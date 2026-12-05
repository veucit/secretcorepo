--[[
	AvatarCheck: the item on several body types side by side + head/face clipping check.

	Rigs come from Players:CreateHumanoidModelFromDescription with different body scales, plus an
	optional dynamic head (paste a head asset ID in settings) and any rigs you select.

	Approximation (check visually!): the copy is placed exactly as Roblox does (body attachment *
	handle attachment inverse) and scaled by the rig's head size relative to the Classic rig's
	head. Roblox's in-game accessory scaling also uses AvatarPartScaleType and body proportions,
	so the in-game result can differ slightly.

	Clipping uses the hair mesh's real vertices (EditableMesh); if the mesh can't be read the
	rigs still show for a visual check.
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local AssetService = game:GetService("AssetService")

local Core = script.Parent.Parent.Core
local Clipping = require(Core.Clipping)
local Util = require(script.Parent.Util)
local Fitter = require(script.Parent.Fitter)
local Preview = require(script.Parent.Preview)

local AvatarCheck = {}

AvatarCheck.MODEL_NAME = "SecretCo UGC Avatar Check"

AvatarCheck.Bodies = {
	{ name = "Classic", props = { BodyTypeScale = 0, ProportionScale = 0, HeadScale = 1, WidthScale = 1, HeightScale = 1, DepthScale = 1 } },
	{ name = "R15 default", props = { BodyTypeScale = 0.3, ProportionScale = 1, HeadScale = 1, WidthScale = 1, HeightScale = 1, DepthScale = 1 } },
	{ name = "Slender", props = { BodyTypeScale = 1, ProportionScale = 1, HeadScale = 0.95, WidthScale = 0.75, HeightScale = 1.05, DepthScale = 0.8 } },
	{ name = "Wide", props = { BodyTypeScale = 0, ProportionScale = 0, HeadScale = 1, WidthScale = 1, HeightScale = 0.9, DepthScale = 1 } },
	{ name = "Dynamic head", dynamicHead = true, props = { BodyTypeScale = 0.3, ProportionScale = 1, HeadScale = 1, WidthScale = 1, HeightScale = 1, DepthScale = 1 } },
}

local function makeRig(body, dynamicHeadId: number): (Model?, string?)
	if body.dynamicHead and dynamicHeadId <= 0 then
		return nil, "skipped - paste a dynamic head asset ID in the settings box"
	end
	local ok, rig = pcall(function()
		local desc = Instance.new("HumanoidDescription")
		for k, v in body.props do
			(desc :: any)[k] = v
		end
		if body.dynamicHead then
			desc.Head = dynamicHeadId
		end
		return Players:CreateHumanoidModelFromDescription(desc, Enum.HumanoidRigType.R15)
	end)
	if not ok or not rig then
		return nil, "couldn't build rig: " .. tostring(rig)
	end
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
		end
	end
	return rig, nil
end

-- Hair vertices in Handle part space (studs), sampled to <= maxPoints. nil if unreadable.
function AvatarCheck.handleVertices(handle: BasePart, maxPoints: number?): { { x: number, y: number, z: number } }?
	local meshId = ""
	if handle:IsA("MeshPart") then
		meshId = handle.MeshId
	else
		local sm = Util.findSpecialMesh(handle)
		meshId = sm and sm.MeshId or ""
	end
	if meshId == "" then
		return nil
	end
	local ok, verts = pcall(function()
		local mesh = (AssetService :: any):CreateEditableMeshAsync((Content :: any).fromUri(meshId))
		local ids = mesh:GetVertices()
		local step = math.max(1, math.floor(#ids / (maxPoints or 6000)))
		local out = {}
		for i = 1, #ids, step do
			table.insert(out, Util.toTable(mesh:GetPosition(ids[i])))
		end
		mesh:Destroy()
		return out
	end)
	if not ok or type(verts) ~= "table" then
		return nil
	end
	return Clipping.meshToPart(verts, Util.toTable(handle.Size))
end

local function headOf(rig: Model): BasePart?
	local h = rig:FindFirstChild("Head")
	return if h and h:IsA("BasePart") then h else nil
end

export type RigResult = { name: string, ok: boolean, message: string }

--[[
	Build the lineup and analyse. extraRigs: rigs you selected (copied, never modified).
	Returns per-rig results.
]]
function AvatarCheck.run(accessory: Accessory, fitSettings, dynamicHeadId: number, extraRigs: { Model }?): { RigResult }
	AvatarCheck.clear()
	local results: { RigResult } = {}
	local folder = Instance.new("Model")
	folder.Name = AvatarCheck.MODEL_NAME

	local rigs: { { name: string, rig: Model } } = {}
	for _, body in AvatarCheck.Bodies do
		local rig, err = makeRig(body, dynamicHeadId)
		if rig then
			rig.Name = body.name
			table.insert(rigs, { name = body.name, rig = rig })
		else
			table.insert(results, { name = body.name, ok = false, message = err or "?" })
		end
	end
	for _, r in extraRigs or {} do
		local copy = r:Clone()
		for _, d in copy:GetDescendants() do
			if d:IsA("BasePart") then
				d.Anchored = true
			end
		end
		table.insert(rigs, { name = r.Name, rig = copy })
	end

	local refHead = rigs[1] and headOf(rigs[1].rig)
	local refSize = if refHead then refHead.Size.Y else 1
	local handle = Util.findHandle(accessory)
	local vertsPart = handle and AvatarCheck.handleVertices(handle)

	for i, entry in rigs do
		local rig = entry.rig
		rig:PivotTo(CFrame.new(-20 - (i - 1) * 5, rig:GetExtentsSize().Y / 2 + 0.1, -12) * CFrame.Angles(0, math.pi, 0))
		rig.Parent = folder
		local bodyAtt = Preview.findBodyAttachment(rig, fitSettings.attachment)
		local head = headOf(rig)
		if not bodyAtt or not head then
			table.insert(results, { name = entry.name, ok = false, message = "rig has no " .. fitSettings.attachment })
			continue
		end
		local clone = accessory:Clone()
		clone.Name = "CheckItem"
		for _, c in clone:GetChildren() do
			if not c:IsA("BasePart") then
				c:Destroy()
			end
		end
		local factor = head.Size.Y / refSize
		if math.abs(factor - 1) > 1e-3 then
			Fitter.scale(clone, factor)
			local att = Fitter.getHandleAttachment(clone, fitSettings.attachment)
			if att then
				att.Position = att.Position * factor
			end
		end
		local h = Util.findHandle(clone) :: BasePart
		local att = Fitter.getHandleAttachment(clone, fitSettings.attachment) :: Attachment
		h.Anchored = true
		h.CFrame = bodyAtt.WorldCFrame * att.CFrame:Inverse()
		clone.Parent = rig

		if vertsPart then
			local pts = table.create(#vertsPart)
			local s = factor
			for k, v in vertsPart do
				local world = h.CFrame:PointToWorldSpace(Vector3.new(v.x * s, v.y * s, v.z * s))
				pts[k] = Util.toTable(head.CFrame:PointToObjectSpace(world))
			end
			local report = Clipping.analyze(pts, Util.toTable(head.Size))
			table.insert(results, { name = entry.name, ok = not (report.clipsHead or report.coversFace), message = report.summary })
		else
			table.insert(results, { name = entry.name, ok = true, message = "placed - mesh unreadable, check visually" })
		end
	end
	folder.Parent = Workspace
	return results
end

function AvatarCheck.clear()
	local old = Workspace:FindFirstChild(AvatarCheck.MODEL_NAME)
	if old then
		old:Destroy()
	end
end

return AvatarCheck
