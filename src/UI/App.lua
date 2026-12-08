--[[
	App: the dock widget, tab bar, status bar and shared state.

	State:
	  app.settings     working preset (Core/Presets shape), autosaved to plugin settings
	  app.presets      PresetStore (saved presets + limits)
	  app.validation   [wrapperFolder] = { results, status } from the last validation run
]]

local Root = script.Parent.Parent
local Constants = require(Root.Core.Constants)
local PresetStore = require(Root.Studio.PresetStore)
local Store = require(Root.Studio.Store)
local BotBridge = require(Root.Studio.BotBridge)
local AutoFit = require(Root.Studio.AutoFit)
local Theme = require(script.Parent.Theme)
local C = require(script.Parent.Components)

local TAB_MODULES = {
	{ id = "Setup", label = "Setup & Fit", module = script.Parent.Tabs.SetupTab },
	{ id = "Bulk", label = "Bulk Import", module = script.Parent.Tabs.BulkTab },
	{ id = "Recolors", label = "Recolors", module = script.Parent.Tabs.RecolorTab },
	{ id = "Thumbnail", label = "Thumbnails", module = script.Parent.Tabs.ThumbnailTab },
	{ id = "Upload", label = "Validate & Upload", module = script.Parent.Tabs.UploadTab },
	{ id = "Pricing", label = "Pricing", module = script.Parent.Tabs.PricingTab },
	{ id = "Presets", label = "Presets", module = script.Parent.Tabs.PresetsTab },
}

local TAB_BAR_HEIGHT = 64 -- two rows of 30 + padding
local HEADER_HEIGHT = 34
local MODE_KEY = Constants.SETTINGS_KEY .. "_mode"
local BOT_KEY = Constants.SETTINGS_KEY .. "_botMode"

local App = {}
App.__index = App

function App.new(plugin: Plugin, widget: DockWidgetPluginGui)
	local self = setmetatable({}, App)
	self.plugin = plugin
	self.widget = widget
	self.presets = PresetStore.new(plugin)
	self.settings = self.presets:loadWorking()
	self.validation = setmetatable({}, { __mode = "k" })
	self.tabs = {}
	self.saveQueued = false
	local okMode, mode = pcall(function()
		return plugin:GetSetting(MODE_KEY)
	end)
	self.mode = if okMode and mode == "Advanced" then "Advanced" else "Easy"
	AutoFit.learnedFor = function(hairType)
		return self.presets:learnedProfile(hairType)
	end
	self.bot = BotBridge.new({
		plugin = plugin,
		presets = function()
			return self.presets
		end,
		easy = function()
			return self.easy
		end,
		settings = function()
			return self.settings
		end,
		limits = function()
			return self:limits()
		end,
		fitFor = function(acc)
			local UploadTab = require(script.Parent.Tabs.UploadTab)
			return UploadTab.deriveSettings(acc, self:fitSettings())
		end,
		onChange = function()
			if self.easy and self.easy.refresh then
				pcall(self.easy.refresh)
			end
		end,
		onStatus = function(connected, why)
			local text = if connected
				then "✓ Connected to Studio Control - the AI can see your items."
				elseif why == "permission"
					then "Studio blocked the plugin's connection to this PC. Allow it: Plugins tab > Manage Plugins > Secret Co UGC Setup > allow HTTP to 127.0.0.1."
				else "Waiting for Studio Control (SecretCoStudioControl.exe) on this PC…"
			if self.botStatusLabel then
				self.botStatusLabel.Text = text
			end
			self:status(
				if connected then "AI helper mode: connected to Studio Control" else "AI helper mode: " .. text,
				if connected then "pass" else "warn"
			)
		end,
	})
	local okBot, bot = pcall(function()
		return plugin:GetSetting(BOT_KEY)
	end)
	self.botMode = okBot and bot == true
	Theme.start()
	self:build()
	if self.botMode then
		self.bot:start()
	end
	return self
end

-- AI helper mode: share items with Studio Control on this PC (127.0.0.1 only). Remembered.
function App:setBotMode(on: boolean)
	self.botMode = on
	pcall(function()
		self.plugin:SetSetting(BOT_KEY, on)
	end)
	if on then
		self.bot:start()
	else
		self.bot:stop()
		if self.botStatusLabel then
			self.botStatusLabel.Text = "Off."
		end
	end
