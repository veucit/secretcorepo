--!strict
--[[
	Learned: fit numbers measured from real Marketplace hairs, per hair type. Pure.

	A measured hair is reduced to a few numbers in attachment space (HairAttachment = top of the
	head; +Y up, +Z back), the same units as HairTypes presets (Classic body scale):
	  width     item width (X) in studs
	  topAbove  item top this far above the attachment
	  back      item centre this far behind the attachment
	  height, depth   for reference
	Only these numbers (plus the asset id and name) are kept; the hair itself never is.

	A type's profile is the median of its samples (after leaving out clear outliers), and it
	replaces the built-in topAbove/back once at least MIN_SAMPLES hairs were measured (auto-fit
	never resizes, so width is information only). A remembered tweak's offset still applies on top.
]]

local Learned = {}

type Vec3 = { x: number, y: number, z: number }
type Box = { min: Vec3, max: Vec3 }

export type Sample = {
	id: number,
	name: string?,
	width: number,
	height: number,
	depth: number,
	topAbove: number,
	back: number,
	camera: { fill: number?, yaw: number?, pitch: number? }?,
}
export type Stat = { median: number, spread: number }
export type Profile = { n: number, width: Stat, topAbove: Stat, back: Stat, height: Stat, used: { number }, dropped: { number } }

Learned.MIN_SAMPLES = 3
Learned.MAX_SAMPLES = 40 -- per type; the oldest are dropped
Learned.FIELDS = { "width", "topAbove", "back", "height" }
Learned.OUTLIER_FLOOR = 0.25 -- studs

-- What a plausible hair looks like (Classic units). Anything else is not used.
Learned.LIMITS = {
	width = { 0.6, 6 },
	height = { 0.3, 8 },
	depth = { 0.3, 6 },
	topAbove = { -1, 3 },
	back = { -1.5, 2.5 },
}

local function round(v: number, step: number?): number
	local s = step or 1e-3
	return math.floor(v / s + 0.5) * s
end

-- Numbers from an item box in attachment space.
function Learned.measure(box: Box): { width: number, height: number, depth: number, topAbove: number, back: number }
	return {
		width = round(box.max.x - box.min.x),
		height = round(box.max.y - box.min.y),
		depth = round(box.max.z - box.min.z),
		topAbove = round(box.max.y),
		back = round((box.min.z + box.max.z) / 2),
	}
end

-- nil when plausible, else why not.
function Learned.implausible(m: { [string]: any }): string?
	for k, lim in Learned.LIMITS do
		local v = m[k]
		if type(v) ~= "number" or v ~= v then
			return k .. " missing"
		end
		if v < lim[1] or v > lim[2] then
			return string.format("%s %.2f is outside %.1f..%.1f", k, v, lim[1], lim[2])
		end
	end
	return nil
end

local function median(xs: { number }): number
	local t = table.clone(xs)
	table.sort(t)
	local n = #t
	if n == 0 then
		return 0
	end
	if n % 2 == 1 then
		return t[(n + 1) // 2]
	end
	return (t[n // 2] + t[n // 2 + 1]) / 2
end
Learned.median = median

-- Median absolute deviation (the spread around the median).
local function mad(xs: { number }, m: number): number
	local d = {}
	for _, x in xs do
		table.insert(d, math.abs(x - m))
	end
	return median(d)
end

--[[
	Profile from samples: leave a sample out (listed in `dropped`) when any field is more than 3
	robust spreads (MAD), and at least OUTLIER_FLOOR, from the median; then take medians.
]]
function Learned.aggregate(samples: { Sample }): Profile?
	if #samples == 0 then
		return nil
	end
	local keep = {}
	for _, s in samples do
		table.insert(keep, s)
	end
	if #samples >= 4 then
		local filtered = {}
		for _, s in samples do
			local ok = true
			for _, f in Learned.FIELDS do
				local xs = {}
				for _, o in samples do
					table.insert(xs, (o :: any)[f])
				end
				local m = median(xs)
				-- 3 robust spreads, but never less than a quarter stud: real hairs of one type
				-- naturally differ by that much, only a clearly odd one is left out
				if math.abs((s :: any)[f] - m) > math.max(3 * 1.4826 * mad(xs, m), Learned.OUTLIER_FLOOR) then
					ok = false
				end
			end
			if ok then
				table.insert(filtered, s)
			end
		end
		if #filtered >= math.max(3, #samples // 2) then
			keep = filtered
		end
	end
	local out: any = { n = #keep, used = {}, dropped = {} }
	local kept = {}
	for _, s in keep do
		table.insert(out.used, s.id)
		kept[s] = true
	end
	for _, s in samples do
		if not kept[s] then
			table.insert(out.dropped, s.id)
		end
	end
	for _, f in Learned.FIELDS do
		local xs = {}
		for _, s in keep do
			table.insert(xs, (s :: any)[f])
		end
		local m = median(xs)
		out[f] = { median = round(m), spread = round(mad(xs, m)) }
	end
	return out
end

-- Add (or replace, same id) a sample in a type's list, newest last, capped.
function Learned.add(list: { Sample }, s: Sample): { Sample }
	local out = {}
	for _, o in list do
		if o.id ~= s.id then
			table.insert(out, o)
		end
	end
	table.insert(out, s)
	while #out > Learned.MAX_SAMPLES do
		table.remove(out, 1)
	end
	return out
end

-- The hair-type preset with the learned numbers in place of the built-in ones (when there are
-- enough samples). Returns the preset and whether learned numbers were used.
function Learned.preset(base: any, profile: Profile?): (any, boolean)
	if not base or not profile or profile.n < Learned.MIN_SAMPLES or (base.width or 0) <= 0 then
		return base, false
	end
	local p = table.clone(base)
	p.width = profile.width.median
	p.topAbove = profile.topAbove.median
	p.back = profile.back.median
	return p, true
end

-- Ids from text like "123, 456 https://www.roblox.com/catalog/789/Name" (deduped, in order).
function Learned.parseIds(text: string): { number }
	local out, seen = {}, {}
	for digits in string.gmatch(text or "", "%d+") do
		local n = tonumber(digits)
		if n and #digits >= 5 and #digits <= 16 and not seen[n] then
			seen[n] = true
			table.insert(out, n)
		end
	end
	return out
end

return Learned
