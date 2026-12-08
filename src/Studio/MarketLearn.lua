--[[
	MarketLearn: measure public Marketplace hairs, so auto-fit starts from how real hairs sit.

	Noah (or the AI helper, with ids Noah's side chose) gives catalog asset ids and a hair type.
	For each id the plugin loads the hair with Roblox's own InsertService (the same as inserting it
	from the Toolbox), WITHOUT putting it in the place: it is never parented, so nothing in the
	place changes and there is no undo step. It reads a few numbers (size and where it sits
	relative to HairAttachment, and its thumbnail camera if it has one), then destroys the copy.
	Nobody else's mesh or texture is kept or reused; only the numbers, the id and the name are
	saved (in this plugin's settings on this PC). Nothing is sent anywhere.
]]

local InsertService = game:GetService("InsertService")
local AssetService = game:GetService("AssetService")

local Core = script.Parent.Parent.Core
local Bounds = require(Core.Bounds)
local Learned = require(Core.Learned)
local Constants = require(Core.Constants)
local HairTypes = require(Core.HairTypes)
local ThumbnailMath = require(Core.ThumbnailMath)
local Util = require(script.Parent.Util)

local MarketLearn = {}

MarketLearn.MAX_IDS = 15 -- per request (each load takes a second or two)

-- tests replace this
MarketLearn.load = function(id: number): (Instance?, string?)
	local ok, res = pcall(function()
		return InsertService:LoadAsset(id)
	end)
	if ok and res then
		return res, nil
	end
	local ok2, objs = pcall(function()
		return game:GetObjects("rbxassetid://" .. tostring(id))
	end)
	if ok2 and type(objs) == "table" and objs[1] then
		local holder = Instance.new("Model")
		for _, o in objs do
			o.Parent = holder
		end
		return holder, nil
	end
	return nil, tostring(res)
end

local function findAccessory(root: Instance): Accessory?
	if root:IsA("Accessory") then
		return root
	end
	return root:FindFirstChildWhichIsA("Accessory", true)
end

--[[
	The hair's real box in Handle space: centre and size. A MeshPart's mesh fills Handle.Size.
	InsertService often gives an old-style Part + SpecialMesh instead, whose mesh does NOT follow
	the Part's size: its size is the mesh's own size x Scale, moved by Offset. The mesh's own size
	is read from a MeshPart made from the same MeshId (never parented, destroyed right away).
]]
MarketLearn.meshSize = function(meshId: string): Vector3?
	local ok, mp = pcall(function()
		return (AssetService :: any):CreateMeshPartAsync((Content :: any).fromUri(meshId))
	end)
	if not ok or not mp then
		return nil
	end
	local size = (mp :: any).MeshSize
	pcall(function()
		mp:Destroy()
	end)
	return if typeof(size) == "Vector3" then size else nil
end

local function handleBox(handle: BasePart): (Vector3?, Vector3?, string?)
	if handle:IsA("MeshPart") then
		return Vector3.new(0, 0, 0), handle.Size, nil
	end
	local mesh = handle:FindFirstChildWhichIsA("SpecialMesh")
	if not mesh then
		return nil, nil, "it has no mesh"
	end
	if mesh.MeshType ~= Enum.MeshType.FileMesh or mesh.MeshId == "" then
		return nil, nil, "its mesh isn't a file mesh"
	end
	local native = MarketLearn.meshSize(mesh.MeshId)
	if not native then
		return nil, nil, "its mesh size couldn't be read"
	end
	return mesh.Offset, native * mesh.Scale, nil
end

-- How the hair's own thumbnail camera frames it: share of a square FOV-70 picture, and the angle.
local function cameraOf(acc: Accessory, att: Attachment, centre: Vector3, size: Vector3)
	local cfg = acc:FindFirstChild("ThumbnailConfiguration")
	local value = cfg and cfg:FindFirstChild("ThumbnailCameraValue")
	if not value or not value:IsA("CFrameValue") then
		return nil
	end
	local cam = value.Value -- relative to the Handle
	local t = math.tan(math.rad(ThumbnailMath.ROBLOX_FOV) / 2)
	local fill = 0
	for _, sx in { -1, 1 } do
		for _, sy in { -1, 1 } do
			for _, sz in { -1, 1 } do
				local p = cam:PointToObjectSpace(centre + Vector3.new(sx, sy, sz) * size / 2)
				if p.Z >= -1e-3 then
					return nil -- inside or behind: not a usable camera
				end
				fill = math.max(fill, math.abs(p.X / (-p.Z * t)), math.abs(p.Y / (-p.Z * t)))
			end
		end
	end
	-- camera position seen from the hair's centre, in attachment space (+Y up, -Z front)
	local inv = att.CFrame:Inverse()
	local d = (inv * cam.Position) - (inv * centre)
	if d.Magnitude < 1e-6 then
		return nil
	end
	d = d.Unit
	return {
		fill = math.floor(fill * 1000 + 0.5) / 1000,
		yaw = math.floor(math.deg(math.atan2(d.X, -d.Z)) * 10 + 0.5) / 10,
		pitch = math.floor(math.deg(math.asin(math.clamp(d.Y, -1, 1))) * 10 + 0.5) / 10,
	}
end

--[[
	Measure one loaded hair. Returns a Learned.Sample, or nil and why it can't be used.
	(InsertService reports AccessoryType Unknown for most hairs, so Unknown counts as hair; the
	HairAttachment check is what matters.)
]]
function MarketLearn.measureAccessory(acc: Accessory, id: number)
	local okType, accType = pcall(function()
		return (acc :: any).AccessoryType
	end)
	if okType and accType ~= nil and accType ~= Enum.AccessoryType.Hair and accType ~= Enum.AccessoryType.Unknown then
		return nil, "it isn't a hair (" .. tostring(accType.Name) .. ")"
	end
	local handle = Util.findHandle(acc)
	if not handle then
		return nil, "it has no Handle"
	end
	local att = handle:FindFirstChild("HairAttachment")
	if not att or not att:IsA("Attachment") then
		return nil, "it doesn't sit on HairAttachment"
	end
	local centre, size, whyBox = handleBox(handle)
	if not centre or not size then
		return nil, whyBox
	end
	-- a hair made for Normal/Slender proportions is smaller in studs: bring it to Classic units
	-- (the units of HairTypes), the same factor auto-fit multiplies by for those proportions
	local scaleTag = handle:FindFirstChild("AvatarPartScaleType")
	local scaleName = if scaleTag and scaleTag:IsA("StringValue") then scaleTag.Value else "Classic"
	local hairBox = Constants.getBounds(scaleName, "Hair", "HairAttachment") or Constants.getBounds("Classic", "Hair", "HairAttachment")
	local sf = if hairBox then HairTypes.scaleFactor(hairBox) else 1
	if sf <= 0 then
		sf = 1
	end
	local inv = att.CFrame:Inverse()
	local points = {}
	for _, c in Bounds.corners(Util.toTable(size)) do
		table.insert(points, Util.toTable((inv * (centre + Util.toVector3(c))) / sf))
	end
	local m = Learned.measure(Bounds.fromPoints(points))
	local why = Learned.implausible(m)
	if why then
		return nil, "its size doesn't look like a hair: " .. why
	end
	local sample: any = m
	sample.id = id
	sample.name = string.sub(acc.Name, 1, 60)
	sample.sf = math.floor(sf * 1000 + 0.5) / 1000 -- 1 = made for Classic
	local okC, cam = pcall(cameraOf, acc, att :: Attachment, centre, size)
	sample.camera = if okC then cam else nil
	return sample, nil
end

-- Load, measure, destroy. Always destroys what it loaded.
function MarketLearn.measureId(id: number)
	local root, err = MarketLearn.load(id)
	if not root then
		return nil, "couldn't load it (" .. tostring(err) .. ")"
	end
	local okM, sample, why = pcall(function()
		local acc = findAccessory(root)
		if not acc then
			return nil, "it isn't an accessory"
		end
		return MarketLearn.measureAccessory(acc, id)
	end)
	pcall(function()
		root:Destroy()
	end)
	if not okM then
		return nil, "couldn't measure it (" .. tostring(sample) .. ")"
	end
	return sample, why
end

--[[
	store = { get: () -> {[hairType]: {Sample}}, set: ({[hairType]: {Sample}}) -> () }
	progress(n) is called after each id; stop() true = give up (nothing is saved).
	Returns ok, a plain-text report, and data for Studio Control.
]]
function MarketLearn.learn(store, hairType: string, ids: { number }, progress: ((number) -> ())?, stop: (() -> boolean)?)
	if #ids == 0 then
		return false, "Give catalog ids (numbers or catalog links).", nil
	end
	if #ids > MarketLearn.MAX_IDS then
		return false, "At most " .. MarketLearn.MAX_IDS .. " ids at a time.", nil
	end
	local measured = {}
	for i, id in ids do
		if stop and stop() then
			return false, "Stopped (the AI helper was turned off): nothing was saved.", nil
		end
		local sample, why = MarketLearn.measureId(id)
		table.insert(measured, { id = id, sample = sample, why = why })
		if progress then
			progress(i)
		end
	end
	-- save once, at the end, re-reading the settings so nothing in between is lost
	local all = store.get()
	local list = all[hairType] or {}
	local lines, results = {}, {}
	for _, mres in measured do
		local id, sample, why = mres.id, mres.sample, mres.why
		if sample then
			list = Learned.add(list, sample)
			table.insert(results, { id = id, ok = true, name = sample.name, width = sample.width, top_above = sample.topAbove, back = sample.back, camera = sample.camera })
			table.insert(lines, string.format("%d %s: width %.2f, top %.2f above, %.2f back", id, sample.name, sample.width, sample.topAbove, sample.back))
		else
			table.insert(results, { id = id, ok = false, why = why })
			table.insert(lines, string.format("%d: not used, %s", id, tostring(why)))
		end
	end
	all[hairType] = list
	store.set(all)
	local prof = Learned.aggregate(list)
	local used = prof ~= nil and prof.n >= Learned.MIN_SAMPLES
	table.insert(lines, MarketLearn.describe(hairType, prof))
	return true, table.concat(lines, "\n"), { hair_type = hairType, results = results, profile = MarketLearn.export(prof), used = used }
end

function MarketLearn.export(prof)
	if not prof then
		return nil
	end
	return {
		n = prof.n,
		width = prof.width,
		top_above = prof.topAbove,
		back = prof.back,
		height = prof.height,
		used_ids = prof.used,
		dropped_ids = prof.dropped,
	}
end

function MarketLearn.describe(hairType: string, prof): string
	if not prof then
		return hairType .. ": no marketplace hairs measured yet (auto-fit uses the built-in numbers)."
	end
	local s = string.format(
		"%s: %d hair(s) - width %.2f (+/-%.2f), top %.2f above, %.2f back",
		hairType,
		prof.n,
		prof.width.median,
		prof.width.spread,
		prof.topAbove.median,
		prof.back.median
	)
	if prof.dropped and #prof.dropped > 0 then
		local ids = {}
		for _, id in prof.dropped do
			table.insert(ids, tostring(id))
		end
		s ..= ". Left out as too different from the rest: " .. table.concat(ids, ", ")
	end
	if prof.n < Learned.MIN_SAMPLES then
		return s .. string.format(". Auto-fit uses the top height and depth from %d hairs on (it never resizes).", Learned.MIN_SAMPLES)
	end
	return s .. ". Auto-fit uses the top height and depth (width is for information: it never resizes)."
end

return MarketLearn
