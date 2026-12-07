--[[
	Validate & Upload tab: pre-checks per item, the upload queue with "Select next", the
	Uploaded flag, and the Creator Hub export.
]]

local Selection = game:GetService("Selection")
local ServerStorage = game:GetService("ServerStorage")

local Root = script.Parent.Parent.Parent
local Constants = require(Root.Core.Constants)
local Validation = require(Root.Core.Validation)
local Checklist = require(Root.Core.Checklist)
local Tracking = require(Root.Core.Tracking)
local Util = require(Root.Studio.Util)
local Store = require(Root.Studio.Store)
local Fitter = require(Root.Studio.Fitter)
local Inspector = require(Root.Studio.Inspector)
local HelperExport = require(Root.Studio.HelperExport)
local SchemaClean = require(Root.Studio.SchemaClean)
local AccessoryBuilder = require(Root.Studio.AccessoryBuilder)
local Theme = require(script.Parent.Parent.Theme)
local C = require(script.Parent.Parent.Components)

local UploadTab = {}

-- Work out type/attachment/scale from the accessory itself, so items of other styles validate correctly.
function UploadTab.deriveSettings(acc: Accessory, fallback)
	local typeKey = fallback.typeKey
	local okType, accType = pcall(function()
		return acc.AccessoryType.Name
	end)
	if okType then
		for _, info in Constants.AccessoryTypes do
			if info.accessoryType == accType then
				typeKey = info.key
			end
		end
	end
	local info = Constants.getAccessoryType(typeKey)
	local attachment = info and info.attachments[1] or fallback.attachment
	local att = Fitter.getHandleAttachment(acc, nil)
	if att and info and table.find(info.attachments, att.Name) then
		attachment = att.Name
	end
	local bodyScale = "Classic"
	local handle = Util.findHandle(acc)
	local sv = handle and handle:FindFirstChild("AvatarPartScaleType")
	if sv and sv:IsA("StringValue") and table.find(Constants.BodyScales, sv.Value) then
		bodyScale = sv.Value
	end
	return { typeKey = typeKey, attachment = attachment, bodyScale = bodyScale }
end

local OFFICIAL_STEPS = table.concat({
	"Official check before paying the fee:",
	"1. Select the item (Select next ready).",
	"2. Run Studio's UGC validation from the Avatar tab, or right-click the Accessory > Save to Roblox.",
	"3. In the dialog choose Avatar Item and the asset type (e.g. Hair). Studio validates on selection;",
	"   hover any error to see details. Fix, re-run Validate here, then confirm the upload fee.",
	"4. Click 'Mark uploaded' and 'Select next ready'.",
}, "\n")

