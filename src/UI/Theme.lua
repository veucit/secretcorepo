--[[
	Theme: Studio-matched colors that update live when the Studio theme changes.

	Theme.bind(instance, { BackgroundColor3 = "MainBackground", TextColor3 = "MainText" })
	Values are Enum.StudioStyleGuideColor names, optionally "Name:Modifier"
	(e.g. "Button:Hover"), or one of the custom keys below.
]]

local Theme = {}

local studioSettings = settings().Studio
local registry: { [Instance]: { [string]: string } } = setmetatable({}, { __mode = "k" }) :: any

local CUSTOM_DARK = {
	Accent = Color3.fromRGB(53, 181, 255),
	AccentText = Color3.fromRGB(255, 255, 255),
	Pass = Color3.fromRGB(76, 200, 124),
	Warn = Color3.fromRGB(240, 186, 64),
	Fail = Color3.fromRGB(240, 90, 90),
	Uploaded = Color3.fromRGB(150, 130, 255),
	Card = Color3.fromRGB(40, 40, 40),
	CardBorder = Color3.fromRGB(58, 58, 58),
}
local CUSTOM_LIGHT = {
	Accent = Color3.fromRGB(0, 122, 204),
	AccentText = Color3.fromRGB(255, 255, 255),
	Pass = Color3.fromRGB(30, 140, 70),
	Warn = Color3.fromRGB(190, 120, 0),
	Fail = Color3.fromRGB(200, 40, 40),
	Uploaded = Color3.fromRGB(100, 80, 210),
	Card = Color3.fromRGB(250, 250, 250),
	CardBorder = Color3.fromRGB(215, 215, 215),
}

local FALLBACK = {
	MainBackground = Color3.fromRGB(46, 46, 46),
	MainText = Color3.fromRGB(230, 230, 230),
	DimmedText = Color3.fromRGB(150, 150, 150),
	SubText = Color3.fromRGB(170, 170, 170),
	Border = Color3.fromRGB(34, 34, 34),
	InputFieldBackground = Color3.fromRGB(37, 37, 37),
	Button = Color3.fromRGB(60, 60, 60),
	ButtonText = Color3.fromRGB(230, 230, 230),
	Titlebar = Color3.fromRGB(53, 53, 53),
	Item = Color3.fromRGB(46, 46, 46),
}

function Theme.isDark(): boolean
	local ok, c = pcall(function()
		return studioSettings.Theme:GetColor(Enum.StudioStyleGuideColor.MainBackground)
	end)
	if not ok then
		return true
	end
	return (c.R + c.G + c.B) / 3 < 0.5
end

function Theme.color(key: string): Color3
	local custom = if Theme.isDark() then CUSTOM_DARK else CUSTOM_LIGHT
	if custom[key] then
		return custom[key]
	end
	local name, modifier = string.match(key, "^(%w+):(%w+)$")
	name = name or key
	local ok, c = pcall(function()
		local guide = (Enum.StudioStyleGuideColor :: any)[name]
		if modifier then
			return studioSettings.Theme:GetColor(guide, (Enum.StudioStyleGuideModifier :: any)[modifier])
		end
		return studioSettings.Theme:GetColor(guide)
	end)
	if ok and c then
		return c
	end
	return FALLBACK[name] or Color3.fromRGB(128, 128, 128)
end

local function apply(inst: Instance, map: { [string]: string })
	for prop, key in map do
		pcall(function()
			(inst :: any)[prop] = Theme.color(key)
		end)
	end
end

function Theme.bind(inst: Instance, map: { [string]: string })
	local existing = registry[inst]
	if existing then
		for k, v in map do
			existing[k] = v
		end
	else
		registry[inst] = table.clone(map)
	end
	apply(inst, map)
	return inst
end

function Theme.refresh()
	for inst, map in registry do
		if inst.Parent then
			apply(inst, map)
		end
	end
end

local connection = nil
function Theme.start()
	if not connection then
		connection = studioSettings.ThemeChanged:Connect(Theme.refresh)
	end
end

function Theme.stop()
	if connection then
		connection:Disconnect()
		connection = nil
	end
end

-- Fonts
local function font(weight: Enum.FontWeight): Font
	local ok, f = pcall(function()
		return Font.new("rbxasset://fonts/families/BuilderSans.json", weight)
	end)
	if ok then
		return f
	end
	return Font.fromEnum(Enum.Font.SourceSans)
end
Theme.Font = font(Enum.FontWeight.Regular)
Theme.FontMedium = font(Enum.FontWeight.Medium)
Theme.FontBold = font(Enum.FontWeight.Bold)
Theme.FontMono = Font.fromEnum(Enum.Font.Code)

Theme.TextSize = 15
Theme.SmallText = 13
Theme.RowHeight = 28
Theme.Gap = 6

return Theme
