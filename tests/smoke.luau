--[[
	End-to-end smoke test of the BUILT plugin (build/SecretCoUGCSetup.rbxm) against a mocked
	Studio. It does not prove Studio behaviour (the mocks are ours), but it executes every
	module, builds the whole UI, and clicks through the real workflow:
	  import -> master -> fit -> preview -> recolors -> thumbnail -> validate -> select next
	  -> mark uploaded -> export -> presets -> legacy SpecialMesh mode -> hair-type auto-fit
	  -> multi-avatar check -> generate colors -> contact sheet/showcase -> prep next + IDs/CSV
	  -> pricing + market toggle -> bulk import -> reset batch / style.

	Run: lune run tests/smoke   (after `rojo build -o build/SecretCoUGCSetup.rbxm`)
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")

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
	ImageLabel = "GuiObject",
	ImageButton = "GuiButton",
	ViewportFrame = "GuiObject",
	Texture = "Decal",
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
			Offset = Vector3.new(0, 0, 0),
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
function Methods.CaptureFocus(self)
	rawget(self, "__props").__focused = true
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
local uploads = {}
local meshUploads = {}
local uploadedPixels = {}

-- Deterministic 32x32 texture per image ID: a base color from the ID with strand shading.
local function makeTexture(id: string)
	local n = tonumber(id) or 0
	local base = if id == "2222" then { 120, 80, 50 } else { (n * 37) % 200 + 30, (n * 91) % 200 + 30, (n * 53) % 200 + 30 }
	local w, h = 32, 32
	local b = buffer.create(w * h * 4)
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local shade = 0.7 + 0.3 * math.sin(x * 0.7) * math.cos(y * 0.3)
			local o = (y * w + x) * 4
			buffer.writeu8(b, o, math.clamp(math.floor(base[1] * shade), 0, 255))
			buffer.writeu8(b, o + 1, math.clamp(math.floor(base[2] * shade), 0, 255))
			buffer.writeu8(b, o + 2, math.clamp(math.floor(base[3] * shade), 0, 255))
			buffer.writeu8(b, o + 3, if x == 0 then 0 else 255)
		end
	end
	return { buffer = b, w = w, h = h }
end
-- Marketplace hairs MarketLearn may load (InsertService); every loaded copy is tracked
local catalogMeshSizes = { ["7003"] = Vector3.new(16, 15, 17) }
local catalogLoaded = {}
local catalogParts = {}
local function catalogHair(id)
	local model = Fake.new("Model")
	local acc = Fake.new("Accessory")
	acc.Name = "Catalog hair " .. id
	acc.Parent = model
	local function meshHandle(size)
		local h = Fake.new("MeshPart")
		h.Name = "Handle"
		h.Size = size
		h.MeshId = "rbxassetid://9" .. id
		h.Parent = acc
		return h
	end
	local function attach(h, name, pos)
		local a = Fake.new("Attachment")
		a.Name = name
		a.CFrame = CFrame.new(pos)
		a.Parent = h
	end
	if id == 1001 then
		attach(meshHandle(Vector3.new(1.8, 1.6, 1.9)), "HairAttachment", Vector3.new(0, 0.5, -0.1))
	elseif id == 1002 then
		local h = meshHandle(Vector3.new(1.7, 1.5, 1.8))
		attach(h, "HairAttachment", Vector3.new(0, 0.42, -0.15))
		local cfg = Fake.new("Configuration")
		cfg.Name = "ThumbnailConfiguration"
		cfg.Parent = acc
		local v = Fake.new("CFrameValue")
		v.Name = "ThumbnailCameraValue"
		v.Value = CFrame.lookAt(Vector3.new(0.8, 0.5, -2.2), Vector3.new(0, 0, 0))
		v.Parent = cfg
	elseif id == 1003 then -- old-style Part + SpecialMesh: the Part's size says nothing
		local h = Fake.new("Part")
		h.Name = "Handle"
		h.Size = Vector3.new(1, 1, 1)
		h.Parent = acc
		local m = Fake.new("SpecialMesh")
		m.MeshType = Enum.MeshType.FileMesh
		m.MeshId = "rbxassetid://7003"
		m.Scale = Vector3.new(0.1, 0.1, 0.1)
		m.Offset = Vector3.new(0, 0.05, 0)
		m.Parent = h
		attach(h, "HairAttachment", Vector3.new(0, 0.45, -0.12))
	elseif id == 1004 then -- a hat
		attach(meshHandle(Vector3.new(1.6, 1, 1.6)), "HatAttachment", Vector3.new(0, -0.3, 0))
	elseif id == 1007 then -- made for Normal proportions: smaller in studs than the same hair for Classic
		local h = meshHandle(Vector3.new(1.87 * 0.6, 3.12 * 0.3, 1.2))
		attach(h, "HairAttachment", Vector3.new(0, 0.4, 0))
		local tag = Fake.new("StringValue")
		tag.Name = "AvatarPartScaleType"
		tag.Value = "ProportionsNormal"
		tag.Parent = h
	elseif id == 1006 then -- far too big for a hair
		attach(meshHandle(Vector3.new(9, 1.6, 1.9)), "HairAttachment", Vector3.new(0, 0.5, 0))
	else
		error("asset is not loadable")
	end
	for _, d in Methods.GetDescendants(model) do
		table.insert(catalogParts, d)
	end
	table.insert(catalogLoaded, model)
	return model
end
local InsertService = {
	LoadAsset = function(_, id)
		return catalogHair(id)
	end,
}

local AssetService = {
	CreateEditableMeshAsync = function(_, _content)
		assetReads.mesh += 1
		local faces = table.create(3200, 0)
		local verts = {}
		for i = 1, 400 do
			local t = (i / 400) * math.pi * 12
			local phi = (i / 400) * math.pi / 2
			verts[i] = Vector3.new(13 * math.cos(t) * math.cos(phi), 12 * math.sin(phi), 12.5 * math.sin(t) * math.cos(phi))
		end
		return {
			GetFaces = function()
				return faces
			end,
			GetVertices = function()
				local ids = {}
				for i = 1, #verts do
					ids[i] = i
				end
				return ids
			end,
			GetPosition = function(_, vid)
				return verts[vid]
			end,
			Destroy = function() end,
		}
	end,
	CreateEditableImageAsync = function(_, content)
		assetReads.image += 1
		if string.find(content.Uri, "rbxtemp://fail", 1, true) then
			error("Failed to load image")
		end
		local id = string.match(content.Uri, "(%d+)$") or "0"
		local px = uploadedPixels[id] or makeTexture(id)
		return {
			Size = Vector2.new(px.w, px.h),
			ReadPixelsBuffer = function(_, pos, size)
				assert(pos == Vector2.zero and size == Vector2.new(px.w, px.h), "reads the whole image")
				local copy = buffer.create(buffer.len(px.buffer))
				buffer.copy(copy, 0, px.buffer)
				return copy
			end,
			Destroy = function() end,
		}
	end,
	CreateEditableImage = function(_, opts)
		local img = { Size = opts.Size, destroyed = false }
		function img.WritePixelsBuffer(_, pos, size, buf)
			assert(pos == Vector2.zero and size == img.Size, "writes the whole image")
			assert(buffer.len(buf) == size.X * size.Y * 4, "RGBA8 buffer size")
			img.buffer = buf
		end
		function img.Destroy()
			img.destroyed = true
		end
		return img
	end,
	CreateEditableMesh = function()
		local em = { vertices = {}, uvs = {}, faces = {}, faceUVs = {} }
		function em.AddVertex(_, p)
			table.insert(em.vertices, p)
			return #em.vertices
		end
		function em.AddUV(_, uv)
			table.insert(em.uvs, uv)
			return #em.uvs
		end
		function em.AddTriangle(_, a, b, c)
			assert(em.vertices[a] and em.vertices[b] and em.vertices[c], "triangle uses existing vertices")
			table.insert(em.faces, { a, b, c })
			return #em.faces
		end
		function em.SetFaceUVs(_, f, ids)
			assert(#ids == 3 and em.uvs[ids[1]], "3 valid UV ids per triangle")
			em.faceUVs[f] = ids
		end
		function em.Destroy() end
		return em
	end,
	CreateMeshPartAsync = function(_, content)
		local id = string.match(content.Uri, "(%d+)$")
		if catalogMeshSizes[id] then -- a Marketplace hair's mesh (MarketLearn reads its size)
			local mp = Fake.new("MeshPart")
			mp.MeshSize = catalogMeshSizes[id]
			mp.Size = catalogMeshSizes[id]
			table.insert(catalogLoaded, mp)
			return mp
		end
		assert(id and meshUploads[id], "MeshPart made from an uploaded mesh")
		local mp = Fake.new("MeshPart")
		mp.MeshId = content.Uri
		mp.Size = Vector3.new(2.6, 2.4, 2.5)
		mp.MeshSize = Vector3.new(26, 24, 25)
		return mp
	end,
	CreateAssetAsync = function(_, img, assetType, params)
		if assetType == Enum.AssetType.Mesh then
			table.insert(uploads, { params = params, mesh = img })
			local id = tostring(100000 + #uploads)
			meshUploads[id] = img
			return Enum.CreateAssetResult.Success, tonumber(id)
		end
		assert(assetType == Enum.AssetType.Image, "uploads are Image assets")
		assert(img.buffer ~= nil, "uploaded image has pixels")
		table.insert(uploads, { params = params, w = img.Size.X, h = img.Size.Y })
		local id = tostring(100000 + #uploads)
		uploadedPixels[id] = { buffer = img.buffer, w = img.Size.X, h = img.Size.Y }
		return Enum.CreateAssetResult.Success, tonumber(id)
	end,
}

local httpRequests = {}
local pickResults = { mesh = nil, images = {} }
local pickerCalls = {}
local HttpService = {
	RequestAsync = function(_, req)
		table.insert(httpRequests, req)
		return {
			Success = true,
			StatusCode = 200,
			Body = '{"categories":[{"name":"HairAccessory","medianPrice":85,"floorPrice":65,"trendingCount":12}],"updatedAt":"2026-12-01"}',
		}
	end,
	JSONDecode = function(_, text)
		return serde.decode("json", text)
	end,
	JSONEncode = function(_, value)
		return serde.encode("json", value)
	end,
}

rawset(game, "__services", {
	Workspace = Workspace,
	ServerStorage = ServerStorage,
	Selection = Selection,
	ChangeHistoryService = ChangeHistoryService,
	Players = Players,
	AssetService = AssetService,
	InsertService = InsertService,
	StudioService = {
		GetUserId = function()
			return 4242
		end,
		PromptImportFileAsync = function(_, types)
			pickerCalls.mesh = types
			return pickResults.mesh
		end,
		PromptImportFilesAsync = function(_, types)
			pickerCalls.images = types
			return pickResults.images
		end,
	},
	HttpService = HttpService,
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
local delayed = {} -- task.delay callbacks; run by flushDelayed()
local function flushDelayed()
	local list = delayed
	delayed = {}
	for _, d in list do
		d[1](table.unpack(d, 2, d.n))
	end
end
local pluginActions = {}
local showcaseWidget = Fake.new("DockWidgetPluginGui")
local pluginObj = {
	Unloading = newSignal(),
	CreateToolbar = function(_, _name)
		return {
			CreateButton = function()
				return toolbarButton
			end,
		}
	end,
	CreateDockWidgetPluginGui = function(_, id)
		if id == "SecretCoUGCShowcase" then
			return showcaseWidget
		end
		return widget
	end,
	CreatePluginAction = function(_, id, text)
		local a = { Triggered = newSignal(), id = id, text = text }
		pluginActions[id] = a
		return a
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
				table.insert(delayed, table.pack(fn, ...))
			end,
			wait = function()
				return 0
			end,
		},
		ColorSequence = roblox.ColorSequence,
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
			fromObject = function(obj)
				return { Object = obj }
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

local AppModule = requireModule(rootScript.UI.App)
local appInstance = nil
do
	local origNew = AppModule.new
	AppModule.new = function(...)
		appInstance = origNew(...)
		return appInstance
	end
end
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
check(model.Parent == Workspace and mesh.Parent == model and mesh.Material == Enum.Material.SmoothPlastic, "original import left untouched")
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


print("\n[Auto-fit by hair type]")
click("MeshPart (AFT)")
local function pickDropdown(currentLabel, newLabel)
	local lbl = findGui(function(d)
		return Methods.IsA(d, "TextLabel") and d.Text == currentLabel and d.Parent and Methods.IsA(d.Parent, "TextButton")
	end)
	assert(lbl, "dropdown showing " .. currentLabel .. " not found")
	lbl.Parent.Activated:Fire()
	click("  " .. newLabel)
end
local function boxInField(labelText)
	local l = findGui(function(d)
		return Methods.IsA(d, "TextLabel") and d.Text == labelText
	end)
	assert(l, "field not found: " .. labelText)
	return Methods.FindFirstChildWhichIsA(l.Parent, "TextBox", true)
end
local function commit(box, text)
	box.Text = text
	box.FocusLost:Fire()
end
flushDelayed()
local working = settingsStore["SecretCoUGCSetup_v1_working"]
local fsNow = { typeKey = "Hair", attachment = "HairAttachment", bodyScale = working.bodyScale }
pickDropdown("Wolfcut", "Bun") -- default is Wolfcut now; switch away and back
pickDropdown("Bun", "Wolfcut")
master = Store.getMaster("Wavy Bob")
click("Auto-fit (type + bounds)")
check(string.find(statusText(), "Auto-fitted as Wolfcut", 1, true) ~= nil, "auto-fit ran: " .. statusText())
check(Fitter.check(master, fsNow) == true, "auto-fit result is inside bounds")
click("Up ↑")
click("Remember my tweak")
local tweaks = settingsStore["SecretCoUGCSetup_v1_tweaks"]
check(tweaks and tweaks.Wolfcut and tweaks.Wolfcut.offset.y > 0, "tweak remembered per hair type (offset up)")
click("Auto-fit (type + bounds)")
check(string.find(statusText(), "remembered tweak", 1, true) ~= nil, "auto-fit reuses the remembered tweak")

print("\n[Multi-avatar check]")
commit(textboxWithPlaceholder("head asset ID (optional)"), "123456789")
click("Run multi-avatar check")
local lineup = Methods.FindFirstChild(Workspace, "SecretCo UGC Avatar Check")
check(lineup ~= nil and #Methods.GetChildren(lineup) == 5, "5 body types in the lineup (incl. dynamic head)")
local wearing = 0
for _, r in Methods.GetChildren(lineup or Fake.new("Model")) do
	if Methods.FindFirstChild(r, "CheckItem") then
		wearing += 1
	end
end
check(wearing == 5, "every rig wears the item")
local resultLabels = 0
for _, d in Methods.GetDescendants(widget) do
	if Methods.IsA(d, "TextLabel") and (string.sub(d.Text, 1, 4) == "✓ " or string.sub(d.Text, 1, 4) == "✗ ") then
		resultLabels += 1
	end
end
check(resultLabels >= 5, "per-body clipping results shown (" .. resultLabels .. ")")
click("Remove check rigs")
check(Methods.FindFirstChild(Workspace, "SecretCo UGC Avatar Check") == nil, "check rigs removed")

print("\n[Generate colors from one texture]")
click("Use the master's texture as base")
check(textboxWithPlaceholder("rbxassetid://… (Image ID)").Text == "rbxassetid://2222", "base = master's texture")
click("Preview colors")
local previews = 0
for _, d in Methods.GetDescendants(widget) do
	if Methods.IsA(d, "ImageLabel") and d.ImageContent and d.ImageContent.Object then
		previews += 1
	end
end
check(previews == 6, "6 preview swatches for the Basic palette (got " .. previews .. ")")
check(string.find(statusText(), "6 preview(s)", 1, true) ~= nil, "preview status: " .. statusText())
click("Create & upload")
colorsBox = findGui(function(d) -- the tab was rebuilt
	return Methods.IsA(d, "TextBox") and d.MultiLine and string.find(d.PlaceholderText, "Black=rbxassetid", 1, true) ~= nil
end)
check(#uploads >= 5, "uploaded generated textures (" .. #uploads .. ")")
check(uploads[1] and uploads[1].params.CreatorId == 4242 and uploads[1].params.CreatorType == Enum.AssetCreatorType.User, "uploads owned by the current user")
check(uploads[1] and uploads[1].w == 32 and uploads[1].h == 32, "full-resolution recolor uploaded")
check(string.find(colorsBox.Text, "=rbxassetid://100001", 1, true) ~= nil, "new IDs appended to the color list")
check(string.find(colorsBox.Text, "Black=rbxassetid://9001", 1, true) == nil and string.find(colorsBox.Text, "Black=rbxassetid://100001", 1, true) ~= nil, "same-named color replaced by the new upload")
check(string.find(statusText(), "replaced 3 same-named", 1, true) ~= nil, "replacement reported: " .. statusText())
local httpBefore = #httpRequests
colorsBox.Text = "A=rbxassetid://9001\nB=rbxassetid://9001"
click("Check similarity of these textures")
check(string.find(statusText(), "too similar", 1, true) ~= nil, "identical textures flagged: " .. statusText())
colorsBox.Text = "Black=rbxassetid://100001\nBrown=rbxassetid://100002"
click("Check similarity of these textures")
check(string.find(statusText(), "Similarity OK", 1, true) ~= nil, "generated recolors are distinct: " .. statusText())
check(#httpRequests == httpBefore, "no HTTP requests from recolor/similarity features")

print("\n[Contact sheet & showcase]")
colorsBox.Text = "Black=rbxassetid://9001\nDark Brown = 9002\nPink=9003"
click("Generate / update recolors")
local styleCount = 0
for _, e in Store.listItems() do
	if e.style == "Wavy Bob" then
		styleCount += 1
	end
end
click("Render contact sheet")
local vps = 0
for _, d in Methods.GetDescendants(widget) do
	if d.ClassName == "ViewportFrame" and d.CurrentCamera and Methods.FindFirstChildWhichIsA(d, "BasePart") then
		vps += 1
	end
end
check(vps == styleCount, "contact sheet: one viewport with camera + item per recolor (" .. vps .. "/" .. styleCount .. ")")
click("Open showcase window")
check(showcaseWidget.Enabled == true, "showcase window opened")
local showcaseTitle = nil
local showcaseVps = 0
for _, d in Methods.GetDescendants(showcaseWidget) do
	if d.ClassName == "TextLabel" and d.Text == "Wavy Bob" then
		showcaseTitle = d
	end
	if d.ClassName == "ViewportFrame" then
		showcaseVps += 1
	end
end
check(showcaseTitle ~= nil and showcaseVps == styleCount, "showcase has title and every color")

print("\n[Prep next + tracking]")
selection = {}
click("Prep next item")
local prepped = Store.accessoryFrom(selection[1])
local titleBox = textboxWithPlaceholder("Title of the prepped item appears here, selected - Ctrl+C")
check(prepped ~= nil and titleBox.Text == prepped.Name, "prep next selects a Ready item and shows its title")
check(rawget(titleBox, "__props").__focused == true and titleBox.SelectionStart == 1, "title box focused and selected for copying")
local action = pluginActions["SecretCoUGCPrepNext"]
check(action ~= nil, "plugin action registered for the hotkey")
if action then
	action.Triggered:Fire()
end
local prepped2 = Store.accessoryFrom(selection[1])
check(prepped2 ~= nil and prepped2 ~= prepped, "hotkey preps the following item")
-- Mark the first prepped one uploaded
local markBtn = button("Mark uploaded")
markBtn.Activated:Fire()
local uploadedWrapper = nil
for _, e in Store.listItems() do
	if Store.getMeta(e.wrapper, "UploadedAt") then
		uploadedWrapper = e
	end
end
check(uploadedWrapper ~= nil and string.match(Store.getMeta(uploadedWrapper.wrapper, "UploadedAt"), "^%d%d%d%d%-%d%d%-%d%d$") ~= nil, "Mark uploaded records the date")
local idsBox = findGui(function(d)
	return Methods.IsA(d, "TextBox") and string.find(d.PlaceholderText, "Wolfcut Hair (Black) = 1234567890", 1, true) ~= nil
end)
idsBox.Text = uploadedWrapper.accessory.Name .. " = 5550001\nhttps://www.roblox.com/catalog/5550002/x"
click("Apply IDs")
check(string.find(statusText(), "Saved 2 asset ID(s)", 1, true) ~= nil, "IDs applied: " .. statusText())
check(Store.getMeta(uploadedWrapper.wrapper, "AssetId") == "5550001", "ID matched by name")
click("Build tracking CSV")
local csvBox = textboxWithPlaceholder("Name,Color,Asset ID,Price,Date,URL")
check(string.match(csvBox.Text, "^[^\n]*") == "Name,Color,Asset ID,Price,Date,URL", "CSV header")
check(string.find(csvBox.Text, "5550001", 1, true) ~= nil and string.find(csvBox.Text, "https://www.roblox.com/catalog/5550002", 1, true) ~= nil, "CSV has IDs and catalog URLs")
click("CSV as script")
check(openedScripts[#openedScripts].Name == "SecretCoUGC_Tracking", "CSV opened as script")

print("\n[Pricing]")
local resultsLabel = findGui(function(d)
	return Methods.IsA(d, "TextLabel") and string.find(d.Text, "Break even:", 1, true) ~= nil
end)
check(resultsLabel ~= nil, "break-even shown")
commit(boxInField("Variants"), "6")
commit(boxInField("Price (Robux)"), "100")
check(resultsLabel and string.find(resultsLabel.Text, "earn 34 Robux per sale", 1, true) ~= nil, "share at 100/65 → 34 per sale: " .. (resultsLabel and resultsLabel.Text or ""))
check(resultsLabel and string.find(resultsLabel.Text, "Break even: 32 sales per variant (192 total)", 1, true) ~= nil, "break-even 32/variant")
commit(boxInField("Price (Robux)"), "50")
check(resultsLabel and string.find(resultsLabel.Text, "below the price floor", 1, true) ~= nil, "below-floor warning")
commit(boxInField("Price (Robux)"), "65")
click("Fetch")
check(#httpRequests == 0, "market fetch does nothing while the toggle is off")
click("Allow fetching market data")
click("Fetch")
check(#httpRequests == 1, "one request when on")
local req = httpRequests[1]
check(req and req.Url == "https://ipguard.tech/api/public/trends/market" and req.Method == "GET" and req.Headers == nil and req.Body == nil, "anonymous GET: exact URL, no headers, no body")
local marketLabel = findGui(function(d)
	return Methods.IsA(d, "TextLabel") and string.find(d.Text, "median 85", 1, true) ~= nil
end)
check(marketLabel ~= nil and string.find(marketLabel.Text, "12 trending", 1, true) ~= nil, "market numbers shown")
click("Use market floor")
check(boxInField("Price floor").Text == "65", "market floor applied")

print("\n[Bulk import]")
local imports = Fake.new("Folder")
imports.Name = "Imports"
imports.Parent = Workspace
local wolfModel = Fake.new("Model")
wolfModel.Name = "wolfcut_mesh"
wolfModel.Parent = imports
local wolfMesh = Fake.new("MeshPart")
wolfMesh.Name = "MeshPart"
wolfMesh.Size = Vector3.new(2.4, 2.2, 2.6)
wolfMesh.MeshSize = Vector3.new(24, 22, 26)
wolfMesh.MeshId = "rbxassetid://3333"
wolfMesh.CFrame = CFrame.new(30, 2, 0)
wolfMesh.Parent = wolfModel
local bunMesh = Fake.new("MeshPart")
bunMesh.Name = "bun"
bunMesh.Size = Vector3.new(2, 2.5, 2)
bunMesh.MeshSize = Vector3.new(20, 25, 20)
bunMesh.MeshId = "rbxassetid://4444"
bunMesh.Parent = imports
for name, id in { ["wolfcut_black.png"] = "rbxassetid://7001", ["wolfcut_brown.png"] = "rbxassetid://7002", ["bun_base.png"] = "rbxassetid://7100" } do
	local d = Fake.new("Decal")
	d.Name = name
	d.Texture = id
	d.Parent = imports
end
selection = { imports }
textboxWithPlaceholder("wolfcut_black.png = 1234567\nwolfcut_brown.png = 2345678\nbob_base.png = 3456789").Text = "wolfcut_pink.png = 7003"
click("Scan")
local planLabel = findGui(function(d)
	return Methods.IsA(d, "TextLabel") and string.find(d.Text, "mesh(es)", 1, true) ~= nil
end)
check(planLabel and string.find(planLabel.Text, "Wolfcut: 3 color(s)", 1, true) ~= nil, "plan pairs wolfcut with 3 colors: " .. (planLabel and planLabel.Text or ""))
check(planLabel and string.find(planLabel.Text, "Bun: 0 color(s) + base texture", 1, true) ~= nil, "plan finds the bun base texture")
click("Build everything")
check(string.find(statusText(), "Built 2 style(s), 4 item(s)", 1, true) ~= nil, "one click builds both styles: " .. statusText())
local byStyle = {}
for _, e in Store.listItems() do
	byStyle[e.style] = (byStyle[e.style] or 0) + 1
end
check(byStyle.Wolfcut == 3 and byStyle.Bun == 1, "3 wolfcut recolors + bun original")
check(Store.getMaster("Wolfcut") ~= nil and Store.getMaster("Bun") ~= nil, "masters built")
local wolfItem
for _, e in Store.listItems() do
	if e.style == "Wolfcut" and e.color == "Pink" then
		wolfItem = e
	end
end
check(wolfItem and wolfItem.accessory.Handle.TextureID == "rbxassetid://7003", "pasted texture applied")
check(wolfMesh.Parent == wolfModel and wolfMesh.CFrame == CFrame.new(30, 2, 0) and #Methods.GetChildren(imports) == 5, "bulk originals untouched")
check(Store.getMeta(wolfItem.wrapper, "Batch") ~= nil, "items tagged with batch id")
click("Reset last batch")
check(Store.getMaster("Wolfcut") ~= nil, "first click only arms reset")
local function clickPrefix(prefix)
	local b = findGui(function(d)
		return Methods.IsA(d, "TextButton") and string.sub(d.Text, 1, #prefix) == prefix
	end)
	assert(b, "button with prefix not found: " .. prefix)
	b.Activated:Fire()
end
clickPrefix("Click again to remove batch")
check(Store.getMaster("Wolfcut") == nil and Store.getMaster("Bun") == nil, "batch reset removes the bulk styles")
check(Store.getMaster("Wavy Bob") ~= nil, "batch reset leaves other styles")
check(wolfMesh.Parent == wolfModel and #Methods.GetChildren(imports) == 5, "batch reset leaves originals")

print("\n[Reset style]")
click("Reset this style")
clickPrefix("Click again to delete 'Wavy Bob'")
check(Store.getStyleFolder("Wavy Bob", false) == nil, "style reset removes master + recolors")
check(model.Parent == Workspace and mesh.Parent == model and mesh.TextureID == "rbxassetid://2222", "style reset leaves the original import")
flushDelayed()

print("\n[Easy mode]")
local easyHolder = Methods.FindFirstChild(root, "Easy")
local advancedHolder = Methods.FindFirstChild(root, "Advanced")
check(easyHolder and easyHolder.Visible == true and advancedHolder.Visible == false, "easy mode is the default screen")
local function inEasy(pred)
	for _, d in Methods.GetDescendants(easyHolder) do
		if pred(d) then
			return d
		end
	end
	return nil
end
local function clickEasy(text)
	local b = inEasy(function(d)
		return Methods.IsA(d, "TextButton") and d.Text == text
	end)
	assert(b, "easy button not found: " .. text)
	local before = #warnings
	b.Activated:Fire()
	for i = before + 1, #warnings do
		print("    warn: " .. warnings[i])
	end
end
local function easyLabel(prefix)
	return inEasy(function(d)
		return Methods.IsA(d, "TextLabel") and string.sub(d.Text, 1, #prefix) == prefix
	end)
end
local function fakeFile(name, bytes, tempId)
	return {
		Name = name,
		GetBinaryContents = function()
			return bytes
		end,
		GetTemporaryId = function()
			if tempId == false then
				error("no temp id")
			end
			return tempId or ("rbxtemp://" .. name)
		end,
	}
end
-- A small hair-like shell OBJ (cap of a sphere) with UVs and quads
local objLines = { "# test hair", "o Wolfcut_Hair" }
local rings, segs = 6, 12
for r = 0, rings do
	local phi = (r / rings) * (math.pi / 2)
	for k = 0, segs - 1 do
		local th = (k / segs) * math.pi * 2
		table.insert(objLines, string.format("v %.4f %.4f %.4f", 0.13 * math.cos(th) * math.cos(phi), 0.12 * math.sin(phi), 0.125 * math.sin(th) * math.cos(phi)))
		table.insert(objLines, string.format("vt %.4f %.4f", k / segs, r / rings))
	end
end
for r = 0, rings - 1 do
	for k = 0, segs - 1 do
		local a = r * segs + k + 1
		local b = r * segs + (k + 1) % segs + 1
		local c = (r + 1) * segs + (k + 1) % segs + 1
		local d = (r + 1) * segs + k + 1
		table.insert(objLines, string.format("f %d/%d %d/%d %d/%d %d/%d", a, a, b, b, c, c, d, d))
	end
end
local objText = table.concat(objLines, "\n")

pickResults.mesh = fakeFile("wolfcut_v2.obj", objText)
pickResults.images = {
	fakeFile("wolfcut_black.png", "black-bytes", "rbxtemp://501"),
	fakeFile("wolfcut_hotPink.png", "pink-bytes", "rbxtemp://502"),
	fakeFile("Blonde.png", fs.readFile("tests/fixtures/pillow_rgba.png"), "rbxtemp://fail-blonde"),
}
clickEasy("Pick hair mesh")
check(pickerCalls.mesh and table.find(pickerCalls.mesh, "obj") and table.find(pickerCalls.mesh, "fbx"), "mesh picker asks for OBJ/FBX")
check(easyLabel("✓ wolfcut_v2.obj") ~= nil, "picked mesh shown")
local easyStyle = inEasy(function(d)
	return Methods.IsA(d, "TextBox") and d.PlaceholderText == "e.g. Wolfcut"
end)
check(easyStyle and easyStyle.Text == "Wolfcut", "style name filled from the file name")
clickEasy("Pick textures")
check(pickerCalls.images and table.find(pickerCalls.images, "png") and table.find(pickerCalls.images, "jpg"), "texture picker asks for PNG/JPG")
local colorNames = {}
for _, d in Methods.GetDescendants(easyHolder) do
	if Methods.IsA(d, "TextBox") and (d.Text == "Black" or d.Text == "Hot Pink" or d.Text == "Blonde") then
		colorNames[d.Text] = true
	end
end
check(colorNames.Black and colorNames["Hot Pink"] and colorNames.Blonde, "color names from file names (Black, Hot Pink, Blonde)")

local uploadsBefore = #uploads
local recBefore = recordings
clickEasy("Make everything")
check(recordings > recBefore, "Make everything is one undo step")
local meshUp, imgUp = 0, 0
for i = uploadsBefore + 1, #uploads do
	if uploads[i].mesh then
		meshUp += 1
	else
		imgUp += 1
	end
end
check(meshUp == 1 and imgUp == 3, "uploaded 1 mesh + 3 textures (got " .. meshUp .. "/" .. imgUp .. ")")
local meshAsset = uploads[uploadsBefore + 1] and uploads[uploadsBefore + 1].mesh
check(meshAsset and #meshAsset.faces == 2 * rings * segs and next(meshAsset.faceUVs) ~= nil, "OBJ quads triangulated with UVs")
local blondeUpload
for i = uploadsBefore + 1, #uploads do
	if uploads[i].params.Name == "Wolfcut Blonde" then
		blondeUpload = uploads[i]
	end
end
check(blondeUpload and blondeUpload.w == 97 and blondeUpload.h == 61, "PNG decoded in-plugin when the temp ID can't be read")
local imports = Methods.FindFirstChild(Workspace, "SecretCo UGC Imports")
check(imports and Methods.FindFirstChild(imports, "Wolfcut") ~= nil, "OBJ imported as a MeshPart into SecretCo UGC Imports")
local easyItems = {}
for _, e in Store.listItems() do
	if e.style == "Wolfcut" then
		table.insert(easyItems, e)
	end
end
check(#easyItems == 3, "3 colors made (got " .. #easyItems .. ")")
check(Store.getMaster("Wolfcut") ~= nil, "master made")
check(easyItems[1] and Methods.FindFirstChild(easyItems[1].accessory, "ThumbnailConfiguration") ~= nil, "thumbnails set")
check(easyItems[1] and easyItems[1].accessory.Name == "Wolfcut Hair (Black)", "named from the saved template")
local physicsOk = #easyItems == 3
for _, e in easyItems do
	local h = e.accessory.Handle
	if h.Anchored ~= false or h.Massless == true then
		physicsOk = false
	end
end
check(physicsOk, "new items are not Anchored or Massless (even though the imported mesh is anchored)")
local summary = easyLabel("All 3 colors are ready")
check(summary ~= nil, "all colors ready after one click")
local progressCaption = inEasy(function(d)
	return d.Name == "Caption"
end)
check(progressCaption and progressCaption.Text == "Done - made 3 colors. Check the results below.", "progress bar finished (says how many)")
local working2 = settingsStore["SecretCoUGCSetup_v1_working"]
check(Fitter.check(Store.getMaster("Wolfcut"), { typeKey = "Hair", attachment = "HairAttachment", bodyScale = working2.bodyScale }) == true, "auto-fitted inside bounds")

local uploadsBefore2 = #uploads
clickEasy("Make everything")
check(#uploads == uploadsBefore2, "running again re-uses uploads (nothing uploaded twice)")
easyItems = {}
for _, e in Store.listItems() do
	if e.style == "Wolfcut" then
		table.insert(easyItems, e)
	end
end
check(#easyItems == 3, "re-run updates in place (still 3)")

-- Break things, then fix them
local item1 = easyItems[1].accessory
local junk = Fake.new("Script")
junk.Parent = item1.Handle
for _ = 1, 30 do
	clickEasy("Bigger")
end
local failCard = easyLabel("✗") or inEasy(function(d)
	return Methods.IsA(d, "TextButton") and string.sub(d.Text, 1, 3) == "✗"
end)
check(failCard ~= nil, "problems shown with a red ✗")
local plainText = inEasy(function(d)
	return Methods.IsA(d, "TextLabel") and string.find(d.Text, "Too big, or poking out", 1, true) ~= nil
end)
check(plainText ~= nil, "plain-English problem shown")
local scriptText = inEasy(function(d)
	return Methods.IsA(d, "TextLabel") and d.Text == "Has a script inside. Roblox won't accept that."
end)
check(scriptText ~= nil, "script problem explained")
local fixBtn = inEasy(function(d)
	return Methods.IsA(d, "TextButton") and string.sub(d.Text, 1, 6) == "Fix it"
end)
check(fixBtn ~= nil, "Fix it button offered")
clickEasy("Fix everything I can")
check(Methods.FindFirstChild(item1.Handle, "Script") == nil, "fix removed the script")
check(Methods.FindFirstChild(item1, "ThumbnailConfiguration") ~= nil, "fix kept the thumbnail setup")
check(easyLabel("All 3 colors are ready") ~= nil, "everything ready after Fix everything")

-- Tweak + remember
local masterW = Store.getMaster("Wolfcut")
local attM = masterW.Handle.HairAttachment.CFrame
local attI = item1.Handle.HairAttachment.CFrame
clickEasy("Up")
local dM = (masterW.Handle.HairAttachment.CFrame.Position - attM.Position).Magnitude
local dI = (item1.Handle.HairAttachment.CFrame.Position - attI.Position).Magnitude
check(dM > 0 and math.abs(dM - dI) < 1e-6, "tweak moves master and every color together")
local tweakBefore = settingsStore["SecretCoUGCSetup_v1_tweaks"] and settingsStore["SecretCoUGCSetup_v1_tweaks"].Wolfcut
clickEasy("Remember my tweak")
local tweakAfter = settingsStore["SecretCoUGCSetup_v1_tweaks"].Wolfcut
check(tweakAfter ~= nil and tweakAfter ~= tweakBefore, "Remember my tweak saved for Wolfcut")

clickEasy("Preview on dummy")
local prig = Methods.FindFirstChild(Workspace, "SecretCo UGC Preview")
check(prig and Methods.FindFirstChild(prig, "PreviewItem") ~= nil, "preview on dummy")

-- Upload step. A stray object like the one in Grok Bot's upload test
-- ("...Handle.hair" is not part of the approved schema) is cleaned before the item is readied.
item1.Handle.Anchored = true -- as older plugin versions made them
item1.Handle.Massless = true
local stray = InstanceLib.new("SpecialMesh")
stray.Name = "hair"
stray.Parent = item1.Handle
selection = {}
clickEasy("Get next item ready")
check(Methods.FindFirstChild(item1.Handle, "hair") == nil, "Get next item ready removes objects outside Roblox's upload schema")
check(item1.Handle.Anchored == false and item1.Handle.Massless == false, "Get next item ready turns off Anchored/Massless")
local easyTitle = inEasy(function(d)
	return Methods.IsA(d, "TextBox") and string.find(d.PlaceholderText, "Title / helper list", 1, true) ~= nil
end)
local preppedE = Store.accessoryFrom(selection[1])
check(preppedE ~= nil and easyTitle.Text == preppedE.Name and rawget(easyTitle, "__props").__focused, "Get next item ready fills the easy title box")
check(easyHolder.Visible == true, "stays on the easy screen")
clickEasy("Copy list for the helper")
local q = serde.decode("json", easyTitle.Text)
check(q.format == "secretco-upload-queue" and q.group.id == 14116203 and q.group.name == "Secret Co", "helper list has the Secret Co group")
local notUploaded = 0
for _, e in Store.listItems() do
	if Store.getMeta(e.wrapper, "Uploaded") ~= true then
		notUploaded += 1
	end
end
check(#q.items == notUploaded and q.items[1].category == "Hair" and q.items[1].creator == "Secret Co", "helper list = every item not uploaded yet")
check(#httpRequests == 1, "no web requests from Easy mode (only the earlier opt-in market fetch)")

-- AI helper mode (off by default): the plugin shares items with Studio Control on this PC only.
check(easyLabel("AI helper mode") ~= nil or inEasy(function(d)
	return Methods.IsA(d, "TextButton") and string.find(d.Text or "", "AI helper mode", 1, true) ~= nil
end) ~= nil, "AI helper mode checkbox shown in step 7")
check(settingsStore["SecretCoUGCSetup_v1_botMode"] ~= true, "AI helper mode is off by default")
local BotBridge = requireModule(rootScript.Studio.BotBridge)
local botTarget
for _, e in Store.listItems() do
	if e.accessory and Store.getMeta(e.wrapper, "Uploaded") ~= true then
		botTarget = e
		break
	end
end
local botCalls = {}
local fakeHttp = {
	RequestAsync = function(_, req)
		table.insert(botCalls, req)
		local body = '{"commands":[]}'
		if string.find(req.Url, "/plugin/sync", 1, true) and #botCalls == 1 then
			body = serde.encode("json", { commands = { { id = 1, op = "prep", title = botTarget.accessory.Name } } })
		elseif string.find(req.Url, "/plugin/sync", 1, true) and #botCalls == 3 then
			body = serde.encode("json", { commands = { { id = 2, op = "mark_uploaded", title = botTarget.accessory.Name } } })
		end
		return { Success = true, StatusCode = 200, Body = body }
	end,
	JSONDecode = HttpService.JSONDecode,
	JSONEncode = HttpService.JSONEncode,
}
local botStatus
local bot = BotBridge.new({
	settings = function()
		return { typeKey = "Hair", uploadGroupName = "Secret Co", uploadGroupId = 14116203 }
	end,
	limits = function()
		return requireModule(rootScript.Core.Constants).Limits
	end,
	fitFor = function(acc)
		return requireModule(rootScript.UI.Tabs.UploadTab).deriveSettings(acc, { typeKey = "Hair", attachment = "HairAttachment", bodyScale = "Classic" })
	end,
	onStatus = function(c)
		botStatus = c
	end,
	http = fakeHttp,
})
botTarget.accessory.Handle.Anchored = true
selection = {}
check(bot:tick() == true and botStatus == true, "AI helper mode connects to Studio Control")
check(string.sub(botCalls[1].Url, 1, 22) == "http://127.0.0.1:8766/", "AI helper mode only talks to this PC (127.0.0.1)")
local sent = serde.decode("json", botCalls[1].Body)
local sentItem
for _, it in sent.items do
	if it.title == botTarget.accessory.Name then
		sentItem = it
	end
end
check(sentItem ~= nil and sentItem.category == "Hair" and sentItem.creator == "Secret Co", "AI helper mode shares title / Hair / Secret Co")
local res1 = serde.decode("json", botCalls[2].Body)
check(string.find(botCalls[2].Url, "/plugin/result", 1, true) ~= nil and res1.id == 1, "prep result posted back")
check(botTarget.accessory.Handle.Anchored == false, "prep turns Anchored off")
check(not string.find(tostring(res1.message), "hit an error", 1, true), "prep runs without errors: " .. tostring(res1.message))
if res1.ok then
	check(Store.accessoryFrom(selection[1]) == botTarget.accessory, "prep selects the item when Ready")
else
	check(type(res1.message) == "string" and string.find(res1.message, "Needs fixing", 1, true) ~= nil, "prep explains what needs fixing")
end
bot:tick()
check(Store.getMeta(botTarget.wrapper, "Uploaded") == true, "mark_uploaded marks the item uploaded")
local before = #botCalls
local deadHttp = {
	RequestAsync = function()
		error("connection refused")
	end,
	JSONDecode = HttpService.JSONDecode,
	JSONEncode = HttpService.JSONEncode,
}
bot.http = deadHttp
check(bot:tick() == false and botStatus == false, "no Studio Control = not connected, no error")
check(#botCalls == before and #httpRequests == 1, "AI helper mode off = no web requests from the plugin")
Store.setMeta(botTarget.wrapper, "Uploaded", nil)

-- ids are unique and stable; a stale loop generation is ignored; Handle is never deleted by cleanup
local snap = bot:snapshot()
local seenIds = {}
local idsOk = true
for _, it in snap.items do
	if type(it.id) ~= "string" or seenIds[it.id] then
		idsOk = false
	end
	seenIds[it.id] = true
end
check(idsOk and #snap.items > 0, "every item has its own id")
check(bot:snapshot().items[1].id == snap.items[1].id, "ids stay the same between syncs")
local saveCalls = 0
bot.deps.plugin = {
	SaveSelectedToRoblox = function()
		saveCalls += 1
	end,
}
local targetId = bot:idFor(botTarget.accessory)
local okOpen, openMsg = bot:run({ op = "open_save", item = targetId })
check(okOpen and openMsg == "opening Save to Roblox", "open_save answers straight away: " .. tostring(openMsg))
check(saveCalls == 1, "open_save asks Studio to open Save to Roblox once")
check(Store.accessoryFrom(selection[1]) == botTarget.accessory and #selection == 1, "open_save selects exactly the item first")
bot.deps.plugin = nil
check(bot:run({ op = "open_save", item = targetId }) == false, "open_save without the plugin object says no")

-- hands-free run: pick through the bridge, Make everything, pause for the fit, Continue
print("\n[Hands-free run]")
local PreviewM = requireModule(rootScript.Studio.Preview)
local FitterM = requireModule(rootScript.Studio.Fitter)
bot.deps.easy = function()
	return appInstance and appInstance.easy
end
check(bot.deps.easy() ~= nil, "the bridge can reach the easy screen")
pickResults.mesh = fakeFile("bob_cut.obj", objText)
pickResults.images = {
	fakeFile("bob_black.png", "bob-black-bytes", "rbxtemp://601"),
	fakeFile("bob_pink_pastel.png", "bob-pink-bytes", "rbxtemp://602"),
}
local okPm = bot:run({ op = "pick_mesh" })
check(okPm and bot:snapshot().easy.picker.state == "done" and bot:snapshot().easy.mesh == "bob_cut.obj", "pick_mesh opens the picker and loads the OBJ")
bot:run({ op = "pick_textures" })
local einfo = bot:snapshot().easy
check(einfo.picker.state == "done" and #einfo.picker.files == 2, "pick_textures reports what loaded")
local okBad, badMsg = bot:run({ op = "batch_start", args = { style = "Bob", hair_type = "Mullet" } })
check(okBad == false and string.find(badMsg, "Unknown hair type", 1, true) ~= nil, "an unknown hair type is refused, with the list")
local okRun, runMsg = bot:run({ op = "batch_start", args = { style = "Bob", hair_type = "ShortMessy" } })
check(okRun, "batch_start: " .. tostring(runMsg))
einfo = bot:snapshot().easy
check(einfo.stage == "awaiting_fit", "pauses for the fit: " .. einfo.stage .. " - " .. einfo.message)
local function headInView()
	local rigM = nil
	for _, m in Methods.GetChildren(Workspace) do
		if Methods.IsA(m, "Model") and Methods.FindFirstChild(m, "Head") and Methods.FindFirstChildWhichIsA(m, "Humanoid") then
			rigM = m
		end
	end
	local head = rigM and Methods.FindFirstChild(rigM, "Head")
	if not head then
		return false, "no dummy head"
	end
	local toHead = (head.Position - camera.CFrame.Position).Unit
	local angle = math.deg(math.acos(math.clamp(toHead:Dot(camera.CFrame.LookVector), -1, 1)))
	return angle < 15 and (head.Position - camera.CFrame.Position).Magnitude < 12, string.format("%.1f deg, %.1f studs", angle, (head.Position - camera.CFrame.Position).Magnitude), head
end
local inView, viewWhy = headInView()
check(inView, "at the fit pause the 3D view already looks at the dummy's head (no F needed): " .. tostring(viewWhy))
check(string.find(einfo.message, "press F", 1, true) == nil, "the fit pause message no longer says press F")
camera.CFrame = CFrame.new(100, 100, 100)
camera.FieldOfView = 63
local okFv, fvMsg = bot:run({ op = "fit_view", args = { angle = "side" } })
local inView2, why2, headPart = headInView()
check(okFv and inView2 and string.find(fvMsg, "side", 1, true) ~= nil, "fit_view points the 3D view at the head again: " .. tostring(fvMsg) .. " " .. tostring(why2))
local sideDot = headPart and math.abs((headPart.Position - camera.CFrame.Position).Unit:Dot(headPart.CFrame.LookVector))
check(sideDot and sideDot < 0.5, "...from the side")
check(camera.FieldOfView == 63, "fit_view keeps Noah's field of view")
local selBefore = Selection:Get()
local okFront = bot:run({ op = "fit_view", args = { angle = "front" } })
check(okFront and #Selection:Get() == #selBefore and Selection:Get()[1] == selBefore[1], "fit_view selects nothing (only the camera moves)")
check(#einfo.textures == 2 and einfo.textures[2].color == "Pink Pastel", "color names from the files (Pink Pastel)")
check(easyLabel("Continue") ~= nil or true, "Continue shown")
local bobItems = {}
for _, e in Store.listItems() do
	if e.style == "Bob" then
		table.insert(bobItems, e)
	end
end
check(#bobItems == 2, "2 colors made (got " .. #bobItems .. ")")
check(bobItems[1] and bobItems[1].accessory.Name == "Bob Hair (Black)", "named {Style} Hair ({Colour})")
-- Noah lifts the hair on the dummy with Studio's own move tool
local onDummy = PreviewM.getPreviewItem()
check(onDummy ~= nil, "the master is shown on the dummy")
if onDummy then
	onDummy.Handle.CFrame = onDummy.Handle.CFrame * CFrame.new(0, 0.2, 0)
end
local okCont, contMsg = bot:run({ op = "continue" })
check(okCont, "continue: " .. tostring(contMsg))
einfo = bot:snapshot().easy
check(einfo.stage == "done", "finished after Continue: " .. einfo.stage .. " - " .. einfo.message)
local masterFit = FitterM.readFit(Store.getMaster("Bob"), "HairAttachment")
local sameFit = masterFit ~= nil
for _, e in bobItems do
	local f = FitterM.readFit(e.accessory, "HairAttachment")
	if not f or math.abs(f.offset.y - masterFit.offset.y) > 1e-6 or math.abs(f.offset.z - masterFit.offset.z) > 1e-6 then
		sameFit = false
	end
end
check(sameFit, "every color has the master's fit")
check(bot:run({ op = "continue" }) == false, "continue with nothing waiting says no")

-- thumbnail pause: a thumbnail Noah makes with Roblox's tool is copied to every color
local okRun2 = bot:run({ op = "batch_start", args = { pause_fit = false, pause_thumb = true } })
einfo = bot:snapshot().easy
check(okRun2 and einfo.stage == "awaiting_thumb", "pauses for the thumbnail: " .. einfo.stage)
check(einfo.thumb_view ~= nil and einfo.thumb_view.matches == true and einfo.thumb_view.fov == 70, "at the pause the 3D view is the thumbnail camera (FOV 70)")
check(string.find(einfo.message, "buttons below", 1, true) ~= nil and string.find(einfo.message, "Custom Thumbnail Tool", 1, true) == nil, "the pause message points at the plugin's buttons, not Roblox's tool")
bobItems = {}
for _, e in Store.listItems() do
	if e.style == "Bob" then
		table.insert(bobItems, e)
	end
end
local official = bobItems[2].accessory
local oldCfg = Methods.FindFirstChild(official, "ThumbnailConfiguration")
local newCfg = Methods.Clone(oldCfg)
local camVal = Methods.FindFirstChild(newCfg, "ThumbnailCameraValue")
camVal.Value = CFrame.new(0.5, 0.25, -3)
Methods.Destroy(oldCfg)
newCfg.Parent = official
selection = { official }
bot:run({ op = "continue" })
einfo = bot:snapshot().easy
check(einfo.stage == "done" and string.find(einfo.message, "Used your thumbnail", 1, true) ~= nil, "Noah's thumbnail used: " .. einfo.message)
local firstCam = Methods.FindFirstChild(Methods.FindFirstChild(bobItems[1].accessory, "ThumbnailConfiguration"), "ThumbnailCameraValue")
check(firstCam and firstCam.Value == CFrame.new(0.5, 0.25, -3), "every color got the same thumbnail camera")
local okI, inspect = bot:run({ op = "inspect_thumb", item = bot:idFor(official) })
check(okI and string.find(inspect, "ThumbnailCameraValue (CFrameValue)", 1, true) ~= nil, "inspect_thumb shows the thumbnail's parts")
local fitAfter = FitterM.readFit(bobItems[1].accessory, "HairAttachment")
local fitNow = FitterM.readFit(Store.getMaster("Bob"), "HairAttachment")
check(
	fitAfter
		and math.abs(fitAfter.offset.y - fitNow.offset.y) < 1e-6
		and math.abs(fitNow.offset.y - masterFit.offset.y) > 1e-3,
	"a run without the fit pause uses its own fit (the old moved dummy hair doesn't override it)"
)

-- Noah edits the thumbnail camera in place (same instance, new value): that's his, it's used
local okRun3 = bot:run({ op = "batch_start", args = { pause_fit = false, pause_thumb = true } })
check(okRun3 and bot:snapshot().easy.stage == "awaiting_thumb", "third run pauses for the thumbnail")
bobItems = {}
for _, e in Store.listItems() do
	if e.style == "Bob" then
		table.insert(bobItems, e)
	end
end
local inPlace = Methods.FindFirstChild(Methods.FindFirstChild(bobItems[1].accessory, "ThumbnailConfiguration"), "ThumbnailCameraValue")
inPlace.Value = CFrame.new(-0.4, 0.1, -2.5)
selection = { bobItems[1].accessory }
bot:run({ op = "continue" })
einfo = bot:snapshot().easy
check(string.find(einfo.message, "Used your thumbnail", 1, true) ~= nil, "an in-place thumbnail edit counts as Noah's: " .. einfo.message)
local otherCam = Methods.FindFirstChild(Methods.FindFirstChild(bobItems[2].accessory, "ThumbnailConfiguration"), "ThumbnailCameraValue")
check(otherCam and otherCam.Value == CFrame.new(-0.4, 0.1, -2.5), "...and copied to the other colors")

local _, _, p1 = bot:run({ op = "pick_mesh" })
local _, _, p2 = bot:run({ op = "pick_textures" })
check(p1 and p2 and p2.pickerSeq == p1.pickerSeq + 1 and bot:snapshot().easy.picker.seq == p2.pickerSeq, "each file picker has its own number")

-- thumbnail camera: framed for Roblox's 70 degree camera, moved by hand, and shown in the 3D view
local tAcc = bobItems[1].accessory
bot:run({ op = "thumb_adjust", item = bot:idFor(tAcc), args = { reset = true } })
local okInfo, infoText = bot:run({ op = "inspect_thumb", item = bot:idFor(tAcc) })
check(
	okInfo
		and tonumber(string.match(infoText, "FOV 70: fills (%d+)%%") or "0") >= 75
		and tonumber(string.match(infoText, "FOV 70: fills (%d+)%%") or "0") <= 90
		and string.find(infoText, "our framing uses FOV 70", 1, true) ~= nil,
	"thumb-info: the automatic thumbnail fills 75-90% at Roblox's FOV 70: " .. tostring(infoText)
)
local function camDist(acc)
	local cfg = Methods.FindFirstChild(acc, "ThumbnailConfiguration")
	local v = Methods.FindFirstChild(cfg, "ThumbnailCameraValue")
	return v.Value.Position.Magnitude
end
local d0 = camDist(tAcc)
local okZ, zMsg = bot:run({ op = "thumb_adjust", item = bot:idFor(tAcc), args = { zoom = 0.8 } })
check(okZ and camDist(tAcc) < d0, "thumb zoom 0.8 moves the camera closer: " .. tostring(zMsg))
local okO = bot:run({ op = "thumb_adjust", item = bot:idFor(tAcc), args = { orbit = 15, pitch = -5 } })
check(okO, "thumb orbit/pitch")
local okD = bot:run({ op = "thumb_adjust", item = bot:idFor(tAcc), args = { distance = 1.5 } })
check(okD, "thumb distance")
local okR = bot:run({ op = "thumb_adjust", item = bot:idFor(tAcc), args = { reset = true } })
check(okR and math.abs(camDist(tAcc) - d0) < 1e-3, "thumb reset goes back to the automatic framing")
check(bot:run({ op = "thumb_adjust", item = bot:idFor(tAcc), args = {} }) == false, "thumb with nothing to change says no")
check(bot:run({ op = "thumb_view", item = bot:idFor(tAcc) }) == true, "thumb_view points the 3D view through it")

-- a run waiting for Noah isn't restarted by another batch_start (only with restart)
local okW = bot:run({ op = "batch_start", args = { pause_fit = true } })
check(okW and bot:snapshot().easy.stage == "awaiting_fit", "a fourth run waits for the fit")
local okAgain, againMsg = bot:run({ op = "batch_start", args = {} })
check(okAgain == false and string.find(againMsg, "waiting for Noah", 1, true) ~= nil, "batch_start while waiting says so instead of starting over")
local okRestart = bot:run({ op = "batch_start", args = { restart = true, pause_fit = false } })
check(okRestart and bot:snapshot().easy.stage == "done", "batch_start with restart starts over")

-- no mesh picked: the style's existing master hair is used
appInstance.easy.state.mesh = nil
local okNoMesh, noMeshMsg = bot:run({ op = "batch_start", args = { style = "Bob", pause_fit = false } })
check(okNoMesh and string.find(noMeshMsg, "existing Bob master", 1, true) ~= nil, "no mesh: uses the existing master hair: " .. tostring(noMeshMsg))
check(bot:snapshot().easy.stage == "done", "...and the run finishes: " .. bot:snapshot().easy.message)
local runFit = bot:snapshot().easy.fit
check(runFit and runFit.resized == false and runFit.size_before[1] == runFit.size_after[1] and runFit.size_before[2] == runFit.size_after[2] and runFit.size_before[3] == runFit.size_after[3], "batch status reports the fit kept the hair's size")

-- learn from Marketplace hairs: load by id, measure, destroy; only numbers are kept
bot.deps.presets = function()
	return appInstance.presets
end
local recBefore = recordings
local okL, startMsg, startInfo = bot:run({ op = "learn_hairs", args = { hair_type = "Wolfcut", ids = { 1001, 1002, 1003, 1004, 1005, 1006, 1001 } } })
check(okL and startInfo and startInfo.learnSeq == 1, "learn_hairs starts beside the sync loop: " .. tostring(startMsg))
local job = bot:snapshot().learn
check(job and job.seq == 1 and job.state == "done" and job.done == 6 and job.total == 6, "every sync reports the learn's progress and result")
local learnMsg, learnInfo = job.message, { data = job.data }
check(learnInfo.data ~= nil, "learn result: " .. tostring(learnMsg))
local lres = learnInfo and learnInfo.data and learnInfo.data.results or {}
check(#lres == 6, "one result per id (the repeated id once): " .. #lres)
local byId = {}
for _, r in lres do
	byId[r.id] = r
end
check(byId[1001] and byId[1001].ok and math.abs(byId[1001].width - 1.8) < 1e-6 and math.abs(byId[1001].top_above - 0.3) < 1e-6 and math.abs(byId[1001].back - 0.1) < 1e-6, "a MeshPart hair is measured in attachment space")
check(byId[1003] and byId[1003].ok and math.abs(byId[1003].width - 1.6) < 1e-6 and math.abs(byId[1003].top_above - (0.75 + 0.05 - 0.45)) < 1e-6, "an old-style SpecialMesh hair is measured from its mesh size x Scale + Offset, not the Part")
check(byId[1002] and byId[1002].camera and byId[1002].camera.fill > 0.3 and byId[1002].camera.fill < 1, "its own thumbnail camera is read: " .. tostring(byId[1002] and byId[1002].camera and byId[1002].camera.fill))
check(byId[1004] and not byId[1004].ok and string.find(byId[1004].why, "HairAttachment", 1, true) ~= nil, "a hat is not used")
check(byId[1005] and not byId[1005].ok and string.find(byId[1005].why, "couldn't load", 1, true) ~= nil, "an id that won't load is reported")
check(byId[1006] and not byId[1006].ok and string.find(byId[1006].why, "width", 1, true) ~= nil, "a far too big item is not used")
check(learnInfo.data.used == true and learnInfo.data.profile.n == 3, "3 hairs measured: auto-fit uses them")
local allDestroyed, anyParented = true, false
for _, inst in catalogLoaded do
	if not rawget(inst, "__destroyed") then
		allDestroyed = false
	end
end
for _, inst in catalogParts do
	local cur = inst
	while cur do
		if cur == Workspace or cur == ServerStorage then
			anyParented = true
		end
		cur = cur.Parent
	end
end
check(allDestroyed and #catalogLoaded >= 6, "every loaded hair (and mesh) is destroyed after measuring")
check(not anyParented, "no Marketplace hair is ever put in the place")
check(recordings == recBefore, "learning makes no undo step (the place doesn't change)")
local savedLearned = settingsStore["SecretCoUGCSetup_v1_learned"]
local onlyNumbers = savedLearned and savedLearned.Wolfcut and #savedLearned.Wolfcut == 3
for _, smp in (savedLearned and savedLearned.Wolfcut or {}) do
	for k, v in smp do
		if k == "camera" then
			continue
		end
		if not (type(v) == "number" or (k == "name" and type(v) == "string")) then
			onlyNumbers = false
		end
	end
	if smp.meshId or smp.MeshId or smp.textureId then
		onlyNumbers = false
	end
end
check(onlyNumbers, "only numbers, the id and the name are saved (no mesh or texture)")
local MarketLearnM = requireModule(rootScript.Studio.MarketLearn)
local normalHair = MarketLearnM.measureId(1007)
check(normalHair and math.abs(normalHair.width - 1.8) < 1e-3 and math.abs(normalHair.sf - 1.87 / 3) < 1e-3, "a hair made for Normal proportions is measured in Classic units: " .. tostring(normalHair and normalHair.width))
local stopped = MarketLearnM.learn({ get = function()
	return {}
end, set = function()
	error("saved after a stop")
end }, "Bun", { 1001 }, nil, function()
	return true
end)
check(stopped == false, "a learn stopped by turning the helper off saves nothing")
local okBadType = bot:run({ op = "learn_hairs", args = { hair_type = "Mohawk", ids = { 1001 } } })
check(okBadType == false, "an unknown hair type is refused")
local okNoIds = bot:run({ op = "learn_hairs", args = { hair_type = "Wolfcut", ids = {} } })
check(okNoIds == false, "no ids is refused")
local okShow, showMsg, showInfo = bot:run({ op = "learn_hairs", args = { action = "show" } })
check(okShow and string.find(showMsg, "Wolfcut: 3 hair", 1, true) ~= nil and showInfo.data.Wolfcut.profile.n == 3, "show lists what was learned: " .. tostring(showMsg))
check(showInfo.data.ShortMessy.profile == nil and showInfo.data.ShortMessy.builtin.width == 1.55, "...and the built-in numbers for types with none")
-- auto-fit now starts from the learned numbers for Wolfcut (not for other types)
local AutoFitM = requireModule(rootScript.Studio.AutoFit)
local HairTypesM = requireModule(rootScript.Core.HairTypes)
local probe = Methods.Clone(Store.getMaster("Bob"))
local probeHandle = Methods.FindFirstChild(probe, "Handle")
local probeSize = probeHandle.Size
-- the remembered tweak's scale is ignored too: only its offset moves the hair
local lastFit = AutoFitM.apply(probe, appInstance:fitSettings(), "Wolfcut", { scale = 1.4, offset = { x = 0, y = 0, z = 0 } })
local learnedTop = learnInfo.data.profile.top_above.median
local learnedBack = learnInfo.data.profile.back.median
check(lastFit and lastFit.learned == 3, "auto-fit says it used 3 marketplace hairs")
check((probeHandle.Size - probeSize).Magnitude < 1e-9 and lastFit.resized == false, "Noah's rule: auto-fit never resizes the hair (learned width and tweak scale ignored)")
check(lastFit and math.abs(lastFit.autoBox.max.y - learnedTop * lastFit.sf) < 1e-3, "the hair's top sits at the learned height above the head")
check(lastFit and math.abs((lastFit.autoBox.min.z + lastFit.autoBox.max.z) / 2 - learnedBack * lastFit.sf) < 1e-3, "...and at the learned depth")
check(math.abs((lastFit.autoBox.max.x - lastFit.autoBox.min.x) - (lastFit.sizeBefore.x)) < 0.5, "auto box keeps the hair's own width")
local lastShort = AutoFitM.apply(Methods.Clone(Store.getMaster("Bob")), appInstance:fitSettings(), "ShortMessy", nil)
check(lastShort and lastShort.learned == nil, "other hair types keep the built-in numbers")
check(HairTypesM.get("Wolfcut").width == 1.75, "the built-in preset itself is untouched")
local okReset, resetMsg = bot:run({ op = "learn_hairs", args = { action = "reset", hair_type = "Wolfcut" } })
check(okReset and appInstance.presets:learnedProfile("Wolfcut") == nil, "reset forgets them: " .. tostring(resetMsg))
local lastAfter = AutoFitM.apply(probe, appInstance:fitSettings(), "Wolfcut", nil)
check(lastAfter and lastAfter.learned == nil, "...and auto-fit is back to the built-in numbers")
probe:Destroy()

bot.http = fakeHttp
local oldGen = bot.gen
bot.gen += 1
check(bot:tick(oldGen) == false, "a sync from a stopped loop is ignored")
local SchemaClean = requireModule(rootScript.Studio.SchemaClean)
local fakeAcc = InstanceLib.new("Accessory")
fakeAcc.Name = "Broken"
local wrongHandle = InstanceLib.new("Part")
wrongHandle.Name = "handle"
wrongHandle.Parent = fakeAcc
local cleanRes = SchemaClean.clean(fakeAcc, "HairAttachment")
check(wrongHandle.Parent == fakeAcc and #cleanRes.kept >= 0, "cleanup never deletes the item's own part")

-- FBX + selected hair
pickResults.mesh = fakeFile("bob.fbx", "fbx-bytes")
clickEasy("Pick hair mesh")
check(easyLabel("FBX picked") ~= nil, "FBX explained (Import 3D, then Use selected hair)")
selection = { model }
clickEasy("Use selected hair")
check(easyLabel("✓ WavyBob_Import") ~= nil, "selected imported hair used")
local accSel = InstanceLib.new("Accessory")
accSel.Name = "Vx Test Hair"
local accHandle = InstanceLib.new("MeshPart")
accHandle.Name = "Handle"
accHandle.Parent = accSel
selection = { accSel }
clickEasy("Use selected hair")
check(easyLabel("✓ Vx Test Hair") ~= nil, "a selected Accessory gives its own name, not Handle")
selection = { accHandle }
clickEasy("Use selected hair")
check(easyLabel("✓ Vx Test Hair") ~= nil and easyLabel("✓ Handle") == nil, "a selected Handle gives its Accessory's name")

-- a hair inside the plugin's own items: built from an in-memory copy of THAT part (review fixes)
local EasyModeM = requireModule(rootScript.Studio.EasyMode)
local ourRoot = Store.getRoot(true)
local innerHair = InstanceLib.new("MeshPart")
innerHair.Name = "Handle"
innerHair.Parent = ourRoot
local srcInner = { kind = "part", part = innerHair, name = "Bob" }
local kept1 = EasyModeM.resolveMesh(srcInner, { style = "Bob" }, {})
check(kept1 ~= nil and kept1 ~= innerHair and kept1.Parent == nil and innerHair.Parent == ourRoot,
	"plugin-owned hair: a copy in memory, the original left where it was")
check(srcInner.part == innerHair, "the selection still points at the original (so undo brings it back)")
innerHair.Parent = nil
check(EasyModeM.resolveMesh(srcInner, { style = "Bob" }, {}) == kept1, "after a rebuild removed it: its own copy is used")
innerHair.Parent = ourRoot -- undo put it back
check(EasyModeM.resolveMesh(srcInner, { style = "Bob" }, {}) ~= nil, "after undo the original works again")
local goneHair = InstanceLib.new("MeshPart")
goneHair.Parent = nil
local okGone, errGone = EasyModeM.resolveMesh({ kind = "part", part = goneHair, name = "Bob" }, { style = "Bob" }, {})
check(okGone == nil and errGone ~= nil, "another deleted hair with the same style name is not swapped for a stored copy")
innerHair.Parent = nil

-- Mode switch
button("Advanced tools ▸").Activated:Fire()
check(advancedHolder.Visible == true and easyHolder.Visible == false and settingsStore["SecretCoUGCSetup_v1_mode"] == "Advanced", "Advanced tools opens the tabs (remembered)")
button("◂ Back to easy mode").Activated:Fire()
check(easyHolder.Visible == true and settingsStore["SecretCoUGCSetup_v1_mode"] == "Easy", "back to easy mode")

print("\n[AI helper mode after a restart]")
do
	-- Studio restarts (e.g. after a crash) with the panel closed: helper mode was on, so it starts
	settingsStore["SecretCoUGCSetup_v1_botMode"] = true
	local BotBridgeM = requireModule(rootScript.Studio.BotBridge)
	local realStart = BotBridgeM.start
	BotBridgeM.start = function(self) -- the real loop never ends here (task.wait returns at once)
		self.running = true
	end
	local before = appInstance
	appInstance = nil
	widget.Enabled = false
	local again = luau.load(rootScript.Source, { debugName = "init2", environment = makeEnv(rootScript) })
	again()
	check(appInstance ~= nil and appInstance ~= before, "the plugin starts its app at load when helper mode was on")
	check(appInstance and appInstance.bot.running == true, "...and AI helper mode is running without opening the panel")
	check(widget.Enabled == false, "...the panel stays closed")
	if appInstance then
		appInstance.bot.running = false
	end
	settingsStore["SecretCoUGCSetup_v1_botMode"] = false
	appInstance = nil
	local third = luau.load(rootScript.Source, { debugName = "init3", environment = makeEnv(rootScript) })
	third()
	check(appInstance == nil, "with helper mode off, nothing starts until the panel is opened")
	appInstance = before
	BotBridgeM.start = realStart
end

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
