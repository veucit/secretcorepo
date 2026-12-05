--!strict
--[[
	Template: token templating and Marketplace-safe name/description cleanup. Pure.

	Tokens are written {Name} and match case-insensitively, e.g. "{Style} Hair ({Color})".
	Known tokens: Style, Color, Group, Type, Index, Count, Keywords, Price (any key in the
	tokens table works).

	Character policy (conservative, not an official list - Roblox only documents that its
	text filter checks names/descriptions): names keep ASCII letters, digits, spaces and
	- _ ' ( ) . , & ! + : / #. Everything else (emoji, accents, symbols) is removed.
]]

local Template = {}

export type Tokens = { [string]: string | number }

local function trim(s: string): string
	return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end
Template.trim = trim

-- Replace {Token} using a case-insensitive lookup. Returns text and the list of unknown tokens.
function Template.render(template: string, tokens: Tokens): (string, { string })
	local lower: { [string]: string } = {}
	for k, v in tokens do
		lower[string.lower(k)] = tostring(v)
	end
	local missing = {}
	local out = string.gsub(template, "{([%w_]+)}", function(name: string)
		local v = lower[string.lower(name)]
		if v == nil then
			table.insert(missing, name)
			return "{" .. name .. "}"
		end
		return v
	end)
	return out, missing
end

local NAME_ALLOWED = "[^%w%s%-_'%(%)%.,&!%+:/#]"

function Template.sanitizeName(name: string): string
	local s = string.gsub(name, "[\r\n\t]", " ")
	s = string.gsub(s, NAME_ALLOWED, "")
	-- tidy what removal or empty tokens leave behind
	s = string.gsub(s, "%(%s*%)", "")
	s = string.gsub(s, "%s+", " ")
	s = string.gsub(s, "%s+([%),%.!])", "%1")
	s = string.gsub(s, "%(%s+", "(")
	return trim(s)
end

-- Cut to maxLen preferring a word boundary; drops dangling "(" "-" "," etc.
function Template.truncateWords(s: string, maxLen: number): string
	if #s <= maxLen then
		return s
	end
	local cut = string.sub(s, 1, maxLen)
	local nextChar = string.sub(s, maxLen + 1, maxLen + 1)
	if nextChar ~= " " then
		local lastSpace = string.find(cut, " [^ ]*$")
		if lastSpace and lastSpace > maxLen * 0.6 then
			cut = string.sub(cut, 1, lastSpace - 1)
		end
	end
	cut = string.gsub(cut, "[%s%-%(,:/&+]+$", "")
	return trim(cut)
end

local function splitWords(s: string): { string }
	local words = {}
	for w in string.gmatch(s, "%S+") do
		table.insert(words, w)
	end
	return words
end

export type NameResult = { name: string, truncated: boolean, shortenedStyle: boolean, missing: { string } }

--[[
	Render a name template and make it fit maxLen.
	If too long, the Style token is shortened word by word first (so the color stays readable),
	then the whole name is cut at a word boundary as a last resort.
]]
function Template.fitName(template: string, tokens: Tokens, maxLen: number): NameResult
	local rendered, missing = Template.render(template, tokens)
	local name = Template.sanitizeName(rendered)
	if #name <= maxLen then
		return { name = name, truncated = false, shortenedStyle = false, missing = missing }
	end

	local styleKey: string? = nil
	for k in tokens do
		if string.lower(k) == "style" then
			styleKey = k
		end
	end
	if styleKey then
		local words = splitWords(tostring(tokens[styleKey]))
		while #words > 1 do
			table.remove(words)
			local t = table.clone(tokens)
			t[styleKey] = table.concat(words, " ")
			local candidate = Template.sanitizeName((Template.render(template, t)))
			if #candidate <= maxLen then
				return { name = candidate, truncated = false, shortenedStyle = true, missing = missing }
			end
		end
	end
	return {
		name = Template.truncateWords(name, maxLen),
		truncated = true,
		shortenedStyle = styleKey ~= nil,
		missing = missing,
	}
end

function Template.sanitizeDescription(desc: string, maxLen: number): (string, boolean)
	local s = string.gsub(desc, "\r\n", "\n")
	s = string.gsub(s, "\t", " ")
	-- drop control characters except newline
	s = string.gsub(s, "[%z\1-\9\11-\31\127]", "")
	s = string.gsub(s, "[ ]+\n", "\n")
	s = string.gsub(s, "[ ][ ]+", " ")
	s = string.gsub(s, "\n\n\n+", "\n\n")
	s = trim(s)
	if #s <= maxLen then
		return s, false
	end
	return Template.truncateWords(s, maxLen), true
end

-- "cute, y2k,  Cute ,aesthetic" -> "cute, y2k, aesthetic" (dedupe case-insensitively, keep order)
function Template.formatKeywords(raw: string | { string }): string
	local list: { string } = {}
	if type(raw) == "table" then
		list = raw
	else
		for piece in string.gmatch(raw :: string, "[^,\n;]+") do
			table.insert(list, piece)
		end
	end
	local seen: { [string]: boolean } = {}
	local out = {}
	for _, kw in list do
		local k = trim(kw)
		local key = string.lower(k)
		if k ~= "" and not seen[key] then
			seen[key] = true
			table.insert(out, k)
		end
	end
	return table.concat(out, ", ")
end

return Template
