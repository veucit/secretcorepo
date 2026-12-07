--[[
	EasyScreen: the default view. Pick mesh -> pick textures -> name -> Make everything ->
	results with one-click fixes -> preview and small fit tweaks.

	Everything else lives behind "Advanced tools" (the tab view). Nothing here replaces those;
	it calls the same Studio modules.
]]

local Selection = game:GetService("Selection")

local Root = script.Parent.Parent
local HairTypes = require(Root.Core.HairTypes)
local Plain = require(Root.Core.Plain)
local Util = require(Root.Studio.Util)
local Store = require(Root.Studio.Store)
local Preview = require(Root.Studio.Preview)
local AutoFit = require(Root.Studio.AutoFit)
local AccessoryBuilder = require(Root.Studio.AccessoryBuilder)
local FileImport = require(Root.Studio.FileImport)
local EasyMode = require(Root.Studio.EasyMode)
local HelperExport = require(Root.Studio.HelperExport)
local Theme = require(script.Parent.Theme)
local C = require(script.Parent.Components)

local EasyScreen = {}

local FIX_LABEL = {
	fit = "Fix it (shrink to fit)",
	clean = "Fix it (remove extras)",
	props = "Fix it (reset settings)",
	texts = "Fix it (rewrite text)",
	thumbnail = "Fix it (add thumbnail)",
	attach = "Fix it (re-attach)",
}

