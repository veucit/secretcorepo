--[[
	Preview: an R15 dummy that wears a *clone* of the item, plus a translucent box showing the
	allowed bounds (green = inside, red = outside).

	The dummy is built with Players:CreateHumanoidModelFromDescription (default
	HumanoidDescription, R15). If that fails (offline / API restricted in edit mode), insert a rig
	with Avatar > Rig Builder and click "Use selected rig".

	Manual placement: drag/rotate/scale the preview clone's Handle with Studio's tools, then click
	"Apply preview placement" - the fit is read back into the master.
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Core = script.Parent.Parent.Core
local Constants = require(Core.Constants)
local Bounds = require(Core.Bounds)
local Util = require(script.Parent.Util)
local Fitter = require(script.Parent.Fitter)

local Preview = {}

local PREVIEW_ITEM = "PreviewItem"
local BOUNDS_PART = "BoundsBox"

local function isRig(model: Instance): boolean
	return model:IsA("Model") and model:FindFirstChildWhichIsA("Humanoid") ~= nil
end

function Preview.getRig(): Model?
	local m = Workspace:FindFirstChild(Constants.PREVIEW_MODEL)
	if m and isRig(m) then
		return m :: Model
	end
	return nil
end

local function anchorAll(model: Model)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
		end
	end
end

-- Create (or return) the preview dummy. Returns rig, error.
function Preview.ensureRig(bodyScale: string?): (Model?, string?)
	local existing = Preview.getRig()
	if existing then
		return existing, nil
	end
	local ok, result = pcall(function()
		local desc = Instance.new("HumanoidDescription")
		if bodyScale == "Classic" or bodyScale == nil then
			desc.BodyTypeScale = 0
			desc.ProportionScale = 0
		elseif bodyScale == "ProportionsSlender" then
			desc.BodyTypeScale = 1
			desc.ProportionScale = 1
		else
			desc.BodyTypeScale = 1
			desc.ProportionScale = 0
		end
		return Players:CreateHumanoidModelFromDescription(desc, Enum.HumanoidRigType.R15)
	end)
	if not ok or not result then
		return nil, "Couldn't create a dummy (" .. tostring(result) .. "). Insert one with Avatar > Rig Builder, select it and click Use selected rig."
	end
	local rig = result :: Model
	rig.Name = Constants.PREVIEW_MODEL
	anchorAll(rig)
	rig.Parent = Workspace
	local height = rig:GetExtentsSize().Y
	rig:PivotTo(CFrame.new(-8, height / 2 + 0.1, 0) * CFrame.Angles(0, math.pi, 0))
	return rig, nil
end

-- Adopt a user-selected rig as the preview rig (renames it).
function Preview.useRig(model: Instance): (Model?, string?)
	local cur = model
	while cur and not isRig(cur) do
		cur = cur.Parent
	end
	if not cur then
		return nil, "Select a rig (a Model with a Humanoid)."
	end
	local old = Preview.getRig()
	if old and old ~= cur then
		old.Name = Constants.PREVIEW_MODEL .. " (old)"
	end
	cur.Name = Constants.PREVIEW_MODEL
	anchorAll(cur :: Model)
	return cur :: Model, nil
end

function Preview.findBodyAttachment(rig: Model, name: string): Attachment?
	for _, d in rig:GetDescendants() do
		if d:IsA("Attachment") and d.Name == name and d.Parent and d.Parent:IsA("BasePart") then
			local p = d.Parent :: BasePart
			if p.Parent == rig then
				return d
			end
		end
	end
	return nil
end

function Preview.clear(rig: Model?)
	local r = rig or Preview.getRig()
	if not r then
		return
	end
	for _, name in { PREVIEW_ITEM, BOUNDS_PART } do
		local x = r:FindFirstChild(name)
		while x do
			x:Destroy()
			x = r:FindFirstChild(name)
		end
	end
end

function Preview.getPreviewItem(): Accessory?
	local rig = Preview.getRig()
	local item = rig and rig:FindFirstChild(PREVIEW_ITEM)
	return if item and item:IsA("Accessory") then item else nil
end

--[[
	Dress the rig in a clone of `accessory` and draw the bounds box.
	Returns inside (bool?), description string.
]]
function Preview.show(accessory: Accessory, s: Fitter.Settings): (boolean?, string)
	local rig = Preview.getRig()
	if not rig then
		return nil, "No preview rig"
	end
	Preview.clear(rig)
	local bodyAtt = Preview.findBodyAttachment(rig, s.attachment)
	if not bodyAtt then
		return nil, "Rig has no " .. s.attachment
	end

	local clone = accessory:Clone()
	clone.Name = PREVIEW_ITEM
	local handle = Util.findHandle(clone)
	local att = Fitter.getHandleAttachment(clone, s.attachment)
	if not handle or not att then
		clone:Destroy()
		return nil, "Item has no Handle/" .. s.attachment
	end
	-- strip thumbnail config etc. from the preview copy
	for _, c in clone:GetChildren() do
		if c ~= handle then
			c:Destroy()
		end
	end
	handle.Anchored = true
	handle.CFrame = bodyAtt.WorldCFrame * att.CFrame:Inverse()
	clone.Parent = rig

	local inside, detail = nil, "Unknown bounds"
	local box = Fitter.boundsBox(s)
	if box then
		local c = Bounds.center(box)
		local size = Bounds.size(box)
		local part = Instance.new("Part")
		part.Name = BOUNDS_PART
		part.Anchored = true
		part.CanCollide = false
		part.CanTouch = false
		part.CanQuery = false
		part.Locked = true
		part.CastShadow = false
		part.Material = Enum.Material.ForceField
		part.Transparency = 0.6
		part.Size = Util.toVector3(size)
		part.CFrame = bodyAtt.WorldCFrame * CFrame.new(Util.toVector3(c))
		local ok, desc = Fitter.check(accessory, s)
		inside, detail = ok, desc or detail
		part.Color = if ok then Color3.fromRGB(70, 200, 120) else Color3.fromRGB(230, 80, 80)
		local sel = Instance.new("SelectionBox")
		sel.Adornee = part
		sel.LineThickness = 0.02
		sel.Color3 = part.Color
		sel.Parent = part
		part.Parent = rig
	end
	return inside, detail
end

-- Read the (possibly hand-moved) preview clone's placement back into `accessory`.
function Preview.applyPlacement(accessory: Accessory, s: Fitter.Settings): (boolean, string?)
	local rig = Preview.getRig()
	local clone = Preview.getPreviewItem()
	if not rig or not clone then
		return false, "Show the preview first."
	end
	local bodyAtt = Preview.findBodyAttachment(rig, s.attachment)
	local cloneHandle = Util.findHandle(clone)
	local handle = Util.findHandle(accessory)
	local att = Fitter.getHandleAttachment(accessory, s.attachment)
	if not bodyAtt or not cloneHandle or not handle or not att then
		return false, "Missing rig attachment or Handle."
	end
	local factor = cloneHandle.Size.X / handle.Size.X
	if math.abs(factor - 1) > 1e-4 then
		Fitter.scale(accessory, factor)
	end
	att.CFrame = cloneHandle.CFrame:Inverse() * bodyAtt.WorldCFrame
	return true, nil
end

--[[
	Point Studio's 3D view at the dummy's head (and the hair on it), so the fit can be looked at
	without selecting anything or pressing F. angle: front, three_quarter (default), side, back,
	other_side. Only the camera moves.
]]
Preview.VIEWS = { front = 0, three_quarter = 35, side = 90, back = 180, other_side = -90 }

function Preview.viewHead(angle: string?): (boolean, string)
	local rig = Preview.getRig()
	if not rig then
		return false, "There's no dummy in the place yet."
	end
	local head = rig:FindFirstChild("Head")
	if not head or not head:IsA("BasePart") then
		return false, "The dummy has no Head."
	end
	local camera = Workspace.CurrentCamera
	if not camera then
		return false, "Studio has no 3D view camera."
	end
	local name = if angle and Preview.VIEWS[angle] then angle else "three_quarter"
	local points = {}
	local function addPart(part: BasePart)
		for _, c in Bounds.corners(Util.toTable(part.Size)) do
			table.insert(points, part.CFrame:PointToWorldSpace(Util.toVector3(c)))
		end
	end
	addPart(head)
	local item = Preview.getPreviewItem()
	local handle = item and Util.findHandle(item)
	if handle then
		addPart(handle)
	end
	local mn, mx = points[1], points[1]
	for _, p in points do
		mn, mx = mn:Min(p), mx:Max(p)
	end
	local centre = (mn + mx) / 2
	local radius = 0
	for _, p in points do
		radius = math.max(radius, (p - centre).Magnitude)
	end
	local up = head.CFrame.UpVector
	local dir = CFrame.fromAxisAngle(up, math.rad(Preview.VIEWS[name])):VectorToWorldSpace(head.CFrame.LookVector)
	dir = (dir + up * math.tan(math.rad(12))).Unit -- a little from above, like looking at a head
	-- frame it at the view's own field of view (never changed: it is Noah's setting)
	local fov = math.clamp(camera.FieldOfView, 1, 120)
	local distance = radius / math.sin(math.rad(fov / 2)) * 1.08
	local eye = centre + dir * distance
	camera.CFrame = CFrame.lookAt(eye, centre, up)
	camera.Focus = CFrame.new(centre)
	return true, "The 3D view shows the dummy's head from the " .. string.gsub(name, "_", " ") .. (if handle then ", wearing the hair." else " (no hair on it yet).")
end

-- If `meshPart` is currently sitting on the preview rig, return the body attachment to keep placement.
function Preview.bodyAttachmentNear(meshPart: BasePart, attachmentName: string): Attachment?
	local rig = Preview.getRig()
	if not rig then
		return nil
	end
	local a = Preview.findBodyAttachment(rig, attachmentName)
	if a and (meshPart.Position - a.WorldPosition).Magnitude < 6 then
		return a
	end
	return nil
end

return Preview
