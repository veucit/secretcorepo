--!strict
--[[
	Checklist: upload queue logic and text export. Pure.
]]

local Checklist = {}

export type ItemStatus = "Ready" | "Needs fix" | "Uploaded" | "Not checked"
export type Item = {
	name: string,
	description: string,
	color: string,
	style: string,
	price: number,
	status: ItemStatus,
	issues: number?,
}

function Checklist.computeStatus(uploaded: boolean, validation: string?): ItemStatus
	if uploaded then
		return "Uploaded"
	end
	if validation == nil then
		return "Not checked"
	end
	if validation == "fail" then
		return "Needs fix"
	end
	return "Ready"
end

--[[
	Index of the next Ready item after `current` (wrapping around). nil when none are Ready.
	current = 0 (or nil) starts from the top.
]]
function Checklist.nextReady(items: { Item }, current: number?): number?
	local n = #items
	if n == 0 then
		return nil
	end
	local start = current or 0
	for step = 1, n do
		local i = ((start + step - 1) % n) + 1
		if items[i].status == "Ready" then
			return i
		end
	end
	return nil
end

function Checklist.counts(items: { Item }): { [string]: number }
	local c = { Ready = 0, ["Needs fix"] = 0, Uploaded = 0, ["Not checked"] = 0, total = #items }
	for _, it in items do
		c[it.status] = (c[it.status] or 0) + 1
	end
	return c
end

-- "65", " 65 R$", "1,000" -> number; invalid -> nil
function Checklist.parsePrice(text: string): number?
	local digits = string.gsub(text, "[%s,R%$]", "")
	if not string.match(digits, "^%d+$") then
		return nil
	end
	return tonumber(digits)
end

local function tsvCell(s: string): string
	return (string.gsub(string.gsub(s, "\t", " "), "\r?\n", " / "))
end

--[[
	format "text": one block per item, easy to copy field by field into Creator Hub.
	format "tsv": one row per item, paste into Google Sheets / Excel.
	options.includeUploaded = false hides items already uploaded.
]]
function Checklist.exportText(items: { Item }, options: { format: string?, includeUploaded: boolean? }?): string
	local opts = options or {}
	local format = opts.format or "text"
	local includeUploaded = opts.includeUploaded ~= false
	local rows = {}
	if format == "tsv" then
		table.insert(rows, "Status\tStyle\tColor\tName\tPrice\tDescription")
	end
	local n = 0
	for _, it in items do
		if not includeUploaded and it.status == "Uploaded" then
			continue
		end
		n += 1
		if format == "tsv" then
			table.insert(
				rows,
				table.concat({
					it.status,
					tsvCell(it.style),
					tsvCell(it.color),
					tsvCell(it.name),
					tostring(it.price),
					tsvCell(it.description),
				}, "\t")
			)
		else
			table.insert(
				rows,
				string.format(
					"#%d  [%s]\nName: %s\nColor: %s\nPrice: %d Robux\nDescription:\n%s\n",
					n,
					it.status,
					it.name,
					it.color,
					it.price,
					it.description
				)
			)
		end
	end
	if format == "tsv" then
		return table.concat(rows, "\n")
	end
	local c = Checklist.counts(items)
	local header = string.format(
		"Secret Co UGC checklist - %d items (%d ready, %d need fixes, %d uploaded)\n%s\n",
		c.total,
		c.Ready,
		c["Needs fix"],
		c.Uploaded,
		string.rep("-", 48)
	)
	return header .. table.concat(rows, string.rep("-", 48) .. "\n")
end

return Checklist
