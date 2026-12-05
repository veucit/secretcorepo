--!native
--[[
	ColorMath: color spaces, color difference and pixel recoloring. Pure (works on Luau `buffer`s
	of RGBA8 pixels, the format EditableImage:ReadPixelsBuffer returns), so it runs in Studio and
	in the Lune tests.

	Color difference: CIEDE2000 (deltaE00). Rough guide: < 2 hard to see, 2-10 noticeable,
	> 10 clearly different colors.
]]

local ColorMath = {}

export type RGB = { r: number, g: number, b: number } -- 0..1
export type Lab = { L: number, a: number, b: number }

local function clamp01(x: number): number
	return if x < 0 then 0 elseif x > 1 then 1 else x
end

-- "#A1B2C3", "a1b2c3", "#abc" -> RGB or nil
function ColorMath.hexToRgb(hex: string): RGB?
	local h = string.match(hex, "^%s*#?(%x+)%s*$")
	if not h then
		return nil
	end
	if #h == 3 then
		h = string.gsub(h, "(%x)", "%1%1")
	end
	if #h ~= 6 then
		return nil
	end
	return {
		r = tonumber(string.sub(h, 1, 2), 16) :: number / 255,
		g = tonumber(string.sub(h, 3, 4), 16) :: number / 255,
		b = tonumber(string.sub(h, 5, 6), 16) :: number / 255,
	}
end

function ColorMath.rgbToHex(c: RGB): string
	return string.format(
		"#%02X%02X%02X",
		math.floor(clamp01(c.r) * 255 + 0.5),
		math.floor(clamp01(c.g) * 255 + 0.5),
		math.floor(clamp01(c.b) * 255 + 0.5)
	)
end

-- HSL (h 0..360, s/l 0..1)
function ColorMath.rgbToHsl(c: RGB): (number, number, number)
	local r, g, b = c.r, c.g, c.b
	local mx, mn = math.max(r, g, b), math.min(r, g, b)
	local l = (mx + mn) / 2
	if mx == mn then
		return 0, 0, l
	end
	local d = mx - mn
	local s = if l > 0.5 then d / (2 - mx - mn) else d / (mx + mn)
	local h
	if mx == r then
		h = (g - b) / d + (if g < b then 6 else 0)
	elseif mx == g then
		h = (b - r) / d + 2
	else
		h = (r - g) / d + 4
	end
	return h * 60, s, l
end

local function hue2rgb(p: number, q: number, t: number): number
	if t < 0 then
		t += 1
	end
	if t > 1 then
		t -= 1
	end
	if t < 1 / 6 then
		return p + (q - p) * 6 * t
	end
	if t < 1 / 2 then
		return q
	end
	if t < 2 / 3 then
		return p + (q - p) * (2 / 3 - t) * 6
	end
	return p
end

function ColorMath.hslToRgb(h: number, s: number, l: number): RGB
	if s <= 0 then
		return { r = l, g = l, b = l }
	end
	local hh = (h % 360) / 360
	local q = if l < 0.5 then l * (1 + s) else l + s - l * s
	local p = 2 * l - q
	return { r = hue2rgb(p, q, hh + 1 / 3), g = hue2rgb(p, q, hh), b = hue2rgb(p, q, hh - 1 / 3) }
end

-- sRGB (D65) <-> CIE Lab
local function toLinear(u: number): number
	return if u <= 0.04045 then u / 12.92 else ((u + 0.055) / 1.055) ^ 2.4
end
local function fromLinear(u: number): number
	return if u <= 0.0031308 then 12.92 * u else 1.055 * u ^ (1 / 2.4) - 0.055
end
local XN, YN, ZN = 0.95047, 1.0, 1.08883
local function f(t: number): number
	return if t > 216 / 24389 then t ^ (1 / 3) else (24389 / 27 * t + 16) / 116
end
local function finv(t: number): number
	local t3 = t * t * t
	return if t3 > 216 / 24389 then t3 else (116 * t - 16) / (24389 / 27)
end

function ColorMath.rgbToLab(c: RGB): Lab
	local r, g, b = toLinear(c.r), toLinear(c.g), toLinear(c.b)
	local x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / XN
	local y = (0.2126729 * r + 0.7151522 * g + 0.0721750 * b) / YN
	local z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / ZN
	local fx, fy, fz = f(x), f(y), f(z)
	return { L = 116 * fy - 16, a = 500 * (fx - fy), b = 200 * (fy - fz) }
