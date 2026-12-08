--[[
	Components: small, dependency-free UI building blocks for the dock widget.
	Everything is plain Instances, themed through UI/Theme.
]]

local Theme = require(script.Parent.Theme)

local C = {}

local counters: { [Instance]: number } = setmetatable({}, { __mode = "k" }) :: any
local overlayRoot: GuiObject? = nil

local function nextOrder(parent: Instance): number
	counters[parent] = (counters[parent] or 0) + 1
	return counters[parent]
end

function C.new(className: string, props: { [string]: any }?, children: { Instance }?): any
	local inst = Instance.new(className)
	local parent = nil
	for k, v in props or {} do
		if k == "Parent" then
			parent = v
		else
			(inst :: any)[k] = v
		end
	end
	for _, child in children or {} do
		child.Parent = inst
	end
	if parent then
		if inst:IsA("GuiObject") and (props == nil or props.LayoutOrder == nil) then
			inst.LayoutOrder = nextOrder(parent)
		end
		inst.Parent = parent
	end
	return inst
end

local function corner(r: number?)
	return C.new("UICorner", { CornerRadius = UDim.new(0, r or 4) })
end

local function padding(all: number, top: number?)
	return C.new("UIPadding", {
		PaddingLeft = UDim.new(0, all),
		PaddingRight = UDim.new(0, all),
		PaddingTop = UDim.new(0, top or all),
		PaddingBottom = UDim.new(0, all),
	})
end

local function vlist(gap: number?)
	return C.new("UIListLayout", {
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, gap or Theme.Gap),
		FillDirection = Enum.FillDirection.Vertical,
		HorizontalAlignment = Enum.HorizontalAlignment.Left,
	})
end

local function stroke(key: string)
	local s = C.new("UIStroke", { Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border })
	Theme.bind(s, { Color = key })
	return s
end

function C.setOverlayRoot(root: GuiObject)
	overlayRoot = root
end

-- Vertical scrolling page.
function C.page(parent: Instance): ScrollingFrame
	local page = C.new("ScrollingFrame", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 6,
		VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar,
		Visible = false,
		Parent = parent,
	}, { vlist(8), padding(8) })
	Theme.bind(page, { ScrollBarImageColor3 = "ScrollBar" })
	return page
end

-- Card with a title. Returns the content frame (vertical list).
function C.section(parent: Instance, title: string, subtitle: string?): Frame
	local card = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BorderSizePixel = 0,
		Parent = parent,
	}, { corner(6), stroke("CardBorder"), vlist(6), padding(10, 8) })
	Theme.bind(card, { BackgroundColor3 = "Card" })
	local head = C.new("TextLabel", {
		Text = title,
		FontFace = Theme.FontBold,
		TextSize = Theme.TextSize + 1,
		Size = UDim2.new(1, 0, 0, 20),
		BackgroundTransparency = 1,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = card,
	})
	Theme.bind(head, { TextColor3 = "MainText" })
	if subtitle then
		C.label(card, subtitle, { dim = true, small = true })
	end
	return card
end

function C.label(parent: Instance, text: string, opts: { dim: boolean?, small: boolean?, color: string?, mono: boolean?, rich: boolean? }?): TextLabel
	local o = opts or {}
	local l = C.new("TextLabel", {
		Text = text,
		RichText = o.rich == true,
		FontFace = if o.mono then Theme.FontMono else Theme.Font,
		TextSize = if o.small then Theme.SmallText else Theme.TextSize,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		TextWrapped = true,
		BackgroundTransparency = 1,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Parent = parent,
	})
	Theme.bind(l, { TextColor3 = o.color or (if o.dim then "DimmedText" else "MainText") })
	return l
end

