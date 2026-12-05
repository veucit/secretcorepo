--[[
	Recolor: create / update one Accessory per color from the style's master.

	Re-running is safe: items are matched by color name and rebuilt in place, keeping their
	price and Uploaded flag. Items already marked Uploaded are skipped.
]]

local Core = script.Parent.Parent.Core
local Constants = require(Core.Constants)
local Template = require(Core.Template)
local Describer = require(Core.Describer)
local Bounds = require(Core.Bounds)
local Util = require(script.Parent.Util)
local Store = require(script.Parent.Store)
local Fitter = require(script.Parent.Fitter)
local Textures = require(script.Parent.Textures)
local Thumbnail = require(script.Parent.Thumbnail)
local AccessoryBuilder = require(script.Parent.AccessoryBuilder)

local Recolor = {}

function Recolor.tokens(settings, colorName: string, index: number, count: number)
	local info = Constants.getAccessoryType(settings.typeKey)
	return {
		Style = settings.style,
		Color = colorName,
		Group = settings.group,
		Type = info and info.label or settings.typeKey,
		Index = index,
		Count = count,
		Keywords = Template.formatKeywords(settings.keywords),
		Price = settings.price,
	}
end

-- Name + description for one color (used by generation and by "Apply names" on existing items).
function Recolor.texts(settings, colorName: string, index: number, count: number, limits)
	local tokens = Recolor.tokens(settings, colorName, index, count)
	local nameRes = Template.fitName(settings.nameTemplate, tokens, limits.MaxNameLength)
	local pool = Describer.parsePool(settings.keywords or "")
	local perItem = settings.keywordsPerItem or 4
	local desc, cut = Describer.build({
		templates = Describer.splitTemplates(settings.descriptionTemplate),
		pool = pool,
		perItem = if perItem > 0 then perItem else #pool,
		index = index,
		tokens = tokens,
		maxLength = limits.MaxDescriptionLength,
	})
	return nameRes, desc, cut
end

local function stagingOrigin(styleFolder: Folder): Vector3
	local row = styleFolder:GetAttribute(Constants.META_PREFIX .. "Row")
	if type(row) ~= "number" then
		local root = styleFolder.Parent
		local used = 0
		if root then
			for _, f in root:GetChildren() do
				local r = f:GetAttribute(Constants.META_PREFIX .. "Row")
				if type(r) == "number" then
					used = math.max(used, r + 1)
				end
			end
		end
		row = used
		styleFolder:SetAttribute(Constants.META_PREFIX .. "Row", row)
	end
	return Vector3.new(4, 6, 10 + (row :: number) * 8)
end

-- Place an accessory upright (as if worn) with its body attachment at `attWorld`.
function Recolor.stage(accessory: Accessory, attachmentName: string, attWorld: CFrame)
	local handle = Util.findHandle(accessory)
	local att = Fitter.getHandleAttachment(accessory, attachmentName)
	if handle and att then
		handle.CFrame = attWorld * att.CFrame:Inverse()
	end
end

export type Report = { created: number, updated: number, skipped: { string }, warnings: { string } }

function Recolor.generate(settings, entries, limits, batchId: string?): Report
	local report: Report = { created = 0, updated = 0, skipped = {}, warnings = {} }
	local master = Store.getMaster(settings.style)
	if not master then
		error("No master accessory for style '" .. settings.style .. "'. Convert one on the Setup tab first.")
	end
	local styleFolder = Store.getStyleFolder(settings.style, true) :: Folder
	if batchId then
		Store.setMeta(styleFolder, "Batch", batchId)
	end
	local origin = stagingOrigin(styleFolder)
	local box = Fitter.itemBox(master, settings.attachment)
	local spacing = if box then math.max(2.5, Bounds.size(box).x + 1.5) else 4

	local handleMode = settings.handleMode
	if settings.textureMode == "SurfaceAppearance" and handleMode == "SpecialMesh" then
		handleMode = "MeshPart"
		table.insert(report.warnings, "SurfaceAppearance needs a MeshPart Handle - Handle mode MeshPart used.")
	end

	for i, entry in entries do
		local nameRes, desc, cut = Recolor.texts(settings, entry.name, i, #entries, limits)
		if nameRes.truncated or nameRes.shortenedStyle then
			table.insert(report.warnings, `{entry.name}: name shortened to "{nameRes.name}"`)
		end
		if #nameRes.missing > 0 then
			table.insert(report.warnings, "Unknown name tokens: " .. table.concat(nameRes.missing, ", "))
		end
		if cut then
			table.insert(report.warnings, entry.name .. ": description cut to " .. limits.MaxDescriptionLength .. " characters")
		end

		local wrapper = Store.findItemByColor(settings.style, entry.name)
		if wrapper and Store.getMeta(wrapper, "Uploaded") then
			table.insert(report.skipped, entry.name .. " (already uploaded)")
			continue
		end

		local acc = master:Clone()
		acc.Name = nameRes.name
		if handleMode == "SpecialMesh" then
			local w = AccessoryBuilder.toLegacy(acc)
			if w then
				table.insert(report.warnings, w)
			end
		end
		for _, err in Textures.apply(acc, entry, settings.textureMode) do
			table.insert(report.warnings, entry.name .. ": " .. err)
		end
		Recolor.stage(acc, settings.attachment, CFrame.new(origin + Vector3.new((i - 1) * spacing, 0, 0)))
		Thumbnail.apply(acc, settings.attachment, settings.thumbnail)

		if wrapper then
			for _, old in wrapper:GetChildren() do
				old:Destroy()
			end
			acc.Parent = wrapper
			report.updated += 1
		else
			wrapper = Store.wrap(acc, settings.style, { Price = settings.price, Uploaded = false })
			report.created += 1
		end
		local w = wrapper :: Folder
		w.Name = Util.uniqueName(styleFolder, nameRes.name, w)
		Store.setMeta(w, "Color", entry.name)
		Store.setMeta(w, "Description", desc)
		Store.setMeta(w, "Index", i)
		Store.setMeta(w, "ColorMap", entry.colorMap)
		if batchId then
			Store.setMeta(w, "Batch", batchId)
		end
		if Store.getMeta(w, "Price") == nil then
			Store.setMeta(w, "Price", settings.price)
		end
	end
	return report
end

-- Re-apply name/description templates to existing items of a style (no rebuild).
function Recolor.applyTexts(settings, limits): number
	local items = {}
	for _, e in Store.listItems() do
		if e.style == settings.style then
			table.insert(items, e)
		end
	end
	for i, e in items do
		local nameRes, desc = Recolor.texts(settings, e.color, i, #items, limits)
		if e.accessory then
			e.accessory.Name = nameRes.name
		end
		e.wrapper.Name = Util.uniqueName(e.wrapper.Parent :: Instance, nameRes.name, e.wrapper)
		Store.setMeta(e.wrapper, "Description", desc)
	end
	return #items
end

-- Wrappers in the style folder whose color isn't in `entries`.
function Recolor.stale(style: string, entries): { Folder }
	local names = {}
	for _, e in entries do
		names[string.lower(e.name)] = true
	end
	local out = {}
	for _, e in Store.listItems() do
		if e.style == style and not names[string.lower(e.color)] then
			table.insert(out, e.wrapper)
		end
	end
	return out
end

return Recolor
