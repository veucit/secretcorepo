--[[
	FileImport: files picked from disk -> things Roblox can use.

	Meshes  StudioService:PromptImportFileAsync({"obj","fbx"})
	        OBJ: parsed here (Core/ObjParser) into an EditableMesh, uploaded as a Mesh asset with
	        AssetService:CreateAssetAsync, then turned into a MeshPart with
	        AssetService:CreateMeshPartAsync. FBX: Roblox has no documented way for a plugin to
	        run the 3D importer, so Easy mode asks for Home > Import 3D instead.
	Images  StudioService:PromptImportFilesAsync({"png","jpg","jpeg"})
	        Read through the file's temporary ID (File:GetTemporaryId) with
	        CreateEditableImageAsync; if Studio refuses that, PNGs are decoded here
	        (Core/PngDecoder). Then uploaded as Image assets (Studio/ImageOps.upload).

	Uploaded IDs are remembered per file (name + size + content sample) in plugin settings, so
	clicking "Make everything" again doesn't upload the same file twice.

	UNCERTAIN (check in Studio): whether CreateEditableImageAsync accepts rbxtemp:// IDs; how long a
	freshly uploaded mesh takes before CreateMeshPartAsync can load it (we retry for ~20 s).
]]

local AssetService = game:GetService("AssetService")
local StudioService = game:GetService("StudioService")

local Root = script.Parent.Parent
local ObjParser = require(Root.Core.ObjParser)
local PngDecoder = require(Root.Core.PngDecoder)
local ColorMath = require(Root.Core.ColorMath)
local ImageOps = require(script.Parent.ImageOps)

local FileImport = {}

FileImport.MESH_TYPES = { "obj", "fbx" }
FileImport.IMAGE_TYPES = { "png", "jpg", "jpeg" }
FileImport.MAX_IMAGE_SIDE = 1024 -- EditableImage limit when written; bigger images are scaled down

function FileImport.pickMesh(): (any?, string?)
	local ok, file = pcall(function()
		return (StudioService :: any):PromptImportFileAsync(FileImport.MESH_TYPES)
	end)
	if not ok then
		return nil, "Studio couldn't open the file picker: " .. tostring(file)
	end
	return file, nil
end

function FileImport.pickImages(): ({ any }?, string?)
	local ok, files = pcall(function()
		return (StudioService :: any):PromptImportFilesAsync(FileImport.IMAGE_TYPES)
	end)
	if not ok then
		return nil, "Studio couldn't open the file picker: " .. tostring(files)
	end
	return files or {}, nil
end

function FileImport.extension(name: string): string
	return string.lower(string.match(name, "%.([%w]+)$") or "")
end

