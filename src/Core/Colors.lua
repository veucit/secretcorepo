--!strict
--[[
	Colors: parse the recolor list. Pure.

	One color per line:
	    Black=rbxassetid://123456
	    Dark Brown = 234567
	    Pink: https://create.roblox.com/store/asset/345678/Pink-Tex
	    Blonde=rbxassetid://1 | normal=rbxassetid://2 | roughness=3 | metalness=4

	Blank lines and lines starting with # or -- are ignored.
	The first value is the color/texture map; optional "| key=value" parts add PBR maps
	(normal, roughness, metalness) for SurfaceAppearance mode.

	Use the *Image* asset ID. A Decal ID is a different asset and will not render as a texture.
]]

local Colors = {}

export type ColorEntry = {
	name: string,
	colorMap: string,
	normalMap: string?,
	roughnessMap: string?,
	metalnessMap: string?,
	line: number,
}
export type ParseError = { line: number, message: string }

local function trim(s: string): string
	return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

--[[
	Accepts: 123, rbxassetid://123, rbxassetid:// 123, http(s) links containing /asset/123,
	/library/123, /catalog/123, ?id=123. Returns "rbxassetid://123" or nil.
]]
function Colors.normalizeAssetId(raw: string): string?
	local s = trim(raw)
	if s == "" then
		return nil
	end
	local n = string.match(s, "^(%d+)$")
		or string.match(s, "^rbxassetid://%s*(%d+)$")
		or string.match(s, "^rbxthumb://.-id=(%d+)")
		or string.match(s, "[?&][iI][dD]=(%d+)")
		or string.match(s, "/asset/(%d+)")
		or string.match(s, "/library/(%d+)")
		or string.match(s, "/catalog/(%d+)")
		or string.match(s, "/store/asset/(%d+)")
	if n then
		return "rbxassetid://" .. n
	end
	return nil
end

function Colors.assetNumber(id: string): number?
	local n = string.match(id, "(%d+)$")
	return if n then tonumber(n) else nil
end

local MAP_KEYS = {
	normal = "normalMap",
	normalmap = "normalMap",
	roughness = "roughnessMap",
	roughnessmap = "roughnessMap",
	metalness = "metalnessMap",
	metalnessmap = "metalnessMap",
	color = "colorMap",
	colormap = "colorMap",
}

function Colors.parseList(text: string): ({ ColorEntry }, { ParseError })
	local entries: { ColorEntry } = {}
	local errors: { ParseError } = {}
	local seen: { [string]: number } = {}
	local lineNo = 0
	for rawLine in string.gmatch(text .. "\n", "([^\n]*)\n") do
		lineNo += 1
		local line = trim((string.gsub(rawLine, "\r", "")))
		if line == "" or string.sub(line, 1, 1) == "#" or string.sub(line, 1, 2) == "--" then
			continue
		end
		local segments = {}
		for seg in string.gmatch(line, "[^|]+") do
			table.insert(segments, trim(seg))
		end
		local first = segments[1]
		-- split on whichever comes first: "=" or a ":" that is not part of "://"
		local eqPos = string.find(first, "=", 1, true)
		local colonPos = string.find(first, ":[^/]")
		local sep = eqPos
		if colonPos and (not eqPos or colonPos < eqPos) then
			sep = colonPos
		end
		local name, value
		if sep then
			name = string.sub(first, 1, sep - 1)
			value = trim(string.sub(first, sep + 1))
		end
		if not name or trim(name) == "" or value == "" then
			table.insert(errors, { line = lineNo, message = "Expected Name=ImageId, got: " .. first })
			continue
		end
		name = trim(name)
		local colorMap = Colors.normalizeAssetId(value)
		if not colorMap then
			table.insert(errors, { line = lineNo, message = `"{name}": could not read an asset ID from "{value}"` })
			continue
		end
		local key = string.lower(name)
		if seen[key] then
			table.insert(errors, { line = lineNo, message = `"{name}" is listed twice (first on line {seen[key]})` })
			continue
		end
		seen[key] = lineNo
		local entry: ColorEntry = { name = name, colorMap = colorMap, line = lineNo }
		local ok = true
		for i = 2, #segments do
			local k, v = string.match(segments[i], "^([%a]+)%s*=%s*(.+)$")
			local field = k and MAP_KEYS[string.lower(k)]
			local id = v and Colors.normalizeAssetId(v)
			if not field or not id then
				table.insert(errors, { line = lineNo, message = `"{name}": bad map "{segments[i]}" (use normal=/roughness=/metalness=)` })
				ok = false
				break
			end
			(entry :: any)[field] = id
		end
		if ok then
			table.insert(entries, entry)
		end
	end
	return entries, errors
end

-- Back to text (used when saving presets / refilling the box).
function Colors.toText(entries: { ColorEntry }): string
	local lines = {}
	for _, e in entries do
		local line = `{e.name}={e.colorMap}`
		if e.normalMap then
			line ..= ` | normal={e.normalMap}`
		end
		if e.roughnessMap then
			line ..= ` | roughness={e.roughnessMap}`
		end
		if e.metalnessMap then
			line ..= ` | metalness={e.metalnessMap}`
		end
		table.insert(lines, line)
	end
	return table.concat(lines, "\n")
end

return Colors
