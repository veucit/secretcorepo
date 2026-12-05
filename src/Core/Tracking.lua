--!strict
--[[
	Tracking: paste asset IDs back after uploading, and build a tracking CSV. Pure.

	Accepted lines:
	    Wavy Bob Hair (Black) = 1234567890          name = id (matched by name, case-insensitive)
	    Black: https://www.roblox.com/catalog/1234567890/Wavy-Bob    color = id/url
	    1234567890                                     bare id/url -> next item in upload order
]]

local Tracking = {}

function Tracking.extractId(s: string): string?
	return string.match(s, "(%d%d%d%d%d+)")
end

export type Target = { name: string, color: string }
export type ParseResult = { ids: { [number]: string }, errors: { string } }

function Tracking.parseIds(text: string, targets: { Target }): ParseResult
	local ids: { [number]: string } = {}
	local errors: { string } = {}
	local byKey: { [string]: number } = {}
	for i, t in targets do
		byKey[string.lower(t.name)] = i
		local ck = "color:" .. string.lower(t.color)
		byKey[ck] = if byKey[ck] then -1 else i -- -1 = ambiguous color
	end
	local nextIndex = 1
	local lineNo = 0
	for raw in string.gmatch(text .. "\n", "([^\n]*)\n") do
		lineNo += 1
		local line = string.gsub(raw, "^%s*(.-)%s*$", "%1")
		if line == "" or string.sub(line, 1, 1) == "#" then
			continue
		end
		local label, rest = string.match(line, "^(.-)%s*[=]%s*(.+)$")
		if not label then
			label, rest = string.match(line, "^(.-)%s*:%s+(.+)$")
		end
		local id = Tracking.extractId(rest or line)
		if not id then
			table.insert(errors, `Line {lineNo}: no asset ID found`)
			continue
		end
		local index: number? = nil
		if label and label ~= "" and not string.match(label, "^https?$") then
			local key = string.lower(label)
			index = byKey[key] or byKey["color:" .. key]
			if index == -1 then
				table.insert(errors, `Line {lineNo}: "{label}" matches several items - use the full name`)
				continue
			elseif not index then
				table.insert(errors, `Line {lineNo}: no item named "{label}"`)
				continue
			end
		else
			while nextIndex <= #targets and ids[nextIndex] do
				nextIndex += 1
			end
			if nextIndex > #targets then
				table.insert(errors, `Line {lineNo}: more IDs than items`)
				continue
			end
			index = nextIndex
		end
		ids[index :: number] = id
	end
	return { ids = ids, errors = errors }
end

local function csvCell(v: any): string
	local s = tostring(v or "")
	if string.find(s, '[,"\r\n]') then
		return '"' .. string.gsub(s, '"', '""') .. '"'
	end
	return s
end

export type Row = { name: string, color: string, assetId: string?, price: number?, date: string? }

function Tracking.csv(rows: { Row }): string
	local lines = { "Name,Color,Asset ID,Price,Date,URL" }
	for _, r in rows do
		local url = if r.assetId then "https://www.roblox.com/catalog/" .. r.assetId else ""
		table.insert(lines, table.concat({
			csvCell(r.name),
			csvCell(r.color),
			csvCell(r.assetId),
			csvCell(r.price),
			csvCell(r.date),
			csvCell(url),
		}, ","))
	end
	return table.concat(lines, "\n")
end

return Tracking
