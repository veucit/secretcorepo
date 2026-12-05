--[[
	Recolors tab: color list, texture mode, name/description templates, generate.
]]

local Selection = game:GetService("Selection")

local Root = script.Parent.Parent.Parent
local Colors = require(Root.Core.Colors)
local Util = require(Root.Studio.Util)
local Store = require(Root.Studio.Store)
local Recolor = require(Root.Studio.Recolor)
local Palettes = require(Root.Core.Palettes)
local ImageOps = require(Root.Studio.ImageOps)
local VariantGenerator = require(Root.Studio.VariantGenerator)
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

	C.button(colorSec, "Check similarity of these textures", function()
		local entries = Colors.parseList(s.colorsText)
		if #entries < 2 then
			app:status("Need at least two colors to compare.", "warn")
			return
		end
		app:status("Reading textures…")
		local verdicts, err = VariantGenerator.checkIds(entries, { warn = s.simWarn, block = s.simBlock })
		if not verdicts then
			app:status(tostring(err), "fail")
			return
		end
		local lines, worst = {}, "pass"
		for i, v in verdicts do
			if v.level ~= "ok" then
				table.insert(lines, entries[i].name .. ": " .. v.reason)
				worst = if v.level == "block" or worst == "fail" then "fail" else "warn"
			end
		end
		parseLabel.Text = if #lines == 0 then "All colors are distinct enough." else table.concat(lines, "\n")
		Theme.bind(parseLabel, { TextColor3 = if worst == "pass" then "Pass" elseif worst == "warn" then "Warn" else "Fail" })
		app:status(if #lines == 0 then "Similarity OK" else #lines .. " color(s) too similar", worst)
	end)

	-- Generate variants ---------------------------------------------------------------------------
	local genSec = C.section(
		page,
		"Generate colors from one texture",
		"Recolors ONE base texture inside Studio (EditableImage), names each color, checks they're distinct, then uploads them as Image assets and adds them to the list above."
	)
	C.field(genSec, "Base texture", function(h)
		return C.textbox(h, {
			text = s.baseTexture,
			placeholder = "rbxassetid://… (Image ID)",
			onChanged = function(t)
				s.baseTexture = Colors.normalizeAssetId(t) or t
				app:changed()
			end,
		})
	end)
	C.button(genSec, "Use the master's texture as base", function()
		local m = app:master()
		local handle = m and m:FindFirstChild("Handle")
		local id = handle and handle:IsA("MeshPart") and handle.TextureID or ""
		if id == "" then
			app:status("The master has no TextureID.", "warn")
			return
		end
		s.baseTexture = id
		app:changed()
		app:reload()
	end)
	C.field(genSec, "Mode", function(h)
		return C.segmented(h, {
			{ value = "keepShading", label = "Keep shading" },
			{ value = "colorize", label = "Colorize" },
			{ value = "hueShift", label = "Hue shift" },
		}, s.recolorMode, function(v)
			s.recolorMode = v
			app:changed()
		end)
	end, 26)
	local paletteOptions = {}
	for _, name in Palettes.Order do
		table.insert(paletteOptions, { value = name, label = name })
	end
	C.field(genSec, "Palette", function(h)
		return C.dropdown(h, paletteOptions, s.palette, function(v)
			s.palette = v
			app:changed()
		end)
	end)
	C.textbox(genSec, {
		text = s.customPalette,
		multiline = true,
		mono = true,
		height = 56,
		placeholder = "Custom palette: #2B1B17, Cherry Cola=#4A0E1A, #F8C8DC …",
		onChanged = function(t)
			s.customPalette = t
			app:changed()
		end,
	})
	local numRow = C.grid(genSec, 3)
	for _, f in { { "recolorContrast", "Shading x" }, { "simWarn", "Warn ΔE <" }, { "simBlock", "Block ΔE <" } } do
		local cell = C.new("Frame", { BackgroundTransparency = 1, Parent = numRow })
		C.new("TextLabel", {
			Text = f[2],
			BackgroundTransparency = 1,
			Size = UDim2.new(0.55, 0, 1, 0),
			FontFace = Theme.Font,
			TextSize = Theme.SmallText,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Theme.color("SubText"),
			Parent = cell,
		})
		local box = C.textbox(cell, {
			text = tostring(s[f[1]]),
			onCommit = function(t)
				local n = tonumber(t)
				if n and n >= 0 then
					s[f[1]] = n
					app:changed()
				end
			end,
		})
		box.Position = UDim2.fromScale(0.55, 0)
		box.Size = UDim2.new(0.45, 0, 1, 0)
	end
	C.field(genSec, "Upload as", function(h)
		return C.segmented(h, { { value = "User", label = "Me" }, { value = "Group", label = "Group" } }, s.creatorType, function(v)
			s.creatorType = v
			app:changed()
		end)
	end, 26)
	C.field(genSec, "Group ID", function(h)
		return C.textbox(h, {
			text = if s.groupId > 0 then tostring(s.groupId) else "",
			placeholder = "Secret Co group ID (for Group uploads)",
			onCommit = function(t)
				s.groupId = tonumber(string.match(t, "%d+") or "") or 0
				app:changed()
			end,
		})
	end)

	local grid = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = genSec,
	}, {
		C.new("UIGridLayout", {
			CellSize = UDim2.fromOffset(104, 140),
			CellPadding = UDim2.fromOffset(6, 6),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	local previewImages = {}
	local variants = nil
	local includeWarned = true
	local function clearPreview()
		for _, img in previewImages do
			pcall(function()
				img:Destroy()
			end)
		end
		table.clear(previewImages)
		C.clear(grid)
	end
	local genRow = C.grid(genSec, 2)
	C.button(genRow, "Preview colors", function()
		if s.baseTexture == "" then
			app:status("Set a base texture first.", "warn")
			return
		end
		app:status("Reading base texture…")
		VariantGenerator.clearCache()
		local list, err = VariantGenerator.preview(s)
		clearPreview()
		if not list then
			app:status(tostring(err), "fail")
			return
		end
		variants = list
		for _, v in list do
			local cell = C.new("Frame", { BorderSizePixel = 0, Parent = grid }, { C.new("UICorner", { CornerRadius = UDim.new(0, 6) }) })
			Theme.bind(cell, { BackgroundColor3 = "InputFieldBackground" })
			local img = C.new("ImageLabel", { BackgroundTransparency = 1, Size = UDim2.fromOffset(104, 96), ScaleType = Enum.ScaleType.Fit, Parent = cell })
			local ed = ImageOps.show(img, v.preview)
			if ed then
				table.insert(previewImages, ed)
			end
			local key = if v.verdict.level == "ok" then "Pass" elseif v.verdict.level == "warn" then "Warn" else "Fail"
			C.new("TextLabel", {
				Text = v.name,
				BackgroundTransparency = 1,
				Position = UDim2.fromOffset(4, 96),
				Size = UDim2.new(1, -8, 0, 18),
				FontFace = Theme.FontMedium,
				TextSize = 13,
				TextTruncate = Enum.TextTruncate.AtEnd,
				TextColor3 = Theme.color("MainText"),
				Parent = cell,
			})
			C.new("TextLabel", {
				Text = if v.verdict.level == "ok" then string.format("✓ ΔE %.0f", v.verdict.delta) else v.verdict.reason,
				BackgroundTransparency = 1,
				Position = UDim2.fromOffset(4, 114),
				Size = UDim2.new(1, -8, 0, 24),
				FontFace = Theme.Font,
				TextSize = 11,
				TextWrapped = true,
				TextColor3 = Theme.color(key),
				Parent = cell,
			})
		end
		local w, b = require(Root.Core.Similarity).counts(list)
		app:status(`{#list} preview(s): {b} blocked, {w} close`, if b > 0 then "fail" elseif w > 0 then "warn" else "pass")
	end)
	C.button(genRow, "Create & upload", function()
		if not variants then
			app:status("Preview first so you can see what will be uploaded.", "warn")
			return
		end
		local entries, errors = VariantGenerator.create(s, variants, {
			includeWarned = includeWarned,
			onProgress = function(msg)
				app:status(msg)
			end,
		})
		for _, e in errors do
			warn("[Secret Co UGC] " .. e)
		end
		if #entries == 0 then
			app:status("Nothing uploaded" .. (if #errors > 0 then " - " .. errors[1] else ""), "fail")
			return
		end
		-- Same-named colors already in the list are replaced by the new uploads (the old image
		-- assets are untouched; only the list line changes).
		local newNames = {}
		for _, e in entries do
			newNames[string.lower(e.name)] = true
		end
		local keep, replaced = {}, 0
		for _, e in Colors.parseList(s.colorsText) do
			if newNames[string.lower(e.name)] then
				replaced += 1
			elseif not string.find(e.colorMap, "rbxassetid://0$") then
				table.insert(keep, e)
			end
		end
		for _, e in entries do
			table.insert(keep, { name = e.name, colorMap = e.colorMap })
		end
		s.colorsText = Colors.toText(keep)
		app:changed()
		app:status(
			`Uploaded {#entries} texture(s) and added them to the color list`
				.. (if replaced > 0 then ` (replaced {replaced} same-named line(s))` else "")
				.. (if #errors > 0 then ` ({#errors} skipped, see Output)` else "")
				.. " - click Generate / update recolors.",
			"pass"
		)
		app:reload()
	end, { primary = true })
	C.checkbox(genSec, "Also upload colors flagged as 'close' (blocked ones are never uploaded)", includeWarned, function(v)
		includeWarned = v
	end)
	C.label(genSec, "Uploads create real Image assets (can't be undone) and go through moderation before they show. Nothing is published as an avatar item.", { dim = true, small = true })

	-- Text ----------------------------------------------------------------------------------------
	local textSec = C.section(
		page,
		"Names & descriptions",
		"Tokens: {Style} {Color} {Group} {Type} {Index} {Count} {Keywords} {AllKeywords} {Price}. Item tags are gone, so put search words in the title and description."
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
	C.field(textSec, "Keywords each", function(h)
		return C.textbox(h, {
			text = tostring(s.keywordsPerItem),
			width = 60,
			onCommit = function(t)
				local n = tonumber(t)
				if n and n >= 0 then
					s.keywordsPerItem = math.floor(n)
					app:changed()
					tab.refreshPreview()
				end
			end,
		})
	end)
	C.label(textSec, "Each recolor gets a rotating set of that many keywords (0 = all), and descriptions rotate through templates separated by a line with ---.", { dim = true, small = true })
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
