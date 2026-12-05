--[[
	ContactSheet: render every recolor through its own thumbnail camera in a grid of
	ViewportFrames, inside the plugin (contact sheet) or in a separate floating "Showcase" window
	laid out for screenshots (X / TikTok promo).
]]

local Root = script.Parent.Parent
local Util = require(Root.Studio.Util)
local Thumbnail = require(Root.Studio.Thumbnail)
local Theme = require(script.Parent.Theme)
local C = require(script.Parent.Components)

local ContactSheet = {}

export type Entry = { accessory: Accessory, label: string }

local function cameraFor(acc: Accessory, attachment: string, preset): CFrame?
	local config = acc:FindFirstChild(Thumbnail.CONFIG_NAME)
	local target = config and config:FindFirstChildWhichIsA("ObjectValue")
	local value = config and config:FindFirstChildWhichIsA("CFrameValue")
	if target and value and target.Value and target.Value:IsA("BasePart") then
		return (target.Value :: BasePart).CFrame * value.Value
	end
	return Thumbnail.cameraWorldCFrame(acc, attachment, preset)
end

-- One ViewportFrame showing `acc` through its thumbnail camera.
function ContactSheet.viewport(parent: Instance, acc: Accessory, attachment: string, preset, props: { [string]: any }?): ViewportFrame
	local vp = C.new("ViewportFrame", {
		BackgroundTransparency = 1,
		Ambient = Color3.fromRGB(170, 170, 170),
		LightColor = Color3.fromRGB(255, 255, 255),
		LightDirection = Vector3.new(-1, -1.5, -1),
		Size = UDim2.fromScale(1, 1),
		Parent = parent,
	})
	for k, v in props or {} do
		(vp :: any)[k] = v
	end
	local handle = Util.findHandle(acc)
	if handle then
		local copy = handle:Clone()
		copy.Anchored = true
		copy.Parent = vp
	end
	local cam = Instance.new("Camera")
	cam.FieldOfView = preset and preset.fov or 30
	cam.CFrame = cameraFor(acc, attachment, preset) or CFrame.new()
	cam.Parent = vp
	vp.CurrentCamera = cam
	return vp
end

-- Fill `container` with a grid of cells (viewport + label).
function ContactSheet.fill(container: Instance, entries: { Entry }, attachment: string, preset, cellSize: number?)
	C.clear(container)
	for _, child in container:GetChildren() do
		if child:IsA("UIGridLayout") then
			child:Destroy()
		end
	end
	local size = cellSize or 104
	C.new("UIGridLayout", {
		CellSize = UDim2.fromOffset(size, size + 18),
		CellPadding = UDim2.fromOffset(6, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		Parent = container,
	})
	for _, e in entries do
		local cell = C.new("Frame", { BorderSizePixel = 0, Parent = container }, { C.new("UICorner", { CornerRadius = UDim.new(0, 6) }) })
		Theme.bind(cell, { BackgroundColor3 = "InputFieldBackground" })
		local holder = C.new("Frame", { BackgroundTransparency = 1, Size = UDim2.fromOffset(size, size), Parent = cell })
		ContactSheet.viewport(holder, e.accessory, attachment, preset)
		local l = C.new("TextLabel", {
			Text = e.label,
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(0, size),
			Size = UDim2.new(1, 0, 0, 16),
			FontFace = Theme.Font,
			TextSize = 12,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Parent = cell,
		})
		Theme.bind(l, { TextColor3 = "MainText" })
	end
end

--[[
	Showcase window: 4:5 portrait card, fixed promo styling (independent of Studio theme).
	layout "Grid": all colors in a grid. "Hero": first color large, the rest in a strip.
]]
local showcaseWidget: DockWidgetPluginGui? = nil
function ContactSheet.openShowcase(plugin: Plugin, entries: { Entry }, attachment: string, preset, opts)
	if not showcaseWidget then
		showcaseWidget = plugin:CreateDockWidgetPluginGui(
			"SecretCoUGCShowcase",
			DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, true, true, 540, 675, 360, 450)
		)
		;(showcaseWidget :: DockWidgetPluginGui).Title = "Secret Co Showcase (screenshot me)"
	end
	local widget = showcaseWidget :: DockWidgetPluginGui
	widget.Enabled = true
	for _, c in widget:GetChildren() do
		c:Destroy()
	end
	local card = C.new("Frame", { Size = UDim2.fromScale(1, 1), BorderSizePixel = 0, BackgroundColor3 = Color3.fromRGB(18, 16, 24), Parent = widget }, {
		C.new("UIGradient", {
			Color = ColorSequence.new(Color3.fromRGB(40, 22, 56), Color3.fromRGB(14, 14, 20)),
			Rotation = 90,
		}),
		C.new("UIPadding", {
			PaddingLeft = UDim.new(0.05, 0),
			PaddingRight = UDim.new(0.05, 0),
			PaddingTop = UDim.new(0.04, 0),
			PaddingBottom = UDim.new(0.04, 0),
		}),
	})
	local white = Color3.fromRGB(255, 255, 255)
	C.new("TextLabel", {
		Text = opts.title,
		FontFace = Theme.FontBold,
		TextScaled = true,
		TextColor3 = white,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0.09),
		Parent = card,
	})
	C.new("TextLabel", {
		Text = opts.subtitle,
		FontFace = Theme.FontMedium,
		TextScaled = true,
		TextColor3 = Color3.fromRGB(230, 180, 255),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0, 0.09),
		Size = UDim2.fromScale(1, 0.045),
		Parent = card,
	})
	local area = C.new("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0, 0.155),
		Size = UDim2.fromScale(1, 0.76),
		Parent = card,
	})
	local function tile(parent: Instance, e: Entry, pos: UDim2, size: UDim2)
		local t = C.new("Frame", {
			BackgroundColor3 = Color3.fromRGB(255, 255, 255),
			BackgroundTransparency = 0.92,
			Position = pos,
			Size = size,
			Parent = parent,
		}, { C.new("UICorner", { CornerRadius = UDim.new(0.08, 0) }) })
		local vpHolder = C.new("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 0.84), Parent = t })
		ContactSheet.viewport(vpHolder, e.accessory, attachment, preset)
		C.new("TextLabel", {
			Text = e.label,
			FontFace = Theme.FontMedium,
			TextScaled = true,
			TextColor3 = white,
			BackgroundTransparency = 1,
			Position = UDim2.fromScale(0.05, 0.84),
			Size = UDim2.fromScale(0.9, 0.13),
			Parent = t,
		})
	end
	local n = #entries
	if opts.layout == "Hero" and n > 1 then
		tile(area, entries[1], UDim2.fromScale(0.1, 0), UDim2.fromScale(0.8, 0.66))
		local rest = n - 1
		local w = 1 / math.max(rest, 1)
		for i = 2, n do
			tile(area, entries[i], UDim2.new(w * (i - 2), 3, 0.7, 0), UDim2.new(w, -6, 0.3, 0))
		end
	else
		local cols = if n <= 1 then 1 elseif n <= 4 then 2 elseif n <= 9 then 3 else 4
		local rows = math.ceil(n / cols)
		for i, e in entries do
			local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
			tile(
				area,
				e,
				UDim2.new(col / cols, 4, row / rows, 4),
				UDim2.new(1 / cols, -8, 1 / rows, -8)
			)
		end
	end
	C.new("TextLabel", {
		Text = opts.footer,
		FontFace = Theme.FontBold,
		TextScaled = true,
		TextColor3 = white,
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0, 0.935),
		Size = UDim2.fromScale(1, 0.05),
		Parent = card,
	})
	return widget
end

return ContactSheet
