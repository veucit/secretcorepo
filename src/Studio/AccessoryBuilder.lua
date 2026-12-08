--[[
	AccessoryBuilder: turn an imported MeshPart (or an existing Accessory) into a clean rigid
	Accessory shaped like the Accessory Fitting Tool's output:

	  Accessory  (AccessoryType set)
	    Handle   MeshPart, Material Plastic, Transparency 0, CanCollide off,
	             Anchored off, Massless off (Roblox's final review flags either one)
	      <XAttachment>          Attachment named after the body attachment
	      AvatarPartScaleType    StringValue: Classic | ProportionsNormal | ProportionsSlender
	      SurfaceAppearance      (only in PBR mode)

	Legacy mode (`toLegacy`) swaps the MeshPart Handle for Part + SpecialMesh, the older format.

	NOTE: Handles are never Anchored or Massless. Roblox's final review rejects either. Physics
	doesn't run in edit mode, so staged items stay put without anchoring.
]]

local Core = script.Parent.Parent.Core
local Constants = require(Core.Constants)
local Util = require(script.Parent.Util)
local Fitter = require(script.Parent.Fitter)

local AccessoryBuilder = {}

-- Find the one MeshPart the user means: the selection itself, or the only MeshPart inside a Model.
function AccessoryBuilder.resolveMeshPart(inst: Instance): (MeshPart?, string?)
	if inst:IsA("MeshPart") then
		return inst, nil
	end
	local found = {}
	for _, d in inst:GetDescendants() do
		if d:IsA("MeshPart") then
			table.insert(found, d)
		end
	end
	if #found == 1 then
		return found[1], nil
	elseif #found == 0 then
		return nil, "Select an imported MeshPart (or the Model the 3D importer created)."
	end
	return nil,
		`Found {#found} MeshParts. Rigid accessories must be a single mesh - join them in Blender and re-import.`
end

-- Anchored / Massless must both be off for upload (Roblox's final review flags them).
-- Returns true if anything changed.
function AccessoryBuilder.resetPhysics(handle: BasePart): boolean
	local changed = handle.Anchored or handle.Massless
	handle.Anchored = false
	handle.Massless = false
	return changed
end

function AccessoryBuilder.prepareHandle(handle: BasePart)
	handle.Name = "Handle"
	handle.Material = Enum.Material.Plastic
	handle.Transparency = 0
	handle.CanCollide = false
	handle.CanTouch = false
	AccessoryBuilder.resetPhysics(handle)
	handle.Locked = false
	pcall(function()
		handle.CastShadow = true
	end)
end

-- Remove children Roblox would flag (welds, scripts, stray attachments, importer leftovers).
function AccessoryBuilder.stripExtras(handle: BasePart, keepAttachment: string?): { string }
	local removed = {}
	for _, child in handle:GetChildren() do
		local keep = child:IsA("SurfaceAppearance")
			or child:IsA("SpecialMesh")
			or (child:IsA("Attachment") and child.Name == keepAttachment)
			or (child:IsA("StringValue") and child.Name == "AvatarPartScaleType")
		if not keep then
			table.insert(removed, child.Name .. " (" .. child.ClassName .. ")")
			child:Destroy()
		end
	end
	return removed
end

function AccessoryBuilder.setScaleType(handle: BasePart, bodyScale: string)
	local v = handle:FindFirstChild("AvatarPartScaleType")
	if not v then
		v = Instance.new("StringValue")
		v.Name = "AvatarPartScaleType"
		v.Parent = handle
	end
	(v :: StringValue).Value = bodyScale
end

function AccessoryBuilder.setAccessoryType(accessory: Accessory, typeKey: string)
	local info = Constants.getAccessoryType(typeKey)
	if info then
		pcall(function()
			accessory.AccessoryType = (Enum.AccessoryType :: any)[info.accessoryType]
		end)
	end
end

--[[
	Set the attachment name on the handle. Reuses an existing accessory attachment (renaming it,
	keeping its placement) or creates one at the Handle's center.
	Returns the attachment and whether it was newly created.
]]
function AccessoryBuilder.ensureAttachment(handle: BasePart, attachmentName: string): (Attachment, boolean)
	local existing = handle:FindFirstChild(attachmentName)
	if existing and existing:IsA("Attachment") then
		return existing, false
	end
	for _, child in handle:GetChildren() do
		if child:IsA("Attachment") and Constants.ValidAttachmentNames[child.Name] then
			child.Name = attachmentName
			return child, false
		end
	end
	local att = Instance.new("Attachment")
	att.Name = attachmentName
	att.Parent = handle
	return att, true
end

export type BuildSettings = {
	name: string,
	typeKey: string,
	attachment: string,
	bodyScale: string,
}

--[[
	Convert a MeshPart into an Accessory. A COPY of the MeshPart becomes the Handle; your
	imported original is never moved, changed or deleted.
	rigAttachment: if the mesh is currently placed on a rig, pass that rig's body attachment
	to keep the placement (what the Accessory Fitting Tool does). Otherwise the item is centered
	in the bounds box.
]]
function AccessoryBuilder.fromMeshPart(original: MeshPart, s: BuildSettings, rigAttachment: Attachment?)
	local accessory = Instance.new("Accessory")
	accessory.Name = s.name
	AccessoryBuilder.setAccessoryType(accessory, s.typeKey)

	local meshPart = original:Clone()
	meshPart.CFrame = original.CFrame
	AccessoryBuilder.prepareHandle(meshPart)
	local removed = AccessoryBuilder.stripExtras(meshPart, nil)
	meshPart.Parent = accessory

	local att = Instance.new("Attachment")
	att.Name = s.attachment
	att.Parent = meshPart
	AccessoryBuilder.setScaleType(meshPart, s.bodyScale)

	local placedFromRig = false
	if rigAttachment then
		att.CFrame = meshPart.CFrame:Inverse() * rigAttachment.WorldCFrame
		placedFromRig = true
	else
		att.CFrame = CFrame.new()
		Fitter.fitInside(accessory, s, { center = true, noScale = true })
	end
	return accessory, { removed = removed, placedFromRig = placedFromRig }
end

-- Bring an existing Accessory up to spec (works on a clone; the original is left alone).
function AccessoryBuilder.adopt(original: Accessory, s: BuildSettings)
	local accessory = original:Clone()
	accessory.Name = s.name
	AccessoryBuilder.setAccessoryType(accessory, s.typeKey)
	local handle = Util.findHandle(accessory)
	if not handle then
		accessory:Destroy()
		return nil, "That Accessory has no part named Handle."
	end
	AccessoryBuilder.prepareHandle(handle)
	local att, created = AccessoryBuilder.ensureAttachment(handle, s.attachment)
	local removed = AccessoryBuilder.stripExtras(handle, att.Name)
	AccessoryBuilder.setScaleType(handle, s.bodyScale)
	-- drop extra parts / scripts directly under the accessory
	for _, child in accessory:GetChildren() do
		if child ~= handle and not (child:IsA("Configuration") and child.Name == "ThumbnailConfiguration") then
			table.insert(removed, child.Name .. " (" .. child.ClassName .. ")")
			child:Destroy()
		end
	end
	if created then
		Fitter.fitInside(accessory, s, { center = true, noScale = true })
	end
	return accessory, { removed = removed, placedFromRig = false }
end

--[[
	Legacy format: Handle becomes a Part with a SpecialMesh (FileMesh).
	SpecialMesh.Scale = Handle.Size / MeshPart.MeshSize so the mesh renders at the fitted size.
	Returns a warning string if MeshSize could not be read (then Scale is a guess of 1,1,1).
]]
function AccessoryBuilder.toLegacy(accessory: Accessory): string?
	local handle = Util.findHandle(accessory)
	if not handle or not handle:IsA("MeshPart") then
		return nil
	end
	local mp = handle :: MeshPart
	local part = Instance.new("Part")
	part.Name = "Handle"
	part.Size = mp.Size
	part.CFrame = mp.CFrame
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	AccessoryBuilder.prepareHandle(part)

	local mesh = Instance.new("SpecialMesh")
	mesh.MeshType = Enum.MeshType.FileMesh
	mesh.MeshId = mp.MeshId
	mesh.TextureId = mp.TextureID
	mesh.VertexColor = Vector3.new(1, 1, 1)
	local warning = nil
	local ok, meshSize = pcall(function()
		return (mp :: any).MeshSize
	end)
	if ok and typeof(meshSize) == "Vector3" and meshSize.X > 0 and meshSize.Y > 0 and meshSize.Z > 0 then
		mesh.Scale = mp.Size / meshSize
	else
		mesh.Scale = Vector3.new(1, 1, 1)
		warning = "Couldn't read MeshPart.MeshSize; SpecialMesh.Scale set to 1,1,1 - check the size in Studio."
	end
	mesh.Parent = part

	for _, child in mp:GetChildren() do
		if not child:IsA("SurfaceAppearance") then
			child.Parent = part
		end
	end
	part.Parent = accessory
	mp:Destroy()
	return warning
end

return AccessoryBuilder
