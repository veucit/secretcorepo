--[[
	Thumbnail tab: one camera preset applied to every recolor, or copy an official-tool
	thumbnail from one item to all.
]]

local Selection = game:GetService("Selection")

local Root = script.Parent.Parent.Parent
local ThumbnailMath = require(Root.Core.ThumbnailMath)
local Util = require(Root.Studio.Util)
local Store = require(Root.Studio.Store)
local Thumbnail = require(Root.Studio.Thumbnail)
local C = require(script.Parent.Parent.Components)
local ContactSheet = require(script.Parent.Parent.ContactSheet)

local ThumbnailTab = {}

local function styleEntries(style: string)
	local out = {}
	for _, e in Store.listItems() do
		if e.style == style and e.accessory then
			table.insert(out, { accessory = e.accessory, label = e.color })
		end
	end
	return out
end

local function styleAccessories(style: string): { Accessory }
	local out = {}
	for _, e in Store.listItems() do
		if e.style == style and e.accessory then
			table.insert(out, e.accessory)
		end
	end
	return out
end

function ThumbnailTab.build(app, page)
	local s = app.settings
	local tab = {}

	local presetSec = C.section(page, "Camera preset", "The camera orbits each item as if worn. Same preset = identical framing for every recolor.")
	local boxes = {}
	local function fillBoxes()
		for key, box in boxes do
			box.Text = tostring(s.thumbnail[key])
		end
	end
	local options = {}
	for _, p in ThumbnailMath.BuiltIn do
		table.insert(options, { value = p.name, label = p.name })
	end
	table.insert(options, { value = "Custom", label = "Custom" })
	local dropdown
	C.field(presetSec, "Preset", function(h)
		dropdown = C.dropdown(h, options, s.thumbnail.name or "Custom", function(v)
			local p = ThumbnailMath.getBuiltIn(v)
			if p then
				s.thumbnail = table.clone(p)
				fillBoxes()
				app:changed()
			end
		end)
		return dropdown
	end)
	for _, f in { { "yaw", "Yaw (°)" }, { "pitch", "Pitch (°)" }, { "zoom", "Zoom (x)" }, { "fov", "Framing FOV (°)" } } do
		C.field(presetSec, f[2], function(h)
			local box = C.textbox(h, {
				text = tostring(s.thumbnail[f[1]]),
				width = 90,
				onCommit = function(t)
					local n = tonumber(t)
					if n then
						s.thumbnail[f[1]] = n
						s.thumbnail.name = "Custom"
						s.thumbnail = ThumbnailMath.normalize(s.thumbnail)
						dropdown:set("Custom")
						fillBoxes()
						app:changed()
					end
				end,
			})
			boxes[f[1]] = box
			return box
		end)
	end
	C.label(presetSec, "Zoom > 1 moves the camera back. Yaw 0 = straight front, 30 = front 3/4.", { dim = true, small = true })

	local applySec = C.section(page, "Apply")
	C.button(applySec, "Apply preset to all items in this style", function()
		local list = styleAccessories(s.style)
		local master = app:master()
		if master then
			table.insert(list, master)
		end
		Util.record("Apply thumbnail preset", function()
			for _, acc in list do
				Thumbnail.apply(acc, s.attachment, s.thumbnail)
			end
		end)
		app:status(`Thumbnail camera set on {#list} accessor{if #list == 1 then "y" else "ies"}`, "pass")
	end, { primary = true })
	local row = C.grid(applySec, 2)
	C.button(row, "Look through selected", function()
		local acc = Store.accessoryFrom(Selection:Get()[1])
		if not acc then
			app:status("Select an accessory.", "warn")
			return
		end
		if not Thumbnail.previewInViewport(acc, s.thumbnail) then
			app:status("That accessory has no ThumbnailConfiguration yet.", "warn")
		end
	end)
	C.button(row, "Restore camera", function()
		Thumbnail.restoreViewport()
	end)

	local officialSec = C.section(
		page,
		"Using Roblox's UGC Custom Thumbnail Tool",
		"Most reliable: frame ONE recolor with the official tool (Toolbox asset 11628621048 - Plugins tab > UGC Thumbnail Tool > Accept), select that accessory, then copy it to the rest."
	)
	C.button(officialSec, "Copy selected item's thumbnail to all in style", function()
		local ref = Store.accessoryFrom(Selection:Get()[1])
		if not ref then
			app:status("Select the accessory you framed with the official tool.", "warn")
			return
		end
		local result = table.pack(Util.record("Copy thumbnail", function()
			return Thumbnail.copyFrom(ref, styleAccessories(s.style))
		end))
		local count, errors = result[1], result[2]
		if count == false then
			app:status("Copy failed - see Output.", "fail")
			return
		end
		if errors and #errors > 0 then
			app:status(errors[1], "warn")
		else
			app:status(`Copied thumbnail to {count} item(s)`, "pass")
		end
	end)
	C.label(
		officialSec,
		"Check one result via Save to Roblox's Asset Configuration preview before uploading the batch - a thumbnail can't be changed after upload.",
		{ dim = true, small = true }
	)

	-- Contact sheet & showcase --------------------------------------------------------------------
	local sheetSec = C.section(
		page,
		"Contact sheet & showcase",
		"Every recolor through the same camera, side by side - check consistency at a glance, or open the Showcase window and screenshot it for X / TikTok."
	)
	local sheet = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = sheetSec,
	})
	local layout = "Grid"
	C.field(sheetSec, "Showcase title", function(h)
		return C.textbox(h, {
			text = s.showcaseTitle,
			placeholder = "Defaults to the style name",
			onChanged = function(t)
				s.showcaseTitle = t
				app:changed()
			end,
		})
	end)
	C.field(sheetSec, "Layout", function(h)
		return C.segmented(h, { { value = "Grid", label = "Grid" }, { value = "Hero", label = "Hero + strip" } }, layout, function(v)
			layout = v
		end)
	end, 26)
	local sheetRow = C.grid(sheetSec, 2)
	C.button(sheetRow, "Render contact sheet", function()
		local entries = styleEntries(s.style)
		if #entries == 0 then
			app:status("No recolors in this style yet.", "warn")
			return
		end
		ContactSheet.fill(sheet, entries, s.attachment, s.thumbnail, 96)
		app:status(`Contact sheet: {#entries} item(s)`, "pass")
	end)
	C.button(sheetRow, "Open showcase window", function()
		local entries = styleEntries(s.style)
		if #entries == 0 then
			app:status("No recolors in this style yet.", "warn")
			return
		end
		local title = if s.showcaseTitle ~= "" then s.showcaseTitle else s.style
		ContactSheet.openShowcase(app.plugin, entries, s.attachment, s.thumbnail, {
			title = title,
			subtitle = `{#entries} color{if #entries == 1 then "" else "s"} • {s.price} Robux`,
			footer = "Secret Co",
			layout = layout,
		})
		app:status("Showcase open - resize it, then screenshot (Win+Shift+S).", "pass")
	end, { primary = true })
	C.label(sheetSec, "Previews use each item's thumbnail camera when it has one; Studio lighting in ViewportFrames is simpler than the real thumbnail renderer.", { dim = true, small = true })

	function tab.refresh()
		fillBoxes()
		dropdown:set(s.thumbnail.name or "Custom")
	end
	return tab
end

return ThumbnailTab
