--!strict
--[[
	HairTypes: auto-fit presets per hair type. Pure.

	All numbers are in attachment space (HairAttachment = top of the head; +Y up, -Z front),
	sized for the Classic body scale and multiplied by the body-scale factor
	(box width / Classic box width) for Normal/Slender.
	  width      target item width in studs
	  topAbove   item top this far above the attachment
	  back       item center this far behind the attachment (+Z)
	These are starting points (our estimates, not Roblox numbers). Every manual tweak you
	"remember" is stored per type and re-applied next time.
]]

local function import(name: string): any
	if script then
		return require((script :: any).Parent[name])
	end
	return (require :: any)("./" .. name)
end

local Bounds = import("Bounds")

local HairTypes = {}

type Vec3 = { x: number, y: number, z: number }
type Box = { min: Vec3, max: Vec3 }

-- camera: how its thumbnail is framed (fill = share of the picture, lift = aim up/down by this
-- share of the height). Long hair is aimed a little low; buns/pigtails get more room.
export type Camera = { fill: number, lift: number }
export type Preset = { key: string, label: string, width: number, topAbove: number, back: number, camera: Camera? }
export type Tweak = { scale: number, offset: { x: number, y: number, z: number } }

HairTypes.Presets = {
	{ key = "None", label = "None (just fit bounds)", width = 0, topAbove = 0, back = 0 },
	{ key = "ShortMessy", label = "Short messy", width = 1.55, topAbove = 0.30, back = 0.08, camera = { fill = 0.86, lift = 0.04 } },
	{ key = "Wolfcut", label = "Wolfcut", width = 1.75, topAbove = 0.38, back = 0.18, camera = { fill = 0.86, lift = 0.05 } },
	{ key = "LongWavy", label = "Long wavy", width = 1.95, topAbove = 0.35, back = 0.32, camera = { fill = 0.82, lift = -0.04 } },
	{ key = "Pigtails", label = "Pigtails", width = 2.70, topAbove = 0.35, back = 0.12, camera = { fill = 0.78, lift = 0.02 } },
	{ key = "Bun", label = "Bun", width = 1.50, topAbove = 0.90, back = 0.22, camera = { fill = 0.8, lift = 0.04 } },
} :: { Preset }

function HairTypes.get(key: string): Preset?
	for _, p in HairTypes.Presets do
		if p.key == key then
			return p
		end
	end
	return nil
end

-- The thumbnail preset with this hair type's framing (a "Custom" preset you set by hand is kept).
function HairTypes.camera(key: string, base: any): any
	local p = HairTypes.get(key)
	local out = table.clone(base or {})
	if p and p.camera and out.name ~= "Custom" then
		out.fill = p.camera.fill
		out.lift = p.camera.lift
	elseif out.fill == nil then
		out.fill = 0.85
	end
	return out
end

HairTypes.CLASSIC_HAIR_WIDTH = 3 -- Classic hair box width; scale factor = box width / this

function HairTypes.scaleFactor(boundsBox: Box): number
	return (boundsBox.max.x - boundsBox.min.x) / HairTypes.CLASSIC_HAIR_WIDTH
end

export type Step = { scale: number, translation: { x: number, y: number, z: number }, resultBox: Box }

--[[
	Step 1 of auto-fit: scale (about the item's center) and move so the item matches the preset
	(then optionally the remembered tweak). keepSize: never scale (the width and the tweak's scale
	are ignored); only move it to the preset's top height and depth. Snap-inside-bounds is a separate Bounds.computeFit.
]]
function HairTypes.place(item: Box, preset: Preset, sf: number, tweak: Tweak?, keepSize: boolean?): Step
	local size = Bounds.size(item)
	local c = Bounds.center(item)
	local s = 1
	if not keepSize and preset.width > 0 and size.x > 1e-6 then
		s = (preset.width * sf) / size.x
	end
	local scaled = Bounds.scaleAbout(item, c, s)
	local sz = Bounds.size(scaled)
	local target = {
		x = 0,
		y = preset.topAbove * sf - sz.y / 2,
		z = preset.back * sf,
	}
	if preset.width <= 0 then
		target = c -- "None": leave where it is
	end
	local t = { x = target.x - c.x, y = target.y - c.y, z = target.z - c.z }
	local box = Bounds.translate(scaled, t)

	if tweak then
		local bc = Bounds.center(box)
		if not keepSize then
			box = Bounds.scaleAbout(box, bc, tweak.scale)
			s *= tweak.scale
		end
		local off = { x = tweak.offset.x * sf, y = tweak.offset.y * sf, z = tweak.offset.z * sf }
		box = Bounds.translate(box, off)
		t = { x = t.x + off.x, y = t.y + off.y, z = t.z + off.z }
	end
	return { scale = s, translation = t, resultBox = box }
end

-- Tweak that turns the auto result `auto` into the user's final `final` box (both attachment space).
function HairTypes.tweakFrom(auto: Box, final: Box, sf: number): Tweak
	local aw = auto.max.x - auto.min.x
	local fw = final.max.x - final.min.x
	local ac, fc = Bounds.center(auto), Bounds.center(final)
	return {
		scale = if aw > 1e-6 then fw / aw else 1,
		offset = { x = (fc.x - ac.x) / sf, y = (fc.y - ac.y) / sf, z = (fc.z - ac.z) / sf },
	}
end

return HairTypes
