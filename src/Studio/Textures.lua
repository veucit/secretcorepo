--[[
	Textures: apply a color entry to an accessory's Handle.

	Modes:
	  "Texture"           MeshPart.TextureID (or SpecialMesh.TextureId). Any SurfaceAppearance is
	                      removed because it would override TextureID.
	  "SurfaceAppearance" SurfaceAppearance.ColorMap (+ NormalMap/RoughnessMap/MetalnessMap).
	                      TextureID is cleared. MeshPart Handle only.

	UNCERTAIN: SurfaceAppearance map properties are writable from plugins only in some Studio
	versions. We try the string properties (ColorMap...) first, then the newer Content
	properties (ColorMapContent...). If both fail you get an error telling you to paste the IDs
	into the SurfaceAppearance by hand.
]]

local Util = require(script.Parent.Util)

local Textures = {}

local MAPS = {
	{ field = "colorMap", prop = "ColorMap" },
	{ field = "normalMap", prop = "NormalMap" },
	{ field = "roughnessMap", prop = "RoughnessMap" },
	{ field = "metalnessMap", prop = "MetalnessMap" },
}

local function setMap(sa: SurfaceAppearance, prop: string, id: string): (boolean, string?)
	local ok, err = pcall(function()
		(sa :: any)[prop] = id
	end)
	if ok then
		return true, nil
	end
	local ok2, err2 = pcall(function()
		(sa :: any)[prop .. "Content"] = (Content :: any).fromUri(id)
	end)
	if ok2 then
		return true, nil
	end
	return false, tostring(err) .. " / " .. tostring(err2)
end

-- Returns list of error strings (empty on success).
function Textures.apply(accessory: Accessory, entry, mode: string): { string }
	local errors = {}
	local handle = Util.findHandle(accessory)
	if not handle then
		return { "No Handle" }
	end
	local mesh = Util.findSpecialMesh(handle)

	if mode == "SurfaceAppearance" then
		if not handle:IsA("MeshPart") then
			return { "SurfaceAppearance needs a MeshPart Handle (switch Handle mode to MeshPart)" }
		end
		local sa = handle:FindFirstChildWhichIsA("SurfaceAppearance")
		if not sa then
			sa = Instance.new("SurfaceAppearance")
			sa.Parent = handle
		end
		for _, m in MAPS do
			local id = entry[m.field]
			if id then
				local ok, err = setMap(sa :: SurfaceAppearance, m.prop, id)
				if not ok then
					table.insert(errors, `{m.prop}: couldn't set ({err}). Paste {id} into the SurfaceAppearance manually.`)
				end
			end
		end
		pcall(function()
			(handle :: MeshPart).TextureID = ""
		end)
	else
		for _, sa in handle:GetChildren() do
			if sa:IsA("SurfaceAppearance") then
				sa:Destroy()
			end
		end
		local ok, err = pcall(function()
			if mesh then
				mesh.TextureId = entry.colorMap
			elseif handle:IsA("MeshPart") then
				handle.TextureID = entry.colorMap
			end
		end)
		if not ok then
			table.insert(errors, "TextureID: " .. tostring(err))
		end
	end
	return errors
end

-- Texture IDs currently on the handle, labeled, for validation.
function Textures.list(accessory: Instance): { { label: string, id: string } }
	local out = {}
	local handle = Util.findHandle(accessory)
	if not handle then
		return out
	end
	local mesh = Util.findSpecialMesh(handle)
	if mesh and mesh.TextureId ~= "" then
		table.insert(out, { label = "TextureId", id = mesh.TextureId })
	elseif handle:IsA("MeshPart") and handle.TextureID ~= "" then
		table.insert(out, { label = "TextureID", id = handle.TextureID })
	end
	local sa = handle:FindFirstChildWhichIsA("SurfaceAppearance")
	if sa then
		for _, m in MAPS do
			local ok, v = pcall(function()
				return (sa :: any)[m.prop]
			end)
			if ok and type(v) == "string" and v ~= "" then
				table.insert(out, { label = m.prop, id = v })
			end
		end
	end
	return out
end

return Textures
