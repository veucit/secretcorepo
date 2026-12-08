--[[
	Secret Co UGC Setup - Roblox Studio plugin entry point.

	Prepares rigid accessories (hair first) for Marketplace upload: convert, fit, recolor,
	name, thumbnail, validate, and queue. Publishing itself stays manual (Save to Roblox >
	Avatar Item): Roblox does not let plugins create avatar assets.
]]

if not plugin then
	return
end

local RunService = game:GetService("RunService")
if RunService:IsRunning() then
	return -- don't load inside Play/Run sessions
end

local Constants = require(script.Core.Constants)
local App = require(script.UI.App)

local toolbar = plugin:CreateToolbar("Secret Co")
local button = toolbar:CreateButton(
	"SecretCoUGCSetup",
	"Prepare hair & rigid accessories for Marketplace upload",
	"", -- text-only button (no bundled icon asset)
	"UGC Setup"
)
button.ClickableWhenViewportHidden = true

local widget = plugin:CreateDockWidgetPluginGui(
	"SecretCoUGCSetupWidget",
	DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Right, false, false, 400, 640, 340, 360)
)
widget.Title = Constants.PLUGIN_NAME
widget.Name = "SecretCoUGCSetup"
widget.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

local app = nil

local function ensureApp()
	if not app then
		local ok, result = pcall(App.new, plugin, widget)
		if ok then
			app = result
		else
			warn("[Secret Co UGC] failed to start: " .. tostring(result))
		end
	end
end

button.Click:Connect(function()
	widget.Enabled = not widget.Enabled
end)

widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	button:SetActive(widget.Enabled)
	if widget.Enabled then
		ensureApp()
	end
end)

if widget.Enabled then
	ensureApp()
	button:SetActive(true)
else
	-- AI helper mode was on last time (e.g. before Studio crashed or restarted): start it now,
	-- without waiting for the panel to be opened. The panel stays closed.
	local okBot, botOn = pcall(function()
		return plugin:GetSetting(Constants.SETTINGS_KEY .. "_botMode")
	end)
	if okBot and botOn == true then
		ensureApp()
	end
end

-- Bindable hotkey (File > Advanced > Customize Shortcuts > "Prep next UGC item"). No default key,
-- so it never clashes with Studio's own shortcuts.
local okAction, prepAction = pcall(function()
	return plugin:CreatePluginAction(
		"SecretCoUGCPrepNext",
		"Prep next UGC item",
		"Secret Co UGC Setup: validate, select the next Ready item and put its title up for copying",
		"",
		true
	)
end)
if okAction and prepAction then
	prepAction.Triggered:Connect(function()
		widget.Enabled = true
		ensureApp()
		if app then
			app:prepNext()
		end
	end)
end

plugin.Unloading:Connect(function()
	if app then
		app:destroy()
		app = nil
	end
end)