end

function ColorMath.labToRgb(lab: Lab): RGB
	local fy = (lab.L + 16) / 116
	local fx = fy + lab.a / 500
	local fz = fy - lab.b / 200
	local x, y, z = finv(fx) * XN, finv(fy) * YN, finv(fz) * ZN
	local r = 3.2404542 * x - 1.5371385 * y - 0.4985314 * z
	local g = -0.9692660 * x + 1.8760108 * y + 0.0415560 * z
	local b = 0.0556434 * x - 0.2040259 * y + 1.0572252 * z
	return { r = clamp01(fromLinear(r)), g = clamp01(fromLinear(g)), b = clamp01(fromLinear(b)) }
end

function ColorMath.deltaE76(p: Lab, q: Lab): number
	local dL, da, db = p.L - q.L, p.a - q.a, p.b - q.b
	return math.sqrt(dL * dL + da * da + db * db)
end

-- CIEDE2000 (Sharma et al. 2005 reference formulation)
function ColorMath.deltaE00(p: Lab, q: Lab): number
	local L1, a1, b1 = p.L, p.a, p.b
	local L2, a2, b2 = q.L, q.a, q.b
	local C1 = math.sqrt(a1 * a1 + b1 * b1)
	local C2 = math.sqrt(a2 * a2 + b2 * b2)
	local Cbar = (C1 + C2) / 2
	local Cbar7 = Cbar ^ 7
	local G = 0.5 * (1 - math.sqrt(Cbar7 / (Cbar7 + 25 ^ 7)))
	local a1p, a2p = (1 + G) * a1, (1 + G) * a2
	local C1p = math.sqrt(a1p * a1p + b1 * b1)
	local C2p = math.sqrt(a2p * a2p + b2 * b2)
	local function hp(b: number, ap: number): number
		if b == 0 and ap == 0 then
			return 0
		end
		local h = math.deg(math.atan2(b, ap))
		return if h < 0 then h + 360 else h
	end
	local h1p, h2p = hp(b1, a1p), hp(b2, a2p)
	local dLp = L2 - L1
	local dCp = C2p - C1p
	local dhp
	if C1p * C2p == 0 then
		dhp = 0
	elseif math.abs(h2p - h1p) <= 180 then
		dhp = h2p - h1p
	elseif h2p - h1p > 180 then
		dhp = h2p - h1p - 360
	else
		dhp = h2p - h1p + 360
	end
	local dHp = 2 * math.sqrt(C1p * C2p) * math.sin(math.rad(dhp / 2))
	local Lbp = (L1 + L2) / 2
	local Cbp = (C1p + C2p) / 2
	local hbp
	if C1p * C2p == 0 then
		hbp = h1p + h2p
	elseif math.abs(h1p - h2p) <= 180 then
		hbp = (h1p + h2p) / 2
	elseif h1p + h2p < 360 then
		hbp = (h1p + h2p + 360) / 2
	else
		hbp = (h1p + h2p - 360) / 2
	end
	local T = 1
		- 0.17 * math.cos(math.rad(hbp - 30))
		+ 0.24 * math.cos(math.rad(2 * hbp))
		+ 0.32 * math.cos(math.rad(3 * hbp + 6))
		- 0.20 * math.cos(math.rad(4 * hbp - 63))
	local dTheta = 30 * math.exp(-(((hbp - 275) / 25) ^ 2))
	local Cbp7 = Cbp ^ 7
	local Rc = 2 * math.sqrt(Cbp7 / (Cbp7 + 25 ^ 7))
	local Sl = 1 + (0.015 * (Lbp - 50) ^ 2) / math.sqrt(20 + (Lbp - 50) ^ 2)
	local Sc = 1 + 0.045 * Cbp
	local Sh = 1 + 0.015 * Cbp * T
	local Rt = -math.sin(math.rad(2 * dTheta)) * Rc
	local tL, tC, tH = dLp / Sl, dCp / Sc, dHp / Sh
	return math.sqrt(tL * tL + tC * tC + tH * tH + Rt * tC * tH)
end

