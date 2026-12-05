--[[
	Bulk Import tab: select many imported meshes/textures (or paste "file = id" lines), see the
	pairing plan, then build every accessory and recolor in one click.
]]

local Selection = game:GetService("Selection")

local Root = script.Parent.Parent.Parent
local Util = require(Root.Studio.Util)
local Store = require(Root.Studio.Store)
local BulkImport = require(Root.Studio.BulkImport)
local Theme = require(script.Parent.Parent.Theme)
local C = require(script.Parent.Parent.Components)

local BulkTab = {}

function BulkTab.build(app, page)
	local s = app.settings
	local tab = {}
	local pasted = ""
	local useSelection = true
	local generatePalette = false
	local plan = nil

	local srcSec = C.section(
		page,
		"1. Sources",
		"Select your imported meshes (or their Models / a Folder) and any Decals/ImageLabels/StringValues holding texture IDs. Or paste file names with Image IDs below."
	)
	C.checkbox(srcSec, "Use objects selected in Explorer", useSelection, function(v)
		useSelection = v
	end)
	C.textbox(srcSec, {
		multiline = true,
		mono = true,
		height = 110,
		placeholder = "wolfcut_black.png = 1234567\nwolfcut_brown.png = 2345678\nbob_base.png = 3456789",
		onChanged = function(t)
			pasted = t
		end,
	})
	C.label(srcSec, "Names pair by filename: wolfcut_mesh + wolfcut_black.png, wolfcut_brown.png. A *_base texture can be auto-recolored with your palette. *_normal / *_roughness / *_metalness become PBR maps.", { dim = true, small = true })

	local planSec = C.section(page, "2. Plan")
	local planLabel = C.label(planSec, "Click Scan to see what will be built.", { small = true, dim = true })
	C.checkbox(planSec, "Styles with only a base texture: generate the palette (uploads images)", generatePalette, function(v)
		generatePalette = v
	end)
	C.label(planSec, "Uses the settings from the other tabs: type, attachment, body scale, hair type auto-fit, name/description templates, thumbnail preset, palette.", { dim = true, small = true })

	local function scan()
		local sel = if useSelection then Selection:Get() else {}
		local g = BulkImport.gather(sel, pasted)
		plan = BulkImport.plan(g)
		local text = `{#g.meshes} mesh(es), {#g.textures} texture(s) found\n` .. BulkImport.describe(plan)
		for _, n in g.notes do
			text ..= "\n! " .. n
		end
		planLabel.Text = text
		Theme.bind(planLabel, { TextColor3 = if #g.meshes > 0 then "MainText" else "Warn" })
		return #g.meshes > 0
	end

	local actSec = C.section(page, "3. Build")
	local row = C.grid(actSec, 2)
	C.button(row, "Scan", function()
		scan()
	end)
	C.button(row, "Build everything", function()
		if not scan() then
			app:status("No meshes found - select imported MeshParts or Models.", "warn")
			return
		end
		app:status("Building…")
		local report = Util.record("Bulk import", function()
			return BulkImport.run(plan, s, app:limits(), {
				generatePalette = generatePalette,
				tweakFor = function(hairType)
					return app.presets:getTweak(hairType)
				end,
				onProgress = function(msg)
					app:status(msg)
				end,
			})
		end)
		if not report then
			app:status("Bulk import failed - see Output.", "fail")
			return
		end
		app.lastBatch = report.batchId
		for _, w in report.warnings do
			warn("[Secret Co UGC] " .. w)
		end
		app:status(
			`Built {#report.styles} style(s), {report.items} item(s) (batch {report.batchId})` .. (if #report.warnings > 0 then ` - {#report.warnings} warning(s) in Output` else ""),
			if #report.warnings > 0 then "warn" else "pass"
		)
		local root = Store.getRoot(false)
		if root then
			Selection:Set({ root })
		end
		tab.refresh()
	end, { primary = true })

	local resetSec = C.section(page, "Reset a batch", "Removes only the styles a bulk run generated. Originals stay. Ctrl+Z restores.")
	local batchLabel = C.label(resetSec, "", { small = true, dim = true })
	local armed = false
	local resetBtn
	resetBtn = C.button(resetSec, "Reset last batch", function()
		local batches = Store.batches()
		local target = app.lastBatch or batches[#batches]
		if not target then
			app:status("No bulk batches in this place.", "warn")
			return
		end
		if not armed then
			armed = true
			resetBtn.Text = "Click again to remove batch " .. target
			task.delay(4, function()
				armed = false
				resetBtn.Text = "Reset last batch"
			end)
			return
		end
		armed = false
		resetBtn.Text = "Reset last batch"
		local removed = Util.record("Reset batch", function()
			return Store.removeBatch(target)
		end) or {}
		if app.lastBatch == target then
			app.lastBatch = nil
		end
		app:status(`Removed {#removed} style(s) from batch {target} (Ctrl+Z to undo)`, "warn")
		tab.refresh()
	end, { danger = true })

	function tab.refresh()
		local batches = Store.batches()
		batchLabel.Text = if #batches == 0 then "No batches yet." else "Batches in this place: " .. table.concat(batches, ", ")
	end
	tab.refresh()
	return tab
end

return BulkTab