-- Stable key for a file's content (for the upload cache).
function FileImport.key(name: string, bytes: string): string
	local h = 0
	local step = math.max(1, #bytes // 4096)
	for i = 1, #bytes, step do
		h = (h * 31 + string.byte(bytes, i)) % 2147483647
	end
	return string.lower(name) .. "|" .. #bytes .. "|" .. h
end

export type Cache = { get: (string) -> string?, set: (string, string) -> () }
export type Creator = ImageOps.Creator

-- OBJ -> MeshPart (uploads the mesh once). Returns the MeshPart (unparented) or an error.
function FileImport.meshFromObj(file: any, style: string, creator: Creator, cache: Cache?, wait: ((number) -> ())?): (MeshPart?, string?)
	local bytes = file:GetBinaryContents()
	local key = FileImport.key(file.Name, bytes)
	local id = cache and cache.get(key)
	if not id then
		local mesh, err = ObjParser.parse(bytes)
		if not mesh then
			return nil, "Couldn't read " .. file.Name .. ": " .. tostring(err)
		end
		local okBuild, em = pcall(function()
			local em = (AssetService :: any):CreateEditableMesh()
			local c = ObjParser.center(mesh)
			local vids = table.create(#mesh.positions)
			for i, p in mesh.positions do
				vids[i] = em:AddVertex(Vector3.new(p.x - c.x, p.y - c.y, p.z - c.z))
			end
			local uvids = table.create(#mesh.uvs)
			for i, uv in mesh.uvs do
				uvids[i] = em:AddUV(Vector2.new(uv.u, uv.v))
			end
			for _, tri in mesh.triangles do
				local a, b, d = tri[1], tri[2], tri[3]
				if a.v ~= b.v and b.v ~= d.v and a.v ~= d.v then
					local face = em:AddTriangle(vids[a.v], vids[b.v], vids[d.v])
					if a.vt and b.vt and d.vt then
						em:SetFaceUVs(face, { uvids[a.vt], uvids[b.vt], uvids[d.vt] })
					end
				end
			end
			return em
		end)
		if not okBuild or not em then
			return nil, "Couldn't build the mesh from " .. file.Name .. ": " .. tostring(em)
		end
		local okUp, result, assetId = pcall(function()
			local params: { [string]: any } = { Name = style .. " hair mesh", Description = "Secret Co UGC hair mesh" }
			if creator.creatorType == "Group" and creator.groupId > 0 then
				params.CreatorId = creator.groupId
				params.CreatorType = Enum.AssetCreatorType.Group
			end
			return (AssetService :: any):CreateAssetAsync(em, Enum.AssetType.Mesh, params)
		end)
		pcall(function()
			em:Destroy()
		end)
		if not okUp or result ~= Enum.CreateAssetResult.Success or not assetId then
			return nil, "Roblox didn't accept the mesh upload (" .. tostring(if okUp then result else result) .. ")."
		end
		id = "rbxassetid://" .. tostring(assetId)
		if cache then
			cache.set(key, id :: string)
		end
	end
	-- A new mesh can take a few seconds before it loads.
	local lastErr = nil
	for attempt = 1, 6 do
		local ok, part = pcall(function()
			return (AssetService :: any):CreateMeshPartAsync((Content :: any).fromUri(id))
		end)
		if ok and part then
			part.Name = style
			return part, nil
		end
		lastErr = part
		if wait and attempt < 6 then
			wait(attempt * 1.5)
		end
	end
	return nil, "Roblox is still processing your mesh (" .. tostring(lastErr) .. "). Wait a minute and click Make everything again - it won't upload twice."
end

-- File -> pixels, via the temporary ID or (PNG only) by decoding the bytes here.
function FileImport.readImage(file: any): (ImageOps.Pixels?, string?)
	local okTemp, tempId = pcall(function()
		return file:GetTemporaryId()
	end)
	if okTemp and tempId then
		local px = ImageOps.read(tempId)
		if px then
			return px, nil
		end
	end
	local bytes = file:GetBinaryContents()
	if PngDecoder.isPng(bytes) then
		local img, err = PngDecoder.decode(bytes)
		if not img then
			return nil, file.Name .. ": " .. tostring(err)
		end
		return { buffer = img.buffer, w = img.w, h = img.h }, nil
	end
	return nil, "Couldn't open " .. file.Name .. " in Studio. Save it as PNG and pick it again."
end

-- File -> "rbxassetid://..." (uploads once per file content).
function FileImport.uploadImage(file: any, title: string, creator: Creator, cache: Cache?): (string?, string?, string?)
	local bytes = file:GetBinaryContents()
	local key = FileImport.key(file.Name, bytes)
	local cached = cache and cache.get(key)
	if cached then
		return cached, nil, nil
	end
	local px, err = FileImport.readImage(file)
	if not px then
		return nil, err, nil
	end
	local note = nil
	if math.max(px.w, px.h) > FileImport.MAX_IMAGE_SIDE then
		local buf, w, h = ColorMath.downsample(px.buffer, px.w, px.h, FileImport.MAX_IMAGE_SIDE)
		note = `{file.Name} was {px.w}×{px.h}; uploaded at {w}×{h} (Studio's editable image limit).`
		px = { buffer = buf, w = w, h = h }
	end
	local id, upErr = ImageOps.upload(px, title, "Secret Co UGC texture", creator)
	if not id then
		return nil, upErr, nil
	end
	if cache then
		cache.set(key, id)
	end
	return id, nil, note
end

return FileImport