------------------------------------------------------------------------------------------------
-- Pixel buffers (RGBA8, row-major, width*height*4 bytes)
------------------------------------------------------------------------------------------------

export type Stats = { meanLab: Lab, meanRgb: RGB, count: number }

-- Mean color of pixels with alpha >= minAlpha (in Lab, averaged in Lab space).
function ColorMath.stats(buf: buffer, w: number, h: number, minAlpha: number?): Stats
	local amin = minAlpha or 128
	local sL, sa, sb, sr, sg, sbl, n = 0, 0, 0, 0, 0, 0, 0
	local total = w * h
	-- sample at most ~65k pixels for speed
	local step = math.max(1, math.floor(total / 65536))
	for i = 0, total - 1, step do
		local o = i * 4
		if buffer.readu8(buf, o + 3) >= amin then
			local c = { r = buffer.readu8(buf, o) / 255, g = buffer.readu8(buf, o + 1) / 255, b = buffer.readu8(buf, o + 2) / 255 }
			local lab = ColorMath.rgbToLab(c)
			sL += lab.L
			sa += lab.a
			sb += lab.b
			sr += c.r
			sg += c.g
			sbl += c.b
			n += 1
		end
	end
	if n == 0 then
		return { meanLab = { L = 0, a = 0, b = 0 }, meanRgb = { r = 0, g = 0, b = 0 }, count = 0 }
	end
	return {
		meanLab = { L = sL / n, a = sa / n, b = sb / n },
		meanRgb = { r = sr / n, g = sg / n, b = sbl / n },
		count = n,
	}
end

export type Mode = "keepShading" | "colorize" | "hueShift"

--[[
	Recolor one pixel. `base` = the base texture's mean Lab, `target` = target color Lab
	(+ its HSL for the HSL modes).
	keepShading: Lab. Lightness keeps the pixel's offset from the base mean (so highlights and
	             shadows survive) around the target's lightness; chroma comes from the target,
	             scaled by `contrast`. Works for black, white and blonde from any base.
	colorize:    HSL. Target hue + saturation, the pixel's lightness shifted by the difference
	             between target and base lightness.
	hueShift:    HSL. Only the hue changes (saturation/lightness kept) - classic hue rotation;
	             can't make black/white from a colored base.
]]
function ColorMath.makeRecolorer(mode: Mode, baseMean: Lab, target: RGB, contrast: number?): (number, number, number) -> (number, number, number)
	local k = contrast or 1
	local tLab = ColorMath.rgbToLab(target)
	local th, ts, tl = ColorMath.rgbToHsl(target)
	local baseRgb = ColorMath.labToRgb(baseMean)
	local _, _, bl = ColorMath.rgbToHsl(baseRgb)
	-- shading compresses toward very dark/light targets so they don't clip
	local headroom = math.min(tLab.L, 100 - tLab.L) / 50
	local shadeScale = k * math.clamp(0.35 + headroom, 0.35, 1)

	if mode == "hueShift" then
		return function(r, g, b)
			local _, s, l = ColorMath.rgbToHsl({ r = r, g = g, b = b })
			local c = ColorMath.hslToRgb(th, s, l)
			return c.r, c.g, c.b
		end
	elseif mode == "colorize" then
		return function(r, g, b)
			local _, _, l = ColorMath.rgbToHsl({ r = r, g = g, b = b })
			local c = ColorMath.hslToRgb(th, ts, clamp01(l + (tl - bl)))
			return c.r, c.g, c.b
		end
	end
	return function(r, g, b)
		local lab = ColorMath.rgbToLab({ r = r, g = g, b = b })
		local L = math.clamp(tLab.L + (lab.L - baseMean.L) * shadeScale, 0, 100)
		-- keep a little of the pixel's own chroma variation for texture
		local da, db = (lab.a - baseMean.a) * 0.15, (lab.b - baseMean.b) * 0.15
		local c = ColorMath.labToRgb({ L = L, a = tLab.a + da, b = tLab.b + db })
		return c.r, c.g, c.b
	end
end

