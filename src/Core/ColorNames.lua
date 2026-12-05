--!strict
--[[
	ColorNames: name a color the way a hair shopper would ("Ash Blonde", "Pastel Pink"), by
	nearest CIEDE2000 match against a hair-focused list. Pure.
]]

local function import(name: string): any
	if script then
		return require((script :: any).Parent[name])
	end
	return (require :: any)("./" .. name)
end

local ColorMath = import("ColorMath")

local ColorNames = {}

type Lab = { L: number, a: number, b: number }

-- Reference colors are the *average* color of a hair texture of that shade (shading included).
ColorNames.List = {
	{ "Jet Black", "#111111" },
	{ "Black", "#1E1B1A" },
	{ "Soft Black", "#2B2725" },
	{ "Dark Brown", "#3B2416" },
	{ "Chocolate Brown", "#4E2E1E" },
	{ "Brown", "#6B4423" },
	{ "Chestnut", "#7B3F22" },
	{ "Light Brown", "#8F6A48" },
	{ "Caramel", "#A86B32" },
	{ "Auburn", "#7E2E1B" },
	{ "Copper", "#B2552A" },
	{ "Ginger", "#C46A2B" },
	{ "Strawberry Blonde", "#D69A6E" },
	{ "Honey Blonde", "#C79A52" },
	{ "Blonde", "#D9B26F" },
	{ "Golden Blonde", "#E0B54F" },
	{ "Ash Blonde", "#B8AC93" },
	{ "Platinum Blonde", "#E6DFC9" },
	{ "White", "#EDEBE6" },
	{ "Silver", "#BFC1C2" },
	{ "Grey", "#8A8A8A" },
	{ "Charcoal", "#454547" },
	{ "Red", "#B3202A" },
	{ "Cherry Red", "#8E1022" },
	{ "Blood Red", "#6A0D12" },
	{ "Wine", "#5A1426" },
	{ "Pink", "#F08CB4" },
	{ "Hot Pink", "#E8338A" },
	{ "Pastel Pink", "#F8C8DC" },
	{ "Rose", "#C8637E" },
	{ "Peach", "#FFD1B3" },
	{ "Coral", "#F07A62" },
	{ "Orange", "#E8762B" },
	{ "Butter Yellow", "#F8E9A1" },
	{ "Yellow", "#E9C930" },
	{ "Lime", "#9ACD32" },
	{ "Mint", "#B5E5CF" },
	{ "Green", "#2E8B3E" },
	{ "Toxic Green", "#2F6B1F" },
	{ "Emerald", "#0F6B4B" },
	{ "Teal", "#1C7C7D" },
	{ "Turquoise", "#3FC1C9" },
	{ "Baby Blue", "#AEC6E8" },
	{ "Sky Blue", "#6CB4EE" },
	{ "Blue", "#2858B8" },
	{ "Royal Blue", "#2A3FA0" },
	{ "Navy", "#1C2552" },
	{ "Midnight Blue", "#1B1F4B" },
	{ "Lavender", "#C9B6E4" },
	{ "Lilac", "#B48FD0" },
	{ "Purple", "#6B3FA0" },
	{ "Deep Purple", "#3B1E54" },
	{ "Plum", "#5E2750" },
	{ "Magenta", "#B0247A" },
}

local labCache: { { name: string, lab: any } }? = nil
local function labs()
	if not labCache then
		local list = {}
		for _, e in ColorNames.List do
			table.insert(list, { name = e[1], lab = ColorMath.rgbToLab(ColorMath.hexToRgb(e[2])) })
		end
		labCache = list
	end
	return labCache :: { { name: string, lab: any } }
end

-- Nearest name and its deltaE00.
function ColorNames.nearest(lab: Lab): (string, number)
	local best, bestD = "Color", math.huge
	for _, e in labs() do
		local d = ColorMath.deltaE00(lab, e.lab)
		if d < bestD then
			best, bestD = e.name, d
		end
	end
	return best, bestD
end

function ColorNames.nearestHex(hex: string): (string, number)
	local rgb = ColorMath.hexToRgb(hex)
	assert(rgb, "bad hex " .. hex)
	return ColorNames.nearest(ColorMath.rgbToLab(rgb))
end

--[[
	Make names unique within a batch. Colliding entries get "Light"/"Dark" by relative
	lightness; any still-equal names get " 2", " 3".
	entries: { { name = string, lab = Lab } } (names may be nil -> nearest is used)
]]
function ColorNames.uniqueNames(entries: { { name: string?, lab: Lab } }): { string }
	local names = {}
	for i, e in entries do
		names[i] = e.name or (ColorNames.nearest(e.lab))
	end
	local groups: { [string]: { number } } = {}
	for i, n in names do
		groups[n] = groups[n] or {}
		table.insert(groups[n], i)
	end
	for n, idxs in groups do
		if #idxs == 2 and entries[idxs[1]].name == nil and entries[idxs[2]].name == nil then
			local a, b = idxs[1], idxs[2]
			if math.abs(entries[a].lab.L - entries[b].lab.L) > 3 then
				local darker = if entries[a].lab.L < entries[b].lab.L then a else b
				local lighter = if darker == a then b else a
				names[darker] = "Dark " .. n
				names[lighter] = "Light " .. n
			end
		end
	end
	local seen: { [string]: number } = {}
	for i, n in names do
		local key = string.lower(n)
		if seen[key] then
			seen[key] += 1
			names[i] = n .. " " .. seen[key]
		else
			seen[key] = 1
		end
	end
	return names
end

return ColorNames