-- Horizontal row of controls. Children size themselves; use C.flex for fill.
function C.row(parent: Instance, height: number?): Frame
	return C.new("Frame", {
		Size = UDim2.new(1, 0, 0, height or Theme.RowHeight),
		BackgroundTransparency = 1,
		Parent = parent,
	}, {
		C.new("UIListLayout", {
			SortOrder = Enum.SortOrder.LayoutOrder,
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, Theme.Gap),
			VerticalAlignment = Enum.VerticalAlignment.Center,
		}),
	})
end

-- Row with N equal-width cells (for button grids).
function C.grid(parent: Instance, columns: number, height: number?): Frame
	local f = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = parent,
	})
	local gap = Theme.Gap
	C.new("UIGridLayout", {
		SortOrder = Enum.SortOrder.LayoutOrder,
		CellPadding = UDim2.fromOffset(gap, gap),
		CellSize = UDim2.new(1 / columns, -gap * (columns - 1) / columns, 0, height or Theme.RowHeight),
		Parent = f,
	})
	return f
end

-- Small floating hint under a control while the mouse is over it.
local tooltipLabel: TextLabel? = nil
function C.attachTooltip(target: GuiObject, text: string)
	target.MouseEnter:Connect(function()
		local root = overlayRoot
		if not root then
			return
		end
		if tooltipLabel then
			tooltipLabel:Destroy()
		end
		local rel = target.AbsolutePosition - root.AbsolutePosition
		local l = C.new("TextLabel", {
			Name = "Tooltip",
			Text = text,
			FontFace = Theme.Font,
			TextSize = Theme.SmallText,
			TextWrapped = true,
			AutomaticSize = Enum.AutomaticSize.Y,
			Size = UDim2.fromOffset(math.max(160, math.min(target.AbsoluteSize.X, 280)), 0),
			Position = UDim2.fromOffset(rel.X, rel.Y + target.AbsoluteSize.Y + 4),
			BorderSizePixel = 0,
			ZIndex = 60,
			Parent = root,
		}, { corner(4), padding(6, 4) })
		Theme.bind(l, { BackgroundColor3 = "Tooltip", TextColor3 = "MainText" })
		tooltipLabel = l
	end)
	target.MouseLeave:Connect(function()
		if tooltipLabel then
			tooltipLabel:Destroy()
			tooltipLabel = nil
		end
	end)
end

function C.button(parent: Instance, text: string, onClick: () -> (), opts: { primary: boolean?, width: number?, danger: boolean?, tooltip: string?, big: boolean? }?): TextButton
	local o = opts or {}
	local bgKey = if o.primary then "Accent" elseif o.danger then "Fail" else "Button"
	local textKey = if o.primary or o.danger then "AccentText" else "ButtonText"
	local height = if o.big then 44 else Theme.RowHeight
	local b = C.new("TextButton", {
		Text = text,
		FontFace = if o.big then Theme.FontBold else Theme.FontMedium,
		TextSize = if o.big then Theme.TextSize + 3 else Theme.TextSize,
		AutoButtonColor = false,
		Size = if o.width then UDim2.new(0, o.width, 0, height) else UDim2.new(1, 0, 0, height),
		BorderSizePixel = 0,
		Parent = parent,
	}, {
		corner(4),
		-- long labels in narrow cells shrink (down to 9 px) instead of spilling onto the next button
		C.new("UITextSizeConstraint", { MaxTextSize = if o.big then Theme.TextSize + 3 else Theme.TextSize, MinTextSize = 9 }),
		C.new("UIPadding", { PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4) }),
	})
	b.TextScaled = true
	b.TextWrapped = true
	if not o.primary and not o.danger then
		stroke("Border").Parent = b
	end
	Theme.bind(b, { BackgroundColor3 = bgKey, TextColor3 = textKey })
	b.MouseEnter:Connect(function()
		b.BackgroundColor3 = Theme.color(bgKey):Lerp(Color3.new(1, 1, 1), 0.08)
	end)
	b.MouseLeave:Connect(function()
		b.BackgroundColor3 = Theme.color(bgKey)
	end)
	b.Activated:Connect(function()
		local ok, err = pcall(onClick)
		if not ok then
			warn("[Secret Co UGC] " .. tostring(err))
		end
	end)
	if o.tooltip then
		C.attachTooltip(b, o.tooltip)
	end
	return b
