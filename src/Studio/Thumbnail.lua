--[[
	Thumbnail: consistent Marketplace thumbnail framing for every recolor.

	Roblox docs (marketplace/custom-thumbnails.md): thumbnail data is stored in a child
	"ThumbnailConfiguration" of the Accessory that "parents a CameraTarget and CameraValue", made
	by the official "UGC Custom Thumbnail Tool" plugin.

	UNCERTAIN: the docs don't spell out the exact child names/classes or whether CameraValue is
	relative to the target. We write:
	    ThumbnailConfiguration  (Configuration)
	      ThumbnailCameraTarget (ObjectValue -> Handle)
	      ThumbnailCameraValue  (CFrameValue: camera CFrame relative to the Handle)
	The ROBUST path is "Copy from reference": make ONE item's thumbnail with the official tool,
	select it, click Copy to all - the exact structure is cloned to every recolor (ObjectValues
	are re-pointed to the matching part in each copy). Recolors share geometry, so the same
	relative camera gives identical framing.
]]

local Workspace = game:GetService("Workspace")

local Core = script.Parent.Parent.Core
local ThumbnailMath = require(Core.ThumbnailMath)
local Bounds = require(Core.Bounds)
local Util = require(script.Parent.Util)
local Fitter = require(script.Parent.Fitter)

local Thumbnail = {}

Thumbnail.CONFIG_NAME = "ThumbnailConfiguration"
Thumbnail.TARGET_NAME = "ThumbnailCameraTarget"
Thumbnail.VALUE_NAME = "ThumbnailCameraValue"

--[[
	Camera CFrame (world) for a preset. The camera orbits the item as if worn: yaw 0 looks at the
	character's front. `attachmentWorld` is where the body attachment would be; by default we use
	the item's own Handle placement (Handle.CFrame * att.CFrame).
]]
function Thumbnail.cameraWorldCFrame(accessory: Accessory, attachmentName: string, preset): CFrame?
	local handle = Util.findHandle(accessory)
	local att = Fitter.getHandleAttachment(accessory, attachmentName)
	local box = Fitter.itemBox(accessory, attachmentName)
	if not handle or not att or not box then
		return nil
	end
	local attWorld = handle.CFrame * att.CFrame
	local p = ThumbnailMath.normalize(preset)
	local center = Bounds.center(box)
	local eye = ThumbnailMath.eye(center, Bounds.size(box), p)
	local centerW = attWorld * Util.toVector3(ThumbnailMath.aim(center, Bounds.size(box), p))
	local eyeW = attWorld * Util.toVector3(eye)
	return CFrame.lookAt(eyeW, centerW, attWorld.UpVector)
end

-- Write a ThumbnailConfiguration on the accessory from a preset. Returns camera world CFrame.
function Thumbnail.apply(accessory: Accessory, attachmentName: string, preset): CFrame?
	local handle = Util.findHandle(accessory)
	local cam = Thumbnail.cameraWorldCFrame(accessory, attachmentName, preset)
	if not handle or not cam then
		return nil
	end
	local old = accessory:FindFirstChild(Thumbnail.CONFIG_NAME)
	if old then
		old:Destroy()
	end
	local config = Instance.new("Configuration")
	config.Name = Thumbnail.CONFIG_NAME
	local target = Instance.new("ObjectValue")
	target.Name = Thumbnail.TARGET_NAME
	target.Value = handle
	target.Parent = config
	local value = Instance.new("CFrameValue")
	value.Name = Thumbnail.VALUE_NAME
	value.Value = handle.CFrame:Inverse() * cam
	value.Parent = config
	config.Parent = accessory
	return cam
end

--[[
	Clone `reference`'s ThumbnailConfiguration onto each target. ObjectValues that point inside the
	reference are re-pointed to the same-path instance in the target.
	Returns count copied, list of error strings.
]]
function Thumbnail.copyFrom(reference: Accessory, targets: { Accessory }): (number, { string })
	local src = reference:FindFirstChild(Thumbnail.CONFIG_NAME)
	if not src then
		return 0, { reference.Name .. " has no ThumbnailConfiguration. Make one with the UGC Custom Thumbnail Tool first." }
	end
	local errors, count = {}, 0
	for _, target in targets do
		if target == reference then
			continue
		end
		local old = target:FindFirstChild(Thumbnail.CONFIG_NAME)
		if old then
			old:Destroy()
		end
		local copy = src:Clone()
		for _, v in copy:GetDescendants() do
			if v:IsA("ObjectValue") and v.Value then
				local path = Util.relativePath(reference, v.Value)
				local mapped = path and Util.resolvePath(target, path)
				if mapped then
					v.Value = mapped
				else
					table.insert(errors, `{target.Name}: couldn't re-point {v.Name}`)
				end
			end
		end
		copy.Parent = target
		count += 1
	end
	return count, errors
end

-- Move the Studio viewport camera to the item's thumbnail view. Returns the previous CFrame.
local savedCamera: CFrame? = nil
function Thumbnail.previewInViewport(accessory: Accessory, preset): boolean
	local config = accessory:FindFirstChild(Thumbnail.CONFIG_NAME)
	local camera = Workspace.CurrentCamera
	if not config or not camera then
		return false
	end
	local target = config:FindFirstChildWhichIsA("ObjectValue")
	local value = config:FindFirstChildWhichIsA("CFrameValue")
	if not target or not value or not target.Value or not target.Value:IsA("BasePart") then
		return false
	end
	savedCamera = savedCamera or camera.CFrame
	camera.CFrame = (target.Value :: BasePart).CFrame * value.Value
	if preset and preset.fov then
		camera.FieldOfView = preset.fov
	end
	return true
end

function Thumbnail.restoreViewport()
	local camera = Workspace.CurrentCamera
	if camera and savedCamera then
		camera.CFrame = savedCamera
		camera.FieldOfView = 70
	end
	savedCamera = nil
end

return Thumbnail
