--!strict
--[[
	Palettes: preset hair-color palettes and the custom hex list parser. Pure.

	Custom list, one per line or comma separated:
	    #2B1B17                 (named automatically from the color)
	    Cherry Cola=#4A0E1A     (your own name)
]]

local Palettes = {}

export type Swatch = { name: string?, hex: string }

Palettes.Presets = {
	Basic = {
		{ name = "Black", hex = "#1E1B1A" },
		{ name = "Brown", hex = "#6B4423" },
		{ name = "Dark Brown", hex = "#3B2416" },
		{ name = "Blonde", hex = "#D9B26F" },
		{ name = "White", hex = "#EDEBE6" },
		{ name = "Pink", hex = "#F08CB4" },
	},
	Pastel = {
		{ name = "Pastel Pink", hex = "#F8C8DC" },
		{ name = "Baby Blue", hex = "#AEC6E8" },
		{ name = "Lavender", hex = "#C9B6E4" },
		{ name = "Mint", hex = "#B5E5CF" },
		{ name = "Peach", hex = "#FFD1B3" },
		{ name = "Butter Yellow", hex = "#F8E9A1" },
	},
	Goth = {
		{ name = "Jet Black", hex = "#111111" },
		{ name = "Blood Red", hex = "#6A0D12" },
		{ name = "Deep Purple", hex = "#3B1E54" },
		{ name = "Midnight Blue", hex = "#1B1F4B" },
		{ name = "Silver", hex = "#BFC1C2" },
		{ name = "Toxic Green", hex = "#2F6B1F" },
	},
} :: { [string]: { Swatch } }

Palettes.Order = { "Basic", "Pastel", "Goth", "Custom" }

local function trim(s: string): string
	return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

function Palettes.parseCustom(text: string): ({ Swatch }, { string })
	local out: { Swatch } = {}
	local errors: { string } = {}
	for piece in string.gmatch(text, "[^\n,;]+") do
		local p = trim(piece)
		if p == "" or string.sub(p, 1, 1) == "-" then
			continue
		end
		local name, hex = string.match(p, "^(.-)%s*[=:]%s*(#?%x+)$")
		if not name then
			hex = string.match(p, "^(#?%x+)$")
		end
		if hex and (#hex == 6 or #hex == 7 or #hex == 3 or #hex == 4) then
			local norm = "#" .. string.upper((string.gsub(hex, "#", "")))
			table.insert(out, { name = if name and trim(name) ~= "" then trim(name) else nil, hex = norm })
		else
			table.insert(errors, `Not a hex color: "{p}"`)
		end
	end
	return out, errors
end

function Palettes.get(name: string, customText: string?): ({ Swatch }, { string })
	if name == "Custom" then
		return Palettes.parseCustom(customText or "")
	end
	local p = Palettes.Presets[name]
	if not p then
		return {}, { "Unknown palette " .. name }
	end
	return table.clone(p), {}
end

return Palettes
