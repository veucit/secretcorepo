--!strict
--[[
	Bounds: pure box math used by the fitter and the validator.

	All vectors are plain tables { x, y, z } so this runs outside Roblox.
	The Studio layer converts Vector3/CFrame into these before calling.

	Model: an item's points are expressed in the *attachment's* local space (what Roblox measures
	against). The allowed box is Constants.Bounds[...] in that same space.
]]

export type Vec3 = { x: number, y: number, z: number }
export type Box = { min: Vec3, max: Vec3 }
export type FitResult = {
	scale: number, -- uniform scale to apply about the item's center (<= 1 unless allowGrow)
	translation: Vec3, -- move to apply after scaling, in attachment space
	fits: boolean, -- true if the result is inside the box
}

local Bounds = {}

local AXES = { "x", "y", "z" }

function Bounds.vec(x: number, y: number, z: number): Vec3
	return { x = x, y = y, z = z }
end

function Bounds.center(b: Box): Vec3
	return {
		x = (b.min.x + b.max.x) / 2,
		y = (b.min.y + b.max.y) / 2,
		z = (b.min.z + b.max.z) / 2,
	}
end

function Bounds.size(b: Box): Vec3
	return { x = b.max.x - b.min.x, y = b.max.y - b.min.y, z = b.max.z - b.min.z }
end

function Bounds.fromCenterSize(c: Vec3, s: Vec3): Box
	return {
		min = { x = c.x - s.x / 2, y = c.y - s.y / 2, z = c.z - s.z / 2 },
		max = { x = c.x + s.x / 2, y = c.y + s.y / 2, z = c.z + s.z / 2 },
	}
end

