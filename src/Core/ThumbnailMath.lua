--!strict
--[[
	ThumbnailMath: camera placement for consistent thumbnails. Pure.

	A preset is { yaw, pitch, zoom, fov } in degrees / multiplier. The camera orbits the item's
	center; yaw 0 = straight in front (Roblox front is -Z), positive yaw swings toward +X
	(the item's left side as you look at it), positive pitch looks down from above.
	Distance is chosen so the item's bounding sphere fills the view at zoom 1.
]]

local ThumbnailMath = {}

export type Vec3 = { x: number, y: number, z: number }
export type Preset = { name: string?, yaw: number, pitch: number, zoom: number, fov: number }

ThumbnailMath.BuiltIn = {
	{ name = "Front 3/4", yaw = 30, pitch = 12, zoom = 1.0, fov = 30 },
	{ name = "Front", yaw = 0, pitch = 5, zoom = 1.0, fov = 30 },
	{ name = "Side", yaw = 90, pitch = 5, zoom = 1.0, fov = 30 },
	{ name = "Back 3/4", yaw = 150, pitch = 12, zoom = 1.0, fov = 30 },
	{ name = "Top 3/4", yaw = 30, pitch = 40, zoom = 1.05, fov = 30 },
} :: { Preset }

function ThumbnailMath.getBuiltIn(name: string): Preset?
	for _, p in ThumbnailMath.BuiltIn do
		if p.name == name then
			return p
		end
	end
	return nil
end

-- Unit vector from the item center toward the camera.
function ThumbnailMath.direction(yawDeg: number, pitchDeg: number): Vec3
	local yaw, pitch = math.rad(yawDeg), math.rad(pitchDeg)
	return {
		x = math.sin(yaw) * math.cos(pitch),
		y = math.sin(pitch),
		z = -math.cos(yaw) * math.cos(pitch),
	}
end

function ThumbnailMath.distance(size: Vec3, fovDeg: number, zoom: number): number
	local radius = math.sqrt(size.x * size.x + size.y * size.y + size.z * size.z) / 2
	local half = math.rad(math.clamp(fovDeg, 1, 120)) / 2
	return (radius / math.sin(half)) * math.max(zoom, 0.05)
end

-- Camera position (look at `center`) in the same space as `center`.
function ThumbnailMath.eye(center: Vec3, size: Vec3, preset: Preset): Vec3
	local d = ThumbnailMath.direction(preset.yaw, preset.pitch)
	local dist = ThumbnailMath.distance(size, preset.fov, preset.zoom)
	return { x = center.x + d.x * dist, y = center.y + d.y * dist, z = center.z + d.z * dist }
end

function ThumbnailMath.normalize(p: any): Preset
	local function num(v: any, default: number, lo: number, hi: number): number
		if type(v) ~= "number" or v ~= v then
			return default
		end
		return math.clamp(v, lo, hi)
	end
	local t = if type(p) == "table" then p else {}
	return {
		name = if type(t.name) == "string" then t.name else "Custom",
		yaw = num(t.yaw, 30, -360, 360),
		pitch = num(t.pitch, 12, -89, 89),
		zoom = num(t.zoom, 1, 0.2, 5),
		fov = num(t.fov, 30, 5, 90),
	}
end

return ThumbnailMath
