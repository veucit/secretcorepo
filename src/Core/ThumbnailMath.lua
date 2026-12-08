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
-- fill: how much of the picture the hair fills (0.8 = 80%, framed on its own box, the way
-- Marketplace hair thumbnails look); lift: move the aim point up (+) or down (-) by this share of
-- the item's height (long hair looks better aimed a little low). Both optional.
export type Preset = { name: string?, yaw: number, pitch: number, zoom: number, fov: number, fill: number?, lift: number?, fovChecked: boolean? }

-- Roblox renders a hair's thumbnail (and its UGC Custom Thumbnail Tool shows it) with a 70 degree
-- vertical field of view, Studio's default camera. Framing for any other FOV puts the hair at the
-- wrong size (v1.15 assumed 32: the hair came out about a third of the picture).
ThumbnailMath.ROBLOX_FOV = 70

ThumbnailMath.BuiltIn = {
	{ name = "Front 3/4", yaw = 28, pitch = 14, zoom = 1.0, fov = 70, fill = 0.85, fovChecked = true },
	{ name = "Front", yaw = 0, pitch = 5, zoom = 1.0, fov = 70, fill = 0.85, fovChecked = true },
	{ name = "Side", yaw = 90, pitch = 5, zoom = 1.0, fov = 70, fill = 0.85, fovChecked = true },
	{ name = "Back 3/4", yaw = 150, pitch = 12, zoom = 1.0, fov = 70, fill = 0.85, fovChecked = true },
	{ name = "Top 3/4", yaw = 30, pitch = 40, zoom = 1.0, fov = 70, fill = 0.85, fovChecked = true },
} :: { Preset }

function ThumbnailMath.getBuiltIn(name: string): Preset?
	for _, p in ThumbnailMath.BuiltIn do
		if p.name == name then
			return p
		end
	end
	return nil
end

-- Steepest camera angle: straight down (or up) has no "up" in the picture, and Roblox's lookAt
-- and our framing would pick different ones.
ThumbnailMath.MAX_PITCH = 85

-- Unit vector from the item center toward the camera.
function ThumbnailMath.direction(yawDeg: number, pitchDeg: number): Vec3
	local m = ThumbnailMath.MAX_PITCH
	local yaw, pitch = math.rad(yawDeg), math.rad(math.clamp(pitchDeg, -m, m))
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

local function dot(a: Vec3, b: Vec3): number
	return a.x * b.x + a.y * b.y + a.z * b.z
end

local function cross(a: Vec3, b: Vec3): Vec3
	return { x = a.y * b.z - a.z * b.y, y = a.z * b.x - a.x * b.z, z = a.x * b.y - a.y * b.x }
end

local function unit(a: Vec3): Vec3
	local m = math.sqrt(dot(a, a))
	if m < 1e-9 then
		return { x = 1, y = 0, z = 0 }
	end
	return { x = a.x / m, y = a.y / m, z = a.z / m }
end

-- Where the camera aims: the box center, moved up/down by `lift` x height.
function ThumbnailMath.target(center: Vec3, size: Vec3, preset: Preset): Vec3
	return { x = center.x, y = center.y + (preset.lift or 0) * size.y, z = center.z }
end

--[[
	Tight framing: the distance at which the box (seen from this direction, aimed at `target`)
	fills `fill` of a square picture. Every corner is projected onto the camera's right/up axes;
	a corner nearer the camera needs more room, so each corner's depth is counted too.
]]
function ThumbnailMath.tightDistance(center: Vec3, size: Vec3, preset: Preset): number
	local d = ThumbnailMath.direction(preset.yaw, preset.pitch) -- toward the camera
	local right = unit(cross({ x = 0, y = 1, z = 0 }, d))
	if math.abs(d.y) > 0.999 then
		right = { x = 1, y = 0, z = 0 }
	end
	local up = cross(d, right)
	local aim = ThumbnailMath.target(center, size, preset)
	local tanHalf = math.tan(math.rad(math.clamp(preset.fov, 1, 120)) / 2) * math.clamp(preset.fill or 0.8, 0.2, 1)
	local need = 0
	for _, sx in { -1, 1 } do
		for _, sy in { -1, 1 } do
			for _, sz in { -1, 1 } do
				local c = {
					x = center.x + sx * size.x / 2 - aim.x,
					y = center.y + sy * size.y / 2 - aim.y,
					z = center.z + sz * size.z / 2 - aim.z,
				}
				local w = math.max(math.abs(dot(c, right)), math.abs(dot(c, up)))
				need = math.max(need, dot(c, d) + w / tanHalf)
			end
		end
	end
	return need * math.max(preset.zoom, 0.05)
