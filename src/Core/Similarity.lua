--!strict
--[[
	Similarity: flag recolors that are too close to each other or to the base texture.

	Roblox does not publish how it detects near-duplicate items. These thresholds are our own
	guess (editable in Settings): average per-texture CIEDE2000 under `block` = blocked, under
	`warn` = warning. Defaults: block 6, warn 12.

	Input distances can come from per-pixel comparison (ColorMath.meanPixelDelta, best) or mean
	colors (ColorMath.deltaE00 of stats.meanLab, fallback when pixels aren't available).
]]

local Similarity = {}

export type Level = "ok" | "warn" | "block"
export type Verdict = { level: Level, closest: string?, delta: number, reason: string }

Similarity.DEFAULT_WARN = 12
Similarity.DEFAULT_BLOCK = 6

--[[
	names: variant names (n). distance(i, j) -> deltaE between variant i and j; j = 0 means the base.
	includeBase: compare against the base texture too.
	Returns a verdict per variant. The later variant of a too-close pair is the one flagged, so
	the first of each look-alike group stays OK.
]]
function Similarity.check(
	names: { string },
	distance: (number, number) -> number,
	thresholds: { warn: number?, block: number? }?,
	includeBase: boolean?
): { Verdict }
	local warnT = thresholds and thresholds.warn or Similarity.DEFAULT_WARN
	local blockT = thresholds and thresholds.block or Similarity.DEFAULT_BLOCK
	local out: { Verdict } = {}
	for i = 1, #names do
		local closestName, closestD = nil :: string?, math.huge
		if includeBase then
			local d = distance(i, 0)
			if d < closestD then
				closestName, closestD = "the base texture", d
			end
		end
		for j = 1, i - 1 do
			local d = distance(i, j)
			if d < closestD then
				closestName, closestD = names[j], d
			end
		end
		local level: Level = "ok"
		local reason = "Distinct"
		if closestD < blockT then
			level = "block"
			reason = string.format("Too close to %s (ΔE %.1f < %g)", closestName or "?", closestD, blockT)
		elseif closestD < warnT then
			level = "warn"
			reason = string.format("Close to %s (ΔE %.1f < %g)", closestName or "?", closestD, warnT)
		end
		out[i] = {
			level = level,
			closest = closestName,
			delta = if closestD == math.huge then 0 else closestD,
			reason = reason,
		}
	end
	return out
end

function Similarity.counts(verdicts: { Verdict }): (number, number)
	local w, b = 0, 0
	for _, v in verdicts do
		if v.level == "warn" then
			w += 1
		elseif v.level == "block" then
			b += 1
		end
	end
	return w, b
end

return Similarity
