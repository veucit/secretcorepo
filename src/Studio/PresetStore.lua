--[[
	PresetStore: persists Core/Presets stores with plugin:GetSetting / plugin:SetSetting.
	Settings are saved per Roblox user on this computer (not in the place file).
]]

local Core = script.Parent.Parent.Core
local Constants = require(Core.Constants)
local Presets = require(Core.Presets)
local Learned = require(Core.Learned)

local PresetStore = {}
PresetStore.__index = PresetStore

function PresetStore.new(plugin: Plugin)
	local self = setmetatable({ plugin = plugin }, PresetStore)
	local ok, raw = pcall(function()
		return plugin:GetSetting(Constants.SETTINGS_KEY)
	end)
	self.store = Presets.normalizeStore(if ok then raw else nil)
	local okL, limits = pcall(function()
		return plugin:GetSetting(Constants.SETTINGS_KEY .. "_limits")
	end)
	self.limits = table.clone(Constants.Limits)
	if okL and type(limits) == "table" then
		for k, v in limits do
			if type(v) == "number" and self.limits[k] ~= nil then
				self.limits[k] = v
			end
		end
	end
	return self
end

function PresetStore:flush()
	pcall(function()
		self.plugin:SetSetting(Constants.SETTINGS_KEY, self.store)
	end)
end

function PresetStore:names()
	return Presets.names(self.store)
end

function PresetStore:get(name: string)
	local p = self.store.presets[name]
	return p and Presets.normalize(p)
end

function PresetStore:save(name: string, preset)
	local clean = Presets.save(self.store, name, preset)
	self:flush()
	return clean
end

function PresetStore:remove(name: string)
	local ok = Presets.remove(self.store, name)
	self:flush()
	return ok
end

function PresetStore:lastUsed()
	return self.store.lastUsed
end

-- The working (unsaved) state survives Studio restarts too.
function PresetStore:loadWorking()
	local ok, raw = pcall(function()
		return self.plugin:GetSetting(Constants.SETTINGS_KEY .. "_working")
	end)
	return Presets.normalize(if ok then raw else nil)
end

function PresetStore:saveWorking(preset)
	pcall(function()
		self.plugin:SetSetting(Constants.SETTINGS_KEY .. "_working", preset)
	end)
end

function PresetStore:setLimit(key: string, value: number)
	self.limits[key] = value
	pcall(function()
		self.plugin:SetSetting(Constants.SETTINGS_KEY .. "_limits", self.limits)
	end)
end

function PresetStore:resetLimits()
	self.limits = table.clone(Constants.Limits)
	pcall(function()
		self.plugin:SetSetting(Constants.SETTINGS_KEY .. "_limits", nil)
	end)
end

-- Remembered manual tweaks per hair type (Core/HairTypes Tweak), shared across styles.
function PresetStore:getTweak(hairType: string)
	local ok, all = pcall(function()
		return self.plugin:GetSetting(Constants.SETTINGS_KEY .. "_tweaks")
	end)
	if ok and type(all) == "table" and type(all[hairType]) == "table" then
		local t = all[hairType]
		if type(t.scale) == "number" and type(t.offset) == "table" then
			return t
		end
	end
	return nil
end

function PresetStore:setTweak(hairType: string, tweak)
	pcall(function()
		local all = self.plugin:GetSetting(Constants.SETTINGS_KEY .. "_tweaks")
		if type(all) ~= "table" then
			all = {}
		end
		all[hairType] = tweak
		self.plugin:SetSetting(Constants.SETTINGS_KEY .. "_tweaks", all)
	end)
end

-- Numbers measured from Marketplace hairs, per hair type (Core/Learned samples; numbers only).
function PresetStore:getLearned(): { [string]: any }
	local ok, all = pcall(function()
		return self.plugin:GetSetting(Constants.SETTINGS_KEY .. "_learned")
	end)
	local out = {}
	if ok and type(all) == "table" then
		for k, list in all do
			if type(k) == "string" and type(list) == "table" then
				local clean = {}
				for _, smp in list do
					if type(smp) == "table" and type(smp.id) == "number" and Learned.implausible(smp) == nil then
						table.insert(clean, smp)
					end
				end
				out[k] = clean
			end
		end
	end
	return out
end

function PresetStore:setLearned(all)
	pcall(function()
		self.plugin:SetSetting(Constants.SETTINGS_KEY .. "_learned", all)
	end)
end

function PresetStore:learnedProfile(hairType: string)
	local list = self:getLearned()[hairType]
	return if list then Learned.aggregate(list) else nil
end

-- Uploaded file -> asset ID, so Easy mode never uploads the same file twice.
function PresetStore:uploadCache()
	local key = Constants.SETTINGS_KEY .. "_uploads"
	return {
		get = function(k: string): string?
			local ok, all = pcall(function()
				return self.plugin:GetSetting(key)
			end)
			if ok and type(all) == "table" and type(all[k]) == "string" then
				return all[k]
			end
			return nil
		end,
		set = function(k: string, v: string)
			pcall(function()
				local all = self.plugin:GetSetting(key)
				if type(all) ~= "table" then
					all = {}
				end
				all[k] = v
				self.plugin:SetSetting(key, all)
			end)
		end,
	}
end

return PresetStore