end

function App:build()
	local root = C.new("Frame", {
		Name = "SecretCoUGC",
		Size = UDim2.fromScale(1, 1),
		BorderSizePixel = 0,
		Parent = self.widget,
	})
	Theme.bind(root, { BackgroundColor3 = "MainBackground" })
	self.root = root
	C.setOverlayRoot(root)

	-- Header: title + Easy/Advanced switch
	local header = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, HEADER_HEIGHT),
		BorderSizePixel = 0,
		Parent = root,
	})
	Theme.bind(header, { BackgroundColor3 = "Titlebar" })
	local title = C.new("TextLabel", {
		Text = "Secret Co UGC",
		Position = UDim2.fromOffset(10, 0),
		Size = UDim2.new(1, -190, 1, 0),
		BackgroundTransparency = 1,
		FontFace = Theme.FontBold,
		TextSize = Theme.TextSize + 1,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = header,
	})
	Theme.bind(title, { TextColor3 = "MainText" })
	self.modeButton = C.button(header, "", function()
		self:setMode(if self.mode == "Easy" then "Advanced" else "Easy")
	end, { width = 170, tooltip = "Advanced tools: presets, bulk import, recolor generator, bounds, export, pricing and more." })
	self.modeButton.Position = UDim2.new(1, -176, 0, 3)

	-- Advanced view: tab bar (4 per row, two rows) + pages
	local advanced = C.new("Frame", {
		Name = "Advanced",
		Position = UDim2.fromOffset(0, HEADER_HEIGHT),
		Size = UDim2.new(1, 0, 1, -HEADER_HEIGHT),
		BackgroundTransparency = 1,
		Parent = root,
	})
	self.advanced = advanced
	local bar = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BorderSizePixel = 0,
		Parent = advanced,
	}, {
		C.new("UIGridLayout", {
			SortOrder = Enum.SortOrder.LayoutOrder,
			CellSize = UDim2.new(0.25, -2, 0, 30),
			CellPadding = UDim2.fromOffset(2, 2),
		}),
	})
	Theme.bind(bar, { BackgroundColor3 = "Titlebar" })
	self.tabBar = bar

	local content = C.new("Frame", {
		Position = UDim2.fromOffset(0, TAB_BAR_HEIGHT),
		Size = UDim2.new(1, 0, 1, -TAB_BAR_HEIGHT - 26),
		BackgroundTransparency = 1,
		Parent = advanced,
	})
	self.content = content

	-- Easy view
	local easy = C.new("Frame", {
		Name = "Easy",
		Position = UDim2.fromOffset(0, HEADER_HEIGHT),
		Size = UDim2.new(1, 0, 1, -HEADER_HEIGHT - 26),
		BackgroundTransparency = 1,
		Parent = root,
	})
	self.easyHolder = easy

	local statusBar = C.new("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, 26),
		BorderSizePixel = 0,
		Parent = root,
	})
	Theme.bind(statusBar, { BackgroundColor3 = "Titlebar" })
	self.statusLabel = C.new("TextLabel", {
		Position = UDim2.fromOffset(8, 0),
		Size = UDim2.new(1, -16, 1, 0),
		BackgroundTransparency = 1,
		FontFace = Theme.Font,
		TextSize = Theme.SmallText,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = Constants.PLUGIN_NAME .. " v" .. Constants.VERSION .. " - select a MeshPart to start",
		Parent = statusBar,
	})
	Theme.bind(self.statusLabel, { TextColor3 = "DimmedText" })

	-- Close dropdowns when clicking elsewhere
	root.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			task.defer(function()
				for _, child in root:GetChildren() do
					if child.Name == "DropdownList" then
						local pos = input.Position
						local p, s = child.AbsolutePosition, child.AbsoluteSize
						if pos.X < p.X or pos.X > p.X + s.X or pos.Y < p.Y or pos.Y > p.Y + s.Y then
							child:Destroy()
						end
					end
				end
			end)
		end
	end)

	self:buildTabs()
	self:selectTab(self.currentTab or "Setup")
	self:setMode(self.mode)
end

