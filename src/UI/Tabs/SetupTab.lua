--[[
	Setup & Fit tab: pick style/type/attachment, turn the selection into the style's master
	accessory, preview it on a dummy, and fit it inside the bounds.
]]

local Selection = game:GetService("Selection")

local Root = script.Parent.Parent.Parent
local Constants = require(Root.Core.Constants)
local Template = require(Root.Core.Template)
local Util = require(Root.Studio.Util)
local Store = require(Root.Studio.Store)
local Fitter = require(Root.Studio.Fitter)
local Preview = require(Root.Studio.Preview)
local AccessoryBuilder = require(Root.Studio.AccessoryBuilder)
local AutoFit = require(Root.Studio.AutoFit)
local AvatarCheck = require(Root.Studio.AvatarCheck)
local HairTypes = require(Root.Core.HairTypes)
local Theme = require(script.Parent.Parent.Theme)
local C = require(script.Parent.Parent.Components)

local SetupTab = {}

function SetupTab.build(app, page)
	local s = app.settings
	local tab = {}

	-- Style & type --------------------------------------------------------------------------
	local styleSec = C.section(page, "1. Style & attachment", "One style = one mesh. Recolors are made from its master.")
	C.field(styleSec, "Style name", function(h)
		return C.textbox(h, {
			text = s.style,
			placeholder = "e.g. Wavy Bob",
			onChanged = function(t)
				s.style = t
				app:changed()
			end,
			onCommit = function()
				tab.refresh()
			end,
		})
	end)

	local typeOptions = {}
	for _, info in Constants.AccessoryTypes do
		table.insert(typeOptions, { value = info.key, label = info.label })
	end
	local function attachmentOptions()
		local info = Constants.getAccessoryType(s.typeKey)
		local out = {}
		for _, a in (info and info.attachments or {}) do
			table.insert(out, { value = a, label = a })
		end
		return out
	end

	local attDropdown
	C.field(styleSec, "Type", function(h)
		return C.dropdown(h, typeOptions, s.typeKey, function(v)
			s.typeKey = v
			local opts = attachmentOptions()
			s.attachment = opts[1].value
			attDropdown:setOptions(opts, s.attachment)
			if v ~= "Hair" and s.nameTemplate == "{Style} Hair ({Color})" then
				s.nameTemplate = "{Style} ({Color})"
			end
			app:changed()
			tab.refresh()
		end)
	end)
	C.field(styleSec, "Attachment", function(h)
		attDropdown = C.dropdown(h, attachmentOptions(), s.attachment, function(v)
			s.attachment = v
			app:changed()
			tab.refresh()
		end)
		return attDropdown
	end)
	local scaleOptions = {}
	for _, key in Constants.BodyScales do
		table.insert(scaleOptions, { value = key, label = Constants.BodyScaleLabels[key] })
	end
	C.field(styleSec, "Body scale", function(h)
		return C.dropdown(h, scaleOptions, s.bodyScale, function(v)
			s.bodyScale = v
			local m = app:master()
			local handle = m and Util.findHandle(m)
			if handle then
				Util.record("Set body scale", function()
					AccessoryBuilder.setScaleType(handle, v)
				end)
			end
			app:changed()
			tab.refresh()
		end)
	end)
	C.field(styleSec, "Handle", function(h)
		return C.segmented(h, {
			{ value = "MeshPart", label = "MeshPart (AFT)" },
			{ value = "SpecialMesh", label = "Part + SpecialMesh" },
		}, s.handleMode, function(v)
			s.handleMode = v
			app:changed()
		end)
	end, 26)
	C.label(styleSec, "MeshPart matches the Accessory Fitting Tool. Part + SpecialMesh is the legacy format; recolors are converted when generated.", { dim = true, small = true })

	-- Master -------------------------------------------------------------------------------
	local masterSec = C.section(page, "2. Make the master accessory")
	local selLabel = C.label(masterSec, "", { small = true })
	local masterLabel = C.label(masterSec, "", { small = true })
	C.button(masterSec, "Make master from selection", function()
		if Template.trim(s.style) == "" then
			app:status("Enter a style name first.", "warn")
			return
		end
		local sel = Selection:Get()[1]
		if not sel then
			app:status("Select an imported MeshPart, its Model, or an Accessory.", "warn")
			return
		end
		local settings = {
			name = s.style,
			typeKey = s.typeKey,
			attachment = s.attachment,
			bodyScale = s.bodyScale,
		}
		local acc, info = Util.record("Make UGC master", function()
			local existingAcc = Store.accessoryFrom(sel)
			local result, detail
			if existingAcc then
				result, detail = AccessoryBuilder.adopt(existingAcc, settings)
			else
				local mp, err = AccessoryBuilder.resolveMeshPart(sel)
				if not mp then
					error(err, 0)
				end
				local rigAtt = Preview.bodyAttachmentNear(mp, s.attachment)
				result, detail = AccessoryBuilder.fromMeshPart(mp, settings, rigAtt)
			end
			if not result then
				error(detail, 0)
			end
			local wrapper = Store.getMasterWrapper(s.style, true) :: Folder
			for _, old in wrapper:GetChildren() do
				old:Destroy()
			end
			result.Parent = wrapper
			return result, detail
		end)
		if not acc then
			app:status(tostring(info), "fail")
			return
		end
		Selection:Set({ acc })
		local msg = "Master created" .. (if info.placedFromRig then " (kept your placement on the rig)" else " (centered in bounds)")
		if #info.removed > 0 then
			msg ..= ". Removed: " .. table.concat(info.removed, ", ")
		end
		app:status(msg, "pass")
		tab.refresh()
	end, { primary = true })
	C.label(
		masterSec,
		"Tip: to keep an exact placement, put the mesh on the preview dummy's head first (Show preview), then make the master.",
		{ dim = true, small = true }
	)

	-- Preview & fit ------------------------------------------------------------------------
	local fitSec = C.section(page, "3. Preview & fit")
	local boundsLabel = C.label(fitSec, "", { small = true })
	local previewRow = C.grid(fitSec, 3)
	C.button(previewRow, "Show preview", function()
		local rig, err = Preview.ensureRig(s.bodyScale)
		if not rig then
			app:status(err or "No rig", "fail")
			return
		end
		tab.refresh()
	end)
	C.button(previewRow, "Use selected rig", function()
		local sel = Selection:Get()[1]
		local rig, err = Preview.useRig(sel or game)
		if not rig then
			app:status(err or "", "warn")
			return
		end
		app:status("Using " .. rig:GetFullName() .. " as preview rig", "pass")
		tab.refresh()
	end)
	C.button(previewRow, "Remove preview", function()
		local rig = Preview.getRig()
		if rig then
			Util.record("Remove preview", function()
				rig:Destroy()
			end)
		end
		tab.refresh()
	end)

	-- Auto-fit by hair type -----------------------------------------------------------------
	local hairOptions = {}
	for _, p in HairTypes.Presets do
		table.insert(hairOptions, { value = p.key, label = p.label })
	end
	C.field(fitSec, "Hair type", function(h)
		return C.dropdown(h, hairOptions, s.hairType, function(v)
			s.hairType = v
			app:changed()
		end)
	end)
	local autoRow = C.grid(fitSec, 2)
	C.button(autoRow, "Auto-fit (type + bounds)", function()
		local m = app:master()
		if not m then
			app:status("Make a master first.", "warn")
			return
		end
		local tweak = app.presets:getTweak(s.hairType)
		local last, err = Util.record("Auto-fit", function()
			return AutoFit.apply(m, app:fitSettings(), s.hairType, tweak)
		end)
		if not last then
			app:status(tostring(err), "fail")
			return
		end
		app.lastAutoFit = last
		app:status(
			"Auto-fitted as "
				.. s.hairType
				.. (if last.learned then " (from " .. last.learned .. " marketplace hairs)" else "")
				.. (if tweak then " + your remembered tweak" else "")
				.. ", snapped inside bounds",
			"pass"
		)
		tab.refresh()
	end, { primary = true })
	C.button(autoRow, "Remember my tweak", function()
		local m = app:master()
		local last = app.lastAutoFit
		if not m or not last then
			app:status("Run Auto-fit first, adjust with the buttons below, then click this.", "warn")
			return
		end
		local tweak = AutoFit.tweakFromCurrent(m, app:fitSettings(), last)
		if tweak then
			app.presets:setTweak(last.hairType, tweak)
			app:status(string.format("Remembered for %s: scale x%.3f, offset %.2f/%.2f/%.2f", last.hairType, tweak.scale, tweak.offset.x, tweak.offset.y, tweak.offset.z), "pass")
		end
	end)
	C.label(fitSec, "Auto-fit places the hair on the head for its type (it never resizes it), then nudges it inside the bounds. Fine-tune below and click Remember - next time that type starts from your tweak (its position).", { dim = true, small = true })

	local step = 0.05
	C.field(fitSec, "Step (studs)", function(h)
		return C.textbox(h, {
			text = "0.05",
			width = 80,
			onCommit = function(t)
				local n = tonumber(t)
				if n and n > 0 then
					step = n
				end
			end,
		})
	end)

	local function withMaster(name: string, fn: (Accessory) -> ())
		local m = app:master()
		if not m then
			app:status("No master for '" .. s.style .. "' yet - make one in step 2.", "warn")
			return
		end
		Util.record(name, function()
			fn(m)
		end)
		tab.refresh()
	end

	local nudge = C.grid(fitSec, 6, 26)
	local moves = {
		{ "← Left", Vector3.new(1, 0, 0) }, -- character's left (+X in attachment space)
		{ "Right →", Vector3.new(-1, 0, 0) },
		{ "↓ Down", Vector3.new(0, -1, 0) },
		{ "Up ↑", Vector3.new(0, 1, 0) },
		{ "Fwd", Vector3.new(0, 0, -1) },
		{ "Back", Vector3.new(0, 0, 1) },
	}
	for _, m in moves do
		C.button(nudge, m[1], function()
			withMaster("Nudge accessory", function(acc)
				Fitter.nudge(acc, s.attachment, m[2] * step)
			end)
		end)
	end
	local rot = C.grid(fitSec, 6, 26)
	for _, r in { { "Pitch -", "X", -1 }, { "Pitch +", "X", 1 }, { "Yaw -", "Y", -1 }, { "Yaw +", "Y", 1 }, { "Roll -", "Z", -1 }, { "Roll +", "Z", 1 } } do
		C.button(rot, r[1], function()
			withMaster("Rotate accessory", function(acc)
				local a = math.rad(5 * r[3])
				local cf = if r[2] == "X" then CFrame.Angles(a, 0, 0) elseif r[2] == "Y" then CFrame.Angles(0, a, 0) else CFrame.Angles(0, 0, a)
				Fitter.rotate(acc, s.attachment, cf)
			end)
		end)
	end
	local scaleRow = C.grid(fitSec, 4, 26)
	for _, f in { { "-5%", 0.95 }, { "-1%", 0.99 }, { "+1%", 1.01 }, { "+5%", 1.05 } } do
		C.button(scaleRow, "Scale " .. f[1], function()
			withMaster("Scale accessory", function(acc)
				Fitter.scale(acc, f[2])
			end)
		end)
	end

	local fitRow = C.grid(fitSec, 2)
	C.button(fitRow, "Fit inside bounds", function()
		withMaster("Fit inside bounds", function(acc)
			local r = Fitter.fitInside(acc, app:fitSettings())
			if r then
				app:status(string.format("Fitted (scale x%.3f)", r.scale), "pass")
			end
		end)
	end, { primary = true })
	C.button(fitRow, "Center in bounds", function()
		withMaster("Center in bounds", function(acc)
			Fitter.fitInside(acc, app:fitSettings(), { center = true })
		end)
	end)
	local fitRow2 = C.grid(fitSec, 2)
	C.button(fitRow2, "Apply preview placement", function()
		withMaster("Apply preview placement", function(acc)
			local ok, err = Preview.applyPlacement(acc, app:fitSettings())
			app:status(if ok then "Read placement from the preview dummy" else err, if ok then "pass" else "warn")
		end)
	end, { tooltip = "Move/scale the preview copy with Studio tools, then click this" })
	C.button(fitRow2, "Save fit to settings", function()
		local m = app:master()
		local fit = m and Fitter.readFit(m, s.attachment)
		if fit then
			s.fit = fit
			app:changed()
			app:status("Fit saved - it's stored with presets (Presets tab).", "pass")
		end
	end)
	C.button(fitSec, "Load fit from settings onto master", function()
		withMaster("Apply saved fit", function(acc)
			if Fitter.applyFit(acc, s.attachment, s.fit) then
				app:status("Applied saved fit", "pass")
			end
		end)
	end)
	C.label(
		fitSec,
		"Moves are in the body attachment's space (Left/Right as the character sees it). Fit changes affect the master; click Generate on the Recolors tab to update recolors.",
		{ dim = true, small = true }
	)

	-- Multi-avatar check --------------------------------------------------------------------
	local avSec = C.section(page, "4. Multi-avatar check", "Classic, R15 default, slender, wide and a dynamic head side by side, with a head/face clipping check from the real mesh.")
	C.field(avSec, "Dynamic head ID", function(h)
		return C.textbox(h, {
			text = if s.dynamicHeadId > 0 then tostring(s.dynamicHeadId) else "",
			placeholder = "head asset ID (optional)",
			onCommit = function(t)
				s.dynamicHeadId = tonumber(string.match(t, "%d+") or "") or 0
				app:changed()
			end,
		})
	end)
	local avResults = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = avSec,
	}, { C.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 2) }) })
	local avRow = C.grid(avSec, 2)
	C.button(avRow, "Run multi-avatar check", function()
		local m = app:master()
		if not m then
			app:status("Make a master first.", "warn")
			return
		end
		local extra = {}
		for _, sel in Selection:Get() do
			if sel:IsA("Model") and sel:FindFirstChildWhichIsA("Humanoid") then
				table.insert(extra, sel)
			end
		end
		app:status("Building rigs…")
		local results = Util.record("Multi-avatar check", function()
			return AvatarCheck.run(m, app:fitSettings(), s.dynamicHeadId, extra)
		end) or {}
		C.clear(avResults)
		local bad = 0
		for _, r in results do
			if not r.ok then
				bad += 1
			end
			C.label(avResults, (if r.ok then "✓ " else "✗ ") .. r.name .. ": " .. r.message, { small = true, color = if r.ok then "Pass" else "Fail" })
		end
		app:status(if bad == 0 then "No clipping found - still eyeball the lineup" else bad .. " body type(s) need attention", if bad == 0 then "pass" else "warn")
	end, { primary = true })
	C.button(avRow, "Remove check rigs", function()
		Util.record("Remove check rigs", AvatarCheck.clear)
		C.clear(avResults)
	end)
	C.label(avSec, "Select your own rigs first to include them too (they're copied, not changed).", { dim = true, small = true })

	-- Reset --------------------------------------------------------------------------------
	local resetSec = C.section(page, "Reset", "Deletes only what the plugin generated for this style (master + recolors). Your imported meshes and textures are never touched. Ctrl+Z restores.")
	local armed = false
	local resetBtn
	resetBtn = C.button(resetSec, "Reset this style", function()
		if not armed then
			armed = true
			resetBtn.Text = "Click again to delete '" .. s.style .. "' items"
			task.delay(4, function()
				armed = false
				resetBtn.Text = "Reset this style"
			end)
			return
		end
		armed = false
		resetBtn.Text = "Reset this style"
		local removed = Util.record("Reset style", function()
			local rig = Preview.getRig()
			if rig then
				Preview.clear(rig)
			end
			return Store.removeStyle(s.style)
		end)
		app:status(if removed then "Removed generated items for " .. s.style .. " (Ctrl+Z to undo)" else "Nothing to reset", "warn")
		tab.refresh()
	end, { danger = true })

	-- Refresh --------------------------------------------------------------------------------
	function tab.refresh()
		local sel = Selection:Get()[1]
		if sel then
			selLabel.Text = "Selected: " .. sel:GetFullName() .. " (" .. sel.ClassName .. ")"
		else
			selLabel.Text = "Selected: nothing"
		end
		local m = app:master()
		if m then
			masterLabel.Text = "Master: " .. m:GetFullName()
			Theme.bind(masterLabel, { TextColor3 = "Pass" })
		else
			masterLabel.Text = "Master: none for '" .. (if s.style == "" then "?" else s.style) .. "'"
			Theme.bind(masterLabel, { TextColor3 = "DimmedText" })
		end

		if not m then
			boundsLabel.Text = "Bounds: make a master first"
			Theme.bind(boundsLabel, { TextColor3 = "DimmedText" })
			return
		end
		local fs = app:fitSettings()
		local box = Fitter.boundsBox(fs)
		local inside, detail = nil, "unknown"
		if Preview.getRig() then
			inside, detail = Preview.show(m, fs)
		else
			inside, detail = Fitter.check(m, fs)
		end
		local sizeText = ""
		if box then
			local item = Fitter.itemBox(m, s.attachment)
			if item then
				sizeText = string.format(
					"  item %.2f x %.2f x %.2f / box %.2f x %.2f x %.2f",
					item.max.x - item.min.x,
					item.max.y - item.min.y,
					item.max.z - item.min.z,
					box.max.x - box.min.x,
					box.max.y - box.min.y,
					box.max.z - box.min.z
				)
			end
		end
		if inside == true then
			boundsLabel.Text = "✓ Inside " .. Constants.BodyScaleLabels[s.bodyScale] .. " " .. s.typeKey .. " bounds." .. sizeText
			Theme.bind(boundsLabel, { TextColor3 = "Pass" })
		elseif inside == false then
			boundsLabel.Text = "✗ Outside bounds: " .. tostring(detail) .. "." .. sizeText
			Theme.bind(boundsLabel, { TextColor3 = "Fail" })
		else
			boundsLabel.Text = "Bounds: " .. tostring(detail)
			Theme.bind(boundsLabel, { TextColor3 = "Warn" })
		end
	end

	local selConn = Selection.SelectionChanged:Connect(function()
		if page.Visible and selLabel.Parent then
			local sel = Selection:Get()[1]
			selLabel.Text = if sel then "Selected: " .. sel:GetFullName() .. " (" .. sel.ClassName .. ")" else "Selected: nothing"
		end
	end)

	page.Destroying:Connect(function()
		selConn:Disconnect()
	end)

	tab.refresh()
	return tab
end

return SetupTab