end

-- The camera's axes for a preset: d (toward the camera), right, up.
local function axes(preset: Preset): (Vec3, Vec3, Vec3)
	local d = ThumbnailMath.direction(preset.yaw, preset.pitch)
	local right = unit(cross({ x = 0, y = 1, z = 0 }, d))
	if math.abs(d.y) > 0.999 then
		right = { x = 1, y = 0, z = 0 }
	end
	return d, right, cross(d, right)
end

-- Where each box corner lands in the picture (-1..1 = edge of a square picture), seen from
-- `eye` looking at `aim`. For checking the framing.
function ThumbnailMath.project(center: Vec3, size: Vec3, eye: Vec3, aim: Vec3, fov: number): { { u: number, v: number } }
	local look = unit({ x = aim.x - eye.x, y = aim.y - eye.y, z = aim.z - eye.z })
	local right = unit(cross(look, { x = 0, y = 1, z = 0 }))
	if math.abs(look.y) > 0.999 then
		right = { x = 1, y = 0, z = 0 }
	end
	local up = cross(right, look)
	local t = math.tan(math.rad(fov) / 2)
	local out = {}
	for _, sx in { -1, 1 } do
		for _, sy in { -1, 1 } do
			for _, sz in { -1, 1 } do
				local c = {
					x = center.x + sx * size.x / 2 - eye.x,
					y = center.y + sy * size.y / 2 - eye.y,
					z = center.z + sz * size.z / 2 - eye.z,
				}
				local depth = dot(c, look)
				table.insert(out, { u = dot(c, right) / (depth * t), v = dot(c, up) / (depth * t) })
			end
		end
	end
	return out
end

