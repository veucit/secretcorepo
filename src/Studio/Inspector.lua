--[[
	Inspector: read an Accessory into the plain `Facts` table Core/Validation expects.

	Triangle count and texture size are read with AssetService:CreateEditableMeshAsync /
	CreateEditableImageAsync. UNCERTAIN: these need Studio's EditableMesh/EditableImage support and
	permission to read the asset (yours or your group's). When they fail the rule shows WARN
	("check in Roblox's validation") instead of guessing. Results are cached per asset ID.
]]

local AssetService = game:GetService("AssetService")

local Core = script.Parent.Parent.Core
local Constants = require(Core.Constants)
local Util = require(script.Parent.Util)
local Fitter = require(script.Parent.Fitter)
local Textures = require(script.Parent.Textures)
local Thumbnail = require(script.Parent.Thumbnail)
local SchemaClean = require(script.Parent.SchemaClean)

local Inspector = {}

local triangleCache: { [string]: number | false } = {}
local imageCache: { [string]: Vector2 | false } = {}

local function contentFromUri(id: string): any
	local ok, c = pcall(function()
		return (Content :: any).fromUri(id)
	end)
	return if ok then c else nil
end

function Inspector.triangles(meshId: string): number?
	if meshId == "" then
		return nil
	end
	local cached = triangleCache[meshId]
	if cached ~= nil then
		return if cached == false then nil else cached :: number
	end
	local ok, count = pcall(function()
		local content = contentFromUri(meshId)
		local mesh = if content
			then (AssetService :: any):CreateEditableMeshAsync(content)
			else (AssetService :: any):CreateEditableMeshAsync(meshId)
		local n = #mesh:GetFaces()
		mesh:Destroy()
		return n
	end)
	triangleCache[meshId] = if ok and type(count) == "number" then count else false
	return if ok and type(count) == "number" then count else nil
end

function Inspector.imageSize(id: string): Vector2?
	local cached = imageCache[id]
	if cached ~= nil then
		return if cached == false then nil else cached :: Vector2
	end
	local ok, size = pcall(function()
		local content = contentFromUri(id)
		local img = if content
			then (AssetService :: any):CreateEditableImageAsync(content)
			else (AssetService :: any):CreateEditableImageAsync(id)
		local s = img.Size
		img:Destroy()
		return s
	end)
	imageCache[id] = if ok and typeof(size) == "Vector2" then size else false
	return if ok and typeof(size) == "Vector2" then size else nil
end

function Inspector.clearCache()
	table.clear(triangleCache)
	table.clear(imageCache)
end

local ALLOWED_UNDER_ACCESSORY = {
	ThumbnailConfiguration = "Configuration",
	ThumbnailCamera = "Camera",
}

-- settings: { typeKey, attachment, bodyScale }; meta: { description? }
function Inspector.facts(root: Instance, s, meta: { description: string? }?, options: { readAssets: boolean? }?)
	local readAssets = not options or options.readAssets ~= false
	local f = {
		rootClass = root.ClassName,
		name = root.Name,
		description = meta and meta.description,
		handleCount = 0,
		handleClass = nil,
		meshSources = 0,
		extraParts = {},
		scripts = {},
		disallowed = {},
		attachments = {},
		typeKey = s.typeKey,
		expectedAttachment = s.attachment,
		accessoryType = nil,
		bodyScale = nil,
		itemBox = nil,
		boundsBox = nil,
		triangles = nil,
		textures = {},
		material = nil,
		transparency = nil,
		vertexColor = nil,
		hasSurfaceAppearance = false,
		hasThumbnail = root:FindFirstChild(Thumbnail.CONFIG_NAME) ~= nil,
	}
	if root:IsA("Accessory") then
		f.accessoryType = (root :: Accessory).AccessoryType.Name
	end

	local handle = Util.findHandle(root)
	for _, child in root:GetChildren() do
		if child:IsA("BasePart") and child.Name == "Handle" then
			f.handleCount += 1
		end
	end

	for _, d in root:GetDescendants() do
		local path = Util.fullName(d, root)
		if Constants.ScriptClasses[d.ClassName] then
			table.insert(f.scripts, path)
		elseif d:IsA("BasePart") then
			if d ~= handle then
				table.insert(f.extraParts, path)
			end
		elseif d.Parent == root then
			if ALLOWED_UNDER_ACCESSORY[d.Name] ~= d.ClassName then
				table.insert(f.disallowed, path .. " (" .. d.ClassName .. ")")
			end
		elseif not Constants.AllowedDescendantClasses[d.ClassName] then
			table.insert(f.disallowed, path .. " (" .. d.ClassName .. ")")
		end
	end

	-- Roblox's exact upload schema (catches what the class list above allows but Studio
	-- rejects, e.g. a SpecialMesh under a MeshPart Handle or a second Attachment).
	f.schemaMissing = {}
	if root:IsA("Accessory") and s.attachment then
		local rep = SchemaClean.report(root, s.attachment)
		local prefix = root.Name .. "."
		for _, p in rep.extra do
			local rel = if string.sub(p, 1, #prefix) == prefix then string.sub(p, #prefix + 1) else p
			local known = false
			for _, list in { f.extraParts, f.scripts, f.disallowed } do
				for _, e in list do
					if e == rel or string.sub(e, 1, #rel + 1) == rel .. " " then
						known = true
					end
				end
			end
			if not known then
				table.insert(f.disallowed, rel .. " (not in Roblox's approved list)")
			end
		end
		for _, b in rep.banned do
			table.insert(f.disallowed, b)
		end
		f.schemaMissing = rep.missing
	end

	if handle then
		f.handleClass = handle.ClassName
		f.material = handle.Material.Name
		f.transparency = handle.Transparency
		f.anchored = handle.Anchored
		f.massless = handle.Massless
		local meshId = ""
		if handle:IsA("MeshPart") and handle.MeshId ~= "" then
			f.meshSources += 1
			meshId = handle.MeshId
		end
		for _, child in handle:GetChildren() do
			if child:IsA("SpecialMesh") then
				if child.MeshType == Enum.MeshType.FileMesh and child.MeshId ~= "" then
					f.meshSources += 1
					meshId = child.MeshId
				end
				f.vertexColor = Util.toTable(child.VertexColor)
			elseif child:IsA("Attachment") then
				table.insert(f.attachments, child.Name)
			elseif child:IsA("SurfaceAppearance") then
				f.hasSurfaceAppearance = true
			elseif child:IsA("StringValue") and child.Name == "AvatarPartScaleType" then
				f.bodyScale = child.Value
			end
		end
		f.itemBox = Fitter.itemBox(root, s.attachment)
		f.boundsBox = Constants.getBounds(f.bodyScale or s.bodyScale or "Classic", s.typeKey, s.attachment)
		if readAssets then
			f.triangles = Inspector.triangles(meshId)
		end
		for _, t in Textures.list(root) do
			local size = if readAssets then Inspector.imageSize(t.id) else nil
			table.insert(f.textures, {
				label = t.label,
				id = t.id,
				width = size and size.X,
				height = size and size.Y,
			})
		end
	end
	return f
end

return Inspector