-- Axis-aligned box around a list of points.
function Bounds.fromPoints(points: { Vec3 }): Box
	assert(#points > 0, "fromPoints needs at least one point")
	local p0 = points[1]
	local mn = { x = p0.x, y = p0.y, z = p0.z }
	local mx = { x = p0.x, y = p0.y, z = p0.z }
	for i = 2, #points do
		local p = points[i]
		for _, a in AXES do
			local v = (p :: any)[a]
			if v < (mn :: any)[a] then
				(mn :: any)[a] = v
			end
			if v > (mx :: any)[a] then
				(mx :: any)[a] = v
			end
		end
	end
	return { min = mn, max = mx }
end

-- The 8 corners of a box of `size` centered on the origin (a part's local corners).
function Bounds.corners(size: Vec3): { Vec3 }
	local hx, hy, hz = size.x / 2, size.y / 2, size.z / 2
	local out = {}
	for _, sx in { -1, 1 } do
		for _, sy in { -1, 1 } do
			for _, sz in { -1, 1 } do
				table.insert(out, { x = sx * hx, y = sy * hy, z = sz * hz })
			end
		end
	end
	return out
end

--[[
	How far `inner` sticks out of `outer` on each side. All values >= 0.
	Returns { minX, maxX, minY, maxY, minZ, maxZ } style table keyed "x-", "x+", ...
]]
function Bounds.overflow(inner: Box, outer: Box): { [string]: number }
	local o = {}
	for _, a in AXES do
		o[a .. "-"] = math.max(0, (outer.min :: any)[a] - (inner.min :: any)[a])
		o[a .. "+"] = math.max(0, (inner.max :: any)[a] - (outer.max :: any)[a])
	end
	return o
end

function Bounds.maxOverflow(inner: Box, outer: Box): number
	local m = 0
	for _, v in Bounds.overflow(inner, outer) do
		m = math.max(m, v)
	end
	return m
end

function Bounds.contains(outer: Box, inner: Box, epsilon: number?): boolean
	return Bounds.maxOverflow(inner, outer) <= (epsilon or 1e-4)
end

-- Human-readable list like "+Y by 0.42, -Z by 0.10".
function Bounds.describeOverflow(inner: Box, outer: Box, epsilon: number?): string
	local eps = epsilon or 1e-4
	local parts = {}
	for _, a in AXES do
		for _, sign in { "-", "+" } do
			local v = Bounds.overflow(inner, outer)[a .. sign]
			if v > eps then
				table.insert(parts, string.format("%s%s by %.2f", sign, string.upper(a), v))
			end
		end
	end
	if #parts == 0 then
		return "inside"
	end
	return table.concat(parts, ", ")
end

function Bounds.scaleAbout(b: Box, c: Vec3, s: number): Box
	return {
		min = { x = c.x + (b.min.x - c.x) * s, y = c.y + (b.min.y - c.y) * s, z = c.z + (b.min.z - c.z) * s },
		max = { x = c.x + (b.max.x - c.x) * s, y = c.y + (b.max.y - c.y) * s, z = c.z + (b.max.z - c.z) * s },
	}
end

function Bounds.translate(b: Box, t: Vec3): Box
	return {
		min = { x = b.min.x + t.x, y = b.min.y + t.y, z = b.min.z + t.z },
		max = { x = b.max.x + t.x, y = b.max.y + t.y, z = b.max.z + t.z },
	}
end

--[[
	Uniform scale factor that makes `itemSize` fit in `boxSize` with a margin (studs per side).
	Returns 1 if it already fits (unless allowGrow, in which case it fills the box).
]]
function Bounds.fitScale(itemSize: Vec3, boxSize: Vec3, margin: number?, allowGrow: boolean?): number
	local m = margin or 0
	local s = math.huge
	for _, a in AXES do
		local item = (itemSize :: any)[a]
		local room = math.max(0, (boxSize :: any)[a] - 2 * m)
		if item > 1e-9 then
			s = math.min(s, room / item)
		end
	end
	if s == math.huge then
		return 1
	end
	if not allowGrow then
		s = math.min(s, 1)
	end
	return s
end

--[[
	Smallest translation that moves `item` inside `outer` (shrunk by margin).
	If the item is bigger than the box on an axis, it is centered on that axis instead.
]]
function Bounds.clampTranslation(item: Box, outer: Box, margin: number?): Vec3
	local m = margin or 0
	local t = { x = 0, y = 0, z = 0 }
	for _, a in AXES do
		local lo = (outer.min :: any)[a] + m
		local hi = (outer.max :: any)[a] - m
		local imin = (item.min :: any)[a]
		local imax = (item.max :: any)[a]
		if imax - imin > hi - lo then
			(t :: any)[a] = (lo + hi) / 2 - (imin + imax) / 2
		elseif imin < lo then
			(t :: any)[a] = lo - imin
		elseif imax > hi then
			(t :: any)[a] = hi - imax
		end
	end
	return t
end

--[[
	Full "fit inside bounds": scale down about the item's center if needed, then nudge inside.
	options.center = true centers the item in the box instead of the minimal nudge.
	options.noScale = true never resizes (Noah's rule for his hairs): only the minimal move, and an
	axis where the item is bigger than the box is left where it is (fits = false says so).
]]
function Bounds.computeFit(
	item: Box,
	outer: Box,
	options: { margin: number?, allowGrow: boolean?, center: boolean?, noScale: boolean? }?
): FitResult
	local opts = options or {}
	local margin = opts.margin or 0.02
	local scale = if opts.noScale then 1 else Bounds.fitScale(Bounds.size(item), Bounds.size(outer), margin, opts.allowGrow)
	local scaled = Bounds.scaleAbout(item, Bounds.center(item), scale)
	local t
	if opts.noScale and not opts.center then
		t = Bounds.clampTranslation(scaled, outer, margin)
		for _, a in AXES do
			local lo = (outer.min :: any)[a] + margin
			local hi = (outer.max :: any)[a] - margin
			if (scaled.max :: any)[a] - (scaled.min :: any)[a] > hi - lo then
				(t :: any)[a] = 0 -- too big on this axis: keep where it was put
			end
		end
	elseif opts.center then
		local ic, oc = Bounds.center(scaled), Bounds.center(outer)
		t = { x = oc.x - ic.x, y = oc.y - ic.y, z = oc.z - ic.z }
	else
		t = Bounds.clampTranslation(scaled, outer, margin)
	end
	local final = Bounds.translate(scaled, t)
	return { scale = scale, translation = t, fits = Bounds.contains(outer, final, 1e-3) }
end

return Bounds
