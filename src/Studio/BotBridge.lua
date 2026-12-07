--[[
	BotBridge: the plugin's "Grok Bot mode". Off by default.

	When on, the plugin talks to Secret Co Studio Control running on THIS PC
	(http://localhost:8766 - never the internet), about once a second:
	  - sends every staged item: title, description, Hair, Secret Co, status (Ready / Needs fix /
	    Uploaded) and plain-English problems, so the AI can read them as cheap text
	  - runs the commands Studio Control asks for:
	      select         select the item in Studio (the Explorer shows it)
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
	return self
end

local function entryByTitle(title: string)
	local want = string.lower(title or "")
	for _, e in Store.listItems() do
		if e.accessory and string.lower(e.accessory.Name) == want then
			return e
		end
	end
	return nil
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
	local sel = Store.accessoryFrom(Selection:Get()[1])
	return { items = items, selected = if sel then sel.Name else nil }
end

function BotBridge:run(cmd): (boolean, string, any)
	local e = entryByTitle(cmd.title)
	if not e then
		return false, `No item called "{cmd.title}" in Studio.`, nil
	end
	if cmd.op == "select" then
		Selection:Set({ e.accessory })
		return true, "selected", nil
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
			item = { status = info.status, problems = info.problems }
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
