--[[
	End-to-end smoke test of the BUILT plugin (build/SecretCoUGCSetup.rbxm) against a mocked
	Studio. It does not prove Studio behaviour (the mocks are ours), but it executes every
	module, builds the whole UI, and clicks through the real workflow:
	  import -> master -> fit -> preview -> recolors -> thumbnail -> validate -> select next
	  -> mark uploaded -> export -> presets -> legacy SpecialMesh mode.

	Run: lune run tests/smoke   (after `rojo build -o build/SecretCoUGCSetup.rbxm`)
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local Vector3, Vector2, CFrame, Color3 = roblox.Vector3, roblox.Vector2, roblox.CFrame, roblox.Color3
local Enum = roblox.Enum

------------------------------------------------------------------------------------------------
-- Signals
------------------------------------------------------------------------------------------------
local function newSignal()
	local s = { handlers = {} }
	function s:Connect(fn)
		local h = { fn = fn, connected = true }
		table.insert(self.handlers, h)
		return {
			Disconnect = function()
				h.connected = false
			end,
		}
	end
	function s:Fire(...)
		for _, h in table.clone(self.handlers) do
			if h.connected then
				h.fn(...)
			end
		end
	end
	return s
end

------------------------------------------------------------------------------------------------
-- Fake instances
------------------------------------------------------------------------------------------------
local SUPER = {
	Part = "BasePart",
	MeshPart = "BasePart",
	Frame = "GuiObject",
	TextLabel = "GuiObject",
	TextButton = "GuiButton",
	TextBox = "GuiObject",
	ScrollingFrame = "GuiObject",
	GuiButton = "GuiObject",
	StringValue = "ValueBase",
	ObjectValue = "ValueBase",
	CFrameValue = "ValueBase",
	Script = "LuaSourceContainer",
	ModuleScript = "LuaSourceContainer",
	SpecialMesh = "DataModelMesh",
	Accessory = "Accoutrement",
}

local EVENTS = {
	Activated = true,
	MouseEnter = true,
	MouseLeave = true,
	InputBegan = true,
	FocusLost = true,
	Destroying = true,
	Changed = true,
	Click = true,
}

local DEFAULTS = {
	Part = function()
		return {
			Size = Vector3.new(4, 1, 2),
			CFrame = CFrame.new(),
			Material = Enum.Material.Plastic,
			Transparency = 0,
			Anchored = false,
		}
	end,
	MeshPart = function()
		return {
			Size = Vector3.new(1, 1, 1),
			CFrame = CFrame.new(),
			Material = Enum.Material.Plastic,
			Transparency = 0,
			MeshId = "",
			TextureID = "",
			MeshSize = Vector3.new(1, 1, 1),
			Anchored = false,
		}
	end,
	Attachment = function()
		return { CFrame = CFrame.new() }
	end,
	SpecialMesh = function()
		return {
			Scale = Vector3.new(1, 1, 1),
			VertexColor = Vector3.new(1, 1, 1),
			MeshId = "",
			TextureId = "",
			MeshType = Enum.MeshType.Head,
		}
	end,
	Accessory = function()
		return { AccessoryType = Enum.AccessoryType.Unknown }
	end,
	StringValue = function()
		return { Value = "" }
	end,
	TextBox = function()
		return { Text = "" }
	end,
	TextButton = function()
		return { Text = "" }
	end,
	TextLabel = function()
		return { Text = "" }
	end,
	Camera = function()
		return { CFrame = CFrame.new(), FieldOfView = 70 }
	end,
	SurfaceAppearance = function()
		return { ColorMap = "", NormalMap = "", RoughnessMap = "", MetalnessMap = "" }
	end,
}

local Fake = {}
local mt = {}
local allInstances = setmetatable({}, { __mode = "k" })

local function isFake(v)
	return type(v) == "table" and getmetatable(v) == mt
end

function Fake.new(className: string)
	local props = DEFAULTS[className] and DEFAULTS[className]() or {}
	props.ClassName = className
	props.Name = className
	local obj = setmetatable({
		__props = props,
		__children = {},
		__attrs = {},
		__signals = {},
		__propSignals = {},
		__parent = nil,
		__destroyed = false,
	}, mt)
	allInstances[obj] = true
	return obj
end

local Methods = {}

function Methods.IsA(self, class)
	local c = rawget(self, "__props").ClassName
	if class == "Instance" then
		return true
	end
	while c do
		if c == class then
			return true
		end
		c = SUPER[c]
	end
	return false
end
function Methods.GetChildren(self)
	return table.clone(rawget(self, "__children"))
end
function Methods.GetDescendants(self)
	local out = {}
	local function walk(x)
		for _, c in rawget(x, "__children") do
			table.insert(out, c)
			walk(c)
		end
	end
	walk(self)
	return out
end
function Methods.FindFirstChild(self, name, recursive)
	for _, c in (if recursive then Methods.GetDescendants(self) else rawget(self, "__children")) do
		if rawget(c, "__props").Name == name then
			return c
		end
	end
	return nil
end
function Methods.FindFirstChildWhichIsA(self, class, recursive)
	for _, c in (if recursive then Methods.GetDescendants(self) else rawget(self, "__children")) do
		if Methods.IsA(c, class) then
			return c
		end
	end
	return nil
end
Methods.FindFirstChildOfClass = Methods.FindFirstChildWhichIsA
function Methods.Destroy(self)
	if rawget(self, "__destroyed") then
		return
	end
	local sig = rawget(self, "__signals").Destroying
	if sig then
		sig:Fire()
	end
	for _, c in table.clone(rawget(self, "__children")) do
		Methods.Destroy(c)
	end
	self.Parent = nil
	rawset(self, "__destroyed", true)
end
function Methods.ClearAllChildren(self)
	for _, c in table.clone(rawget(self, "__children")) do
		Methods.Destroy(c)
	end
end
function Methods.Clone(self)
	local copy = Fake.new(rawget(self, "__props").ClassName)
	for k, v in rawget(self, "__props") do
		rawget(copy, "__props")[k] = v
	end
	for k, v in rawget(self, "__attrs") do
		rawget(copy, "__attrs")[k] = v
	end
	for _, c in rawget(self, "__children") do
		Methods.Clone(c).Parent = copy
	end
	return copy
end
function Methods.GetAttribute(self, k)
	return rawget(self, "__attrs")[k]
end
function Methods.SetAttribute(self, k, v)
	rawget(self, "__attrs")[k] = v
end
function Methods.GetAttributes(self)
	return table.clone(rawget(self, "__attrs"))
end
function Methods.GetPropertyChangedSignal(self, prop)
	local ps = rawget(self, "__propSignals")
	ps[prop] = ps[prop] or newSignal()
	return ps[prop]
end
function Methods.GetFullName(self)
	local parts = {}
	local cur = self
	while cur and rawget(cur, "__props").ClassName ~= "DataModel" do
		table.insert(parts, 1, rawget(cur, "__props").Name)
		cur = rawget(cur, "__parent")
	end
	return table.concat(parts, ".")
end
function Methods.IsDescendantOf(self, other)
	local cur = rawget(self, "__parent")
	while cur do
		if cur == other then
			return true
		end
		cur = rawget(cur, "__parent")
	end
	return false
end
function Methods.GetExtentsSize(_self)
	return Vector3.new(4, 5, 1)
end
function Methods.PivotTo(self, cf)
	for _, d in Methods.GetDescendants(self) do
		if Methods.IsA(d, "BasePart") then
			d.CFrame = cf * d.CFrame
		end
	end
end
function Methods.GetService(self, name)
	return self.__services[name]
end

mt.__index = function(self, key)
	if Methods[key] then
		return Methods[key]
	end
	local props = rawget(self, "__props")
	if key == "Parent" then
		return rawget(self, "__parent")
	end
	if key == "Position" and props.CFrame then
		return props.CFrame.Position
	end
	if key == "WorldCFrame" or key == "WorldPosition" then
		local parent = rawget(self, "__parent")
		local pcf = if parent and rawget(parent, "__props").CFrame then rawget(parent, "__props").CFrame else CFrame.new()
		local w = pcf * props.CFrame
		return if key == "WorldCFrame" then w else w.Position
	end
	if key == "AbsolutePosition" then
		return Vector2.new(0, 0)
	end
	if key == "AbsoluteSize" then
		return Vector2.new(300, 28)
	end
	local v = props[key]
	if v ~= nil then
		return v
	end
	if EVENTS[key] then
		local sigs = rawget(self, "__signals")
		sigs[key] = sigs[key] or newSignal()
		return sigs[key]
	end
	return Methods.FindFirstChild(self, key)
end

mt.__newindex = function(self, key, value)
	if rawget(self, "__destroyed") and key == "Parent" and value ~= nil then
		error("The Parent property of " .. tostring(rawget(self, "__props").Name) .. " is locked", 2)
	end
	if key == "Parent" then
		local old = rawget(self, "__parent")
		if old then
			local kids = rawget(old, "__children")
			local i = table.find(kids, self)
			if i then
				table.remove(kids, i)
			end
		end
		if value ~= nil then
			assert(isFake(value), "Parent must be an instance")
			table.insert(rawget(value, "__children"), self)
		end
		rawset(self, "__parent", value)
		return
	end
	if key == "Position" and rawget(self, "__props").CFrame then
		local cf = rawget(self, "__props").CFrame
		rawget(self, "__props").CFrame = CFrame.new(value) * cf.Rotation
	else
		rawget(self, "__props")[key] = value
	end
	local ps = rawget(self, "__propSignals")[key]
	if ps then
		ps:Fire()
	end
end
mt.__tostring = function(self)
	return rawget(self, "__props").Name
end

------------------------------------------------------------------------------------------------
-- Services & globals
------------------------------------------------------------------------------------------------
local warnings = {}
local prints = {} -- captured print() output from the plugin

local game = Fake.new("DataModel")
local Workspace = Fake.new("Workspace")
Workspace.Name = "Workspace"
Workspace.Parent = game
local camera = Fake.new("Camera")
camera.Parent = Workspace
Workspace.CurrentCamera = camera
local ServerStorage = Fake.new("ServerStorage")
ServerStorage.Name = "ServerStorage"
ServerStorage.Parent = game

local selection = {}
local Selection = {
	SelectionChanged = newSignal(),
	Get = function()
		return table.clone(selection)
	end,
	Set = function(_, list)
		selection = table.clone(list)
		-- fire on next "tick" like Studio does, synchronously here
	end,
}

local recordings = 0
local ChangeHistoryService = {
	TryBeginRecording = function(_, _name)
		recordings += 1
		return "rec" .. recordings
	end,
	FinishRecording = function() end,
	SetWaypoint = function() end,
}

local function makeRig()
	local rig = Fake.new("Model")
	rig.Name = "Rig"
	local humanoid = Fake.new("Humanoid")
	humanoid.Parent = rig
	local head = Fake.new("Part")
	head.Name = "Head"
	head.Size = Vector3.new(1.2, 1.2, 1.2)
	head.CFrame = CFrame.new(0, 4.5, 0)
	head.Parent = rig
	for name, pos in { HairAttachment = Vector3.new(0, 0.6, 0), HatAttachment = Vector3.new(0, 0.6, 0), FaceFrontAttachment = Vector3.new(0, 0, -0.6) } do
		local a = Fake.new("Attachment")
		a.Name = name
		a.CFrame = CFrame.new(pos)
		a.Parent = head
	end
	return rig
end

local Players = {
	CreateHumanoidModelFromDescription = function(_, desc, rigType)
		assert(rigType == Enum.HumanoidRigType.R15, "expected R15")
		assert(desc ~= nil, "expected a HumanoidDescription")
		return makeRig()
	end,
}

local assetReads = { mesh = 0, image = 0 }
local AssetService = {
	CreateEditableMeshAsync = function(_, _content)
		assetReads.mesh += 1
		local faces = table.create(3200, 0)
		return {
			GetFaces = function()
				return faces
			end,
			Destroy = function() end,
		}
	end,
	CreateEditableImageAsync = function(_, _content)
		assetReads.image += 1
		return { Size = Vector2.new(1024, 1024), Destroy = function() end }
	end,
}

rawset(game, "__services", {
	Workspace = Workspace,
	ServerStorage = ServerStorage,
	Selection = Selection,
	ChangeHistoryService = ChangeHistoryService,
	Players = Players,
	AssetService = AssetService,
	RunService = {
		IsRunning = function()
			return false
		end,
	},
})

local themeChanged = newSignal()
local studioSettings = {
	Studio = {
		ThemeChanged = themeChanged,
		Theme = {
			GetColor = function(_, guide, _modifier)
				assert(guide ~= nil, "unknown StudioStyleGuideColor")
				return Color3.fromRGB(46, 46, 46)
			end,
		},
	},
}

-- plugin
local settingsStore = {}
local widget = Fake.new("DockWidgetPluginGui")
widget.Enabled = false
local toolbarButton = { Click = newSignal(), active = false }
function toolbarButton:SetActive(v)
	self.active = v
end
local openedScripts = {}
local pluginObj = {
	Unloading = newSignal(),
	CreateToolbar = function(_, _name)
		return {
			CreateButton = function()
				return toolbarButton
			end,
		}
	end,
	CreateDockWidgetPluginGui = function()
		return widget
	end,
	GetSetting = function(_, k)
		return settingsStore[k]
	end,
	SetSetting = function(_, k, v)
		settingsStore[k] = v
	end,
	OpenScript = function(_, s)
		table.insert(openedScripts, s)
	end,
}

local InstanceLib = {
	new = function(className, parent)
		local i = Fake.new(className)
		if parent then
			i.Parent = parent
		end
		return i
	end,
}

local function fakeTypeof(v)
	if isFake(v) then
		return "Instance"
	end
	return typeof(v)
end

------------------------------------------------------------------------------------------------
-- Module loader over the built model
------------------------------------------------------------------------------------------------
local modelFile = "build/SecretCoUGCSetup.rbxm"
local tree = roblox.deserializeModel(fs.readFile(modelFile))
local rootScript = tree[1]
assert(rootScript.ClassName == "Script", "root should be the plugin Script")

local cache = {}
local loading = {}
local makeEnv

local function requireModule(inst)
	if cache[inst] ~= nil then
		return cache[inst]
	end
	assert(inst.ClassName == "ModuleScript", "require of non-module " .. inst:GetFullName())
	assert(not loading[inst], "circular require: " .. inst:GetFullName())
	loading[inst] = true
	local chunk = luau.load(inst.Source, { debugName = inst:GetFullName(), environment = makeEnv(inst) })
	local result = chunk()
	loading[inst] = nil
	cache[inst] = result
	return result
end

function makeEnv(scriptInst)
	return {
		script = scriptInst,
		require = requireModule,
		game = game,
		workspace = Workspace,
		plugin = pluginObj,
		settings = function()
			return studioSettings
		end,
		warn = function(...)
			local msg = table.concat(table.pack(...) :: any, " ")
			table.insert(warnings, msg)
		end,
		print = function(...)
			table.insert(prints, table.concat(table.pack(...) :: any, " "))
		end,
		_prints = prints,
		typeof = fakeTypeof,
		task = {
			spawn = function(fn, ...)
				fn(...)
			end,
			defer = function(fn, ...)
				fn(...)
			end,
			delay = function(_, fn, ...)
				fn(...)
			end,
		},
		Instance = InstanceLib,
		Vector3 = Vector3,
		Vector2 = Vector2,
		CFrame = CFrame,
		Color3 = Color3,
		UDim = roblox.UDim,
		UDim2 = roblox.UDim2,
		Enum = Enum,
		Font = roblox.Font,
		Content = {
			fromUri = function(uri)
				return { Uri = uri }
			end,
		},
		DockWidgetPluginGuiInfo = {
			new = function(...)
				return { ... }
			end,
		},
	}
end

------------------------------------------------------------------------------------------------
-- Test helpers
------------------------------------------------------------------------------------------------
local failures = 0
local checks = 0
local function check(cond, msg)
	checks += 1
	if not cond then
		failures += 1
		print("  FAIL: " .. msg)
	else
		print("  ok   " .. msg)
	end
end

local function findGui(pred)
	for _, d in Methods.GetDescendants(widget) do
		if pred(d) then
			return d
		end
	end
	return nil
end

local function button(text)
	local b = findGui(function(d)
		return Methods.IsA(d, "TextButton") and d.Text == text
	end)
	assert(b, "button not found: " .. text)
	return b
end

local function click(text)
	local before = #warnings
	button(text).Activated:Fire()
	for i = before + 1, #warnings do
		print("    warn: " .. warnings[i])
	end
end

local function textboxWithPlaceholder(ph)
	return findGui(function(d)
		return Methods.IsA(d, "TextBox") and d.PlaceholderText == ph
	end)
end

local function statusText()
	local root = Methods.FindFirstChild(widget, "SecretCoUGC")
	for _, d in Methods.GetDescendants(root) do
		if Methods.IsA(d, "TextLabel") and string.find(d.Text, "", 1, true) and rawget(d, "__parent") and rawget(rawget(d, "__parent"), "__props").ClassName == "Frame" then
			-- status label is the only TextLabel directly inside the bottom bar with TextTruncate
			if d.TextTruncate == Enum.TextTruncate.AtEnd and d.Size == roblox.UDim2.new(1, -16, 1, 0) then
				return d.Text
			end
		end
	end
	return "?"
end

------------------------------------------------------------------------------------------------
-- Scenario
------------------------------------------------------------------------------------------------
print("Loading plugin…")
local mainChunk = luau.load(rootScript.Source, { debugName = "init", environment = makeEnv(rootScript) })
mainChunk()

widget.Enabled = true -- fires the Enabled property signal -> App.new
check(toolbarButton.active, "toolbar button active when widget opens")
local root = Methods.FindFirstChild(widget, "SecretCoUGC")
check(root ~= nil, "UI root built")
local tabErrors = findGui(function(d)
	return Methods.IsA(d, "TextLabel") and string.find(d.Text, "failed to load", 1, true) ~= nil
end)
check(tabErrors == nil, "all tabs built" .. (if tabErrors then (": " .. tabErrors.Text) else ""))

-- 1. Imported mesh, as the 3D importer leaves it (Model > MeshPart + junk)
local model = Fake.new("Model")
model.Name = "WavyBob_Import"
model.Parent = Workspace
local mesh = Fake.new("MeshPart")
mesh.Name = "WavyBob"
mesh.Size = Vector3.new(2.6, 2.4, 2.5)
mesh.MeshSize = Vector3.new(26, 24, 25)
mesh.CFrame = CFrame.new(10, 3, 0)
mesh.MeshId = "rbxassetid://1111"
mesh.TextureID = "rbxassetid://2222"
mesh.Material = Enum.Material.SmoothPlastic
mesh.Parent = model
local weld = Fake.new("WeldConstraint")
weld.Parent = mesh
selection = { model }

print("\n[Setup]")
local styleBox = textboxWithPlaceholder("e.g. Wavy Bob")
styleBox.Text = "Wavy Bob"
click("Make master from selection")
local rootFolder = Methods.FindFirstChild(Workspace, "SecretCo UGC")
check(rootFolder ~= nil, "root folder created")
local master = rootFolder and Methods.FindFirstChild(rootFolder, "Wavy Bob", true)
master = master and Methods.FindFirstChild(Methods.FindFirstChild(master, "_Master"), "Wavy Bob")
check(master ~= nil and Methods.IsA(master, "Accessory"), "master Accessory exists")
local handle = master and master.Handle
check(handle ~= nil and handle.ClassName == "MeshPart", "Handle is the MeshPart")
check(handle and handle.Material == Enum.Material.Plastic, "material forced to Plastic")
check(handle and handle.HairAttachment ~= nil, "HairAttachment created")
check(handle and handle.AvatarPartScaleType and handle.AvatarPartScaleType.Value == "Classic", "AvatarPartScaleType = Classic")
check(handle and Methods.FindFirstChild(handle, "WeldConstraint") == nil, "importer weld stripped")
check(master and master.AccessoryType == Enum.AccessoryType.Hair, "AccessoryType = Hair")
check(model.Parent == nil, "empty importer Model removed")
check(selection[1] == master, "master selected")

local Fitter = requireModule(rootScript.Studio.Fitter)
local fs1 = { typeKey = "Hair", attachment = "HairAttachment", bodyScale = "Classic" }
local inside = Fitter.check(master, fs1)
check(inside == true, "master centered inside Classic hair bounds")

-- Oversize it, then Fit inside bounds
for _ = 1, 10 do
	click("Scale +5%")
end
check(Fitter.check(master, fs1) == false, "scaled-up master is outside bounds")
click("Fit inside bounds")
check(Fitter.check(master, fs1) == true, "Fit inside bounds brings it back inside")
local sizeBefore = handle.Size
click("Up ↑")
click("Yaw +")
check(handle.Size == sizeBefore, "nudge/rotate keep size")

click("Show preview")
local rig = Methods.FindFirstChild(Workspace, "SecretCo UGC Preview")
check(rig ~= nil, "preview rig created")
check(rig and Methods.FindFirstChild(rig, "PreviewItem") ~= nil, "rig wears a preview clone")
check(rig and Methods.FindFirstChild(rig, "BoundsBox") ~= nil, "bounds box drawn")
click("Apply preview placement")
check(Fitter.check(master, fs1) ~= nil, "placement read back from preview")
check(Fitter.check(master, fs1) == false, "rotating a tightly fitted item pushes it out (validation must catch this)")
click("Fit inside bounds")
check(Fitter.check(master, fs1) == true, "re-fit after rotating")
click("Save fit to settings")

-- Body scale change -> Normal box is smaller; Fit again
print("\n[Recolors]")
local colorsBox = findGui(function(d)
	return Methods.IsA(d, "TextBox") and d.MultiLine and string.find(d.PlaceholderText, "Black=rbxassetid", 1, true) ~= nil
end)
colorsBox.Text = "Black=rbxassetid://9001\nDark Brown = 9002\nPink: https://create.roblox.com/store/asset/9003/Pink\nbad line"
click("Generate / update recolors")
check(string.find(statusText(), "Fix the color list", 1, true) ~= nil, "bad color line blocks generation: " .. statusText())
colorsBox.Text = "Black=rbxassetid://9001\nDark Brown = 9002\nPink: https://create.roblox.com/store/asset/9003/Pink"
click("Generate / update recolors")
local Store = requireModule(rootScript.Studio.Store)
local items = Store.listItems()
check(#items == 3, "3 recolors created (got " .. #items .. ")")
check(items[1] and items[1].accessory.Name == "Wavy Bob Hair (Black)", "templated name: " .. tostring(items[1] and items[1].accessory.Name))
check(items[2] and items[2].accessory.Handle.TextureID == "rbxassetid://9002", "texture applied to Dark Brown")
check(items[3] and items[3].color == "Pink", "color meta stored")
local desc = items[1] and Store.getMeta(items[1].wrapper, "Description")
check(type(desc) == "string" and string.find(desc, "Secret Co", 1, true) ~= nil, "description rendered")
check(items[1] and next(Methods.GetAttributes(items[1].accessory)) == nil, "no attributes on the Accessory itself")
check(items[1] and Methods.FindFirstChild(items[1].accessory, "ThumbnailConfiguration") ~= nil, "thumbnail config on recolor")
-- idempotent re-run
click("Generate / update recolors")
items = Store.listItems()
check(#items == 3, "re-generate updates in place (still 3)")

print("\n[Thumbnail]")
click("Apply preset to all items in this style")
local cfg = items[1].accessory.ThumbnailConfiguration
check(cfg and cfg.ThumbnailCameraTarget.Value == items[1].accessory.Handle, "camera target points at own Handle")
local rel1 = cfg.ThumbnailCameraValue.Value
local rel2 = items[2].accessory.ThumbnailConfiguration.ThumbnailCameraValue.Value
check((rel1.Position - rel2.Position).Magnitude < 1e-4, "identical relative camera for every recolor")
selection = { items[1].accessory }
click("Copy selected item's thumbnail to all in style")
check(items[2].accessory.ThumbnailConfiguration.ThumbnailCameraTarget.Value == items[2].accessory.Handle, "copied config re-pointed to target's Handle")
click("Look through selected")
check((camera.CFrame.Position - (items[1].accessory.Handle.CFrame * rel1).Position).Magnitude < 1e-4, "viewport moved to thumbnail camera")
click("Restore camera")

print("\n[Validate & Upload]")
click("Validate all")
check(assetReads.mesh > 0 and assetReads.image > 0, "mesh/texture read via AssetService")
check(string.find(statusText(), "3 ready", 1, true) ~= nil, "all 3 ready: " .. statusText())
selection = {}
click("Select next ready")
check(selection[1] == items[1].accessory, "Select next -> first item")
click("Select next ready")
check(selection[1] == items[2].accessory, "Select next -> second item")
click("Mark uploaded")
local uploadedCount = 0
for _, e in Store.listItems() do
	if Store.getMeta(e.wrapper, "Uploaded") then
		uploadedCount += 1
	end
end
check(uploadedCount == 1, "one item marked uploaded")
click("Build export")
local exportBox = textboxWithPlaceholder("Click Build export, then Ctrl+A, Ctrl+C")
check(string.find(exportBox.Text, "Name: Wavy Bob Hair (Dark Brown)", 1, true) ~= nil, "export lists names")
check(string.find(exportBox.Text, "Price: 65 Robux", 1, true) ~= nil, "export has default price 65")
click("Open as script")
check(#openedScripts == 1 and string.find(openedScripts[1].Source, "Wavy Bob Hair (Pink)", 1, true) ~= nil, "export opened as script")

-- Uploaded items are skipped on regenerate
click("Generate / update recolors")
check(string.find(statusText(), "1 skipped", 1, true) ~= nil, "uploaded item skipped on regenerate: " .. statusText())
items = Store.listItems()

-- A broken item is caught
local broken = items[3].accessory
local extra = Fake.new("Part")
extra.Parent = broken
local scr = Fake.new("Script")
scr.Parent = broken.Handle
click("Validate all")
check(string.find(statusText(), "1 need fixes", 1, true) ~= nil, "broken item needs fix: " .. statusText())

print("\n[Presets]")
click("Save preset")
local saved = settingsStore["SecretCoUGCSetup_v1"]
check(saved and saved.presets["Wavy Bob"] ~= nil, "preset saved via plugin:SetSetting")
check(saved and saved.presets["Wavy Bob"].fit.size ~= nil, "preset includes the saved fit")
click("Load")
check(findGui(function(d)
	return Methods.IsA(d, "TextBox") and d.Text == "Wavy Bob"
end) ~= nil, "loading preset rebuilds UI with its values")

print("\n[Legacy SpecialMesh mode]")
click("Part + SpecialMesh")
broken:Destroy()
Methods.Destroy(items[3].wrapper)
click("Generate / update recolors")
local legacy
for _, e in Store.listItems() do
	if e.color == "Pink" then
		legacy = e.accessory
	end
end
check(legacy and legacy.Handle.ClassName == "Part", "legacy Handle is a Part")
local sm = legacy and Methods.FindFirstChildWhichIsA(legacy.Handle, "SpecialMesh")
check(sm and sm.MeshId == "rbxassetid://1111" and sm.TextureId == "rbxassetid://9003", "SpecialMesh has mesh + texture")
check(sm and math.abs(sm.Scale.X - legacy.Handle.Size.X / 26) < 1e-6, "SpecialMesh.Scale = Size / MeshSize")
check(legacy and legacy.Handle.HairAttachment ~= nil, "attachment carried over")

-- Validation of the legacy item via the selection button
selection = { legacy }
click("Validate selection (any accessory)")
check(string.find(statusText(), "0 fail", 1, true) ~= nil, "legacy item validates: " .. statusText())

print("\n[Theme + unload]")
themeChanged:Fire()
pluginObj.Unloading:Fire()
check(settingsStore["SecretCoUGCSetup_v1_working"] ~= nil, "working settings persisted on unload")

local unexpected = {}
for _, w in warnings do
	table.insert(unexpected, w)
end
print(string.format("\n%d checks, %d failed, %d warn() calls", checks, failures, #warnings))
for _, w in unexpected do
	print("  warn: " .. w)
end
process.exit(if failures == 0 then 0 else 1)
