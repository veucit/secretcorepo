--!strict
--[[
	Plain: turns validation results into short plain-English problems for Easy mode, each with
	an optional automatic fix, and names colors/styles from file names. Pure.

	Fix ids (handled by Studio/EasyMode.fix):
	  "fit"       shrink/move the hair back inside the allowed space
	  "clean"     remove extra parts, scripts and other objects Roblox won't accept
	  "props"     reset material / see-through / tint settings
	  "texts"     rewrite name and description from the templates
	  "thumbnail" set the thumbnail camera again
	  "attach"    re-add the head attachment, accessory type and body scale tag
]]

local function import(name: string): any
	if script then
		return require((script :: any).Parent[name])
	end
	return (require :: any)("./" .. name)
end

local Pairing = import("Pairing")

local Plain = {}

export type Result = { id: string, label: string, status: string, detail: string }
export type Problem = { text: string, fix: string?, severity: string }

local FAIL_TEXT: { [string]: (Result) -> (string, string?) } = {
	bounds = function(r)
		return "Too big, or poking out of the space Roblox allows (" .. r.detail .. ").", "fit"
	end,
	triangles = function(r)
		return "The mesh is too detailed (" .. r.detail .. "). Ask for a version under 4,000 triangles.", nil
	end,
	texture = function(r)
		return "The texture is too big (" .. r.detail .. "). Save it at 2048×2048 or smaller and pick it again.", nil
	end,
	extras = function(_r)
		return "Has extra parts or objects inside that Roblox won't accept.", "clean"
	end,
	scripts = function(_r)
		return "Has a script inside. Roblox won't accept that.", "clean"
	end,
	schema = function(r)
		return "Missing something Roblox requires (" .. r.detail .. ").", "attach"
	end,
	props = function(_r)
		return "Material, see-through, tint, Anchored or Massless settings are wrong.", "props"
	end,
	name = function(r)
		return "The name won't be accepted (" .. r.detail .. ").", "texts"
	end,
	description = function(r)
		return "The description won't be accepted (" .. r.detail .. ").", "texts"
	end,
	attachment = function(_r)
		return "It isn't attached to the head the right way.", "attach"
	end,
	accessoryType = function(_r)
		return "It isn't marked as hair.", "attach"
	end,
	root = function(_r)
		return "This item is broken. Click Make everything again.", nil
	end,
	handle = function(_r)
		return "This item is broken (no main part). Click Make everything again.", nil
	end,
	mesh = function(r)
		return "Problem with the mesh: " .. r.detail .. ".", nil
	end,
	pbr = function(r)
		return "Texture setup problem: " .. r.detail .. ".", nil
	end,
}

-- Warnings worth a fix in Easy mode (others are shown as small notes).
local WARN_FIX: { [string]: string } = {
	thumbnail = "thumbnail",
	scaleType = "attach",
	attachment = "attach",
	accessoryType = "attach",
}

local WARN_TEXT: { [string]: string } = {
	thumbnail = "No thumbnail camera yet.",
	scaleType = "Missing the body-size tag.",
	attachment = "Has more than one attachment.",
	accessoryType = "It isn't marked as hair.",
	triangles = "Couldn't count triangles here - Roblox checks when you upload.",
	texture = "Couldn't check the texture size here - Roblox checks when you upload.",
}

function Plain.problems(results: { Result }): { Problem }
	local out: { Problem } = {}
	for _, r in results do
		if r.status == "fail" then
			local f = FAIL_TEXT[r.id]
			if f then
				local text, fix = f(r)
				table.insert(out, { text = text, fix = fix, severity = "fail" })
			else
				table.insert(out, { text = r.label .. ": " .. r.detail, fix = nil, severity = "fail" })
			end
		elseif r.status == "warn" then
			local text = WARN_TEXT[r.id] or (r.label .. ": " .. r.detail)
			if r.id == "texture" and r.detail == "No texture set" then
				text = "No texture is set, so it will upload plain grey."
			end
			table.insert(out, { text = text, fix = WARN_FIX[r.id], severity = "warn" })
		end
	end
	-- failures first, otherwise keep the check order (table.sort isn't stable)
	local sorted: { Problem } = {}
	for _, sev in { "fail", "warn" } do
		for _, p in out do
			if p.severity == sev then
				table.insert(sorted, p)
			end
		end
	end
	out = sorted
	return out
end

-- Distinct fixes for a list of problems, in a stable order.
local FIX_ORDER = { "clean", "attach", "props", "fit", "texts", "thumbnail" }
function Plain.fixes(problems: { Problem }): { string }
	local want: { [string]: boolean } = {}
	for _, p in problems do
		if p.fix then
			want[p.fix] = true
		end
	end
	local out = {}
	for _, f in FIX_ORDER do
		if want[f] then
			table.insert(out, f)
		end
	end
	return out
end

function Plain.hasFail(problems: { Problem }): boolean
	for _, p in problems do
		if p.severity == "fail" then
			return true
		end
	end
	return false
end

local EXT = { "%.png$", "%.jpe?g$", "%.tga$", "%.bmp$", "%.obj$", "%.fbx$" }
local function stripExt(fileName: string): string
	fileName = string.gsub(fileName, "(%l)(%u)", "%1 %2") -- hotPink -> hot Pink
	local s = string.lower(fileName)
	for _, e in EXT do
		if string.find(s, e) then
			return string.sub(fileName, 1, (string.find(s, e) :: number) - 1)
		end
	end
	return fileName
end

-- "wolfcut_mesh_v2.fbx" -> "Wolfcut". Falls back to "Hair".
function Plain.styleFromFile(fileName: string): string
	local t = Pairing.tokens(stripExt(fileName))
	local s = Pairing.titleCase(t)
	return if s == "" then "Hair" else s
end

--[[
	Color name from a texture file name, dropping the style words:
	  colorFromFile("wolfcut_dark_brown.png", "Wolfcut") -> "Dark Brown"
	  colorFromFile("Black.png", "Wolfcut")              -> "Black"
	  colorFromFile("wolfcut.png", "Wolfcut")            -> "Original"
]]
function Plain.colorFromFile(fileName: string, style: string): string
	local words = Pairing.tokens(stripExt(fileName))
	local drop: { [string]: boolean } = {}
	for _, w in Pairing.tokens(style) do
		drop[w] = true
	end
	local rest = {}
	for _, w in words do
		if not drop[w] then
			table.insert(rest, w)
		end
	end
	local s = Pairing.titleCase(rest)
	return if s == "" then "Original" else s
end

-- Make color names unique within a list ("Black", "Black 2", ...).
function Plain.uniqueColors(names: { string }): { string }
	local seen: { [string]: number } = {}
	local out = {}
	for i, n in names do
		local key = string.lower(n)
		local c = (seen[key] or 0) + 1
		seen[key] = c
		out[i] = if c == 1 then n else n .. " " .. c
	end
	return out
end

return Plain
