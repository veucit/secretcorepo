--[[
	Fitter: placement of the Handle relative to its accessory attachment.

	Roblox measures a rigid accessory in the *attachment's* space: when worn,
	    Handle.CFrame = CharacterAttachment.WorldCFrame * HandleAttachment.CFrame:Inverse()
	so an item point p (in Handle space) lands at HandleAttachment.CFrame:Inverse() * p
	relative to the character's attachment. Every operation here edits only:
	  - HandleAttachment.CFrame (position / rotation of the item relative to the body), and
	  - Handle.Size (+ SpecialMesh.Scale) for scaling,
	so it needs no rig at all. The preview rig just visualises the result.

	The item box uses the Handle's part box (Handle.Size), which for a MeshPart encloses its mesh.
	Roblox's validator may test actual mesh vertices, which is never larger than this box, so a
	pass here is conservative.
]]

local Core = script.Parent.Parent.Core
local Bounds = require(Core.Bounds)
local Constants = require(Core.Constants)
local Util = require(script.Parent.Util)

local Fitter = {}

export type Settings = { typeKey: string, attachment: string, bodyScale: string }

function Fitter.getHandleAttachment(accessory: Instance, attachmentName: string?): Attachment?
	local handle = Util.findHandle(accessory)
	if not handle then
		return nil
	end
	if attachmentName then
		local a = handle:FindFirstChild(attachmentName)
		if a and a:IsA("Attachment") then
			return a
		end
	end
	for _, child in handle:GetChildren() do
		if child:IsA("Attachment") and Constants.ValidAttachmentNames[child.Name] then
			return child
		end
	end
	return nil
end

-- Item AABB in attachment space, as a pure Box.
function Fitter.itemBox(accessory: Instance, attachmentName: string?)
	local handle = Util.findHandle(accessory)
	local att = Fitter.getHandleAttachment(accessory, attachmentName)
	if not handle or not att then
		return nil
	end
	local inv = att.CFrame:Inverse()
	local points = {}
	for _, c in Bounds.corners(Util.toTable(handle.Size)) do
		table.insert(points, Util.toTable(inv * Util.toVector3(c)))
	end
	return Bounds.fromPoints(points)
end

function Fitter.boundsBox(s: Settings)
	return Constants.getBounds(s.bodyScale, s.typeKey, s.attachment)
end

function Fitter.check(accessory: Instance, s: Settings)
	local item = Fitter.itemBox(accessory, s.attachment)
	local box = Fitter.boundsBox(s)
	if not item or not box then
		return nil, "No Handle/attachment or unknown bounds"
	end
	return Bounds.contains(box, item, 1e-3), Bounds.describeOverflow(item, box, 1e-3), item, box
end

-- Move the item by `delta` studs (attachment space: +X left of the character's view, +Y up, -Z front).
function Fitter.nudge(accessory: Instance, attachmentName: string, delta: Vector3)
	local att = Fitter.getHandleAttachment(accessory, attachmentName)
	if att then
		att.CFrame = att.CFrame * CFrame.new(-delta)
	end
end

-- Rotate the item about its own center, around an attachment-space axis.
function Fitter.rotate(accessory: Instance, attachmentName: string, rotation: CFrame)
	local att = Fitter.getHandleAttachment(accessory, attachmentName)
	if not att then
		return
	end
	local m = att.CFrame:Inverse() -- handle space -> attachment space
	local c = m.Position -- handle center in attachment space
	local m2 = CFrame.new(c) * rotation * CFrame.new(-c) * m
	att.CFrame = m2:Inverse()
end

function Fitter.scale(accessory: Instance, factor: number)
	local handle = Util.findHandle(accessory)
	if not handle or factor <= 0 then
		return
	end
	handle.Size = handle.Size * factor
	local mesh = Util.findSpecialMesh(handle)
	if mesh then
		mesh.Scale = mesh.Scale * factor
	end
end

--[[
	Scale down if needed and move the item inside the bounds box.
	options.center: center it in the box (used on first conversion when there is no rig placement).
	options.noScale: only move it, never resize (everything automatic uses this: Noah's rule).
]]
function Fitter.fitInside(accessory: Instance, s: Settings, options: { center: boolean?, margin: number?, noScale: boolean? }?)
	local item = Fitter.itemBox(accessory, s.attachment)
	local box = Fitter.boundsBox(s)
	if not item or not box then
		return nil
	end
	local fit = Bounds.computeFit(
		item,
		box,
		{ margin = options and options.margin or 0.02, center = options and options.center, noScale = options and options.noScale }
	)
	if fit.scale < 1 - 1e-6 then
		Fitter.scale(accessory, fit.scale)
	end
	local t = fit.translation
	if math.abs(t.x) + math.abs(t.y) + math.abs(t.z) > 1e-6 then
		Fitter.nudge(accessory, s.attachment, Util.toVector3(t))
	end
	return fit
end

-- Snapshot of the fit, for presets.
function Fitter.readFit(accessory: Instance, attachmentName: string)
	local handle = Util.findHandle(accessory)
	local att = Fitter.getHandleAttachment(accessory, attachmentName)
	if not handle or not att then
		return nil
	end
	local rx, ry, rz = att.CFrame:ToEulerAnglesXYZ()
	return {
		offset = Util.toTable(att.CFrame.Position),
		rotation = { x = math.deg(rx), y = math.deg(ry), z = math.deg(rz) },
		size = Util.toTable(handle.Size),
	}
end

function Fitter.applyFit(accessory: Instance, attachmentName: string, fit)
	local handle = Util.findHandle(accessory)
	local att = Fitter.getHandleAttachment(accessory, attachmentName)
	if not handle or not att or not fit then
		return false
	end
	if fit.size then
		local newSize = Util.toVector3(fit.size)
		local mesh = Util.findSpecialMesh(handle)
		if mesh and handle.Size.Magnitude > 0 then
			mesh.Scale = mesh.Scale * (newSize.X / handle.Size.X)
		end
		handle.Size = newSize
	end
	local r = fit.rotation
	att.CFrame = CFrame.new(Util.toVector3(fit.offset)) * CFrame.fromEulerAnglesXYZ(math.rad(r.x), math.rad(r.y), math.rad(r.z))
	return true
end

return Fitter
