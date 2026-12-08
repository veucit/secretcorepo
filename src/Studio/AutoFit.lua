--[[
	AutoFit: hair-type presets applied to an accessory, then snapped inside the bounds.

	NEVER resizes the hair (Noah's rule): only where it sits.
	1. HairTypes.place (with the numbers learned from Marketplace hairs, when 3+ were measured
	   for this type): center on the head (X), top at the preset height above HairAttachment,
	   preset depth bias (+ the position part of your remembered tweak).
	2. Fitter.fitInside without scaling: the minimal move to be inside the Roblox bounds. If the
	   hair is bigger than the bounds it stays where it was put and `inside` is false.
	The pre-snap result is returned so "Remember my tweak" can compare your manual edits to it.
]]

local Core = script.Parent.Parent.Core
local HairTypes = require(Core.HairTypes)
local Bounds = require(Core.Bounds)
local Util = require(script.Parent.Util)
local Fitter = require(script.Parent.Fitter)

local Learned = require(Core.Learned)

local AutoFit = {}

export type Last = {
	hairType: string,
	autoBox: Bounds.Box,
	sf: number,
	learned: number?,
	sizeBefore: { x: number, y: number, z: number }?,
	sizeAfter: { x: number, y: number, z: number }?,
	resized: boolean?, -- always false: auto-fit never resizes (Noah's rule); kept so a change would show
	inside: boolean?, -- inside Roblox's bounds after placing (false = bigger than the box: Noah decides)
}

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
	local handle = Util.findHandle(accessory)
	local before = if handle then handle.Size else nil
	-- Noah's rule: his hair meshes are never resized. Auto-fit (built-in or learned numbers) only
	-- sets where the hair sits: its top height above the head and how far back.
	local step = HairTypes.place(item, preset, sf, tweak, true)
	Fitter.nudge(accessory, fitSettings.attachment, Util.toVector3(step.translation))
	local fit = Fitter.fitInside(accessory, fitSettings, { noScale = true })
	local after = if handle then handle.Size else nil
	return {
		hairType = hairType,
		autoBox = step.resultBox,
		sf = sf,
		learned = if usedLearned then profile.n else nil,
		sizeBefore = if before then Util.toTable(before) else nil,
		sizeAfter = if after then Util.toTable(after) else nil,
		resized = before ~= nil and after ~= nil and (before - after).Magnitude > 1e-6,
		inside = fit == nil or fit.fits,
	}, nil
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
