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
local ContactSheet = require(script.Parent.ContactSheet)
local FileImport = require(Root.Studio.FileImport)
local EasyMode = require(Root.Studio.EasyMode)
local HelperExport = require(Root.Studio.HelperExport)
local Fitter = require(Root.Studio.Fitter)
local Thumbnail = require(Root.Studio.Thumbnail)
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
	-- the selected hair as a mesh source (nil if the selection isn't one hair mesh)
	local function selectedMesh(): any
		local sel = Selection:Get()[1]
		local mp = sel and AccessoryBuilder.resolveMeshPart(sel)
		if not mp then
			return nil
		end
		-- the hair's own name, never "Handle": a selected Accessory/Model gives its name, and so does
		-- the Accessory/Model around a selected Handle
		local holder = if sel:IsA("MeshPart") then sel.Parent else sel
		local name = if holder and (holder:IsA("Model") or holder:IsA("Accessory"))
			then holder.Name
			elseif string.lower(mp.Name) == "handle" and mp.Parent and mp.Parent ~= workspace then mp.Parent.Name
			else mp.Name
		return { kind = "part", part = mp :: MeshPart, name = name }
	end
	screen.selectedMesh = selectedMesh
	C.button(meshSec, "Use selected hair", function()
		local src = selectedMesh()
		if not src then
			app:status("Select the imported hair in the Explorer first (the Model or MeshPart).", "warn")
			return
		end
		screen.setMesh(src)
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
		if screen.refreshThumbs then
			pcall(screen.refreshThumbs) -- bigger/smaller/turn change the framing: redo ours
		end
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
	local angle = 5
	C.label(tweakSec, "Step: how far each move (studs) or tilt/turn (degrees) goes.", { dim = true, small = true })
	local stepRow = C.grid(tweakSec, 5, 26)
	local stepButtons = {}
	local function markSteps()
		for k, b in stepButtons do
			b.Text = (if k == step or k == angle then "● " else "") .. b:GetAttribute("label")
		end
	end
	for _, st in { { 0.01, "0.01" }, { 0.05, "0.05" }, { 0.1, "0.1" } } do
		local b = C.button(stepRow, st[2], function()
			step = st[1]
			markSteps()
		end, { tooltip = "How far Up/Down/Forward/Back move the hair (studs)." })
		b:SetAttribute("label", st[2])
		stepButtons[st[1]] = b
	end
	for _, an in { { 1, "1°" }, { 5, "5°" } } do
		local b = C.button(stepRow, an[2], function()
			angle = an[1]
			markSteps()
		end, { tooltip = "How far the tilt/turn buttons rotate the hair." })
		b:SetAttribute("label", an[2])
		stepButtons[an[1]] = b
	end
	markSteps()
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
	local turns = C.grid(tweakSec, 2, 30)
	for _, t in {
		{ "Tilt forward", function(a)
			return CFrame.Angles(math.rad(-a), 0, 0)
		end },
		{ "Tilt back", function(a)
			return CFrame.Angles(math.rad(a), 0, 0)
		end },
		{ "Turn left", function(a)
			return CFrame.Angles(0, math.rad(a), 0)
		end },
		{ "Turn right", function(a)
			return CFrame.Angles(0, math.rad(-a), 0)
		end },
	} do
		C.button(turns, t[1], function()
			if not app:master() then
				app:status("Click Make everything first.", "warn")
				return
			end
			Util.record(t[1], function()
				EasyMode.tweak(s, "rotate", t[2](angle))
			end)
			afterTweak()
		end, { tooltip = t[1] .. " by the chosen angle (all colors together)." })
	end
	local sizes = C.grid(tweakSec, 2, 30)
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
	C.button(tweakSec, "Remember my tweak", function()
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

	-- Hands-free run (the AI starts it; Noah only checks the fit) -----------------------------------
	local batchSec = C.section(page, "AI run")
	local batchLabel = C.label(batchSec, "Not running. The AI can start one (studioctl batch-hair).", { dim = true, small = true })
	local continueBtn = C.button(batchSec, "Continue", function()
		local ok, msg = screen.batchOp("continue", {})
		app:status(msg, if ok then "pass" else "warn")
	end, { primary = true, big = true, tooltip = "The fit (or thumbnail) looks right: make every color match it and carry on." })
	continueBtn.Visible = false
	-- what the thumbnail will be: the hair alone through its thumbnail camera, square like Roblox's
	local thumbBox = C.new("Frame", {
		Size = UDim2.fromOffset(200, 200),
		BorderSizePixel = 0,
		Visible = false,
		Parent = batchSec,
	}, { C.new("UICorner", { CornerRadius = UDim.new(0, 6) }) })
	Theme.bind(thumbBox, { BackgroundColor3 = "InputFieldBackground" })
	-- move the thumbnail camera by hand (writes the same value Roblox's thumbnail tool does)
	local thumbCam = C.grid(batchSec, 4, 26)
	thumbCam.Visible = false
	local thumbItem: Accessory? = nil
	local function showThumbBox(acc: Accessory?, preset)
		C.clear(thumbBox)
		thumbBox.Visible = acc ~= nil
		thumbCam.Visible = acc ~= nil
		thumbItem = acc
		if acc then
			ContactSheet.viewport(thumbBox, acc, s.attachment, preset)
		end
	end
	for _, b in {
		{ "Closer", { zoom = 0.9 } },
		{ "Farther", { zoom = 1.1 } },
		{ "Higher", { pitch = 5 } },
		{ "Lower", { pitch = -5 } },
		{ "Orbit ⟲", { orbit = 10 } },
		{ "Orbit ⟳", { orbit = -10 } },
		{ "Reset", { reset = true } },
	} do
		C.button(thumbCam, b[1], function()
			local acc = thumbItem
			if not acc or not acc.Parent then
				return
			end
			local preset = HairTypes.camera(state.hairType, s.thumbnail)
			local ok, msg
			Util.record("Thumbnail camera", function()
				ok, msg = Thumbnail.adjust(acc, s.attachment, b[2], preset)
			end)
			app:status(msg, if ok then "pass" else "warn")
			if ok and screen.thumbChanged then
				screen.thumbChanged(acc)
			end
		end, { tooltip = "Moves this color's thumbnail camera. Continue gives every color the same one." })
	end
	local batch = {
		stage = "idle",
		message = "",
		pauseFit = true,
		pauseThumb = false,
		made = 0,
		picker = nil :: any,
		pickerSeq = 0, -- each picker gets a number so Studio Control never reads an old one's result
		autoThumbs = setmetatable({}, { __mode = "k" }), -- [accessory] = { cfg, value } we wrote
		onDummy = false, -- this run put the master on the dummy (so a moved dummy hair is Noah's)
	}
	local function setStage(stage: string, message: string)
		batch.stage = stage
		batch.message = message
		batchLabel.Text = message
		Theme.bind(batchLabel, { TextColor3 = if stage == "error" then "Fail" elseif stage:sub(1, 8) == "awaiting" then "Warn" else "DimmedText" })
		continueBtn.Visible = stage == "awaiting_fit" or stage == "awaiting_thumb"
		if stage ~= "awaiting_thumb" then
			showThumbBox(nil)
		end
	end

	-- what the last auto-fit did, for studioctl: it never resizes (Noah's rule), so a size change
	-- shows up here if anything ever does
	local function fitSummary(last)
		if type(last) ~= "table" or not last.sizeBefore then
			return nil
		end
		local function r(v)
			return { math.floor(v.x * 1000 + 0.5) / 1000, math.floor(v.y * 1000 + 0.5) / 1000, math.floor(v.z * 1000 + 0.5) / 1000 }
		end
		return {
			hair_type = last.hairType,
			resized = last.resized == true,
			size_before = r(last.sizeBefore),
			size_after = r(last.sizeAfter or last.sizeBefore),
			inside_bounds = last.inside ~= false,
			learned_from = last.learned,
		}
	end

	-- studioctl fit-view: show the master hair on the dummy and point the 3D view at its head
	function screen.fitView(angle: string?): (boolean, string)
		if batch.stage == "making" or batch.stage == "fitting" then
			return false, "The hands-free run is " .. batch.stage .. ": try again when it's done or paused."
		end
		local master = app:master()
		if not master then
			return false, "There's no hair made yet (make everything first)."
		end
		local rig, err = Preview.ensureRig(s.bodyScale)
		if not rig then
			return false, err or "Couldn't make the dummy."
		end
		if not Preview.getPreviewItem() then
			Preview.show(master, app:fitSettings())
		end
		Thumbnail.forgetView()
		return Preview.viewHead(angle)
	end

	function screen.batchInfo()
		local tex = {}
		for _, t in state.textures do
			table.insert(tex, { color = t.color, file = t.file.Name })
		end
		return {
			stage = batch.stage,
			message = batch.message,
			style = state.style,
			hair_type = state.hairType,
			mesh = if state.mesh then state.mesh.name else nil,
			textures = tex,
			made = batch.made,
			pause_fit = batch.pauseFit,
			pause_thumb = batch.pauseThumb,
			picker = batch.picker,
			thumb_view = if batch.stage == "awaiting_thumb" then Thumbnail.viewportState() else nil,
			fit = fitSummary(app.lastAutoFit),
		}
	end

	local function thumbPreset()
		return HairTypes.camera(state.hairType, s.thumbnail)
	end

	-- a thumbnail camera changed (buttons here, or the AI's studioctl thumb): show it again
	function screen.thumbChanged(acc: Accessory)
		Thumbnail.previewInViewport(acc, thumbPreset())
		if batch.stage == "awaiting_thumb" then
			showThumbBox(acc, thumbPreset())
		end
	end

	local function colorItems()
		local out = {}
		for _, e in EasyMode.items(s.style) do
			if Store.getMeta(e.wrapper, "Uploaded") ~= true then
				table.insert(out, e.accessory)
			end
		end
		return out
	end

	-- the hair on the dummy was moved/resized with Studio's own tools (not where the master says)?
	local function dummyMoved(master: Accessory): boolean
		local clone = Preview.getPreviewItem()
		local rig = Preview.getRig()
		if not clone or not rig then
			return false
		end
		local fs = app:fitSettings()
		local bodyAtt = Preview.findBodyAttachment(rig, fs.attachment)
		local ch, mh = Util.findHandle(clone), Util.findHandle(master)
		local att = Fitter.getHandleAttachment(master, fs.attachment)
		if not bodyAtt or not ch or not mh or not att then
			return false
		end
		local expected = bodyAtt.WorldCFrame * att.CFrame:Inverse()
		local moved = (ch.Position - expected.Position).Magnitude > 1e-3
		local turned = ch.CFrame.LookVector:Dot(expected.LookVector) < 0.99999 or ch.CFrame.UpVector:Dot(expected.UpVector) < 0.99999
		local resized = math.abs(ch.Size.X - mh.Size.X) > 1e-4
		return moved or turned or resized
	end

	local function camValue(cfg: Instance?): any
		local v = cfg and cfg:FindFirstChildWhichIsA("CFrameValue")
		return if v then (v :: CFrameValue).Value else nil
	end

	-- still the thumbnail we made (not replaced or edited by Noah or Roblox's tool)?
	local function isAutoThumb(acc: Accessory): boolean
		local rec = batch.autoThumbs[acc]
		local cfg = acc:FindFirstChild(Thumbnail.CONFIG_NAME)
		return rec ~= nil and cfg ~= nil and rec.cfg == cfg and rec.value == camValue(cfg)
	end

	local function rememberThumbs()
		for _, acc in colorItems() do
			local cfg = acc:FindFirstChild(Thumbnail.CONFIG_NAME)
			if cfg then
				batch.autoThumbs[acc] = { cfg = cfg, value = camValue(cfg) }
			end
		end
	end

	-- onlyOurs: leave a thumbnail Noah made or changed alone
	local function applyThumbs(onlyOurs: boolean?): number
		local preset = thumbPreset()
		local n = 0
		for _, acc in colorItems() do
			if onlyOurs and not isAutoThumb(acc) then
				continue
			end
			if Thumbnail.apply(acc, s.attachment, preset) then
				local cfg = acc:FindFirstChild(Thumbnail.CONFIG_NAME)
				batch.autoThumbs[acc] = { cfg = cfg, value = camValue(cfg) }
				n += 1
			end
		end
		return n
	end
	screen.refreshThumbs = function()
		return applyThumbs(true)
	end

	local function finish(extra: string?)
		Thumbnail.restoreViewport()
		results = EasyMode.check(s, app:limits())
		screen.renderResults()
		local ready = 0
		for _, r in results do
			if not Plain.hasFail(r.problems) then
				ready += 1
			end
		end
		setStage("done", `Done: {ready} of {#results} colors ready to upload.` .. (if extra then " " .. extra else ""))
	end

	local function afterThumb()
		local items = colorItems()
		-- a thumbnail Noah made with Roblox's UGC Custom Thumbnail Tool (not ours) wins: copy it to all
		local ref = nil
		local sel = Selection:Get()[1]
		local candidates = {}
		if sel and sel:IsA("Accessory") then
			table.insert(candidates, sel)
		end
		for _, acc in items do
			table.insert(candidates, acc)
		end
		for _, acc in candidates do
			local cfg = acc:FindFirstChild(Thumbnail.CONFIG_NAME)
			if cfg and not isAutoThumb(acc) and table.find(items, acc) then
				ref = acc
				break
			end
		end
		local extra = nil
		if ref then
			local n, errs = 0, {}
			Util.record("Copy thumbnail to all colors", function()
				n, errs = Thumbnail.copyFrom(ref, items)
			end)
			extra = `Used your thumbnail from {ref.Name} for {n} other color(s).` .. (if #errs > 0 then " " .. table.concat(errs, "; ") else "")
		end
		finish(extra)
	end

	local function afterFit()
		setStage("fitting", "Making every color match the fit…")
		local master = app:master()
		if not master then
			setStage("error", "The master hair is gone. Click Make everything again.")
			return
		end
		local note = nil
		Util.record("Use this fit for every color", function()
			if batch.onDummy and dummyMoved(master) then
				local ok, err = Preview.applyPlacement(master, app:fitSettings())
				note = if ok then "Used the hair's position on the dummy." else err
			end
			local fit = Fitter.readFit(master, s.attachment)
			for _, acc in colorItems() do
				Fitter.applyFit(acc, s.attachment, fit)
			end
			applyThumbs()
		end)
		results = EasyMode.check(s, app:limits())
		screen.renderResults()
		if batch.pauseThumb then
			local items = colorItems()
			if items[1] then -- the 3D view is on the thumbnail camera before the pause is reported
				Selection:Set({ items[1] })
				Thumbnail.previewInViewport(items[1], thumbPreset())
			end
			setStage(
				"awaiting_thumb",
				"Check the thumbnail of "
					.. (if items[1] then items[1].Name else "the first color")
					.. " (the square picture here and the 3D view show it). Tweak it with the buttons below (or studioctl thumb), then click Continue: every color gets the same thumbnail."
			)
			if items[1] then
				showThumbBox(items[1], thumbPreset())
			end
			return
		end
		finish(note)
	end

	local function runBatch()
		setStage("making", "Making the hair and every color…")
		local ok = screen.makeEverything()
		if not ok then
			setStage("error", "Make everything stopped: " .. (notesLabel.Text ~= "" and notesLabel.Text or "see the status line."))
			return
		end
		batch.made = #results
		rememberThumbs() -- Make everything's thumbnails are ours
		batch.onDummy = false
		if batch.pauseFit then
			local master = app:master()
			local rig = Preview.ensureRig(s.bodyScale)
			if master and rig then
				Preview.show(master, app:fitSettings())
				batch.onDummy = true
				local item = Preview.getPreviewItem()
				Selection:Set({ item or rig })
				Thumbnail.forgetView()
				pcall(Preview.viewHead, "three_quarter") -- the 3D view shows the fit: no F needed
			end
			setStage(
				"awaiting_fit",
				`Made {#results} color(s). Check the fit on the dummy (the 3D view shows its head). Adjust it with the buttons below or move/rotate the hair on the dummy with Studio's tools, then click Continue.`
			)
			return
		end
		afterFit()
	end

	function screen.batchOp(op: string, args): (boolean, string, any)
		args = if type(args) == "table" then args else {}
		if op == "batch_status" then
			return true, batch.stage .. ": " .. batch.message, nil
		elseif op == "pick_mesh" or op == "pick_textures" then
			if batch.picker and batch.picker.state == "open" then
				return false, "A file picker is already open in Studio.", nil
			end
			batch.pickerSeq += 1
			batch.picker = {
				kind = if op == "pick_mesh" then "mesh" else "textures",
				state = "open",
				files = {},
				seq = batch.pickerSeq,
			}
			local picker = batch.picker
			task.spawn(function()
				local files, err
				if op == "pick_mesh" then
					local f
					f, err = FileImport.pickMesh()
					files = if f then { f } else nil
				else
					files, err = FileImport.pickImages()
				end
				if err then
					picker.state, picker.error = "error", err
					return
				end
				if not files or #files == 0 then
					picker.state = "cancelled"
					return
				end
				if op == "pick_mesh" then
					screen.setMesh({ kind = "file", file = files[1], name = files[1].Name })
				else
					if args.replace ~= false then
						table.clear(state.textures)
					end
					for _, f in files do
						table.insert(state.textures, { file = f, color = Plain.colorFromFile(f.Name, state.style), edited = false } :: any)
					end
					screen.refreshTextures()
				end
				for _, f in files do
					local okSize, size = pcall(function()
						return (f :: any).Size
					end)
					table.insert(picker.files, { name = f.Name, size = if okSize then size else nil })
				end
				picker.state = "done"
			end)
			return true, "The file picker is opening in Studio.", { pickerSeq = picker.seq }
		elseif op == "batch_start" then
			if batch.stage == "making" or batch.stage == "fitting" then
				return false, "A run is already going (" .. batch.stage .. "). Follow it with studioctl batch-status --follow.", nil
			end
			if string.sub(batch.stage, 1, 8) == "awaiting" and args.restart ~= true then
				return false,
					"A run is waiting for Noah ("
						.. batch.stage
						.. "). Use studioctl continue when he says it's right, follow it with studioctl batch-status --follow, or start over with batch-hair --restart.",
					nil
			end
			if type(args.style) == "string" and args.style ~= "" then
				state.style = args.style
				styleTyped = true
				styleBox.Text = args.style
				for _, tex in state.textures do
					if not (tex :: any).edited then
						tex.color = Plain.colorFromFile(tex.file.Name, args.style)
					end
				end
				screen.refreshTextures()
			end
			if type(args.hair_type) == "string" and args.hair_type ~= "" then
				local found = nil
				for _, p in HairTypes.Presets do
					if p.key ~= "None" and (string.lower(p.key) == string.lower(args.hair_type) or string.lower(p.label) == string.lower(args.hair_type)) then
						found = p.key
					end
				end
				if not found then
					local names = {}
					for _, p in HairTypes.Presets do
						if p.key ~= "None" then
							table.insert(names, p.key)
						end
					end
					return false, "Unknown hair type " .. args.hair_type .. " (use one of: " .. table.concat(names, ", ") .. ").", nil
				end
				state.hairType = found
			end
			local meshNote = nil
			if not state.mesh then
				-- no OBJ picked: this style's existing master hair, else the hair selected in the Explorer
				local master = Store.getMaster(state.style)
				local handle = master and Util.findHandle(master)
				if handle and handle:IsA("MeshPart") then
					screen.setMesh({ kind = "part", part = handle, name = state.style })
					meshNote = "Using the existing " .. state.style .. " master hair as the mesh."
				else
					local src = selectedMesh()
					if src then
						screen.setMesh(src)
						meshNote = "Using the selected hair (" .. src.name .. ") as the mesh."
					end
				end
			end
			if not state.mesh then
				return false,
					"No hair mesh yet. Either pick an OBJ (studioctl pick --mesh), or ask Noah to select the imported hair in Studio's Explorer and run again (or click Use selected hair).",
					nil
			end
			if #state.textures == 0 then
				return false,
					"No textures yet (Studio only keeps picked files until the plugin reloads): load them with batch-hair --textures FOLDER or studioctl pick --textures FOLDER.",
					nil
			end
			batch.pauseFit = args.pause_fit ~= false
			batch.pauseThumb = args.pause_thumb == true
			batch.made = 0
			setStage("making", "Starting…")
			task.spawn(runBatch)
			return true, if meshNote then "started. " .. meshNote else "started", nil
		elseif op == "continue" then
			if batch.stage == "awaiting_fit" then
				task.spawn(afterFit)
				return true, "Continuing: every color gets this fit.", nil
			elseif batch.stage == "awaiting_thumb" then
				task.spawn(afterThumb)
				return true, "Continuing: every color gets this thumbnail.", nil
			end
			return false, "Nothing is waiting (stage: " .. batch.stage .. ").", nil
		end
		return false, "Unknown command " .. op, nil
	end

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