--[[
	Recolor a whole RGBA8 buffer into a new buffer. Alpha is preserved.
	`yieldEvery` + `yield`: call yield() every N pixels so Studio stays responsive.
]]
function ColorMath.recolorBuffer(
	src: buffer,
	w: number,
	h: number,
	recolor: (number, number, number) -> (number, number, number),
	yieldEvery: number?,
	yield: (() -> ())?
): buffer
	local total = w * h
	local out = buffer.create(total * 4)
	local cache: { [number]: number } = {}
	for i = 0, total - 1 do
		local o = i * 4
		local r8, g8, b8, a8 = buffer.readu8(src, o), buffer.readu8(src, o + 1), buffer.readu8(src, o + 2), buffer.readu8(src, o + 3)
		local key = r8 * 65536 + g8 * 256 + b8
		local packed = cache[key]
		if not packed then
			local r, g, b = recolor(r8 / 255, g8 / 255, b8 / 255)
			packed = math.floor(clamp01(r) * 255 + 0.5) * 65536 + math.floor(clamp01(g) * 255 + 0.5) * 256 + math.floor(clamp01(b) * 255 + 0.5)
			cache[key] = packed
		end
		buffer.writeu8(out, o, bit32.rshift(packed, 16))
		buffer.writeu8(out, o + 1, bit32.band(bit32.rshift(packed, 8), 255))
		buffer.writeu8(out, o + 2, bit32.band(packed, 255))
		buffer.writeu8(out, o + 3, a8)
		if yield and yieldEvery and i % yieldEvery == 0 and i > 0 then
			yield()
		end
	end
	return out
end

-- Nearest-neighbour downsample so the longest side is <= maxSide. Returns buffer, w, h.
function ColorMath.downsample(src: buffer, w: number, h: number, maxSide: number): (buffer, number, number)
	local scale = math.max(w, h) / maxSide
	if scale <= 1 then
		local copy = buffer.create(w * h * 4)
		buffer.copy(copy, 0, src, 0, w * h * 4)
		return copy, w, h
	end
	local nw, nh = math.max(1, math.floor(w / scale)), math.max(1, math.floor(h / scale))
	local out = buffer.create(nw * nh * 4)
	for y = 0, nh - 1 do
		local sy = math.min(h - 1, math.floor((y + 0.5) * scale))
		for x = 0, nw - 1 do
			local sx = math.min(w - 1, math.floor((x + 0.5) * scale))
			buffer.writeu32(out, (y * nw + x) * 4, buffer.readu32(src, (sy * w + sx) * 4))
		end
	end
	return out, nw, nh
end

--[[
	Average per-pixel deltaE00 between two same-size buffers (only pixels opaque in both).
	This is the "would a moderator see these as the same item" metric: it compares the textures
	as they'd actually look, not just their average color.
]]
function ColorMath.meanPixelDelta(a: buffer, b: buffer, w: number, h: number, minAlpha: number?): number
	local amin = minAlpha or 128
	local sum, n = 0, 0
	local total = w * h
	local step = math.max(1, math.floor(total / 16384))
	for i = 0, total - 1, step do
		local o = i * 4
		if buffer.readu8(a, o + 3) >= amin and buffer.readu8(b, o + 3) >= amin then
			local la = ColorMath.rgbToLab({ r = buffer.readu8(a, o) / 255, g = buffer.readu8(a, o + 1) / 255, b = buffer.readu8(a, o + 2) / 255 })
			local lb = ColorMath.rgbToLab({ r = buffer.readu8(b, o) / 255, g = buffer.readu8(b, o + 1) / 255, b = buffer.readu8(b, o + 2) / 255 })
			sum += ColorMath.deltaE00(la, lb)
			n += 1
		end
	end
	return if n == 0 then 0 else sum / n
end

-- Fill a buffer with one color (tests + placeholders).
function ColorMath.solid(w: number, h: number, c: RGB, alpha: number?): buffer
	local buf = buffer.create(w * h * 4)
	local r, g, b = math.floor(c.r * 255 + 0.5), math.floor(c.g * 255 + 0.5), math.floor(c.b * 255 + 0.5)
	for i = 0, w * h - 1 do
		buffer.writeu8(buf, i * 4, r)
		buffer.writeu8(buf, i * 4 + 1, g)
		buffer.writeu8(buf, i * 4 + 2, b)
		buffer.writeu8(buf, i * 4 + 3, alpha or 255)
	end
	return buf
end

return ColorMath
