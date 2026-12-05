--[[
	Recolors tab: color list, texture mode, name/description templates, generate.
]]

local Selection = game:GetService("Selection")

local Root = script.Parent.Parent.Parent
local Colors = require(Root.Core.Colors)
local Util = require(Root.Studio.Util)
local Store = require(Root.Studio.Store)
local Recolor = require(Root.Studio.Recolor)
local Theme = require(script.Parent.Parent.Theme)
local C = require(script.Parent.Parent.Components)

local RecolorTab = {}

function RecolorTab.build(app, page)
	local s = app.settings
	local tab = {}

	-- Colors ------------------------------------------------------------------------------------
	local colorSec = C.section(
		page,
		"Colors",
		"One per line: Name=ImageID. Use the Image ID (not the Decal ID). PBR: Name=id | normal=id | roughness=id | metalness=id"
	)
	local parseLabel
	C.textbox(colorSec, {
		text = s.colorsText,
		multiline = true,
		mono = true,
		height = 150,
		placeholder = "Black=rbxassetid://123\nDark Brown=rbxassetid://456",
		onChanged = function(t)
			s.colorsText = t
			app:changed()
			tab.refreshPreview()
		end,
	})
	parseLabel = C.label(colorSec, "", { small = true })
	C.field(colorSec, "Texture mode", function(h)
		return C.segmented(h, {
			{ value = "Texture", label = "TextureID (classic)" },
			{ value = "SurfaceAppearance", label = "SurfaceAppearance (PBR)" },
		}, s.textureMode, function(v)
			s.textureMode = v
			app:changed()
		end)
	end, 26)

	-- Text ----------------------------------------------------------------------------------------
	local textSec = C.section(
		page,
		"Names & descriptions",
		"Tokens: {Style} {Color} {Group} {Type} {Index} {Count} {Keywords} {Price}. Item tags are gone, so put search words in the title and description."
	)
	C.field(textSec, "Name template", function(h)
		return C.textbox(h, {
			text = s.nameTemplate,
			onChanged = function(t)
				s.nameTemplate = t
				app:changed()
				tab.refreshPreview()
			end,
		})
	end)
	C.label(textSec, "Description template", { dim = true, small = true })
	C.textbox(textSec, {
		text = s.descriptionTemplate,
		multiline = true,
		height = 96,
		onChanged = function(t)
			s.descriptionTemplate = t
			app:changed()
			tab.refreshPreview()
		end,
	})
	C.field(textSec, "Keywords", function(h)
		return C.textbox(h, {
			text = s.keywords,
			placeholder = "comma separated",
			onChanged = function(t)
				s.keywords = t
				app:changed()
				tab.refreshPreview()
			end,
		})
	end)
	C.field(textSec, "Group", function(h)
		return C.textbox(h, {
			text = s.group,
			onChanged = function(t)
				s.group = t
				app:changed()
				tab.refreshPreview()
			end,
		})
	end)
	C.field(textSec, "Default price", function(h)
		return C.textbox(h, {
			text = tostring(s.price),
			width = 90,
			onCommit = function(t)
				local n = tonumber(t)
				if n and n >= 0 then
					s.price = math.floor(n)
					app:changed()
				end
			end,
		})
	end)
	local previewName = C.label(textSec, "", { small = true })
	local previewDesc = C.label(textSec, "", { small = true, dim = true })

	-- Actions -------------------------------------------------------------------------------------
	local actSec = C.section(page, "Generate")
	C.button(actSec, "Generate / update recolors", function()
		local entries, errors = Colors.parseList(s.colorsText)
		if #errors > 0 then
			app:status(`Fix the color list first (line {errors[1].line}: {errors[1].message})`, "fail")
			return
		end
		if #entries == 0 then
			app:status("Add at least one color.", "warn")
			return
		end
		local report = Util.record("Generate recolors", function()
			return Recolor.generate(s, entries, app:limits())
		end)
		if not report then
			app:status("Generate failed - see Output.", "fail")
			return
		end
		local msg = `{report.created} created, {report.updated} updated`
		if #report.skipped > 0 then
			msg ..= `, {#report.skipped} skipped (uploaded)`
		end
		if #report.warnings > 0 then
			msg ..= ` - {#report.warnings} warning(s), see Output`
			for _, w in report.warnings do
				warn("[Secret Co UGC] " .. w)
			end
		end
		app:status(msg, if #report.warnings > 0 then "warn" else "pass")
		local folder = Store.getStyleFolder(s.style, false)
		if folder then
			Selection:Set({ folder })
		end
	end, { primary = true })
	local row = C.grid(actSec, 2)
	C.button(row, "Re-apply names only", function()
		local n = Util.record("Apply names", function()
			return Recolor.applyTexts(s, app:limits())
		end)
		app:status(`Renamed {n or 0} item(s)`, "pass")
	end)
	C.button(row, "Remove colors not in list", function()
		local entries = Colors.parseList(s.colorsText)
		local stale = Recolor.stale(s.style, entries)
		if #stale == 0 then
			app:status("Nothing to remove.", "pass")
			return
		end
		Util.record("Remove stale recolors", function()
			for _, w in stale do
				w:Destroy()
			end
		end)
		app:status(`Removed {#stale} item(s) (Ctrl+Z to undo)`, "warn")
	end)
	C.label(
		actSec,
		"Re-running updates existing colors in place (price and Uploaded flag are kept). Uploaded items are never rebuilt.",
		{ dim = true, small = true }
	)

	function tab.refreshPreview()
		local entries, errors = Colors.parseList(s.colorsText)
		if #errors > 0 then
			local lines = {}
			for i, e in errors do
				if i > 3 then
					table.insert(lines, `…and {#errors - 3} more`)
					break
				end
				table.insert(lines, `Line {e.line}: {e.message}`)
			end
			parseLabel.Text = `{#entries} color(s) OK, {#errors} problem(s):\n` .. table.concat(lines, "\n")
			Theme.bind(parseLabel, { TextColor3 = "Fail" })
		else
			parseLabel.Text = `{#entries} color(s) ready`
			Theme.bind(parseLabel, { TextColor3 = if #entries > 0 then "Pass" else "DimmedText" })
		end
		local first = entries[1] and entries[1].name or "Black"
		local limits = app:limits()
		local nameRes, desc, cut = Recolor.texts(s, first, 1, math.max(#entries, 1), limits)
		local warnText = ""
		if nameRes.shortenedStyle or nameRes.truncated then
			warnText = " (shortened to fit)"
		end
		if #nameRes.missing > 0 then
			warnText ..= " unknown token(s): " .. table.concat(nameRes.missing, ", ")
		end
		previewName.Text = `Preview: {nameRes.name}  [{#nameRes.name}/{limits.MaxNameLength}]{warnText}`
		Theme.bind(previewName, { TextColor3 = if warnText ~= "" then "Warn" else "MainText" })
		previewDesc.Text = desc .. `\n[{#desc}/{limits.MaxDescriptionLength}]` .. (if cut then " (cut)" else "")
	end

	tab.refresh = tab.refreshPreview
	tab.refreshPreview()
	return tab
end

return RecolorTab
