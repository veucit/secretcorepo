--!native
--[[
	ObjParser: Wavefront OBJ text -> positions, UVs and triangles. Pure Luau.

	Used by "Pick hair mesh" so an OBJ can be turned into an EditableMesh without the 3D
	importer. Faces with more than 3 corners are fan-triangulated; negative (relative) indices
	are supported; normals are ignored (Roblox recomputes them). OBJ UVs start at the bottom
	(v = 0), Roblox's at the top, so v is flipped. Several objects/groups are merged into one
	mesh (rigid accessories must be a single mesh) and reported in `objects`.
]]

local ObjParser = {}

export type Vec3 = { x: number, y: number, z: number }
export type Corner = { v: number, vt: number? }
export type Mesh = {
	positions: { Vec3 },
	uvs: { { u: number, v: number } },
	triangles: { { Corner } }, -- each triangle = 3 corners with 1-based indices
	objects: { string },
	min: Vec3,
	max: Vec3,
}

local function resolve(index: number, count: number): number
	if index < 0 then
		return count + index + 1
	end
	return index
end

function ObjParser.parse(text: string): (Mesh?, string?)
	local positions: { Vec3 } = {}
	local uvs = {}
	local triangles = {}
	local objects: { string } = {}
	local seenObject: { [string]: boolean } = {}
	local lineNo = 0
	local minV = { x = math.huge, y = math.huge, z = math.huge }
	local maxV = { x = -math.huge, y = -math.huge, z = -math.huge }

	for line in string.gmatch(text, "[^\r\n]+") do
		lineNo += 1
		local tag, rest = string.match(line, "^%s*(%S+)%s*(.*)$")
		if tag == "v" then
			local x, y, z = string.match(rest, "^(%S+)%s+(%S+)%s+(%S+)")
			local nx, ny, nz = tonumber(x), tonumber(y), tonumber(z)
			if not (nx and ny and nz) then
				return nil, `Line {lineNo}: a vertex needs 3 numbers`
			end
			table.insert(positions, { x = nx, y = ny, z = nz })
			minV.x, minV.y, minV.z = math.min(minV.x, nx), math.min(minV.y, ny), math.min(minV.z, nz)
			maxV.x, maxV.y, maxV.z = math.max(maxV.x, nx), math.max(maxV.y, ny), math.max(maxV.z, nz)
		elseif tag == "vt" then
			local u, v = string.match(rest, "^(%S+)%s*(%S*)")
			local nu, nv = tonumber(u), tonumber(v) or 0
			if not nu then
				return nil, `Line {lineNo}: a texture coordinate needs numbers`
			end
			table.insert(uvs, { u = nu, v = 1 - nv })
		elseif tag == "f" then
			local corners: { Corner } = {}
			for token in string.gmatch(rest, "%S+") do
				local vs, vts = string.match(token, "^([%-%d]+)/?([%-%d]*)")
				local vi = tonumber(vs)
				if not vi then
					return nil, `Line {lineNo}: can't read face corner '{token}'`
				end
				vi = resolve(vi, #positions)
				if vi < 1 or vi > #positions then
					return nil, `Line {lineNo}: face uses vertex {vs}, which doesn't exist`
				end
				local ti = tonumber(vts)
				if ti then
					ti = resolve(ti, #uvs)
					if ti < 1 or ti > #uvs then
						ti = nil
					end
				end
				table.insert(corners, { v = vi, vt = ti })
			end
			if #corners < 3 then
				return nil, `Line {lineNo}: a face needs at least 3 corners`
			end
			for i = 2, #corners - 1 do
				table.insert(triangles, { corners[1], corners[i], corners[i + 1] })
			end
		elseif tag == "o" or tag == "g" then
			local name = string.gsub(rest, "%s+$", "")
			if name ~= "" and not seenObject[name] then
				seenObject[name] = true
				table.insert(objects, name)
			end
		end
	end
	if #positions == 0 or #triangles == 0 then
		return nil, "No mesh found in this file (it has no faces)."
	end
	return {
		positions = positions,
		uvs = uvs,
		triangles = triangles,
		objects = objects,
		min = minV,
		max = maxV,
	}, nil
end

-- Size of the mesh's bounding box.
function ObjParser.size(mesh: Mesh): Vec3
	return { x = mesh.max.x - mesh.min.x, y = mesh.max.y - mesh.min.y, z = mesh.max.z - mesh.min.z }
end

function ObjParser.center(mesh: Mesh): Vec3
	return { x = (mesh.max.x + mesh.min.x) / 2, y = (mesh.max.y + mesh.min.y) / 2, z = (mesh.max.z + mesh.min.z) / 2 }
end

return ObjParser