--[[
	Exact framing: aim so the box is centred in the picture (seen in perspective from a 3/4 angle
	the box's middle isn't the picture's middle), then move in until the widest corner touches
	`fill` of the picture. `lift` then moves the hair up/down in the picture by that share of its
	height. Returns eye, aim.
]]
function ThumbnailMath.frame(center: Vec3, size: Vec3, preset: Preset): (Vec3, Vec3)
	local d, right, up = axes(preset)
	local fill = math.clamp(preset.fill or 0.8, 0.2, 1)
	local t = math.tan(math.rad(math.clamp(preset.fov, 1, 120)) / 2)
	local aim = { x = center.x, y = center.y, z = center.z }
	local dist = ThumbnailMath.tightDistance(center, size, { yaw = preset.yaw, pitch = preset.pitch, zoom = 1, fov = preset.fov, fill = fill })
	local function eyeAt(a, r)
		return { x = a.x + d.x * r, y = a.y + d.y * r, z = a.z + d.z * r }
	end
	-- centre and fill depend on each other (perspective), so settle both together. Half steps:
	-- at a wide angle a full step overshoots (near corners swing more than far ones).
	local best, bestErr = { aim = aim, dist = dist }, math.huge
	for _ = 1, 400 do
		local pts = ThumbnailMath.project(center, size, eyeAt(aim, dist), aim, preset.fov)
		local umin, umax, vmin, vmax = math.huge, -math.huge, math.huge, -math.huge
		for _, q in pts do
			umin, umax = math.min(umin, q.u), math.max(umax, q.u)
			vmin, vmax = math.min(vmin, q.v), math.max(vmax, q.v)
		end
		local du, dv = (umin + umax) / 2, (vmin + vmax) / 2
		local m = math.max(umax - du, vmax - dv) -- half the picture the box takes, once centred
		local err = math.max(math.abs(du), math.abs(dv), math.abs(m - fill))
		if err == err and err < bestErr then
			best, bestErr = { aim = aim, dist = dist }, err
		end
		if err < 1e-9 or umin ~= umin then
			break
		end
		local k = dist * t * 0.5
		aim = {
			x = aim.x + (right.x * du + up.x * dv) * k,
			y = aim.y + (right.y * du + up.y * dv) * k,
			z = aim.z + (right.z * du + up.z * dv) * k,
		}
		if m > 0 then
			dist *= math.sqrt(m / fill)
		end
	end
	aim, dist = best.aim, best.dist -- the closest it got (exact for any normal camera)
	-- lift: the hair sits higher (+) or lower (-) in the picture, so the camera aims the other way
	local lift = (preset.lift or 0) * size.y
	if lift ~= 0 then
		aim = { x = aim.x - up.x * lift, y = aim.y - up.y * lift, z = aim.z - up.z * lift }
		-- the hair moved off centre: step back (or in) so its farthest corner is at `fill` again,
		-- never pushed out of the picture
		for _ = 1, 80 do
			local m = 0
			for _, q in ThumbnailMath.project(center, size, eyeAt(aim, dist), aim, preset.fov) do
				m = math.max(m, math.abs(q.u), math.abs(q.v))
			end
			if m ~= m or math.abs(m - fill) < 1e-6 then
				break
			end
			dist *= 1 + (m - fill) * 0.5
		end
	end
	return eyeAt(aim, dist * math.max(preset.zoom, 0.05)), aim
end

-- Camera position in the same space as `center` (it looks at ThumbnailMath.aim).
-- A preset with `fill` is framed exactly on the box; an old one without it keeps the sphere fit.
function ThumbnailMath.eye(center: Vec3, size: Vec3, preset: Preset): Vec3
	if preset.fill then
		return (ThumbnailMath.frame(center, size, preset))
	end
	local d = ThumbnailMath.direction(preset.yaw, preset.pitch)
	local dist = ThumbnailMath.distance(size, preset.fov, preset.zoom)
	return { x = center.x + d.x * dist, y = center.y + d.y * dist, z = center.z + d.z * dist }
end

-- Where the camera looks (pairs with ThumbnailMath.eye).
function ThumbnailMath.aim(center: Vec3, size: Vec3, preset: Preset): Vec3
	if preset.fill then
		local _, a = ThumbnailMath.frame(center, size, preset)
		return a
	end
	return center
end

function ThumbnailMath.normalize(p: any): Preset
	local function num(v: any, default: number, lo: number, hi: number): number
		if type(v) ~= "number" or v ~= v then
			return default
		end
		return math.clamp(v, lo, hi)
	end
	local t = if type(p) == "table" then p else {}
	if t.fovChecked ~= true and type(t.name) == "string" then
		-- a built-in preset saved before the FOV was known: take today's version of it whole
		local b = ThumbnailMath.getBuiltIn(t.name)
		if b then
			local fill, lift = t.fill, t.lift -- set per hair type on top of the preset: keep them
			t = table.clone(b)
			-- 0.8 was the old built-in's own fill, not a hair type's
			t.fill = if fill ~= nil and fill ~= 0.8 then fill else b.fill
			t.lift = lift
		end
	end
	return {
		name = if type(t.name) == "string" then t.name else "Custom",
		yaw = num(t.yaw, 30, -360, 360),
		pitch = num(t.pitch, 12, -89, 89),
		zoom = num(t.zoom, 1, 0.2, 5),
		-- presets saved before the FOV was known carry 32: move them to Roblox's
		fov = if t.fovChecked == true then num(t.fov, ThumbnailMath.ROBLOX_FOV, 5, 90) else ThumbnailMath.ROBLOX_FOV,
		fovChecked = true,
		fill = if t.fill == nil then nil else num(t.fill, 0.8, 0.2, 1),
		lift = if t.lift == nil then nil else num(t.lift, 0, -0.5, 0.5),
	}
end

return ThumbnailMath
