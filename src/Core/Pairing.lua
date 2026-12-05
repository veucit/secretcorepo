--!strict
--[[
	Pairing: match meshes to their textures by filename. Pure.

	    wolfcut_mesh            -> style "Wolfcut"
	    wolfcut_black.png       -> Wolfcut / "Black"
	    Wolfcut-Dark_Brown.png  -> Wolfcut / "Dark Brown"
	    wolfcut_base.png        -> Wolfcut base texture (for generated variants)
	    wolfcut_black_normal    -> Black's NormalMap (normal/nrm/rough/roughness/metal/metalness)
	    secretco_wolfcut_pink   -> Wolfcut / "Pink" (style may appear anywhere)

	Noise words (mesh, hair, texture, diffuse, final, v2...) are ignored. When styles share a
	prefix ("bob", "bob long"), the longest matching style wins.
]]

local Pairing = {}

local EXTENSIONS = { "png", "jpg", "jpeg", "tga", "bmp", "fbx", "obj", "gltf", "glb", "rbxm", "rbxmx" }
local NOISE = {
	mesh = true,
	model = true,
	hair = true,
	geo = true,
	geometry = true,
	tex = true,
	texture = true,
	diffuse = true,
	albedo = true,
	basecolor = true,
	color = true,
	colour = true,
	col = true,
	final = true,
	export = true,
	lod0 = true,
	hq = true,
	map = true,
	img = true,
	image = true,
}
local MAPS = {
	normal = "normalMap",
	nrm = "normalMap",
	norm = "normalMap",
	roughness = "roughnessMap",
	rough = "roughnessMap",
	metalness = "metalnessMap",
	metallic = "metalnessMap",
	metal = "metalnessMap",
}
local BASE_WORDS = { base = true, original = true, default = true, main = true }

function Pairing.tokens(name: string): { string }
	local s = string.lower(name)
	for _, ext in EXTENSIONS do
		s = string.gsub(s, "%." .. ext .. "$", "")
	end
	-- camelCase -> words ("WolfCutBlack" -> "wolf cut black") only when there are no separators
	if not string.find(s, "[%s_%-%.]") then
		s = string.gsub(string.gsub(name, "%..-$", ""), "(%l)(%u)", "%1 %2")
		s = string.lower(s)
	end
	local out = {}
	for t in string.gmatch(s, "[%w]+") do
		-- drop version suffixes like v2, 01
		if not NOISE[t] and not string.match(t, "^v%d+$") and not string.match(t, "^%d+$") then
			table.insert(out, t)
		end
	end
	return out
end

function Pairing.titleCase(words: { string }): string
	local out = {}
	for _, w in words do
		table.insert(out, string.upper(string.sub(w, 1, 1)) .. string.sub(w, 2))
	end
	return table.concat(out, " ")
end

-- Position where `needle` occurs contiguously in `hay` (1-based), or nil.
local function findSeq(hay: { string }, needle: { string }): number?
	if #needle == 0 then
		return nil
	end
	for i = 1, #hay - #needle + 1 do
		local ok = true
		for j = 1, #needle do
			if hay[i + j - 1] ~= needle[j] then
				ok = false
				break
			end
		end
		if ok then
			return i
		end
	end
	return nil
end

export type Input = { key: any, name: string }
export type Color = { name: string, texture: any, normalMap: any?, roughnessMap: any?, metalnessMap: any? }
export type Style = { mesh: any, style: string, colors: { Color }, base: any?, pendingMaps: { [string]: any } }
export type Result = { styles: { Style }, unmatched: { any }, warnings: { string } }

function Pairing.pair(meshes: { Input }, textures: { Input }): Result
	local styles: { Style } = {}
	local styleTokens: { { string } } = {}
	local warnings: { string } = {}
	for _, m in meshes do
		local toks = Pairing.tokens(m.name)
		if #toks == 0 then
			toks = { string.lower(m.name) }
		end
		table.insert(styles, { mesh = m.key, style = Pairing.titleCase(toks), colors = {}, base = nil, pendingMaps = {} })
		table.insert(styleTokens, toks)
	end

	local unmatched = {}
	local mapsLater: { { style: Style, color: string, field: string, key: any } } = {}
	for _, t in textures do
		local toks = Pairing.tokens(t.name)
		local bestIdx, bestLen, bestPos = nil :: number?, 0, 0
		for i, st in styleTokens do
			local pos = findSeq(toks, st)
			if pos and (#st > bestLen or (#st == bestLen and pos < bestPos)) then
				bestIdx, bestLen, bestPos = i, #st, pos
			end
		end
		if not bestIdx and #meshes == 1 then
			-- one mesh: every texture belongs to it, the whole name is the color
			bestIdx, bestLen, bestPos = 1, 0, 1
		end
		if not bestIdx then
			table.insert(unmatched, t.key)
			continue
		end
		local style = styles[bestIdx]
		local rest = {}
		for i = bestPos + bestLen, #toks do
			table.insert(rest, toks[i])
		end
		-- trailing map word?
		local field = rest[#rest] and MAPS[rest[#rest]]
		if field then
			table.remove(rest)
		end
		local isBase = #rest == 0 or (#rest == 1 and BASE_WORDS[rest[1]])
		local colorName = if isBase then nil else Pairing.titleCase(rest)
		if field then
			table.insert(mapsLater, { style = style, color = colorName or "", field = field, key = t.key })
		elseif isBase then
			if style.base then
				table.insert(warnings, `{style.style}: more than one base texture ({t.name}); using the first`)
			else
				style.base = t.key
			end
		else
			local dup = false
			for _, c in style.colors do
				if string.lower(c.name) == string.lower(colorName :: string) then
					dup = true
				end
			end
			if dup then
				table.insert(warnings, `{style.style}: two textures for "{colorName}" ({t.name} ignored)`)
			else
				table.insert(style.colors, { name = colorName :: string, texture = t.key })
			end
		end
	end

	-- attach PBR maps to their color (or to every color when the map has no color: shared map)
	for _, m in mapsLater do
		local attached = false
		for _, c in m.style.colors do
			if m.color == "" or string.lower(c.name) == string.lower(m.color) then
				(c :: any)[m.field] = m.key
				attached = true
			end
		end
		if not attached then
			if m.color == "" then
				m.style.pendingMaps[m.field] = m.key
			else
				table.insert(warnings, `{m.style.style}: map for unknown color "{m.color}"`)
			end
		end
	end

	for _, s in styles do
		table.sort(s.colors, function(a, b)
			return a.name < b.name
		end)
		if #s.colors == 0 and not s.base then
			table.insert(warnings, s.style .. ": no textures found")
		end
	end
	return { styles = styles, unmatched = unmatched, warnings = warnings }
end

return Pairing
