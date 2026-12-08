--[[
	BotBridge: the plugin's "AI helper mode" (for Claude Code / Grok Bot through Studio Control).
	Off by default.

	When on, the plugin talks to Secret Co Studio Control running on THIS PC
	(http://127.0.0.1:8766 - never the internet), about once a second:
	  - sends every staged item: title, description, Hair, Secret Co, status (Ready / Needs fix /
	    Uploaded) and plain-English problems, so the AI can read them as cheap text
	  - gives each item a unique id (so same-named items / folders never mix up) and its Explorer path
	  - runs the commands Studio Control asks for (by id, or by title when it's unique):
	      select         select the item in Studio (the Explorer shows it)
	      is_selected    is exactly this Accessory selected right now? (fill-item checks before opening)
	      deselect       clear the selection (so fill-item can tell whether its click selected the item)
	      prep           clean it for Roblox's upload check, check it, select it if Ready
	      mark_uploaded  mark it uploaded (same as the Mark uploaded button)
	      fit_view       point the 3D view at the dummy's head wearing the hair (only the camera moves)
	      learn_hairs    measure public Marketplace hairs by catalog id (numbers only; see MarketLearn)
	      open_save      select it and open Studio's own Save to Roblox window for it
	                     (plugin:SaveSelectedToRoblox - the same window as Explorer > Save to Roblox;
	                     nothing is filled in or submitted by the plugin)
	Every change is one undo step. Nothing is ever deleted except what the upload cleanup
	removes from the plugin's own staged copies (never the item's own part).
]]

local HttpService = game:GetService("HttpService")
local ChangeHistoryService = game:GetService("ChangeHistoryService")
local Selection = game:GetService("Selection")

local Root = script.Parent.Parent
local Plain = require(Root.Core.Plain)
local HelperQueue = require(Root.Core.HelperQueue)
local BuildInfo = require(Root.Core.BuildInfo)
local Store = require(script.Parent.Store)
local Util = require(script.Parent.Util)
local SchemaClean = require(script.Parent.SchemaClean)
local AccessoryBuilder = require(script.Parent.AccessoryBuilder)
local EasyMode = require(script.Parent.EasyMode)
local Inspector = require(script.Parent.Inspector)
local Thumbnail = require(script.Parent.Thumbnail)
local HairTypes = require(Root.Core.HairTypes)
local ThumbnailMath = require(Root.Core.ThumbnailMath)
local Learned = require(Root.Core.Learned)
local MarketLearn = require(script.Parent.MarketLearn)

local BotBridge = {}
BotBridge.__index = BotBridge
-- 127.0.0.1, not "localhost": on Windows "localhost" can try ::1 first, which Studio Control doesn't use.
BotBridge.URL = "http://127.0.0.1:8766"

export type Deps = {
	settings: () -> any, -- the working settings (style, typeKey, attachment, group...)
	limits: () -> { [string]: number },
	fitFor: (Accessory) -> any, -- { typeKey, attachment, bodyScale } for an item
	onChange: (() -> ())?, -- refresh the UI after a change
	onStatus: ((boolean, string?) -> ())?, -- connected / not connected (+ why: "permission", "not running")
	http: any?, -- HttpService (tests pass a fake)
	plugin: any?, -- the plugin object (open_save uses plugin:SaveSelectedToRoblox)
	easy: (() -> any)?, -- the easy screen (hands-free run: pickers, Make everything, Continue)
	presets: (() -> any)?, -- the PresetStore (learn_hairs saves its numbers there)
}

function BotBridge.new(deps: Deps)
	local self = setmetatable({}, BotBridge)
	self.deps = deps
	self.http = deps.http or HttpService
	self.running = false
	self.connected = false
	self.gen = 0 -- bumps on every start/stop, so an old loop or a late reply can't act
	self.cache = {} -- [wrapper] = { status, problems }
	self.ids = {} -- [accessory] = unique id (pruned when the accessory is gone)
	self.nextId = 0
	-- a per-session prefix: ids from before a plugin reload never match a different item
	local okG, guid = pcall(function()
		return HttpService:GenerateGUID(false)
	end)
	self.instance = if okG and type(guid) == "string" then guid else tostring(os.clock())
	self.session = if okG and type(guid) == "string"
		then string.lower(string.sub(guid, 1, 4))
		else tostring(math.random(1000, 9999))
	self.lastError = nil
	return self
end

-- A unique id per item, so two items (or an item and its folder) with the same name never mix up.
function BotBridge:idFor(acc: Instance): string
	local id = self.ids[acc]
	if not id then
		self.nextId += 1
		id = self.session .. "-" .. self.nextId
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

local function listed()
	local out = {}
	for _, e in Store.listItems() do
		if e.accessory then
			table.insert(out, e)
		end
	end
	return out
end

-- By id when given (exact); else by title, refusing when two items share it.
function BotBridge:entryFor(cmd): (any, string?)
	local want = string.lower(cmd.title or "")
	local hits = {}
	for _, e in listed() do
		if cmd.item and self:idFor(e.accessory) == cmd.item then
			return e, nil
		end
		if not cmd.item and string.lower(e.accessory.Name) == want then
			table.insert(hits, e)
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

local function problemTexts(problems)
	local texts = {}
	for _, p in problems do
		if p.severity == "fail" then
			table.insert(texts, p.text)
		end
	end
	return texts
end

function BotBridge:check(e)
	local fs = self.deps.fitFor(e.accessory)
	local problems = EasyMode.validateItem(e.accessory, e.wrapper, fs, self.deps.limits())
	local info = { status = if Plain.hasFail(problems) then "Needs fix" else "Ready", problems = problemTexts(problems) }
	self.cache[e.wrapper] = info
	return info
end

-- Items changed (Make everything, Fix all, edits): statuses are re-checked a few per sync.
function BotBridge:invalidate()
	self.cache = {}
end

function BotBridge:checkSome(n: number, gen: number?)
	local done = 0
	for _, e in listed() do
		if done >= n or (gen and self.gen ~= gen) then
			break
		end
		if not self.cache[e.wrapper] and Store.getMeta(e.wrapper, "Uploaded") ~= true then
			pcall(function()
				self:check(e)
			end)
			done += 1
		end
	end
	if done > 0 then
		Inspector.clearCache()
	end
end

-- Commands this version knows (Studio Control only sends a copy the commands it lists).
BotBridge.OPS = {
	"select",
	"is_selected",
	"prep",
	"open_save",
	"mark_uploaded",
	"inspect_thumb",
	"thumb_adjust",
	"thumb_view",
	"pick_mesh",
	"pick_textures",
	"batch_start",
	"batch_status",
	"continue",
	"learn_hairs",
	"fit_view",
}
-- handled by the easy screen's hands-free run (no item needed)
local EASY_OPS = { pick_mesh = true, pick_textures = true, batch_start = true, batch_status = true, continue = true }

local function easyInfo(self)
	local easy = self.deps.easy and self.deps.easy()
	if not easy or not easy.batchInfo then
		return nil
	end
	local ok, info = pcall(easy.batchInfo)
	return if ok then info else nil
end

function BotBridge:snapshot()
	local s = self.deps.settings()
	local raw = {}
	local entries = {}
	local live = {}
	for _, e in listed() do
		local desc = Store.getMeta(e.wrapper, "Description")
		local okFit, fs = pcall(self.deps.fitFor, e.accessory)
		live[e.accessory] = true
		table.insert(raw, {
			title = e.accessory.Name,
			description = if type(desc) == "string" then desc else "",
			typeKey = if okFit and type(fs) == "table" and fs.typeKey then fs.typeKey else s.typeKey,
			style = e.style,
			color = e.color,
		})
		table.insert(entries, e)
	end
	for acc in self.ids do -- forget accessories that are gone
		if not live[acc] and acc.Parent == nil then
			self.ids[acc] = nil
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
	local selAcc = if #sel == 1 then Store.accessoryFrom(sel[1]) else nil
	local isItem = selAcc ~= nil and live[selAcc] == true
	return {
		items = items,
		selected = if isItem and selAcc then selAcc.Name else nil,
		-- only when the Accessory itself (one of the items) is selected, not its folder or Handle
		selected_id = if isItem and selAcc and sel[1] == selAcc then self:idFor(selAcc) else nil,
		-- so Studio Control can tell this copy of the plugin apart from an older one loaded too
		plugin_version = BuildInfo.version,
		instance = self.instance,
		ops = BotBridge.OPS,
		easy = easyInfo(self),
		learn = self.learnJob, -- the last learn_hairs run: { seq, state, done, total, message, data }
	}
end

local function busy(): boolean
	local ok, res = pcall(function()
		return ChangeHistoryService:IsRecordingInProgress()
	end)
	return ok and res == true
end

function BotBridge:run(cmd): (boolean, string, any)
	if cmd.op == "deselect" then -- needs no item
		Selection:Set({})
		return true, "nothing selected", nil
	end
	if cmd.op == "fit_view" then -- needs no item: only the camera moves (and the dummy is shown)
		local easy = self.deps.easy and self.deps.easy()
		if not easy or not easy.fitView then
			return false, "Open the plugin's easy screen in Studio (not Advanced tools) first.", nil
		end
		if busy() then
			return false, "Studio is busy with another step. Try again in a moment.", nil
		end
		local angle = if type(cmd.args) == "table" and type(cmd.args.angle) == "string" then cmd.args.angle else nil
		return easy.fitView(angle)
	end
	if cmd.op == "learn_hairs" then -- needs no item
		return self:learnHairs(type(cmd.args) == "table" and cmd.args or {})
	end
	if EASY_OPS[cmd.op] then
		local easy = self.deps.easy and self.deps.easy()
		if not easy or not easy.batchOp then
			return false, "Open the plugin's easy screen in Studio (not Advanced tools) first.", nil
		end
		if cmd.op ~= "batch_status" and cmd.op ~= "continue" and busy() then
			return false, "Studio is busy with another step. Try again in a moment.", nil
		end
		return easy.batchOp(cmd.op, cmd.args)
	end
	local e, err = self:entryFor(cmd)
	if not e then
		return false, err or "Item not found.", nil
	end
	local where = { id = self:idFor(e.accessory), path = pathOf(e.accessory) }
	if cmd.op == "select" then
		Selection:Set({ e.accessory })
		local ok, msg = onlySelected(e.accessory)
		return ok, msg, where
	elseif cmd.op == "is_selected" then
		local ok, msg = onlySelected(e.accessory)
		return ok, msg, where
	end
	if (cmd.op == "prep" or cmd.op == "mark_uploaded" or cmd.op == "open_save" or cmd.op == "thumb_adjust") and busy() then
		return false, "Studio is busy with another step (e.g. Make everything). Try again in a moment.", nil
	end
	if cmd.op == "prep" then
		if Store.getMeta(e.wrapper, "Uploaded") == true then
			return false, "That item is already marked uploaded.", nil
		end
		local fs = self.deps.fitFor(e.accessory)
		local cleaned = Util.record("Clean for upload (AI helper)", function()
			local h = Util.findHandle(e.accessory)
			if h then
				AccessoryBuilder.resetPhysics(h)
			end
			return SchemaClean.clean(e.accessory, fs.attachment)
		end)
		local info = self:check(e)
		Inspector.clearCache()
		local note = if type(cleaned) == "table" then SchemaClean.summary(e.accessory.Name, cleaned) else nil
		if info.status ~= "Ready" then
			return false, "Needs fixing first: " .. table.concat(info.problems, " / "), info
		end
		Selection:Set({ e.accessory })
		local okSel, selMsg = onlySelected(e.accessory)
		if not okSel then
			return false, "Ready, but Studio didn't select it (" .. selMsg .. ").", info
		end
		info.id = where.id
		info.path = where.path
		return true, if note then "ready (" .. note .. ")" else "ready", info
	elseif cmd.op == "open_save" then
		local p = self.deps.plugin
		if not p then
			return false, "The plugin can't open Save to Roblox here.", where
		end
		Selection:Set({ e.accessory })
		local okSel, selMsg = onlySelected(e.accessory)
		if not okSel then
			return false, "Couldn't select it (" .. selMsg .. ").", where
		end
		-- it may wait until the window closes: run it on its own, answer straight away
		task.spawn(function()
			local ok, err = pcall(function()
				p:SaveSelectedToRoblox()
			end)
			if not ok then
				warn("[Secret Co UGC] Couldn't open Save to Roblox: " .. tostring(err))
			end
		end)
		return true, "opening Save to Roblox", where
	elseif cmd.op == "inspect_thumb" then
		-- what a thumbnail looks like inside (e.g. one made with Roblox's UGC Custom Thumbnail Tool),
		-- so we can match its exact format
		local cfg = e.accessory:FindFirstChild("ThumbnailConfiguration")
		if not cfg then
			return false, "It has no ThumbnailConfiguration.", where
		end
		local handle = Util.findHandle(e.accessory)
		local lines = { cfg.ClassName .. " " .. cfg.Name }
		for k, v in cfg:GetAttributes() do
			table.insert(lines, "  attribute " .. k .. " = " .. tostring(v))
		end
		for _, d in cfg:GetDescendants() do
			local value = ""
			local okV, v = pcall(function()
				return (d :: any).Value
			end)
			if okV then
				if typeof(v) == "Instance" then
					value = v:GetFullName()
				elseif typeof(v) == "CFrame" then
					local cf = v :: CFrame
					local rx, ry, rz = cf:ToEulerAnglesXYZ()
					value = string.format("pos (%.3f, %.3f, %.3f) rot (%.1f, %.1f, %.1f)", cf.X, cf.Y, cf.Z, math.deg(rx), math.deg(ry), math.deg(rz))
					if handle then
						local w = handle.CFrame * cf
						value ..= string.format(" | if relative to Handle: camera %.3f studs from it", (w.Position - handle.Position).Magnitude)
						value ..= string.format(" | if world: %.3f studs from Handle", (cf.Position - handle.Position).Magnitude)
					end
				else
					value = tostring(v)
				end
			end
			table.insert(lines, "  " .. d:GetFullName():sub(#cfg:GetFullName() + 2) .. " (" .. d.ClassName .. ")" .. (if value ~= "" then " = " .. value else ""))
		end
		if handle then
			table.insert(lines, string.format("  Handle size (%.3f, %.3f, %.3f)", handle.Size.X, handle.Size.Y, handle.Size.Z))
			-- how much of a square picture the hair's box takes from that camera, at a few fields of
			-- view (Roblox doesn't publish its thumbnail FOV, so compare with an official-tool thumbnail)
			local value = cfg:FindFirstChildWhichIsA("CFrameValue")
			local s = self.deps.settings()
			local ours = ThumbnailMath.normalize(s.thumbnail).fov
			if value then
				table.insert(
					lines,
					string.format("  Roblox's thumbnail camera: FOV %d (vertical, square picture); our framing uses FOV %g", ThumbnailMath.ROBLOX_FOV, ours)
				)
				local okF, text = pcall(function()
					local cam = handle.CFrame * (value :: CFrameValue).Value
					local out = {}
					for _, fov in { 20, 32, 50, 70 } do
						local t = math.tan(math.rad(fov) / 2)
						local umin, umax, vmin, vmax = math.huge, -math.huge, math.huge, -math.huge
						local behind = false
						for _, sx in { -1, 1 } do
							for _, sy in { -1, 1 } do
								for _, sz in { -1, 1 } do
									local wp = handle.CFrame:PointToWorldSpace(Vector3.new(sx, sy, sz) * handle.Size / 2)
									local p = cam:PointToObjectSpace(wp)
									if p.Z >= -1e-3 then
										behind = true
									end
									local u, v = p.X / (-p.Z * t), p.Y / (-p.Z * t)
									umin, umax, vmin, vmax = math.min(umin, u), math.max(umax, u), math.min(vmin, v), math.max(vmax, v)
								end
							end
						end
						if behind then
							return "the camera is inside or behind the hair's box"
						end
						local fill = math.max(math.abs(umin), math.abs(umax), math.abs(vmin), math.abs(vmax))
						table.insert(out, string.format("FOV %d: fills %d%%, centre off by (%.2f, %.2f)", fov, math.floor(fill * 100 + 0.5), (umin + umax) / 2, (vmin + vmax) / 2))
					end
					return table.concat(out, "; ")
				end)
				table.insert(lines, "  Framing from this camera: " .. (if okF then text else "couldn't work it out"))
			end
		end
		return true, table.concat(lines, "\n"), where
	elseif cmd.op == "thumb_adjust" or cmd.op == "thumb_view" then
		local s = self.deps.settings()
		local fs = self.deps.fitFor(e.accessory)
		local attachment = if type(fs) == "table" and fs.attachment then fs.attachment else s.attachment
		local info = easyInfo(self)
		local stored = Store.getMeta(e.wrapper, "HairType")
		local hairType = if type(stored) == "string" then stored
			elseif info and type(info.hair_type) == "string" then info.hair_type
			else s.hairType
		local preset = HairTypes.camera(hairType or "None", s.thumbnail)
		local ok, msg = true, "The 3D view shows this item's thumbnail camera."
		if cmd.op == "thumb_adjust" then
			if info and (info.stage == "making" or info.stage == "fitting") then
				return false, "The hands-free run is " .. info.stage .. " (it sets every thumbnail): try again when it's done or paused.", where
			end
			local args = if type(cmd.args) == "table" then cmd.args else {}
			ok, msg = Util.record("Thumbnail camera (AI helper)", function()
				return Thumbnail.adjust(e.accessory, attachment, args, preset)
			end)
			ok, msg = ok == true, tostring(msg)
		end
		if ok and not Thumbnail.worldCamera(e.accessory) then
			return false, "It has no thumbnail camera yet (make everything, or studioctl thumb --reset).", where
		end
		if ok then
			local easy = self.deps.easy and self.deps.easy()
			if easy and easy.thumbChanged then
				pcall(easy.thumbChanged, e.accessory)
			else
				Thumbnail.previewInViewport(e.accessory, preset)
			end
		end
		return ok, msg, where
	elseif cmd.op == "mark_uploaded" then
		Util.record("Mark uploaded (AI helper)", function()
			Store.setMeta(e.wrapper, "Uploaded", true)
			Store.setMeta(e.wrapper, "UploadedAt", os.date("%Y-%m-%d"))
		end)
		return true, "marked uploaded", where
	end
	return false, "Unknown command " .. tostring(cmd.op), nil
end

--[[
	learn_hairs: measure public Marketplace hairs (MarketLearn), or show / forget what was learned.
	args: { action = "learn" | "show" | "reset", hair_type = "Wolfcut", ids = { 123, ... } }
	Never touches the place: the hairs are loaded unparented and destroyed after measuring.
]]
function BotBridge:learnHairs(args): (boolean, string, any)
	local presets = self.deps.presets and self.deps.presets()
	if not presets then
		return false, "This copy of the plugin can't save learned numbers.", nil
	end
	local action = if type(args.action) == "string" then args.action else "learn"
	local hairType = args.hair_type
	if hairType ~= nil and (type(hairType) ~= "string" or not HairTypes.get(hairType) or hairType == "None") then
		local keys = {}
		for _, p in HairTypes.Presets do
			if p.key ~= "None" then
				table.insert(keys, p.key)
			end
		end
		return false, "Unknown hair type " .. tostring(hairType) .. ". Use one of: " .. table.concat(keys, ", ") .. ".", nil
	end
	local store = {
		get = function()
			return presets:getLearned()
		end,
		set = function(all)
			presets:setLearned(all)
		end,
	}
	if action == "show" then
		local all = store.get()
		local lines, data = {}, {}
		for _, p in HairTypes.Presets do
			if p.key ~= "None" and (hairType == nil or hairType == p.key) then
				local prof = Learned.aggregate(all[p.key] or {})
				table.insert(lines, MarketLearn.describe(p.key, prof))
				local ids = {}
				for _, smp in all[p.key] or {} do
					table.insert(ids, { id = smp.id, name = smp.name, width = smp.width, top_above = smp.topAbove, back = smp.back, camera = smp.camera })
				end
				data[p.key] = { profile = MarketLearn.export(prof), samples = ids, builtin = { width = p.width, top_above = p.topAbove, back = p.back } }
			end
		end
		return true, table.concat(lines, "\n"), { data = data }
	elseif action == "reset" then
		local all = store.get()
		if hairType then
			all[hairType] = nil
		else
			all = {}
		end
		store.set(all)
		return true, "Forgot the marketplace numbers for " .. (hairType or "every hair type") .. ": auto-fit uses the built-in numbers.", nil
	elseif action ~= "learn" then
		return false, "Unknown action " .. tostring(action) .. " (learn, show or reset).", nil
	end
	if not hairType then
		return false, "Say which hair type these hairs are (e.g. Wolfcut).", nil
	end
	local info = easyInfo(self)
	if info and (info.stage == "making" or info.stage == "fitting") then
		return false, "The hands-free run is " .. info.stage .. ": learn when it's done or paused.", nil
	end
	local ids = {}
	for _, v in (if type(args.ids) == "table" then args.ids else {}) do
		local n = tonumber(v)
		if n and n > 0 and n == math.floor(n) and not table.find(ids, n) then
			table.insert(ids, n)
		end
	end
	if #ids == 0 then
		return false, "Give catalog ids (numbers or catalog links).", nil
	end
	if #ids > MarketLearn.MAX_IDS then
		return false, "At most " .. MarketLearn.MAX_IDS .. " ids at a time.", nil
	end
	if self.learnJob and self.learnJob.state == "running" then
		return false, "Still measuring the last hairs: wait for them (studioctl learn waits by itself).", nil
	end
	-- measuring takes a second or two per hair: do it beside the sync loop (which keeps talking to
	-- Studio Control), and report progress and the result in every sync (snapshot.learn)
	self.learnSeq = (self.learnSeq or 0) + 1
	local job = { seq = self.learnSeq, state = "running", done = 0, total = #ids, hair_type = hairType }
	self.learnJob = job
	local gen = self.gen
	task.spawn(function()
		local okRun, ok, msg, data = pcall(MarketLearn.learn, store, hairType, ids, function(n)
			job.done = n
		end, function()
			return self.gen ~= gen
		end)
		if not okRun then
			ok, msg, data = false, "The plugin hit an error: " .. tostring(ok), nil
		end
		job.state = if ok then "done" else "error"
		job.message = tostring(msg)
		job.data = data
		if self.deps.onChange then
			pcall(self.deps.onChange)
		end
	end)
	return true, string.format("Measuring %d hair(s)…", #ids), { learnSeq = job.seq }
end

local function post(self, path: string, body): any
	local okE, encoded = pcall(function()
		return self.http:JSONEncode(body)
	end)
	if not okE then
		self.lastError = "couldn't encode the items: " .. tostring(encoded)
		warn("[Secret Co UGC] AI helper: " .. self.lastError)
		return nil
	end
	local ok, res = pcall(function()
		return self.http:RequestAsync({
			Url = BotBridge.URL .. path,
			Method = "POST",
			Headers = { ["Content-Type"] = "application/json" },
			Body = encoded,
		})
	end)
	if not ok then
		local msg = string.lower(tostring(res))
		if
			string.find(msg, "permission", 1, true)
			or string.find(msg, "not allowed", 1, true)
			or string.find(msg, "denied", 1, true)
		then
			self.lastError = "permission"
		else
			self.lastError = "not running"
		end
		return nil
	end
	if not res or not res.Success then
		self.lastError = "not running"
		return nil
	end
	local okJ, data = pcall(function()
		return self.http:JSONDecode(res.Body)
	end)
	if not okJ or type(data) ~= "table" then
		self.lastError = "bad reply"
		return nil
	end
	self.lastError = nil
	return data
end

function BotBridge:setConnected(c: boolean)
	local was = self.connected
	self.connected = c
	if was ~= c and self.deps.onStatus then
		pcall(self.deps.onStatus, c, self.lastError)
	end
end

-- One sync: send the items, run whatever Studio Control asked for. Returns connected.
function BotBridge:tick(gen: number?): boolean
	local myGen = gen or self.gen
	local reply = post(self, "/plugin/sync", self:snapshot())
	if self.gen ~= myGen then -- stopped (or restarted) while waiting: ignore this reply
		return false
	end
	self:setConnected(reply ~= nil)
	if not reply then
		return false
	end
	local cmds = reply.commands
	if type(cmds) ~= "table" then
		cmds = {}
	end
	local changed = false
	for _, cmd in cmds do
		if self.gen ~= myGen then
			return false
		end
		if type(cmd) ~= "table" then
			continue
		end
		local okRun, ok, message, info = pcall(function()
			return self:run(cmd)
		end)
		if not okRun then
			ok, message, info = false, "The plugin hit an error: " .. tostring(ok), nil
		end
		changed = true
		local item = nil
		if type(info) == "table" then
			item = { status = info.status, problems = info.problems, id = info.id, path = info.path }
		end
		post(self, "/plugin/result", {
			id = cmd.id,
			ok = ok == true,
			message = tostring(message),
			item = item,
			picker_seq = if type(info) == "table" then info.pickerSeq else nil,
			data = if type(info) == "table" then info.data else nil,
			learn_seq = if type(info) == "table" then info.learnSeq else nil,
		})
	end
	if changed and self.deps.onChange then
		pcall(self.deps.onChange)
	end
	return true
end

function BotBridge:start()
	if self.running then
		return
	end
	self.running = true
	self.gen += 1
	local gen = self.gen
	self:invalidate()
	-- any undo step (Make everything, Fix all, a manual edit, undo/redo) can change statuses
	self.conns = {}
	for _, ev in { "OnRecordingFinished", "OnUndo", "OnRedo" } do
		pcall(function()
			table.insert(self.conns, (ChangeHistoryService :: any)[ev]:Connect(function()
				self:invalidate()
			end))
		end)
	end
	task.spawn(function()
		while self.running and self.gen == gen do
			local ok, err = pcall(function()
				self:tick(gen)
				if self.connected and self.gen == gen then
					self:checkSome(2, gen) -- a couple of items per sync: statuses fill in without freezing Studio
				end
			end)
			if not ok then
				warn("[Secret Co UGC] AI helper: " .. tostring(err))
			end
			task.wait(if self.connected then 1 else 3)
		end
	end)
end

function BotBridge:stop()
	self.running = false
	self.gen += 1
	for _, c in self.conns or {} do
		pcall(function()
			c:Disconnect()
		end)
	end
	self.conns = {}
	self:setConnected(false)
end

return BotBridge
