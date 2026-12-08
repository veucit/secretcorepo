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

--[[
	Move an item's thumbnail camera by hand: zoom (distance x this, 0.8 = closer), orbit (degrees
	around the hair, positive = counter-clockwise seen from above), pitch (degrees, positive = higher, looking down
	more), or reset to the automatic framing. The camera turns around the middle of the hair's box
	and keeps its framing offset. Writes ThumbnailCameraValue, the same value Roblox's UGC Custom
	Thumbnail Tool writes.
]]
function Thumbnail.adjust(accessory: Accessory, attachmentName: string, change: { [string]: any }, preset): (boolean, string)
	if change.reset then
		if Thumbnail.apply(accessory, attachmentName, preset) then
			return true, "Thumbnail camera reset to the automatic framing."
		end
		return false, "Couldn't frame it (no Handle or attachment)."
	end
	local cam, part = Thumbnail.worldCamera(accessory)
	local config = accessory:FindFirstChild(Thumbnail.CONFIG_NAME)
	local value = config and config:FindFirstChildWhichIsA("CFrameValue")
	local handle = Util.findHandle(accessory)
	local att = Fitter.getHandleAttachment(accessory, attachmentName)
	local box = Fitter.itemBox(accessory, attachmentName)
	if not cam or not part or not value then
		return false, "It has no thumbnail camera yet."
	end
	if not handle or not att or not box then
		return false, "No Handle or attachment."
	end
	local attWorld = handle.CFrame * att.CFrame
	local pivot = attWorld * Util.toVector3(Bounds.center(box))
	local up = attWorld.UpVector
	local done = {}
	if type(change.orbit) == "number" and change.orbit == change.orbit and change.orbit ~= 0 then
		local a = math.rad(math.clamp(change.orbit, -180, 180))
		cam = CFrame.new(pivot) * CFrame.fromAxisAngle(up, a) * CFrame.new(-pivot) * cam
		table.insert(done, string.format("orbit %+.0f°", math.deg(a)))
	end
	if type(change.pitch) == "number" and change.pitch == change.pitch and change.pitch ~= 0 then
		local o = cam.Position - pivot
		local axis = o:Cross(up)
		if o.Magnitude > 1e-4 and axis.Magnitude > 1e-4 then
			local elev = math.deg(math.asin(math.clamp(o.Unit:Dot(up), -1, 1)))
			-- never past 80 degrees, and never the other way than asked (it may already be past)
			local delta = math.clamp(elev + change.pitch, math.min(-80, elev), math.max(80, elev)) - elev
			if math.abs(delta) > 1e-3 then
				cam = CFrame.new(pivot) * CFrame.fromAxisAngle(axis.Unit, math.rad(delta)) * CFrame.new(-pivot) * cam
				table.insert(done, string.format("%s %.0f°", if delta >= 0 then "up" else "down", math.abs(delta)))
			end
		end
	end
	if type(change.zoom) == "number" and change.zoom == change.zoom and change.zoom ~= 1 then
		local f = math.clamp(change.zoom, 0.2, 5)
		cam = CFrame.new(pivot + (cam.Position - pivot) * f) * cam.Rotation
		table.insert(done, string.format("distance x%.2f", f))
	end
	if type(change.distance) == "number" and change.distance == change.distance then
		local d = math.clamp(change.distance, 0.3, 50)
		local o = cam.Position - pivot
		if o.Magnitude > 1e-4 then
			cam = CFrame.new(pivot + o.Unit * d) * cam.Rotation
			table.insert(done, string.format("distance %.2f studs", d))
		end
	end
	if #done == 0 then
		return false, "Nothing to change (give zoom, distance, orbit, pitch or reset)."
	end
	(value :: CFrameValue).Value = part.CFrame:Inverse() * cam
	return true, "Thumbnail camera: " .. table.concat(done, ", ") .. string.format(" (now %.2f studs from the hair's middle).", (cam.Position - pivot).Magnitude)
end

-- Move the Studio viewport camera to the item's thumbnail view. Returns the previous CFrame.
local savedCamera: CFrame? = nil
local savedFocus: CFrame? = nil
local savedFov: number? = nil
local viewToken = 0
local viewing: { cframe: CFrame, fov: number }? = nil