function EasyScreen.build(app, page)
	local s = app.settings
	local screen = {}
	-- A new hair starts with an empty style name; it's filled from the mesh file unless typed.
	local state: EasyMode.State = { mesh = nil, textures = {}, style = "", hairType = s.hairType }
	local styleTyped = false
	if not HairTypes.get(state.hairType) or state.hairType == "None" then
		state.hairType = "Wolfcut"
	end
	local results: { EasyMode.ItemResult } = {}

	local function setStatus(label: TextLabel, text: string, key: string)
		label.Text = text
		Theme.bind(label, { TextColor3 = key })
	end

	-- 1. Mesh ---------------------------------------------------------------------------------
	local meshSec = C.section(page, "1. Your hair")
	C.button(meshSec, "Pick hair mesh", function()
		local file, err = FileImport.pickMesh()
		if err then
			app:status(err, "fail")
			return
		end
		if not file then
			return -- cancelled
		end
		screen.setMesh({ kind = "file", file = file, name = file.Name })
	end, { big = true, tooltip = "Choose the hair's .obj or .fbx file from your computer." })
	local meshLabel = C.label(meshSec, "No hair picked yet.", { dim = true })
	C.button(meshSec, "Use selected hair", function()
		local sel = Selection:Get()[1]
		local mp = sel and AccessoryBuilder.resolveMeshPart(sel)
		if not mp then
			app:status("Select the imported hair in the Explorer first (the Model or MeshPart).", "warn")
			return
		end
		-- the hair's own name, never "Handle": a selected Accessory/Model gives its name, and so does
		-- the Accessory/Model around a selected Handle
		local holder = if sel:IsA("MeshPart") then sel.Parent else sel
		local name = if holder and (holder:IsA("Model") or holder:IsA("Accessory"))
			then holder.Name
			elseif string.lower(mp.Name) == "handle" and mp.Parent and mp.Parent ~= workspace then mp.Parent.Name
			else mp.Name
		screen.setMesh({ kind = "part", part = mp :: MeshPart, name = name })
	end, { tooltip = "Already imported? Select the hair in the Explorer, then click this." })
	C.label(meshSec, "FBX file? Studio only lets plugins read OBJ. Use Home > Import 3D, select the hair in the Explorer, then click Use selected hair.", { dim = true, small = true })

	-- 2. Textures -----------------------------------------------------------------------------
	local texSec = C.section(page, "2. Colors")
	local texList
	C.button(texSec, "Pick textures", function()
		local files, err = FileImport.pickImages()
		if err then
			app:status(err, "fail")
			return
		end
		for _, f in files or {} do
			table.insert(state.textures, { file = f, color = Plain.colorFromFile(f.Name, state.style), edited = false } :: any)
		end
		screen.refreshTextures()
	end, { big = true, tooltip = "Choose one PNG or JPG per color. The file name becomes the color name (wolfcut_black.png → Black)." })
	texList = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = texSec,
	}, { C.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 3) }) })

	function screen.refreshTextures()
		C.clear(texList)
		if #state.textures == 0 then
			C.label(texList, "No textures picked yet. Each file = one color.", { dim = true })
			return
		end
		for i, t in state.textures do
			local row = C.new("Frame", { Size = UDim2.new(1, 0, 0, Theme.RowHeight), BackgroundTransparency = 1, Parent = texList })
			local box = C.textbox(row, {
				text = t.color,
				onChanged = function(v)
					t.color = v
					;(t :: any).edited = true
				end,
			})
			box.Size = UDim2.new(0.45, 0, 1, 0)
			local fileLabel = C.new("TextLabel", {
				Text = "← " .. t.file.Name,
				BackgroundTransparency = 1,
				Position = UDim2.new(0.45, 6, 0, 0),
				Size = UDim2.new(0.55, -40, 1, 0),
				FontFace = Theme.Font,
				TextSize = Theme.SmallText,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Parent = row,
			})
			Theme.bind(fileLabel, { TextColor3 = "DimmedText" })
			local remove = C.button(row, "✕", function()
				table.remove(state.textures, i)
				screen.refreshTextures()
			end, { width = 30, tooltip = "Leave this color out" })
			remove.Position = UDim2.new(1, -30, 0, 0)
		end
	end

	-- 3. Name & type --------------------------------------------------------------------------
	local nameSec = C.section(page, "3. Name and hair type")
	local styleBox = C.field(nameSec, "Style name", function(h)
		return C.textbox(h, {
			text = state.style,
			placeholder = "e.g. Wolfcut",
			onChanged = function(t)
				if t ~= state.style then
					styleTyped = t ~= ""
				end
				state.style = t
				for _, tex in state.textures do
					if not (tex :: any).edited then
						tex.color = Plain.colorFromFile(tex.file.Name, t)
					end
				end
			end,
			onCommit = function()
				screen.refreshTextures()
			end,
		})
	end) :: TextBox
	local hairOptions = {}
	for _, p in HairTypes.Presets do
		if p.key ~= "None" then
			table.insert(hairOptions, { value = p.key, label = p.label })
		end
	end
	C.field(nameSec, "Hair type", function(h)
		return C.dropdown(h, hairOptions, state.hairType, function(v)
			state.hairType = v
		end)
	end)
	C.label(nameSec, "Names, descriptions, price and the thumbnail angle come from your saved settings (Advanced tools).", { dim = true, small = true })

	function screen.setMesh(src)
		state.mesh = src
		local isFbx = src.kind == "file" and FileImport.extension(src.name) == "fbx"
		if isFbx then
			setStatus(meshLabel, "FBX picked: " .. src.name .. ". Import it with Home > Import 3D, select it, then click Use selected hair.", "Warn")
		else
			setStatus(meshLabel, "✓ " .. src.name, "Pass")
		end
		if not styleTyped then
			state.style = Plain.styleFromFile(src.name)
			styleBox.Text = state.style
		end
	end

	-- Make everything -------------------------------------------------------------------------
	local goSec = C.section(page, "4. Make everything")
	local progress
	local resultsSec
	C.button(goSec, "Make everything", function()
		screen.makeEverything()
	end, {
		primary = true,
		big = true,
		tooltip = "Uploads your textures, makes the hair, fits it to the head, makes every color, names it, sets thumbnails and checks it all.",
	})
	progress = C.progress(goSec)
	local notesLabel = C.label(goSec, "", { dim = true, small = true })

	-- 5. Results ------------------------------------------------------------------------------
	resultsSec = C.section(page, "5. Results")
	local summaryLabel = C.label(resultsSec, "Nothing made yet.", { dim = true })
	local fixAllBtn = C.button(resultsSec, "Fix everything I can", function()
		local n = 0
		Util.record("Fix everything", function()
			for _, r in results do
				n += EasyMode.fixAll(r, s, app:limits())
			end
		end)
		screen.renderResults()
		app:status(if n > 0 then `Applied {n} fix(es)` else "Nothing left that I can fix automatically", if n > 0 then "pass" else "warn")
	end, { primary = true, tooltip = "Runs every 'Fix it' below." })
	fixAllBtn.Visible = false
	local resultList = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = resultsSec,
	}, { C.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 4) }) })

	function screen.renderResults()
		C.clear(resultList)
		local ready, fixable = 0, false
		for _, r in results do
			local bad = Plain.hasFail(r.problems)
			if not bad then
				ready += 1
			end
			local card = C.new("Frame", {
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BorderSizePixel = 0,
				Parent = resultList,
			}, {
				C.new("UICorner", { CornerRadius = UDim.new(0, 6) }),
				C.new("UIPadding", {
					PaddingLeft = UDim.new(0, 8),
					PaddingRight = UDim.new(0, 8),
					PaddingTop = UDim.new(0, 6),
					PaddingBottom = UDim.new(0, 6),
				}),
				C.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 3) }),
			})
			Theme.bind(card, { BackgroundColor3 = "Card" })
			local head = C.new("TextButton", {
				Text = (if bad then "✗  " else "✓  ") .. r.accessory.Name,
				AutoButtonColor = false,
				BackgroundTransparency = 1,
				FontFace = Theme.FontMedium,
				TextSize = Theme.TextSize,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Size = UDim2.new(1, 0, 0, 22),
				Parent = card,
			})
			Theme.bind(head, { TextColor3 = if bad then "Fail" else "Pass" })
			head.Activated:Connect(function()
				Selection:Set({ r.accessory })
			end)
			C.attachTooltip(head, "Click to select this item in the Explorer.")
			if #r.problems == 0 then
				C.label(card, "Ready to upload.", { small = true, color = "Pass" })
			end
			for _, p in r.problems do
				C.label(card, p.text, { small = true, color = if p.severity == "fail" then "Fail" else "DimmedText" })
			end
			local fixes = Plain.fixes(r.problems)
			if #fixes > 0 then
				fixable = true
				local label = if #fixes == 1 then FIX_LABEL[fixes[1]] or "Fix it" else "Fix it"
				C.button(card, label, function()
					Util.record("Fix " .. r.accessory.Name, function()
						EasyMode.fixAll(r, s, app:limits())
					end)
					screen.renderResults()
				end, { width = 190 })
			end
		end
		fixAllBtn.Visible = fixable
		if #results == 0 then
			setStatus(summaryLabel, "Nothing made yet.", "DimmedText")
		elseif ready == #results then
			setStatus(summaryLabel, `All {#results} colors are ready to upload.`, "Pass")
		else
			setStatus(summaryLabel, `{ready} of {#results} ready. Problems are below in plain words.`, "Warn")
		end
	end

	function screen.makeEverything(): boolean
		s.style = state.style
		s.hairType = state.hairType
		app:changed()
		progress.set(0.02, "Starting…")
		local report = Util.record("Make everything", function()
			return EasyMode.run(state, s, {
				limits = app:limits(),
				cache = app.presets:uploadCache(),
				tweakFor = function(h)
					return app.presets:getTweak(h)
				end,
				progress = function(f, text)
					progress.set(f, text)
					app:status(text)
				end,
				wait = function(sec)
					task.wait(sec)
				end,
			})
		end)
		if not report then
			progress.set(1, "Something went wrong - see the Output window.")
			app:status("Make everything failed - see Output.", "fail")
			return false
		end
		if not report.ok then
			progress.hide()
			app:status(report.error or "Couldn't finish.", "fail")
			setStatus(notesLabel, report.error or "", "Fail")
			return false
		end
		if report.autoFit then
			app.lastAutoFit = report.autoFit
		end
		results = report.results
		if #results == 0 and #EasyMode.items(s.style) > 0 then -- show what's there, never a stale "Nothing made"
			results = EasyMode.check(s, app:limits())
		end
		notesLabel.Text = table.concat(report.notes, "\n")
		Theme.bind(notesLabel, { TextColor3 = "DimmedText" })
		screen.renderResults()
		if #results == 0 then
			progress.set(1, "Nothing was made - pick at least one texture (step 2).")
			app:status("Nothing was made - pick at least one texture (step 2).", "warn")
			return false
		end
		progress.set(1, `Done - made {#results} color{if #results == 1 then "" else "s"}. Check the results below.`)
		local root = Store.getStyleFolder(s.style, false)
		if root then
			Selection:Set({ root })
		end
		local ready = 0
		for _, r in results do
			if not Plain.hasFail(r.problems) then
				ready += 1
			end
		end
		app:status(summaryLabel.Text, if ready == #results then "pass" else "warn")
		return true
	end

	-- 6. Preview & tweak ------------------------------------------------------------------------
	local tweakSec = C.section(page, "6. Check it on a dummy (optional)")
	local function afterTweak()
		results = EasyMode.check(s, app:limits())
		screen.renderResults()
		local master = app:master()
		local rig = Preview.getRig()
		if master and rig then
			Preview.show(master, app:fitSettings())
		end
	end
	C.button(tweakSec, "Preview on dummy", function()
		local master = app:master()
		if not master then
			app:status("Click Make everything first.", "warn")
			return
		end
		local rig, err = Preview.ensureRig(s.bodyScale)
		if not rig then
			app:status(err or "Couldn't make the dummy.", "fail")
			return
		end
		Preview.show(master, app:fitSettings())
		local item = Preview.getPreviewItem()
		Selection:Set({ item or rig })
		app:status("Dummy shown. Press F in the 3D view to zoom to it.", "pass")
	end, { big = true, tooltip = "Puts the hair on a test character next to the bounds box (green = OK)." })
	local step = 0.05
	local moves = C.grid(tweakSec, 4, 30)
	for _, m in {
		{ "Up", Vector3.new(0, 1, 0), "Move the hair up a little" },
		{ "Down", Vector3.new(0, -1, 0), "Move the hair down a little" },
		{ "Forward", Vector3.new(0, 0, -1), "Move the hair toward the face" },
		{ "Back", Vector3.new(0, 0, 1), "Move the hair toward the back of the head" },
	} do
		C.button(moves, m[1], function()
			if not app:master() then
				app:status("Click Make everything first.", "warn")
				return
			end
			Util.record("Move hair " .. m[1], function()
				EasyMode.tweak(s, "move", m[2] * step)
			end)
			afterTweak()
		end, { tooltip = m[3] .. " (all colors move together)." })
	end
	local sizes = C.grid(tweakSec, 3, 30)
	for _, z in { { "Bigger", 1.03 }, { "Smaller", 0.97 } } do
		C.button(sizes, z[1], function()
			if not app:master() then
				app:status("Click Make everything first.", "warn")
				return
			end
			Util.record("Make hair " .. string.lower(z[1]), function()
				EasyMode.tweak(s, "scale", z[2])
			end)
			afterTweak()
		end, { tooltip = "3% " .. string.lower(z[1]) .. " (all colors together)." })
	end
	C.button(sizes, "Remember my tweak", function()
		local m = app:master()
		local last = app.lastAutoFit
		if not m or not last then
			app:status("Click Make everything first, then tweak, then Remember.", "warn")
			return
		end
		local tweak = AutoFit.tweakFromCurrent(m, app:fitSettings(), last)
		if tweak then
			app.presets:setTweak(last.hairType, tweak)
			app:status(`Remembered - the next {last.hairType} hair starts from this fit.`, "pass")
		end
	end, { primary = true, tooltip = "Next time you make this hair type, it starts from your adjustment." })

	-- 7. Upload ---------------------------------------------------------------------------------
	local upSec = C.section(page, "7. Upload")
	C.label(
		upSec,
		"Click Get next item ready, copy the title, then right-click the selected item > Save to Roblox. Or let the Windows helper fill the form: click Copy list for the helper.",
		{ small = true }
	)
	local upRow = C.grid(upSec, 2, 34)
	local titleBox
	C.button(upRow, "Get next item ready", function()
		app:prepNext(titleBox)
	end, { primary = true, tooltip = "Checks the next color, selects it and puts its title below ready to copy." })
	C.button(upRow, "Copy list for the helper", function()
		local text, count = HelperExport.json(s)
		titleBox.Text = text
		titleBox:CaptureFocus()
		titleBox.SelectionStart = 1
		titleBox.CursorPosition = #text + 1
		app:status(if count > 0 then `{count} item(s) - press Ctrl+C now, then click "Load list" in the helper.` else "Nothing left to upload.", if count > 0 then "pass" else "warn")
	end, { tooltip = "Makes the list the Windows upload helper reads (titles, descriptions, Hair, Secret Co)." })
	titleBox = C.textbox(upSec, { placeholder = "Title / helper list appears here, already selected - press Ctrl+C", height = 34 })
	screen.titleBox = titleBox

	C.checkbox(upSec, "AI helper mode (lets Claude Code / Studio Control on this PC see and select your items)", app.botMode, function(on)
		app:setBotMode(on)
	end)
	app.botStatusLabel = C.label(
		upSec,
		if app.botMode
			then (if app.bot.connected then "✓ Connected to Studio Control - the AI can see your items." else "Waiting for Studio Control (SecretCoStudioControl.exe) on this PC…")
			else "Off. Turn on when an AI (Claude Code) uploads for you: it can then read each item's status and problems, have it cleaned and selected, and mark it uploaded. Talks only to this PC.",
		{ dim = true, small = true }
	)

	function screen.refresh()
		if #results == 0 and s.style ~= "" and #EasyMode.items(s.style) > 0 then
			results = EasyMode.check(s, app:limits())
			screen.renderResults()
		end
	end

	screen.state = state
	screen.refreshTextures()
	return screen
end

return EasyScreen
