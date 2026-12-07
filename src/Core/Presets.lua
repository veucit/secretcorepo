--!strict
--[[
	Presets: per-style settings schema, defaults, normalization and the store table that the
	Studio layer persists with plugin:SetSetting. Pure (no plugin calls here).
]]

local function import(name: string): any
	if script then
		return require((script :: any).Parent[name])
	end
	return (require :: any)("./" .. name)
end

local Constants = import("Constants")
local ThumbnailMath = import("ThumbnailMath")

local Presets = {}

Presets.SCHEMA_VERSION = 1

Presets.DEFAULT_NAME_TEMPLATE = "{Style} Hair ({Color})"
-- Several templates separated by a "---" line; recolors rotate through them (Core/Describer).
Presets.DEFAULT_DESCRIPTION_TEMPLATE = "{Style} hair in {Color} by {Group}.\n\n"
	.. "Part of the {Style} collection - {Count} colors available.\n\n"
	.. "{Keywords}\n"
	.. "---\n"
	.. "{Color} {Style} hair from {Group}. One of {Count} shades - collect them all!\n\n"
	.. "{Keywords}\n"
	.. "---\n"
	.. "Soft {Style} hairstyle in {Color}, made by {Group}.\n\n"
	.. "{Keywords}"

function Presets.defaults(): { [string]: any }
	return {
		version = Presets.SCHEMA_VERSION,
		style = "",
		typeKey = "Hair",
		attachment = "HairAttachment",
		bodyScale = "Classic",
		handleMode = "MeshPart", -- "MeshPart" (Accessory Fitting Tool style) | "SpecialMesh" (legacy)
		textureMode = "Texture", -- "Texture" (TextureID) | "SurfaceAppearance" (PBR ColorMap)
		fit = {
			offset = { x = 0, y = 0, z = 0 }, -- attachment position in Handle space, studs
			rotation = { x = 0, y = 0, z = 0 }, -- degrees
			size = nil, -- handle size in studs once fitted (nil = keep the mesh's size)
		},
		nameTemplate = Presets.DEFAULT_NAME_TEMPLATE,
		descriptionTemplate = Presets.DEFAULT_DESCRIPTION_TEMPLATE,
		keywords = "hair, cute, aesthetic, fluffy, messy, y2k, emo, kawaii, soft, trendy",
		group = "Secret Co",
		price = Constants.Limits.DefaultPrice,
		thumbnail = table.clone(ThumbnailMath.BuiltIn[1]),
		colorsText = "Black=rbxassetid://0\nBrown=rbxassetid://0",
		-- automation
		hairType = "Wolfcut", -- Core/HairTypes key (Easy mode default)
		keywordsPerItem = 4, -- rotating keywords per recolor ({Keywords})
		recolorMode = "keepShading", -- keepShading | colorize | hueShift
		recolorContrast = 1,
		palette = "Basic", -- Basic | Pastel | Goth | Custom
		customPalette = "",
		baseTexture = "",
		simWarn = 12, -- similarity guard (CIEDE2000)
		simBlock = 6,
		creatorType = "User", -- who owns generated Image assets: User | Group
		groupId = 0,
		showcaseTitle = "",
		pricing = {
			floor = 65,
			advance = 1000,
			uploadFee = 80,
			countAdvance = true,
			curve = "1x:30%, 6x:70%",
		},
		marketEnabled = false, -- optional HTTP market data (off by default)
		dynamicHeadId = 0, -- head asset for the multi-avatar check (0 = skip)
		-- Who the avatar items are uploaded as (for the Windows upload helper's queue)
		uploadGroupName = "Secret Co",
		uploadGroupId = 14116203,
	}
end

local function vec(v: any, default: { x: number, y: number, z: number })
	if type(v) ~= "table" then
		return table.clone(default)
	end
	local function n(x: any, d: number): number
		return if type(x) == "number" and x == x then x else d
	end
	return { x = n(v.x, default.x), y = n(v.y, default.y), z = n(v.z, default.z) }
end

local function oneOf(v: any, allowed: { string }, default: string): string
	if type(v) == "string" and table.find(allowed, v) then
		return v
	end
	return default
end

-- Fill missing fields with defaults and drop wrong types, so old/corrupt saves still load.
function Presets.normalize(raw: any): { [string]: any }
	local d = Presets.defaults()
	local r = if type(raw) == "table" then raw else {}
	local out = table.clone(d)

	for _, key in { "style", "nameTemplate", "descriptionTemplate", "keywords", "group", "colorsText" } do
		if type(r[key]) == "string" then
			out[key] = r[key]
		end
	end

	local typeKeys = {}
	for _, t in Constants.AccessoryTypes do
		table.insert(typeKeys, t.key)
	end
	out.typeKey = oneOf(r.typeKey, typeKeys, d.typeKey)
	local info = Constants.getAccessoryType(out.typeKey)
	out.attachment = oneOf(r.attachment, info and info.attachments or {}, info and info.attachments[1] or d.attachment)
	out.bodyScale = oneOf(r.bodyScale, Constants.BodyScales, d.bodyScale)
	out.handleMode = oneOf(r.handleMode, { "MeshPart", "SpecialMesh" }, d.handleMode)
	out.textureMode = oneOf(r.textureMode, { "Texture", "SurfaceAppearance" }, d.textureMode)

	local fit = if type(r.fit) == "table" then r.fit else {}
	out.fit = {
		offset = vec(fit.offset, d.fit.offset),
		rotation = vec(fit.rotation, d.fit.rotation),
		size = if type(fit.size) == "table" then vec(fit.size, { x = 1, y = 1, z = 1 }) else nil,
	}
	out.price = if type(r.price) == "number" and r.price >= 0 then math.floor(r.price) else d.price
	out.thumbnail = ThumbnailMath.normalize(r.thumbnail or d.thumbnail)

	local function numIn(v: any, default: number, lo: number, hi: number): number
		if type(v) ~= "number" or v ~= v then
			return default
		end
		return math.clamp(v, lo, hi)
	end
	for _, key in { "customPalette", "baseTexture", "showcaseTitle" } do
		if type(r[key]) == "string" then
			out[key] = r[key]
		end
	end
	out.hairType = if type(r.hairType) == "string" then r.hairType else d.hairType
	out.keywordsPerItem = math.floor(numIn(r.keywordsPerItem, d.keywordsPerItem, 0, 30))
	out.recolorMode = oneOf(r.recolorMode, { "keepShading", "colorize", "hueShift" }, d.recolorMode)
	out.recolorContrast = numIn(r.recolorContrast, 1, 0, 3)
	out.palette = oneOf(r.palette, { "Basic", "Pastel", "Goth", "Custom" }, d.palette)
	out.simWarn = numIn(r.simWarn, d.simWarn, 0, 100)
	out.simBlock = numIn(r.simBlock, d.simBlock, 0, 100)
	out.creatorType = oneOf(r.creatorType, { "User", "Group" }, d.creatorType)
	out.groupId = math.floor(numIn(r.groupId, 0, 0, 1e15))
	out.marketEnabled = r.marketEnabled == true
	out.dynamicHeadId = math.floor(numIn(r.dynamicHeadId, 0, 0, 1e15))
	out.uploadGroupName = if type(r.uploadGroupName) == "string" and r.uploadGroupName ~= "" then r.uploadGroupName else d.uploadGroupName
	out.uploadGroupId = math.floor(numIn(r.uploadGroupId, d.uploadGroupId, 0, 1e15))
	local pr = if type(r.pricing) == "table" then r.pricing else {}
	out.pricing = {
		floor = numIn(pr.floor, d.pricing.floor, 0, 1e7),
		advance = numIn(pr.advance, d.pricing.advance, 0, 1e7),
		uploadFee = numIn(pr.uploadFee, d.pricing.uploadFee, 0, 1e7),
		countAdvance = pr.countAdvance ~= false,
		curve = if type(pr.curve) == "string" then pr.curve else d.pricing.curve,
	}
	out.version = Presets.SCHEMA_VERSION
	return out
end

-- Store: { presets = { [name] = preset }, lastUsed = name? }
function Presets.emptyStore(): { presets: { [string]: any }, lastUsed: string? }
	return { presets = {}, lastUsed = nil }
end

function Presets.normalizeStore(raw: any)
	local store = Presets.emptyStore()
	if type(raw) == "table" and type(raw.presets) == "table" then
		for name, p in raw.presets do
			if type(name) == "string" and name ~= "" then
				store.presets[name] = Presets.normalize(p)
			end
		end
		if type(raw.lastUsed) == "string" and store.presets[raw.lastUsed] then
			store.lastUsed = raw.lastUsed
		end
	end
	return store
end

function Presets.save(store, name: string, preset: any)
	local clean = string.gsub(name, "^%s*(.-)%s*$", "%1")
	assert(clean ~= "", "Preset name cannot be empty")
	store.presets[clean] = Presets.normalize(preset)
	store.lastUsed = clean
	return clean
end

function Presets.remove(store, name: string): boolean
	if store.presets[name] then
		store.presets[name] = nil
		if store.lastUsed == name then
			store.lastUsed = nil
		end
		return true
	end
	return false
end

function Presets.names(store): { string }
	local list = {}
	for name in store.presets do
		table.insert(list, name)
	end
	table.sort(list, function(a, b)
		return string.lower(a) < string.lower(b)
	end)
	return list
end

return Presets