function UploadTab.build(app, page)
	local s = app.settings
	local tab = {}
	local showUploaded = true
	local rows = {}
	local selectedWrapper: Instance? = nil

	local queueSec = C.section(page, "Upload queue")
	local countsLabel = C.label(queueSec, "", { small = true })
	local actions = C.grid(queueSec, 3)
	local listFrame

	local function itemStatus(e)
		local v = app.validation[e.wrapper]
		return Checklist.computeStatus(Store.getMeta(e.wrapper, "Uploaded") == true, v and v.status)
	end

	local function currentItems()
		local items = Store.listItems()
		local out = {}
		for _, e in items do
			if e.accessory then
				e.status = itemStatus(e)
				table.insert(out, e)
			end
		end
		return out
	end

	-- Details -----------------------------------------------------------------------------------
	local detailSec = C.section(page, "Details")
	local detailTitle = C.label(detailSec, "Click an item to see its checks.", { dim = true, small = true })
	local detailList = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = detailSec,
	}, { C.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 2) }) })

	local function showDetails(e)
		C.clear(detailList)
		selectedWrapper = e.wrapper
		detailTitle.Text = (e.accessory and e.accessory.Name or e.wrapper.Name)
			.. "  •  " .. e.color .. "  •  " .. tostring(Store.getMeta(e.wrapper, "Price") or s.price) .. " Robux"
		Theme.bind(detailTitle, { TextColor3 = "MainText" })
		local v = app.validation[e.wrapper]
		if not v then
			C.label(detailList, "Not validated yet - click Validate all.", { dim = true, small = true })
		else
			local icons = { pass = "✓", warn = "!", fail = "✗" }
			for _, r in v.results do
				C.label(detailList, `{icons[r.status]}  {r.label}: {r.detail}`, { small = true, color = C.statusKey(r.status) })
			end
		end
		local desc = Store.getMeta(e.wrapper, "Description")
		if type(desc) == "string" and desc ~= "" then
			C.label(detailList, "Description:\n" .. desc, { small = true, dim = true })
		end
	end

	local function validateOne(e)
		local acc = e.accessory
		if not acc then
			return
		end
		local fs = UploadTab.deriveSettings(acc, app:fitSettings())
		local desc = Store.getMeta(e.wrapper, "Description")
		local facts = Inspector.facts(acc, fs, { description = if type(desc) == "string" then desc else nil })
		local results = Validation.run(facts, app:limits())
		local status = Validation.summarize(results)
		app.validation[e.wrapper] = { results = results, status = status }
	end

	-- Rows ---------------------------------------------------------------------------------------
	local function buildRow(e, index)
		local row = C.new("Frame", {
			Size = UDim2.new(1, 0, 0, 30),
			BorderSizePixel = 0,
			Parent = listFrame,
		}, {
			C.new("UICorner", { CornerRadius = UDim.new(0, 4) }),
			C.new("UIPadding", { PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4) }),
			C.new("UIListLayout", {
				SortOrder = Enum.SortOrder.LayoutOrder,
				FillDirection = Enum.FillDirection.Horizontal,
				Padding = UDim.new(0, 6),
				VerticalAlignment = Enum.VerticalAlignment.Center,
			}),
		})
		Theme.bind(row, { BackgroundColor3 = if e.wrapper == selectedWrapper then "Item:Selected" else "MainBackground" })
		C.pill(row, e.status, e.status, 74)
		local name = C.new("TextButton", {
			Text = `{index}. {e.accessory.Name}`,
			FontFace = Theme.Font,
			TextSize = Theme.SmallText + 1,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			BackgroundTransparency = 1,
			Size = UDim2.new(1, -(74 + 54 + 84 + 18 + 8), 0, 26),
			Parent = row,
		})
		Theme.bind(name, { TextColor3 = "MainText" })
		name.Activated:Connect(function()
			Selection:Set({ e.accessory })
			showDetails(e)
			tab.refreshList()
		end)
		C.textbox(row, {
			text = tostring(Store.getMeta(e.wrapper, "Price") or s.price),
			width = 54,
			onCommit = function(t)
				local n = Checklist.parsePrice(t)
				if n then
					Util.record("Set price", function()
						Store.setMeta(e.wrapper, "Price", n)
					end)
				else
					app:status("Price must be a whole number of Robux.", "warn")
				end
			end,
		}).Size = UDim2.fromOffset(54, 24)
		local uploaded = Store.getMeta(e.wrapper, "Uploaded") == true
		C.button(row, if uploaded then "Undo upload" else "Mark uploaded", function()
			Util.record("Mark uploaded", function()
				Store.setMeta(e.wrapper, "Uploaded", not uploaded)
				Store.setMeta(e.wrapper, "UploadedAt", if uploaded then nil else os.date("%Y-%m-%d"))
			end)
			tab.refreshList()
		end, { width = 84 }).TextSize = Theme.SmallText
		rows[e.wrapper] = row
	end

	function tab.refreshList()
		C.clear(listFrame)
		table.clear(rows)
		local items = currentItems()
		local c = Checklist.counts(items)
		countsLabel.Text = string.format(
			"%d items • %d ready • %d need fixes • %d not checked • %d uploaded",
			c.total,
			c.Ready,
			c["Needs fix"],
			c["Not checked"],
			c.Uploaded
		)
		local shown = 0
		for i, e in items do
			if showUploaded or e.status ~= "Uploaded" then
				buildRow(e, i)
				shown += 1
			end
		end
		if shown == 0 then
			C.label(listFrame, "No items yet. Generate recolors on the Recolors tab.", { dim = true, small = true })
		end
	end

	C.button(actions, "Validate all", function()
		local items = currentItems()
		app:status("Validating " .. #items .. " item(s)…")
		for i, e in items do
			validateOne(e)
			app:status(`Validating {i}/{#items}…`)
		end
		Inspector.clearCache()
		tab.refreshList()
		local c = Checklist.counts(currentItems())
		app:status(`Validated: {c.Ready} ready, {c["Needs fix"]} need fixes`, if c["Needs fix"] > 0 then "warn" else "pass")
	end, { primary = true })
	C.button(actions, "Select next ready", function()
		local items = currentItems()
		local current = 0
		local sel = Store.accessoryFrom(Selection:Get()[1])
		for i, e in items do
			if e.accessory == sel then
				current = i
			end
		end
		local nextIndex = Checklist.nextReady(items, current)
		if not nextIndex then
			local c = Checklist.counts(items)
			app:status(
				if c["Not checked"] > 0 then "Nothing Ready - click Validate all first." else "No Ready items left.",
				"warn"
			)
			return
		end
		local e = items[nextIndex]
		Selection:Set({ e.accessory })
		showDetails(e)
		tab.refreshList()
		app:status(`Selected {e.accessory.Name} - right-click > Save to Roblox > Avatar Item`, "pass")
	end)
	C.button(actions, "Refresh", function()
		tab.refreshList()
	end)
	-- Prep next: validate → select → title ready to copy ------------------------------------------
	local prepRow = C.row(queueSec, 30)
	local titleBox = C.textbox(prepRow, { placeholder = "Title of the prepped item appears here, selected - Ctrl+C" })
	titleBox.Size = UDim2.new(1, -130, 1, 0)
	local prepBtn = C.button(prepRow, "Prep next item", function()
		tab.prepNext()
	end, { primary = true, width = 124 })
	prepBtn.Position = UDim2.new(1, -124, 0, 0)
	C.label(
		queueSec,
		"Hotkey: File > Advanced > Customize Shortcuts, search \"Prep next UGC item\" and bind a key. It validates, selects the next Ready item and puts its title here, selected for copying.",
		{ dim = true, small = true }
	)

	function tab.prepNext(target: TextBox?): boolean
		local box = target or titleBox
		local items = currentItems()
		if #items == 0 then
			app:status("No items yet - generate recolors first.", "warn")
			return false
		end
		local current = 0
		local sel = Store.accessoryFrom(Selection:Get()[1])
		for i, e in items do
			if e.accessory == sel then
				current = i
			end
		end
		-- Walk forward (wrapping) from the selection, validating items as we go.
		for step = 1, #items do
			local i = (current + step - 1) % #items + 1
			local e = items[i]
			if Store.getMeta(e.wrapper, "Uploaded") == true then
				continue
			end
			-- Strip anything Roblox's upload check would reject before Noah opens Save to Roblox.
			local fs = UploadTab.deriveSettings(e.accessory, app:fitSettings())
			local cleaned = Util.record("Clean for upload", function()
				local h = Util.findHandle(e.accessory)
				if h then
					AccessoryBuilder.resetPhysics(h)
				end
				return SchemaClean.clean(e.accessory, fs.attachment)
			end)
			local cleanNote = cleaned and SchemaClean.summary(e.accessory.Name, cleaned)
			if cleanNote then
				print(cleanNote)
			end
			validateOne(e)
			e.status = itemStatus(e)
			if e.status == "Ready" then
				Inspector.clearCache()
				Selection:Set({ e.accessory })
				showDetails(e)
				tab.refreshList()
				box.Text = e.accessory.Name
				box:CaptureFocus()
				box.SelectionStart = 1
				box.CursorPosition = #box.Text + 1
				app:status(
					`Prepped {e.accessory.Name}{if cleanNote then " (cleaned for upload - see Output)" else ""} - Ctrl+C the title, then right-click > Save to Roblox`,
					"pass"
				)
				return true
			end
		end
		Inspector.clearCache()
		tab.refreshList()
		app:status("No item is Ready - check the Details of items marked Needs fix.", "warn")
		return false
	end

	C.checkbox(queueSec, "Show uploaded items", showUploaded, function(v)
		showUploaded = v
		tab.refreshList()
	end)
	C.button(queueSec, "Validate selection (any accessory)", function()
		local acc = Store.accessoryFrom(Selection:Get()[1])
		if not acc then
			app:status("Select an Accessory.", "warn")
			return
		end
		local fs = UploadTab.deriveSettings(acc, app:fitSettings())
		local results = Validation.run(Inspector.facts(acc, fs, nil), app:limits())
		print(Validation.toText(acc:GetFullName(), results))
		local status, fails, warns = Validation.summarize(results)
		app:status(`{acc.Name}: {fails} fail, {warns} warn (full list in Output)`, status)
	end)

	listFrame = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = queueSec,
	}, { C.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 3) }) })

	-- Move details under the queue
	detailSec.LayoutOrder = queueSec.LayoutOrder + 1

	local officialSec = C.section(page, "Roblox's official validation")
	officialSec.LayoutOrder = detailSec.LayoutOrder + 1
	C.label(officialSec, OFFICIAL_STEPS, { small = true })
	C.label(
		officialSec,
		"This plugin's checks are pre-checks. Roblox's validation is the authority; when they disagree, trust Roblox and tell us which rule.",
		{ dim = true, small = true }
	)

	-- Export -------------------------------------------------------------------------------------
	local exportSec = C.section(page, "Export for Creator Hub")
	exportSec.LayoutOrder = officialSec.LayoutOrder + 1
	local format = "text"
	local includeUploaded = true
	C.field(exportSec, "Format", function(h)
		return C.segmented(h, { { value = "text", label = "Text blocks" }, { value = "tsv", label = "Spreadsheet (TSV)" } }, format, function(v)
			format = v
		end)
	end, 26)
	C.checkbox(exportSec, "Include uploaded items", includeUploaded, function(v)
		includeUploaded = v
	end)
	local output = C.textbox(exportSec, { multiline = true, mono = true, height = 180, placeholder = "Click Build export, then Ctrl+A, Ctrl+C" })
	local function buildExport(): string
		local list = {}
		for _, e in currentItems() do
			local desc = Store.getMeta(e.wrapper, "Description")
			table.insert(list, {
				name = e.accessory.Name,
				description = if type(desc) == "string" then desc else "",
				color = e.color,
				style = e.style,
				price = Store.getMeta(e.wrapper, "Price") or s.price,
				status = e.status,
			})
		end
		return Checklist.exportText(list, { format = format, includeUploaded = includeUploaded })
	end
	local exRow = C.grid(exportSec, 2)
	C.button(exRow, "Build export", function()
		output.Text = buildExport()
		app:status("Export ready - click in the box, Ctrl+A, Ctrl+C", "pass")
	end, { primary = true })
	C.button(exRow, "Open as script", function()
		local text = buildExport()
		local eq = "="
		while string.find(text, "]" .. eq .. "]", 1, true) do
			eq ..= "="
		end
		local m = ServerStorage:FindFirstChild("SecretCoUGC_Export")
		if not m then
			m = Instance.new("ModuleScript")
			m.Name = "SecretCoUGC_Export"
			m.Parent = ServerStorage
		end
		;(m :: ModuleScript).Source = "--[" .. eq .. "[\n" .. text .. "\n]" .. eq .. "]\nreturn nil\n"
		app.plugin:OpenScript(m)
		app:status("Opened ServerStorage.SecretCoUGC_Export (safe to delete)", "pass")
	end)

	-- Asset IDs & tracking ------------------------------------------------------------------------
	local trackSec = C.section(
		page,
		"Asset IDs & tracking",
		"After uploading, paste the new IDs or catalog links. One per line: 'Item name = id', 'Color: link', or just the IDs in the order you uploaded."
	)
	trackSec.LayoutOrder = exportSec.LayoutOrder + 1
	local idsBox = C.textbox(trackSec, {
		multiline = true,
		mono = true,
		height = 90,
		placeholder = "Wolfcut Hair (Black) = 1234567890\nBrown: https://www.roblox.com/catalog/2345678901/…\n3456789012",
	})
	local csvBox
	local function uploadOrder()
		-- Uploaded items first (by upload date), then the rest in queue order.
		local items = currentItems()
		local ordered = {}
		for i, e in items do
			table.insert(ordered, { e = e, i = i, up = Store.getMeta(e.wrapper, "Uploaded") == true, at = Store.getMeta(e.wrapper, "UploadedAt") or "" })
		end
		table.sort(ordered, function(a, b)
			if a.up ~= b.up then
				return a.up
			end
			if a.at ~= b.at then
				return a.at < b.at
			end
			return a.i < b.i
		end)
		local out = {}
		for _, o in ordered do
			table.insert(out, o.e)
		end
		return out
	end
	local function buildCsv(): string
		local rows = {}
		for _, e in uploadOrder() do
			local id = Store.getMeta(e.wrapper, "AssetId")
			table.insert(rows, {
				name = e.accessory.Name,
				color = e.color,
				assetId = if type(id) == "string" and id ~= "" then id else nil,
				price = tostring(Store.getMeta(e.wrapper, "Price") or s.price),
				date = Store.getMeta(e.wrapper, "UploadedAt") or "",
			})
		end
		return Tracking.csv(rows)
	end
	local trRow = C.grid(trackSec, 3)
	C.button(trRow, "Apply IDs", function()
		local items = uploadOrder()
		local targets = {}
		for _, e in items do
			table.insert(targets, { name = e.accessory.Name, color = e.color })
		end
		local parsed = Tracking.parseIds(idsBox.Text, targets)
		local n = 0
		Util.record("Apply asset IDs", function()
			for index, id in parsed.ids do
				local e = items[index]
				Store.setMeta(e.wrapper, "AssetId", id)
				if Store.getMeta(e.wrapper, "Uploaded") ~= true then
					Store.setMeta(e.wrapper, "Uploaded", true)
				end
				if not Store.getMeta(e.wrapper, "UploadedAt") then
					Store.setMeta(e.wrapper, "UploadedAt", os.date("%Y-%m-%d"))
				end
				n += 1
			end
		end)
		for _, err in parsed.errors do
			warn("[Secret Co UGC] " .. err)
		end
		tab.refreshList()
		app:status(`Saved {n} asset ID(s)` .. (if #parsed.errors > 0 then ` - {#parsed.errors} line(s) not matched (see Output)` else ""), if #parsed.errors > 0 then "warn" else "pass")
	end, { primary = true })
	C.button(trRow, "Build tracking CSV", function()
		csvBox.Text = buildCsv()
		app:status("CSV ready - Ctrl+A, Ctrl+C, paste into a .csv file or a spreadsheet", "pass")
	end)
	C.button(trRow, "CSV as script", function()
		local m = ServerStorage:FindFirstChild("SecretCoUGC_Tracking")
		if not m then
			m = Instance.new("ModuleScript")
			m.Name = "SecretCoUGC_Tracking"
			m.Parent = ServerStorage
		end
		local text = buildCsv()
		local eq = "="
		while string.find(text, "]" .. eq .. "]", 1, true) do
			eq ..= "="
		end
		;(m :: ModuleScript).Source = "--[" .. eq .. "[\n" .. text .. "\n]" .. eq .. "]\nreturn nil\n"
		app.plugin:OpenScript(m)
		app:status("Opened ServerStorage.SecretCoUGC_Tracking (copy everything between the brackets)", "pass")
	end)
	csvBox = C.textbox(trackSec, { multiline = true, mono = true, height = 120, placeholder = "Name,Color,Asset ID,Price,Date,URL" })

	-- Windows upload helper -----------------------------------------------------------------------
	local helperSec = C.section(
		page,
		"Windows upload helper",
		"The helper (in the helper folder next to this plugin) fills Studio's Save to Roblox form for you and stops before Submit. Copy this list, then click Load list in the helper."
	)
	helperSec.LayoutOrder = trackSec.LayoutOrder + 1
	C.field(helperSec, "Upload as group", function(h)
		return C.textbox(h, {
			text = s.uploadGroupName,
			onCommit = function(t)
				if t ~= "" then
					s.uploadGroupName = t
					app:changed()
				end
			end,
		})
	end)
	C.field(helperSec, "Group ID", function(h)
		return C.textbox(h, {
			text = tostring(s.uploadGroupId),
			onCommit = function(t)
				local n = tonumber(string.match(t, "%d+") or "")
				if n then
					s.uploadGroupId = n
					app:changed()
				end
			end,
		})
	end)
	local helperBox = C.textbox(helperSec, { multiline = true, mono = true, height = 80, placeholder = "Helper list (JSON) appears here, selected - press Ctrl+C" })
	C.button(helperSec, "Copy list for the helper", function()
		local text, count = HelperExport.json(s)
		helperBox.Text = text
		helperBox:CaptureFocus()
		helperBox.SelectionStart = 1
		helperBox.CursorPosition = #text + 1
		app:status(`{count} item(s) in the list - press Ctrl+C now`, if count > 0 then "pass" else "warn")
	end, { primary = true })

	tab.refresh = tab.refreshList
	tab.refreshList()
	return tab
end

return UploadTab
