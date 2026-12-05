--[[
	Presets tab: save/load the full per-style settings, and edit the limits used by validation.
]]

local Root = script.Parent.Parent.Parent
local Constants = require(Root.Core.Constants)
local Presets = require(Root.Core.Presets)
local C = require(script.Parent.Parent.Components)
local Theme = require(script.Parent.Parent.Theme)

local PresetsTab = {}

local LIMIT_FIELDS = {
	{ "MaxTriangles", "Max triangles" },
	{ "MaxTextureSize", "Max texture px" },
	{ "MaxNameLength", "Max name chars" },
	{ "MaxDescriptionLength", "Max desc chars" },
}

function PresetsTab.build(app, page)
	local tab = {}

	local saveSec = C.section(
		page,
		"Save current settings",
		"Saves style, type, attachment, body scale, handle/texture modes, saved fit, templates, keywords, price, thumbnail preset and color list."
	)
	local nameBox
	C.field(saveSec, "Preset name", function(h)
		nameBox = C.textbox(h, { text = app.settings.style, placeholder = "usually the style name" })
		return nameBox
	end)
	C.button(saveSec, "Save preset", function()
		local name = nameBox.Text
		if string.match(name, "^%s*$") then
			name = app.settings.style
			nameBox.Text = name
		end
		if string.match(name, "^%s*$") then
			app:status("Give the preset a name.", "warn")
			return
		end
		local saved = app.presets:save(name, app.settings)
		app:status(`Saved preset "{saved}"`, "pass")
		tab.refresh()
	end, { primary = true })

	local listSec = C.section(page, "Saved presets", "Stored in your Studio plugin settings on this computer.")
	local listFrame = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = listSec,
	}, { C.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 4) }) })

	local resetSec = C.section(page, "Start fresh")
	C.button(resetSec, "Reset working settings to defaults", function()
		local defaults = Presets.defaults()
		for k in app.settings do
			app.settings[k] = nil
		end
		for k, v in defaults do
			app.settings[k] = v
		end
		app:changed()
		app:reload()
		app:status("Settings reset", "pass")
	end)

	local limitSec = C.section(
		page,
		"Limits",
		"Defaults come from Roblox's rigid accessory spec (4k triangles, 2048px textures). Name/description lengths were not in the docs we could check - adjust if Creator Hub says otherwise."
	)
	for _, f in LIMIT_FIELDS do
		C.field(limitSec, f[2], function(h)
			return C.textbox(h, {
				text = tostring(app:limits()[f[1]]),
				width = 90,
				onCommit = function(t)
					local n = tonumber(t)
					if n and n > 0 then
						app.presets:setLimit(f[1], math.floor(n))
						app:status(`{f[2]} = {math.floor(n)}`, "pass")
					end
				end,
			})
		end)
	end
	C.button(limitSec, "Reset limits", function()
		app.presets:resetLimits()
		app:reload()
	end)

	local aboutSec = C.section(page, "About")
	C.label(
		aboutSec,
		Constants.PLUGIN_NAME .. " v" .. Constants.VERSION .. " - built for Secret Co.\nPublishing avatar items can't be automated by plugins: the last step (Save to Roblox > Avatar Item + fee) is always yours.",
		{ dim = true, small = true }
	)

	function tab.refresh()
		if string.match(nameBox.Text, "^%s*$") then
			nameBox.Text = app.settings.style
		end
		C.clear(listFrame)
		local names = app.presets:names()
		if #names == 0 then
			C.label(listFrame, "No presets yet.", { dim = true, small = true })
		end
		for _, name in names do
			local p = app.presets:get(name)
			local row = C.row(listFrame)
			local label = C.new("TextLabel", {
				Text = name .. "  ·  " .. (p and p.typeKey or "?") .. "  ·  " .. (p and p.attachment or ""),
				Size = UDim2.new(1, -(70 + 70 + 12), 1, 0),
				BackgroundTransparency = 1,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				FontFace = Theme.Font,
				TextSize = Theme.SmallText + 1,
				Parent = row,
			})
			Theme.bind(label, { TextColor3 = "MainText" })
			C.button(row, "Load", function()
				local loaded = app.presets:get(name)
				if loaded then
					for k in app.settings do
						app.settings[k] = nil
					end
					for k, v in loaded do
						app.settings[k] = v
					end
					app.presets.store.lastUsed = name
					app.presets:flush()
					app:changed()
					app:reload()
					app:status(`Loaded "{name}"`, "pass")
				end
			end, { width = 70 })
			C.button(row, "Delete", function()
				app.presets:remove(name)
				tab.refresh()
				app:status(`Deleted "{name}"`, "warn")
			end, { width = 70, danger = true })
		end
	end

	tab.refresh()
	return tab
end

return PresetsTab