function App:buildEasy()
	C.clear(self.easyHolder)
	for _, c in self.easyHolder:GetChildren() do
		c:Destroy()
	end
	local page = C.page(self.easyHolder)
	page.Visible = true
	local ok, screen = pcall(function()
		return require(script.Parent.EasyScreen).build(self, page)
	end)
	if not ok then
		C.label(page, "Easy mode failed to load:\n" .. tostring(screen), { color = "Fail" })
		screen = {}
	end
	self.easy = screen
end

-- "Easy" = the one-screen flow; "Advanced" = all tabs. Remembered between sessions.
function App:setMode(mode: string)
	self.mode = mode
	if mode == "Easy" and not self.easy then
		self:buildEasy()
	end
	self.easyHolder.Visible = mode == "Easy"
	self.advanced.Visible = mode ~= "Easy"
	self.modeButton.Text = if mode == "Easy" then "Advanced tools ▸" else "◂ Back to easy mode"
	pcall(function()
		self.plugin:SetSetting(MODE_KEY, mode)
	end)
	if mode == "Easy" and self.easy and self.easy.refresh then
		task.spawn(self.easy.refresh)
	end
end

function App:buildTabs()
	C.clear(self.tabBar)
	for _, page in self.content:GetChildren() do
		page:Destroy()
	end
	self.tabs = {}
	for _, t in TAB_MODULES do
		local button = C.new("TextButton", {
			Text = t.label,
			FontFace = Theme.FontMedium,
			TextSize = Theme.SmallText,
			TextWrapped = true,
			AutoButtonColor = false,
			BorderSizePixel = 0,
			Parent = self.tabBar,
		})
		button.Activated:Connect(function()
			self:selectTab(t.id)
		end)
		local page = C.page(self.content)
		local ok, tab = pcall(function()
			return require(t.module).build(self, page)
		end)
		if not ok then
			C.label(page, "This tab failed to load:\n" .. tostring(tab), { color = "Fail" })
			tab = {}
		end
		self.tabs[t.id] = { button = button, page = page, tab = tab }
	end
end

function App:selectTab(id: string)
	self.currentTab = id
	for tid, t in self.tabs do
		local active = tid == id
		t.page.Visible = active
		Theme.bind(t.button, {
			BackgroundColor3 = if active then "MainBackground" else "Titlebar",
			TextColor3 = if active then "MainText" else "DimmedText",
		})
		if active and t.tab.refresh then
			task.spawn(t.tab.refresh)
		end
	end
end

-- Rebuild every tab from app.settings (after loading a preset).
function App:reload()
	local current = self.currentTab
	self:buildTabs()
	self:selectTab(current or "Setup")
	if self.easy then
		self.easy = nil
		if self.mode == "Easy" then
			self:buildEasy()
		end
	end
end

-- Hotkey action: validate → select next Ready item → title ready to copy.
function App:prepNext(target: TextBox?)
	local t = self.tabs.Upload
	if not (t and t.tab.prepNext) then
		return false
	end
	if self.mode == "Easy" then
		return t.tab.prepNext(target or (self.easy and self.easy.titleBox))
	end
	self:selectTab("Upload")
	return t.tab.prepNext(target)
end

function App:status(message: string, kind: string?)
	local key = if kind == "pass" then "Pass" elseif kind == "warn" then "Warn" elseif kind == "fail" then "Fail" else "DimmedText"
	Theme.bind(self.statusLabel, { TextColor3 = key })
	self.statusLabel.Text = message
	if kind == "fail" then
		warn("[Secret Co UGC] " .. message)
	end
end

-- Mark settings dirty; saved to plugin settings shortly after.
function App:changed()
	if self.saveQueued then
		return
	end
	self.saveQueued = true
	task.delay(1, function()
		self.saveQueued = false
		self.presets:saveWorking(self.settings)
	end)
end

function App:limits()
	return self.presets.limits
end

function App:fitSettings()
	return {
		typeKey = self.settings.typeKey,
		attachment = self.settings.attachment,
		bodyScale = self.settings.bodyScale,
	}
end

function App:master(): Accessory?
	return Store.getMaster(self.settings.style)
end

function App:destroy()
	self.bot:stop()
	self.presets:saveWorking(self.settings)
	Theme.stop()
	if self.root then
		self.root:Destroy()
	end
end

return App
