--[[
	AutoFit: hair-type presets applied to an accessory, then snapped inside the bounds.

	1. HairTypes.place: scale to the preset width, center on the head (X), top at the preset
	   height above HairAttachment, preset depth bias (+ your remembered tweak).
	2. Fitter.fitInside: the minimal scale/move to be inside the Roblox bounds.
	The pre-snap result is returned so "Remember my tweak" can compare your manual edits to it.
]]

local Core = script.Parent.Parent.Core
local HairTypes = require(Core.HairTypes)
local Bounds = require(Core.Bounds)
local Util = require(script.Parent.Util)
local Fitter = require(script.Parent.Fitter)

local AutoFit = {}

export type Last = { hairType: string, autoBox: Bounds.Box, sf: number }

function AutoFit.apply(accessory: Accessory, fitSettings, hairType: string, tweak: HairTypes.Tweak?): (Last?, string?)
	local preset = HairTypes.get(hairType)
	if not preset then
		return nil, "Unknown hair type " .. tostring(hairType)
	end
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
	return { hairType = hairType, autoBox = step.resultBox, sf = sf }, nil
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
