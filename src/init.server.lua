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
end

plugin.Unloading:Connect(function()
	if app then
		app:destroy()
		app = nil
	end
end)
