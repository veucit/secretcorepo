--!strict
--[[
	Describer: varied descriptions across recolors. Pure.

	- Several description templates separated by a line containing only "---"; recolor i uses
	  template ((i-1) mod n)+1.
	- A keyword pool per style; each recolor gets `perItem` keywords, a rotating window over the
	  pool so neighbouring recolors share as few keywords as possible.
	Tokens: {Keywords} = this item's rotating set, {AllKeywords} = the whole pool.
]]

local function import(name: string): any
	if script then
		return require((script :: any).Parent[name])
	end
	return (require :: any)("./" .. name)
end

local Template = import("Template")

local Describer = {}

function Describer.splitTemplates(text: string): { string }
	local out = {}
	local current = {}
	for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
		if string.match(line, "^%s*%-%-%-+%s*$") then
			local t = Template.trim(table.concat(current, "\n"))
			if t ~= "" then
				table.insert(out, t)
			end
			current = {}
		else
			table.insert(current, line)
		end
	end
	local t = Template.trim(table.concat(current, "\n"))
	if t ~= "" then
		table.insert(out, t)
	end
	return out
end

function Describer.parsePool(raw: string): { string }
	local s = Template.formatKeywords(raw)
	local out = {}
	for kw in string.gmatch(s, "[^,]+") do
		table.insert(out, Template.trim(kw))
	end
	return out
end

-- Rotating window of `perItem` keywords for item `index` (1-based).
function Describer.keywordsFor(pool: { string }, index: number, perItem: number): { string }
	local n = #pool
	if n == 0 or perItem <= 0 then
		return {}
	end
	if perItem >= n then
		-- rotate order so even full sets don't read identically
		local out = {}
		for k = 0, n - 1 do
			table.insert(out, pool[((index - 1 + k) % n) + 1])
		end
		return out
	end
	local out = {}
	local start = ((index - 1) * perItem) % n
	for k = 0, perItem - 1 do
		table.insert(out, pool[((start + k) % n) + 1])
	end
	return out
end

export type Options = {
	templates: { string },
	pool: { string },
	perItem: number,
	index: number,
	tokens: { [string]: any },
	maxLength: number,
}

function Describer.build(o: Options): (string, boolean)
	local templates = if #o.templates > 0 then o.templates else { "{Style} hair in {Color}. {Keywords}" }
	local template = templates[((o.index - 1) % #templates) + 1]
	local tokens = table.clone(o.tokens)
	tokens.Keywords = table.concat(Describer.keywordsFor(o.pool, o.index, o.perItem), ", ")
	tokens.AllKeywords = table.concat(o.pool, ", ")
	local text = Template.render(template, tokens)
	return Template.sanitizeDescription(text, o.maxLength)
end

-- How many descriptions are exact duplicates of an earlier one.
function Describer.duplicateCount(list: { string }): number
	local seen: { [string]: boolean } = {}
	local dup = 0
	for _, d in list do
		if seen[d] then
			dup += 1
		end
		seen[d] = true
	end
	return dup
end

return Describer
