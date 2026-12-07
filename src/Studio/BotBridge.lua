--[[
	BotBridge: the plugin's "Grok Bot mode". Off by default.

	When on, the plugin talks to Secret Co Studio Control running on THIS PC
	(http://localhost:8766 - never the internet), about once a second:
	  - sends every staged item: title, description, Hair, Secret Co, status (Ready / Needs fix /
	    Uploaded) and plain-English problems, so the AI can read them as cheap text
	  - gives each item a unique id (so same-named items / folders never mix up) and its Explorer path
	  - runs the commands Studio Control asks for (by id, or by title when it's unique):
	      select         select the item in Studio (the Explorer shows it)
	      is_selected    is exactly this Accessory selected right now? (fill-item checks before opening)
	      deselect       clear the selection (so fill-item can tell whether its click selected the item)
	      prep           clean it for Roblox's upload check, check it, select it if Ready
	      mark_uploaded  mark it uploaded (same as the Mark uploaded button)
	Every change is one undo step. Nothing is ever deleted except what the upload cleanup
	removes from the plugin's own staged copies.
]]

local HttpService = game:GetService("HttpService")
local Selection = game:GetService("Selection")

local Root = script.Parent.Parent
local Plain = require(Root.Core.Plain)
local HelperQueue = require(Root.Core.HelperQueue)
local Store = require(script.Parent.Store)
local Util = require(script.Parent.Util)
local SchemaClean = require(script.Parent.SchemaClean)
local AccessoryBuilder = require(script.Parent.AccessoryBuilder)
local EasyMode = require(script.Parent.EasyMode)
local Inspector = require(script.Parent.Inspector)

local BotBridge = {}
BotBridge.__index = BotBridge
BotBridge.URL = "http://localhost:8766"

export type Deps = {
	settings: () -> any, -- the working settings (style, typeKey, attachment, group...)
	limits: () -> { [string]: number },
	fitFor: (Accessory) -> any, -- { typeKey, attachment, bodyScale } for an item
	onChange: (() -> ())?, -- refresh the UI after a change
	onStatus: ((boolean) -> ())?, -- connected / not connected
	http: any?, -- HttpService (tests pass a fake)
}

function BotBridge.new(deps: Deps)
	local self = setmetatable({}, BotBridge)
	self.deps = deps
	self.http = deps.http or HttpService
	self.running = false
	self.connected = false
	self.cache = {} -- [wrapper] = { status, problems }
	self.ids = setmetatable({}, { __mode = "k" }) -- [accessory] = unique id (this session)
	self.nextId = 0
	return self
end

-- A unique id per item, so two items (or an item and its folder) with the same name never mix up.
function BotBridge:idFor(acc: Instance): string
	local id = self.ids[acc]
	if not id then
		self.nextId += 1
		id = "item-" .. self.nextId
		self.ids[acc] = id
	end
	return id
end

-- Names from the top of the Explorer down to the item, e.g. {"Workspace", "Folder", "Item"}.
local function pathOf(inst: Instance): { string }
	local names = {}
	local cur: Instance? = inst
	while cur and cur ~= game do
		table.insert(names, 1, cur.Name)
		cur = cur.Parent
	end
	return names
end
BotBridge.pathOf = pathOf

-- By id when given (exact); else by title, refusing when two items share it.
function BotBridge:entryFor(cmd): (any, string?)
	local want = string.lower(cmd.title or "")
	local hits = {}
	for _, e in Store.listItems() do
		if e.accessory then
			if cmd.item and self:idFor(e.accessory) == cmd.item then
				return e, nil
			end
			if not cmd.item and string.lower(e.accessory.Name) == want then
				table.insert(hits, e)
			end
		end
	end
	if cmd.item then
		return nil, `No item with id {cmd.item} (run items again).`
	end
	if #hits > 1 then
		return nil, `{#hits} items are called "{cmd.title}". Use the item's id (from items) instead.`
	end
	if #hits == 0 then
		return nil, `No item called "{cmd.title}" in Studio.`
	end
	return hits[1], nil
end

-- Is exactly this accessory selected in Studio?
local function onlySelected(acc: Instance): (boolean, string)
	local sel = Selection:Get()
	if #sel == 1 and sel[1] == acc then
		return true, "selected"
	end
	local names = {}
	for i, x in sel do
		if i > 3 then
			break
		end
		table.insert(names, table.concat(pathOf(x), " > ") .. " (" .. x.ClassName .. ")")
	end
	return false, if #sel == 0 then "nothing is selected" else "selected: " .. table.concat(names, "; ")
end

function BotBridge:check(e)
	local fs = self.deps.fitFor(e.accessory)
	local problems = EasyMode.validateItem(e.accessory, e.wrapper, fs, self.deps.limits())
	Inspector.clearCache()
	local texts = {}
	for _, p in problems do
		if p.severity == "fail" then
			table.insert(texts, p.text)
		end
	end
	local info = { status = if Plain.hasFail(problems) then "Needs fix" else "Ready", problems = texts }
	self.cache[e.wrapper] = info
	return info
end

function BotBridge:snapshot()
	local s = self.deps.settings()
	local raw = {}
	local entries = {}
	for _, e in Store.listItems() do
		if e.accessory then
			local desc = Store.getMeta(e.wrapper, "Description")
			self:idFor(e.accessory)
			table.insert(raw, {
				title = e.accessory.Name,
				description = if type(desc) == "string" then desc else "",
				typeKey = s.typeKey,
				style = e.style,
				color = e.color,
			})
			table.insert(entries, e)
		end
	end
	local q = HelperQueue.build(raw, s.uploadGroupName, s.uploadGroupId)
	local items = {}
	for i, it in q.items do
		local e = entries[i]
		local uploaded = Store.getMeta(e.wrapper, "Uploaded") == true
		local info = self.cache[e.wrapper]
		table.insert(items, {
			id = self:idFor(e.accessory),
			path = pathOf(e.accessory),
			title = it.title,
			description = it.description,
			category = it.category,
			creator = it.creator,
			style = it.style,
			color = it.color,
			uploaded = uploaded,
			status = if uploaded then "Uploaded" elseif info then info.status else "Not checked",
			problems = if info and not uploaded then info.problems else {},
		})
	end
	local sel = Selection:Get()
	local acc = #sel == 1 and Store.accessoryFrom(sel[1])
	local exact = acc and sel[1] == acc
	return {
		items = items,
		selected = if acc then acc.Name else nil,
		selected_id = if exact then self:idFor(acc) else nil, -- only when the Accessory itself is selected
	}
end

function BotBridge:run(cmd): (boolean, string, any)
	local e, err = self:entryFor(cmd)
	if not e then
		return false, err or "Item not found.", nil
	end
	if cmd.op == "select" then
		Selection:Set({ e.accessory })
		local ok, msg = onlySelected(e.accessory)
		return ok, msg, { id = self:idFor(e.accessory), path = pathOf(e.accessory) }
	elseif cmd.op == "deselect" then
		Selection:Set({})
		return true, "nothing selected", nil
	elseif cmd.op == "is_selected" then
		local ok, msg = onlySelected(e.accessory)
		return ok, msg, { id = self:idFor(e.accessory), path = pathOf(e.accessory) }
	elseif cmd.op == "prep" then
		if Store.getMeta(e.wrapper, "Uploaded") == true then
			return false, "That item is already marked uploaded.", nil
		end
		local fs = self.deps.fitFor(e.accessory)
		local cleaned = Util.record("Clean for upload (Grok Bot)", function()
			local h = Util.findHandle(e.accessory)
			if h then
				AccessoryBuilder.resetPhysics(h)
			end
			return SchemaClean.clean(e.accessory, fs.attachment)
		end)
		local info = self:check(e)
		local note = cleaned and SchemaClean.summary(e.accessory.Name, cleaned)
		if info.status ~= "Ready" then
			return false, "Needs fixing first: " .. table.concat(info.problems, " / "), info
		end
		Selection:Set({ e.accessory })
		local okSel, selMsg = onlySelected(e.accessory)
		if not okSel then
			return false, "Ready, but Studio didn't select it (" .. selMsg .. ").", info
		end
		info.id = self:idFor(e.accessory)
		info.path = pathOf(e.accessory)
		return true, if note then "ready (" .. note .. ")" else "ready", info
	elseif cmd.op == "mark_uploaded" then
		Util.record("Mark uploaded (Grok Bot)", function()
			Store.setMeta(e.wrapper, "Uploaded", true)
			Store.setMeta(e.wrapper, "UploadedAt", os.date("%Y-%m-%d"))
		end)
		return true, "marked uploaded", nil
	end
	return false, "Unknown command " .. tostring(cmd.op), nil
end

local function post(self, path: string, body): any
	local ok, res = pcall(function()
		return self.http:RequestAsync({
			Url = BotBridge.URL .. path,
			Method = "POST",
			Headers = { ["Content-Type"] = "application/json" },
			Body = self.http:JSONEncode(body),
		})
	end)
	if not ok or not res or not res.Success then
		return nil
	end
	local okJ, data = pcall(function()
		return self.http:JSONDecode(res.Body)
	end)
	return if okJ then data else nil
end

-- One sync: send the items, run whatever Studio Control asked for. Returns connected.
function BotBridge:tick(): boolean
	local reply = post(self, "/plugin/sync", self:snapshot())
	local was = self.connected
	self.connected = reply ~= nil
	if was ~= self.connected and self.deps.onStatus then
		self.deps.onStatus(self.connected)
	end
	if not reply then
		return false
	end
	local changed = false
	for _, cmd in reply.commands or {} do
		local okRun, ok, message, info = pcall(function()
			return self:run(cmd)
		end)
		if not okRun then
			ok, message, info = false, "The plugin hit an error: " .. tostring(ok), nil
		end
		changed = true
		local item = nil
		if info then
			item = { status = info.status, problems = info.problems, id = info.id, path = info.path }
		end
		post(self, "/plugin/result", { id = cmd.id, ok = ok, message = message, item = item })
	end
	if changed and self.deps.onChange then
		self.deps.onChange()
	end
	return true
end

function BotBridge:start()
	if self.running then
		return
	end
	self.running = true
	-- Check every item once so the AI sees real statuses straight away.
	for _, e in Store.listItems() do
		if e.accessory and Store.getMeta(e.wrapper, "Uploaded") ~= true then
			pcall(function()
				self:check(e)
			end)
		end
	end
	task.spawn(function()
		while self.running do
			self:tick()
			task.wait(if self.connected then 1 else 3)
		end
	end)
end

function BotBridge:stop()
	self.running = false
	if self.connected and self.deps.onStatus then
		self.deps.onStatus(false)
	end
	self.connected = false
end

return BotBridge