end

-- Progress bar with a caption. Returns { set(fraction, text), hide() }.
function C.progress(parent: Instance)
	local holder = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 40),
		BackgroundTransparency = 1,
		Visible = false,
		Parent = parent,
	})
	local track = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, 12),
		BorderSizePixel = 0,
		Parent = holder,
	}, { corner(6) })
	Theme.bind(track, { BackgroundColor3 = "InputFieldBackground" })
	local fill = C.new("Frame", {
		Name = "Fill",
		Size = UDim2.new(0, 0, 1, 0),
		BorderSizePixel = 0,
		Parent = track,
	}, { corner(6) })
	Theme.bind(fill, { BackgroundColor3 = "Accent" })
	local caption = C.new("TextLabel", {
		Name = "Caption",
		Text = "",
		Position = UDim2.fromOffset(0, 16),
		Size = UDim2.new(1, 0, 0, 20),
		BackgroundTransparency = 1,
		FontFace = Theme.Font,
		TextSize = Theme.SmallText,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = holder,
	})
	Theme.bind(caption, { TextColor3 = "SubText" })
	local self = { frame = holder, caption = caption, fraction = 0 }
	function self.set(f: number, text: string)
		self.fraction = math.clamp(f, 0, 1)
		holder.Visible = true
		fill.Size = UDim2.new(self.fraction, 0, 1, 0)
		caption.Text = text
	end
	function self.hide()
		holder.Visible = false
	end
	return self
end

function C.textbox(parent: Instance, opts: { text: string?, placeholder: string?, multiline: boolean?, height: number?, mono: boolean?, onChanged: ((string) -> ())?, onCommit: ((string) -> ())?, width: number? }?): TextBox
	local o = opts or {}
	local box = C.new("TextBox", {
		Text = o.text or "",
		PlaceholderText = o.placeholder or "",
		ClearTextOnFocus = false,
		MultiLine = o.multiline == true,
		TextWrapped = o.multiline == true,
		FontFace = if o.mono then Theme.FontMono else Theme.Font,
		TextSize = Theme.TextSize - (if o.mono then 1 else 0),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = if o.multiline then Enum.TextYAlignment.Top else Enum.TextYAlignment.Center,
		Size = UDim2.new(if o.width then 0 else 1, o.width or 0, 0, o.height or Theme.RowHeight),
		ClipsDescendants = true,
		BorderSizePixel = 0,
		Parent = parent,
	}, { corner(4), stroke("InputFieldBorder"), padding(6, if o.multiline then 4 else 0) })
	Theme.bind(box, { BackgroundColor3 = "InputFieldBackground", TextColor3 = "MainText", PlaceholderColor3 = "DimmedText" })
	if o.onChanged then
		box:GetPropertyChangedSignal("Text"):Connect(function()
			o.onChanged(box.Text)
		end)
	end
	if o.onCommit then
		box.FocusLost:Connect(function()
			o.onCommit(box.Text)
		end)
	end
	return box
end

-- Label on the left, control on the right. build(container) must create the control.
function C.field(parent: Instance, labelText: string, build: (Frame) -> Instance?, height: number?): Instance?
	local row = C.new("Frame", {
		Size = UDim2.new(1, 0, 0, height or Theme.RowHeight),
		BackgroundTransparency = 1,
		Parent = parent,
	})
	local l = C.new("TextLabel", {
		Text = labelText,
		FontFace = Theme.Font,
		TextSize = Theme.TextSize - 1,
		Size = UDim2.new(0, 104, 0, Theme.RowHeight),
		BackgroundTransparency = 1,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = row,
	})
	Theme.bind(l, { TextColor3 = "SubText" })
	local holder = C.new("Frame", {
		Position = UDim2.new(0, 108, 0, 0),
		Size = UDim2.new(1, -108, 1, 0),
		BackgroundTransparency = 1,
		Parent = row,
	})
	return build(holder)
