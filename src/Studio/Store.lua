--[[
	Store: where prepared items live in the place, and their checklist metadata.

	Layout (in Workspace so items can be seen and thumbnails framed):

	  SecretCo UGC                      Folder
	    <Style>                         Folder   (attr SCU_Style)
	      _Master                       Folder   (attr SCU_IsMaster = true)
	        <Accessory>                 the fitted base accessory recolors are cloned from
	      <Item Name>                   Folder   (attrs: SCU_Color, SCU_Description, SCU_Price,
	        <Accessory>                           SCU_Uploaded, SCU_Index)

	Metadata lives on the wrapper Folder, never on the Accessory: Roblox's upload validation may
	reject attributes on the uploaded instance tree, and the wrapper is not uploaded.
]]

local Workspace = game:GetService("Workspace")

local Core = script.Parent.Parent.Core
local Constants = require(Core.Constants)

local Store = {}

local P = Constants.META_PREFIX

function Store.getRoot(create: boolean?): Folder?
	local root = Workspace:FindFirstChild(Constants.ROOT_FOLDER)
	if not root and create then
		root = Instance.new("Folder")
		root.Name = Constants.ROOT_FOLDER
		root.Parent = Workspace
	end
	return root
end

local function styleFolderName(style: string): string
	local s = string.gsub(style, "^%s*(.-)%s*$", "%1")
	return if s == "" then "Untitled Style" else s
end

function Store.getStyleFolder(style: string, create: boolean?): Folder?
	local root = Store.getRoot(create)
	if not root then
		return nil
	end
	local name = styleFolderName(style)
	local folder = root:FindFirstChild(name)
	if not folder and create then
		folder = Instance.new("Folder")
		folder.Name = name
		folder:SetAttribute(P .. "Style", style)
		folder.Parent = root
	end
	return folder
end

function Store.getMasterWrapper(style: string, create: boolean?): Folder?
	local styleFolder = Store.getStyleFolder(style, create)
	if not styleFolder then
		return nil
	end
	local w = styleFolder:FindFirstChild(Constants.MASTER_FOLDER)
	if not w and create then
		w = Instance.new("Folder")
		w.Name = Constants.MASTER_FOLDER
		w:SetAttribute(P .. "IsMaster", true)
		w.Parent = styleFolder
	end
	return w
end

function Store.getMaster(style: string): Accessory?
	local w = Store.getMasterWrapper(style, false)
	return w and w:FindFirstChildWhichIsA("Accessory") or nil
end

-- Put `accessory` in its own wrapper folder under the style folder.
function Store.wrap(accessory: Accessory, style: string, meta: { [string]: any }): Folder
	local styleFolder = Store.getStyleFolder(style, true) :: Folder
	local wrapper = Instance.new("Folder")
	wrapper.Name = accessory.Name
	for k, v in meta do
		wrapper:SetAttribute(P .. k, v)
	end
	wrapper.Parent = styleFolder
	accessory.Parent = wrapper
	return wrapper
end

function Store.getMeta(wrapper: Instance, key: string): any
	return wrapper:GetAttribute(P .. key)
end

function Store.setMeta(wrapper: Instance, key: string, value: any)
	wrapper:SetAttribute(P .. key, value)
end

export type Entry = {
	wrapper: Folder,
	accessory: Accessory?,
	style: string,
	color: string,
	index: number,
}

-- All prepared items (not masters), ordered by style then index.
function Store.listItems(): { Entry }
	local out = {}
	local root = Store.getRoot(false)
	if not root then
		return out
	end
	for _, styleFolder in root:GetChildren() do
		if not styleFolder:IsA("Folder") then
			continue
		end
		local style = styleFolder:GetAttribute(P .. "Style") or styleFolder.Name
		for _, wrapper in styleFolder:GetChildren() do
			if wrapper:IsA("Folder") and not wrapper:GetAttribute(P .. "IsMaster") then
				table.insert(out, {
					wrapper = wrapper,
					accessory = wrapper:FindFirstChildWhichIsA("Accessory"),
					style = style,
					color = wrapper:GetAttribute(P .. "Color") or "",
					index = wrapper:GetAttribute(P .. "Index") or 0,
				})
			end
		end
	end
	table.sort(out, function(a, b)
		if a.style ~= b.style then
			return a.style < b.style
		end
		if a.index ~= b.index then
			return a.index < b.index
		end
		return a.wrapper.Name < b.wrapper.Name
	end)
	return out
end

function Store.findItemByColor(style: string, color: string): Folder?
	local styleFolder = Store.getStyleFolder(style, false)
	if not styleFolder then
		return nil
	end
	local key = string.lower(color)
	for _, w in styleFolder:GetChildren() do
		local c = w:GetAttribute(P .. "Color")
		if w:IsA("Folder") and type(c) == "string" and string.lower(c) == key then
			return w
		end
	end
	return nil
end

-- If an Accessory (or something inside one) is selected, return that Accessory and its wrapper.
function Store.accessoryFrom(inst: Instance?): (Accessory?, Folder?)
	local cur = inst
	while cur and not cur:IsA("Accessory") do
		cur = cur.Parent
	end
	if not cur then
		if inst and inst:IsA("Folder") then
			local acc = inst:FindFirstChildWhichIsA("Accessory")
			if acc then
				return acc, inst
			end
		end
		return nil, nil
	end
	local parent = cur.Parent
	local wrapper = if parent and parent:IsA("Folder") and parent:GetAttribute(P .. "Color") ~= nil then parent else nil
	return cur :: Accessory, wrapper
end

--[[
	Reset helpers. They only ever remove things this plugin generated (style folders under
	"SecretCo UGC", preview/check rigs). Your imported meshes are never inside these folders,
	because masters are built from copies. Wrap calls in Util.record so Ctrl+Z restores.
]]
function Store.removeStyle(style: string): boolean
	local folder = Store.getStyleFolder(style, false)
	if folder then
		folder:Destroy()
		return true
	end
	return false
end

function Store.batches(): { string }
	local out, seen = {}, {}
	local root = Store.getRoot(false)
	for _, f in (root and root:GetChildren() or {}) do
		local b = f:GetAttribute(P .. "Batch")
		if type(b) == "string" and not seen[b] then
			seen[b] = true
			table.insert(out, b)
		end
	end
	table.sort(out)
	return out
end

-- Remove every style folder created by bulk batch `batchId`. Returns style names removed.
function Store.removeBatch(batchId: string): { string }
	local removed = {}
	local root = Store.getRoot(false)
	for _, f in (root and root:GetChildren() or {}) do
		if f:GetAttribute(P .. "Batch") == batchId then
			table.insert(removed, f.Name)
			f:Destroy()
		end
	end
	return removed
end

return Store
