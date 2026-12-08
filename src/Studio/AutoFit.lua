--[[
	AutoFit: hair-type presets applied to an accessory, then snapped inside the bounds.

	1. HairTypes.place (with the numbers learned from Marketplace hairs, when 3+ were measured
	   for this type): scale to the preset width, center on the head (X), top at the preset
	   height above HairAttachment, preset depth bias (+ your remembered tweak).
	2. Fitter.fitInside: the minimal scale/move to be inside the Roblox bounds.
	The pre-snap result is returned so "Remember my tweak" can compare your manual edits to it.
]]

local Core = script.Parent.Parent.Core
local HairTypes = require(Core.HairTypes)
local Bounds = require(Core.Bounds)
local Util = require(script.Parent.Util)
local Fitter = require(script.Parent.Fitter)

local Learned = require(Core.Learned)

local AutoFit = {}

export type Last = { hairType: string, autoBox: Bounds.Box, sf: number, learned: number? }

-- hairType -> Learned.Profile? (numbers measured from Marketplace hairs). The app sets it.
AutoFit.learnedFor = nil :: ((string) -> any)?

function AutoFit.apply(accessory: Accessory, fitSettings, hairType: string, tweak: HairTypes.Tweak?): (Last?, string?)
	local preset: any = HairTypes.get(hairType)
	if not preset then
		return nil, "Unknown hair type " .. tostring(hairType)
	end
	local profile = nil
	if AutoFit.learnedFor then
		local okP, p = pcall(AutoFit.learnedFor, hairType)
		profile = if okP then p else nil
	end
	local usedLearned
	preset, usedLearned = Learned.preset(preset, profile)
	local item = Fitter.itemBox(accessory, fitSettings.attachment)
	local box = Fitter.boundsBox(fitSettings)
	if not item or not box then
		return nil, "No Handle/attachment or unknown bounds"
	end
	local sf = HairTypes.scaleFactor(box)
	local step = HairTypes.place(item, preset, sf, tweak)
	if math.abs(step.scale - 1) > 1e-6 then
		Fitter.scale(accessory, step.scale)
	end
	Fitter.nudge(accessory, fitSettings.attachment, Util.toVector3(step.translation))
	Fitter.fitInside(accessory, fitSettings)
	return { hairType = hairType, autoBox = step.resultBox, sf = sf, learned = if usedLearned then profile.n else nil }, nil
end

-- Tweak = difference between the last auto result and the accessory as it is now.
function AutoFit.tweakFromCurrent(accessory: Accessory, fitSettings, last: Last): HairTypes.Tweak?
	local now = Fitter.itemBox(accessory, fitSettings.attachment)
	if not now then
		return nil
	end
	return HairTypes.tweakFrom(last.autoBox, now, last.sf)
end

return AutoFit