end

export type Option = { value: string, label: string }

--[[
	Dropdown: button that opens a floating list on the overlay root.
	Returns an object with :set(value), :setOptions(options, value).
]]
function C.dropdown(parent: Instance, options: { Option }, value: string, onChange: (string) -> ())
	local self = { options = options, value = value }
	local button = C.new("TextButton", {
		Text = "",
		AutoButtonColor = false,
		Size = UDim2.new(1, 0, 0, Theme.RowHeight),
		BorderSizePixel = 0,
		Parent = parent,
	}, { corner(4), stroke("InputFieldBorder") })
	Theme.bind(button, { BackgroundColor3 = "InputFieldBackground" })
	local text = C.new("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(8, 0),
		Size = UDim2.new(1, -28, 1, 0),
		FontFace = Theme.Font,
		TextSize = Theme.TextSize,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = button,
	})
	Theme.bind(text, { TextColor3 = "MainText" })
	local arrow = C.new("TextLabel", {
		BackgroundTransparency = 1,
		Text = "▾",
		Position = UDim2.new(1, -22, 0, 0),
		Size = UDim2.new(0, 16, 1, 0),
		FontFace = Theme.Font,
		TextSize = Theme.TextSize,
		Parent = button,
	})
	Theme.bind(arrow, { TextColor3 = "DimmedText" })

	local list: Frame? = nil
	local function close()
		if list then
			list:Destroy()
			list = nil
		end
	end
	local function labelFor(v: string): string
		for _, o in self.options do
			if o.value == v then
				return o.label
			end
		end
		return v
	end
	function self.set(_, v: string)
		self.value = v
		text.Text = labelFor(v)
	end
	function self.setOptions(_, opts: { Option }, v: string?)
		self.options = opts
		self:set(v or (opts[1] and opts[1].value) or "")
	end
	self:set(value)

	button.Activated:Connect(function()
		if list then
			close()
			return
		end
		local root = overlayRoot
		if not root then
			return
		end
		local rel = button.AbsolutePosition - root.AbsolutePosition
		local itemH = 24
		local l = C.new("Frame", {
			Name = "DropdownList",
			Position = UDim2.fromOffset(rel.X, rel.Y + button.AbsoluteSize.Y + 2),
			Size = UDim2.fromOffset(button.AbsoluteSize.X, math.min(#self.options, 10) * itemH + 4),
			BorderSizePixel = 0,
			ZIndex = 50,
			Parent = root,
		}, { corner(4), stroke("Border") })
		Theme.bind(l, { BackgroundColor3 = "Dropdown" })
		local scroll = C.new("ScrollingFrame", {
			Size = UDim2.new(1, -4, 1, -4),
			Position = UDim2.fromOffset(2, 2),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ScrollBarThickness = 4,
			ZIndex = 51,
			Parent = l,
		}, { C.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }) })
		for _, o in self.options do
			local item = C.new("TextButton", {
				Text = "  " .. o.label,
				FontFace = Theme.Font,
				TextSize = Theme.TextSize,
				TextXAlignment = Enum.TextXAlignment.Left,
				Size = UDim2.new(1, 0, 0, itemH),
				BorderSizePixel = 0,
				AutoButtonColor = false,
				ZIndex = 52,
				Parent = scroll,
			})
			Theme.bind(item, {
				BackgroundColor3 = if o.value == self.value then "Item:Selected" else "Dropdown",
				TextColor3 = "MainText",
			})
			item.MouseEnter:Connect(function()
				item.BackgroundColor3 = Theme.color("Item:Hover")
			end)
			item.MouseLeave:Connect(function()
				item.BackgroundColor3 = Theme.color(if o.value == self.value then "Item:Selected" else "Dropdown")
			end)
			item.Activated:Connect(function()
				close()
				if o.value ~= self.value then
					self:set(o.value)
					onChange(o.value)
				end
			end)
		end
		list = l
	end)
	button.Destroying:Connect(close)
	self.button = button
	self.close = close
	return self
