--!strict
--[[
	Clipping: does a hair mesh cut into the head or cover the face? Pure.

	The head is approximated by the ellipsoid inside its part box (works for classic, R15 and
	dynamic heads reasonably well). Points are hair vertices in the head part's local space
	(studs; -Z = face).
	  inside: vertex inside the ellipsoid shrunk by `shrink` (default 0.85 - hairlines naturally
	          sit a little inside the scalp, so only deeper penetration counts)
	  face:   vertex in front of the face (z < -front) inside the eyes/nose band
]]

local Clipping = {}

export type Vec3 = { x: number, y: number, z: number }
export type Report = {
	total: number,
	inside: number,
	face: number,
	insideRatio: number,
	faceRatio: number,
	clipsHead: boolean,
	coversFace: boolean,
	summary: string,
}

Clipping.DEFAULTS = {
	shrink = 0.85,
	insideRatio = 0.02, -- > 2% of vertices deep inside the head = clipping
	faceRatio = 0.01, -- > 1% of vertices over the eyes/nose band = covering face
	faceHalfWidth = 0.6, -- fraction of head half-width
	faceTop = 0.25, -- band from +0.25 (brow) ...
	faceBottom = -0.45, -- ... to -0.45 (nose/mouth) of head half-height
	faceFront = 0.55, -- in front of z = -0.55 * half-depth
}

-- Map raw mesh vertices into part space: the mesh's own bounds are stretched to fill partSize.
function Clipping.meshToPart(vertices: { Vec3 }, partSize: Vec3): { Vec3 }
	if #vertices == 0 then
		return {}
	end
	local mn = { x = math.huge, y = math.huge, z = math.huge }
	local mx = { x = -math.huge, y = -math.huge, z = -math.huge }
	for _, v in vertices do
		mn.x, mn.y, mn.z = math.min(mn.x, v.x), math.min(mn.y, v.y), math.min(mn.z, v.z)
		mx.x, mx.y, mx.z = math.max(mx.x, v.x), math.max(mx.y, v.y), math.max(mx.z, v.z)
	end
	local function axis(v: number, lo: number, hi: number, size: number): number
		local ext = hi - lo
		if ext < 1e-9 then
			return 0
		end
		return (v - (lo + hi) / 2) * (size / ext)
	end
	local out = table.create(#vertices)
	for i, v in vertices do
		out[i] = { x = axis(v.x, mn.x, mx.x, partSize.x), y = axis(v.y, mn.y, mx.y, partSize.y), z = axis(v.z, mn.z, mx.z, partSize.z) }
	end
	return out
end

function Clipping.analyze(points: { Vec3 }, headSize: Vec3, options: { [string]: number }?): Report
	local o = table.clone(Clipping.DEFAULTS)
	for k, v in options or {} do
		(o :: any)[k] = v
	end
	local hx, hy, hz = headSize.x / 2, headSize.y / 2, headSize.z / 2
	local ex, ey, ez = hx * o.shrink, hy * o.shrink, hz * o.shrink
	local inside, face = 0, 0
	for _, p in points do
		local e = (p.x / ex) ^ 2 + (p.y / ey) ^ 2 + (p.z / ez) ^ 2
		if e < 1 then
			inside += 1
		elseif p.z < -hz * o.faceFront and math.abs(p.x) < hx * o.faceHalfWidth and p.y < hy * o.faceTop and p.y > hy * o.faceBottom then
			face += 1
		end
	end
	local n = #points
	local ir = if n > 0 then inside / n else 0
	local fr = if n > 0 then face / n else 0
	local clips = ir > o.insideRatio
	local covers = fr > o.faceRatio
	local parts = {}
	if clips then
		table.insert(parts, string.format("clips into head (%.1f%% of vertices)", ir * 100))
	end
	if covers then
		table.insert(parts, string.format("covers the face (%.1f%%)", fr * 100))
	end
	return {
		total = n,
		inside = inside,
		face = face,
		insideRatio = ir,
		faceRatio = fr,
		clipsHead = clips,
		coversFace = covers,
		summary = if #parts == 0 then "no clipping" else table.concat(parts, ", "),
	}
end

return Clipping