-- Noah moved the 3D view away from the thumbnail camera we last showed.
function Thumbnail.userMovedAway(camera: Camera): boolean
	return viewing ~= nil
		and ((camera.CFrame.Position - viewing.cframe.Position).Magnitude > 0.01 or camera.CFrame.LookVector:Dot(viewing.cframe.LookVector) < 0.9999)
end

-- The thumbnail camera of `accessory` in world space (nil if it has no thumbnail).
function Thumbnail.worldCamera(accessory: Accessory): (CFrame?, BasePart?)
	local config = accessory:FindFirstChild(Thumbnail.CONFIG_NAME)
	local target = config and config:FindFirstChildWhichIsA("ObjectValue")
	local value = config and config:FindFirstChildWhichIsA("CFrameValue")
	if not target or not value or not target.Value or not target.Value:IsA("BasePart") then
		return nil, nil
	end
	local part = target.Value :: BasePart
	return part.CFrame * (value :: CFrameValue).Value, part
end

-- Point Studio's 3D view through the thumbnail camera (same place, angle and field of view), so
-- Noah sees what the thumbnail will show. Set again a moment later in case Studio's own camera
-- moved it back (e.g. right after a selection change).
function Thumbnail.previewInViewport(accessory: Accessory, preset): boolean
	local camera = Workspace.CurrentCamera
	local cf, part = Thumbnail.worldCamera(accessory)
	if not camera or not cf or not part then
		return false
	end
	if not savedCamera then
		savedCamera, savedFocus, savedFov = camera.CFrame, camera.Focus, camera.FieldOfView
	elseif Thumbnail.userMovedAway(camera) then
		-- Noah moved the view since our last preview: that's his view now (his FOV is still the
		-- one we saved: the live one is ours)
		savedCamera, savedFocus = camera.CFrame, camera.Focus
	end
	local fov = if preset and preset.fov then preset.fov else camera.FieldOfView
	viewToken += 1
	local token = viewToken
	local function put()
		if token ~= viewToken then
			return
		end
		local now = Thumbnail.worldCamera(accessory) or cf
		camera.FieldOfView = fov
		camera.CFrame = now
		-- Studio turns its camera toward Focus: put it on the camera's own line of sight (as far as
		-- the hair), or the view swings onto the Handle's centre (8 degrees off at the pause)
		local reach = math.max((now.Position - (part :: BasePart).Position).Magnitude, 0.5)
		camera.Focus = CFrame.new(now.Position + now.LookVector * reach)
		viewing = { cframe = now, fov = fov }
	end
	put()
	task.delay(0.3, put)
	task.delay(1, put)
	return true
end

-- Stop putting the thumbnail camera back (something else, e.g. the fit view, uses the 3D view now).
function Thumbnail.forgetView()
	viewToken += 1
	viewing = nil
end

-- What the 3D view shows compared with the thumbnail camera (for the AI to check).
function Thumbnail.viewportState(): { [string]: any }?
	local camera = Workspace.CurrentCamera
	if not viewing or not camera then
		return nil
	end
	local off = (camera.CFrame.Position - viewing.cframe.Position).Magnitude
	local turned = math.deg(math.acos(math.clamp(camera.CFrame.LookVector:Dot(viewing.cframe.LookVector), -1, 1)))
	return {
		fov = viewing.fov,
		matches = off < 0.01 and turned < 0.5 and math.abs(camera.FieldOfView - viewing.fov) < 0.01,
		off_studs = math.floor(off * 1000 + 0.5) / 1000,
		off_degrees = math.floor(turned * 10 + 0.5) / 10,
	}
end

function Thumbnail.restoreViewport()
	viewToken += 1
	local camera = Workspace.CurrentCamera
	-- only put the view back if it still shows our thumbnail camera: if Noah moved it, leave it
	local shownFov = viewing and viewing.fov
	local moved = viewing == nil or (camera ~= nil and Thumbnail.userMovedAway(camera))
	viewing = nil
	if camera and savedCamera and moved then
		if shownFov and math.abs(camera.FieldOfView - shownFov) < 0.01 then
			camera.FieldOfView = savedFov or 70 -- he moved, but the field of view is still ours
		end
	elseif camera and savedCamera then
		camera.CFrame = savedCamera
		if savedFocus then
			camera.Focus = savedFocus
		end
		camera.FieldOfView = savedFov or 70
	end
	savedCamera, savedFocus, savedFov = nil, nil, nil
end

return Thumbnail