end

-- Segmented control: a row of toggle buttons, one active.
function C.segmented(parent: Instance, options: { Option }, value: string, onChange: (string) -> ())
	local self = { value = value, buttons = {} }
	local frame = C.grid(parent, #options, 26)
	local function paint()
		for v, b in self.buttons do
			local active = v == self.value
			Theme.bind(b, {
				BackgroundColor3 = if active then "Accent" else "Button",
				TextColor3 = if active then "AccentText" else "ButtonText",
			})
		end
	end
	for _, o in options do
		local b = C.new("TextButton", {
			Text = o.label,
			FontFace = Theme.FontMedium,
			TextSize = Theme.SmallText + 1,
			AutoButtonColor = false,
			BorderSizePixel = 0,
			Parent = frame,
		}, { corner(4) })
		self.buttons[o.value] = b
		b.Activated:Connect(function()
			if self.value ~= o.value then
				self.value = o.value
				paint()
				onChange(o.value)
			end
		end)
	end
	function self.set(_, v: string)
		self.value = v
		paint()
	end
	paint()
	return self
end

function C.checkbox(parent: Instance, text: string, value: boolean, onChange: (boolean) -> ())
	local self = { value = value }
	local row = C.row(parent, 24)
	local box = C.new("TextButton", {
		Text = "",
		Size = UDim2.fromOffset(18, 18),
		AutoButtonColor = false,
		BorderSizePixel = 0,
		Parent = row,
	}, { corner(3), stroke("CheckedFieldBorder") })
	local label = C.new("TextButton", {
		Text = text,
		BackgroundTransparency = 1,
		FontFace = Theme.Font,
		TextSize = Theme.TextSize - 1,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 20),
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = row,
	})
	Theme.bind(label, { TextColor3 = "MainText" })
	local function paint()
		box.Text = if self.value then "✓" else ""
		Theme.bind(box, {
			BackgroundColor3 = if self.value then "Accent" else "InputFieldBackground",
			TextColor3 = "AccentText",
		})
	end
	local function toggle()
		self.value = not self.value
		paint()
		onChange(self.value)
	end
	box.Activated:Connect(toggle)
	label.Activated:Connect(toggle)
	function self.set(_, v: boolean)
		self.value = v
		paint()
	end
	paint()
	return self
end

local STATUS_KEYS = {
	pass = "Pass",
	warn = "Warn",
	fail = "Fail",
	Ready = "Pass",
	["Needs fix"] = "Fail",
	Uploaded = "Uploaded",
	["Not checked"] = "DimmedText",
}

function C.pill(parent: Instance, text: string, status: string, width: number?): TextLabel
	local p = C.new("TextLabel", {
		Text = text,
		FontFace = Theme.FontBold,
		TextSize = Theme.SmallText - 1,
		Size = UDim2.fromOffset(width or 78, 20),
		BorderSizePixel = 0,
		Parent = parent,
	}, { corner(10) })
	Theme.bind(p, { BackgroundColor3 = STATUS_KEYS[status] or "Button", TextColor3 = "AccentText" })
	return p
end

function C.statusKey(status: string): string
	return STATUS_KEYS[status] or "MainText"
end

function C.divider(parent: Instance)
	local d = C.new("Frame", { Size = UDim2.new(1, 0, 0, 1), BorderSizePixel = 0, Parent = parent })
	Theme.bind(d, { BackgroundColor3 = "CardBorder" })
	return d
end

function C.clear(container: Instance)
	for _, child in container:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
	counters[container] = 0
end

return C
