--!native
--[[
	PngDecoder: PNG bytes (File:GetBinaryContents) -> RGBA8 pixels in a buffer. Pure Luau.

	Used when Studio can't open a picked texture directly through its temporary ID.
	Supports the PNGs paint programs and Blender write: 8 or 16 bits per channel, greyscale,
	grey+alpha, RGB, RGBA and palette (1/2/4/8-bit, with tRNS transparency). Interlaced (Adam7)
	PNGs are refused with a plain message - re-save without interlacing.
]]

local PngDecoder = {}

export type Image = { w: number, h: number, buffer: buffer }

-- Inflate (RFC 1951) ------------------------------------------------------------------------

local LBASE = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 }
local LEXT = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
local DBASE = {
	1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
	1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
}
local DEXT = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 }
local CL_ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }

type Huff = { count: { [number]: number }, symbol: { [number]: number } }

local function buildHuff(lengths: { [number]: number }, n: number): Huff
	local count = {}
	for len = 0, 15 do
		count[len] = 0
	end
	for i = 0, n - 1 do
		local l = lengths[i] or 0
		count[l] += 1
	end
	local offs = { [1] = 0 }
	for len = 1, 14 do
		offs[len + 1] = offs[len] + count[len]
	end
	local symbol = {}
	for i = 0, n - 1 do
		local l = lengths[i] or 0
		if l ~= 0 then
			symbol[offs[l]] = i
			offs[l] += 1
		end
	end
	return { count = count, symbol = symbol }
end

local FIXED_LIT, FIXED_DIST
do
	local l = {}
	for i = 0, 143 do
		l[i] = 8
	end
	for i = 144, 255 do
		l[i] = 9
	end
	for i = 256, 279 do
		l[i] = 7
	end
	for i = 280, 287 do
		l[i] = 8
	end
	FIXED_LIT = buildHuff(l, 288)
	local d = {}
	for i = 0, 29 do
		d[i] = 5
	end
	FIXED_DIST = buildHuff(d, 30)
end

-- Inflate `src` starting at byte `start` (1-based). Returns a buffer and its used length.
function PngDecoder.inflate(src: string, start: number?): (buffer, number)
	local pos = start or 1
	local srcLen = #src
	local bitbuf, bitcnt = 0, 0
	local cap = math.max(1024, srcLen * 4)
	local out = buffer.create(cap)
	local outLen = 0

	local function need(n: number)
		if outLen + n > cap then
			while outLen + n > cap do
				cap *= 2
			end
			local bigger = buffer.create(cap)
			buffer.copy(bigger, 0, out, 0, outLen)
			out = bigger
		end
	end

	local function bits(n: number): number
		while bitcnt < n do
			if pos > srcLen then
				error("The PNG file ends too early (damaged or not fully saved).", 0)
			end
			bitbuf = bit32.bor(bitbuf, bit32.lshift(string.byte(src, pos), bitcnt))
			pos += 1
			bitcnt += 8
		end
		local v = bit32.band(bitbuf, bit32.lshift(1, n) - 1)
		bitbuf = bit32.rshift(bitbuf, n)
		bitcnt -= n
		return v
	end

	local function decode(h: Huff): number
		local code, first, index = 0, 0, 0
		local count = h.count
		for len = 1, 15 do
			code = bit32.bor(code, bits(1))
			local c = count[len]
			if code - c < first then
				return h.symbol[index + (code - first)]
			end
			index += c
			first = (first + c) * 2
			code *= 2
		end
		error("The PNG file has damaged image data.", 0)
	end

	local function codes(lit: Huff, dist: Huff)
		while true do
			local sym = decode(lit)
			if sym < 256 then
				need(1)
				buffer.writeu8(out, outLen, sym)
				outLen += 1
			elseif sym == 256 then
				return
			else
				sym -= 256
				if sym > 29 then
					error("The PNG file has damaged image data.", 0)
				end
				local len = LBASE[sym] + bits(LEXT[sym])
				local dsym = decode(dist) + 1
				if dsym > 30 then
					error("The PNG file has damaged image data.", 0)
				end
				local d = DBASE[dsym] + bits(DEXT[dsym])
				if d > outLen then
					error("The PNG file has damaged image data.", 0)
				end
				need(len)
				local from = outLen - d
				if d >= len then
					buffer.copy(out, outLen, out, from, len)
					outLen += len
				else
					for _ = 1, len do
						buffer.writeu8(out, outLen, buffer.readu8(out, from))
						outLen += 1
						from += 1
					end
				end
			end
		end
	end

	repeat
		local last = bits(1)
		local btype = bits(2)
		if btype == 0 then
			bitbuf, bitcnt = 0, 0
			if pos + 3 > srcLen then
				error("The PNG file ends too early (damaged or not fully saved).", 0)
			end
			local len = string.byte(src, pos) + string.byte(src, pos + 1) * 256
			pos += 4 -- LEN + NLEN
			if pos + len - 1 > srcLen then
				error("The PNG file ends too early (damaged or not fully saved).", 0)
			end
			need(len)
			buffer.writestring(out, outLen, string.sub(src, pos, pos + len - 1))
			outLen += len
			pos += len
		elseif btype == 1 then
			codes(FIXED_LIT, FIXED_DIST)
		elseif btype == 2 then
			local nlen = bits(5) + 257
			local ndist = bits(5) + 1
			local ncode = bits(4) + 4
			local lengths = {}
			for i = 1, 19 do
				lengths[CL_ORDER[i]] = if i <= ncode then bits(3) else 0
			end
			local lencode = buildHuff(lengths, 19)
			local all = {}
			local index = 0
			while index < nlen + ndist do
				local sym = decode(lencode)
				if sym < 16 then
					all[index] = sym
					index += 1
				else
					local len, rep = 0, 0
					if sym == 16 then
						if index == 0 then
							error("The PNG file has damaged image data.", 0)
						end
						len = all[index - 1]
						rep = 3 + bits(2)
					elseif sym == 17 then
						rep = 3 + bits(3)
					else
						rep = 11 + bits(7)
					end
					for _ = 1, rep do
						all[index] = len
						index += 1
					end
				end
			end
			local litLengths, distLengths = {}, {}
			for i = 0, nlen - 1 do
				litLengths[i] = all[i]
			end
			for i = 0, ndist - 1 do
				distLengths[i] = all[nlen + i]
			end
			codes(buildHuff(litLengths, nlen), buildHuff(distLengths, ndist))
		else
			error("The PNG file has damaged image data.", 0)
		end
	until last == 1
	return out, outLen
end

-- PNG ------------------------------------------------------------------------------------------

local SIGNATURE = "\137PNG\r\n\26\n"

local function u32(s: string, i: number): number
	local a, b, c, d = string.byte(s, i, i + 3)
	return ((a * 256 + b) * 256 + c) * 256 + d
end

local CHANNELS = { [0] = 1, [2] = 3, [3] = 1, [4] = 2, [6] = 4 }

local function paeth(a: number, b: number, c: number): number
	local p = a + b - c
	local pa, pb, pc = math.abs(p - a), math.abs(p - b), math.abs(p - c)
	if pa <= pb and pa <= pc then
		return a
	elseif pb <= pc then
		return b
	end
	return c
end

function PngDecoder.isPng(bytes: string): boolean
	return string.sub(bytes, 1, 8) == SIGNATURE
end

function PngDecoder.decode(bytes: string): (Image?, string?)
	local ok, result = pcall(function(): Image
		if not PngDecoder.isPng(bytes) then
			error("That file isn't a PNG.", 0)
		end
		local pos = 9
		local w, h, depth, ctype, interlace = 0, 0, 0, 0, 0
		local palette: { number } = {}
		local trns: string? = nil
		local idat = {}
		while pos + 8 <= #bytes do
			local len = u32(bytes, pos)
			local kind = string.sub(bytes, pos + 4, pos + 7)
			local data = string.sub(bytes, pos + 8, pos + 7 + len)
			pos += 12 + len
			if kind == "IHDR" then
				w, h = u32(data, 1), u32(data, 5)
				depth, ctype = string.byte(data, 9), string.byte(data, 10)
				interlace = string.byte(data, 13)
			elseif kind == "PLTE" then
				for i = 1, #data do
					palette[i] = string.byte(data, i)
				end
			elseif kind == "tRNS" then
				trns = data
			elseif kind == "IDAT" then
				table.insert(idat, data)
			elseif kind == "IEND" then
				break
			end
		end
		if w == 0 or h == 0 then
			error("The PNG has no image size (damaged file).", 0)
		end
		if interlace ~= 0 then
			error("This PNG is saved 'interlaced'. Re-save it without interlacing and pick it again.", 0)
		end
		local channels = CHANNELS[ctype]
		if not channels then
			error("Unsupported PNG color type " .. ctype .. ".", 0)
		end
		if depth ~= 8 and depth ~= 16 and not (ctype == 3 or ctype == 0) then
			error("Unsupported PNG bit depth " .. depth .. ".", 0)
		end
		if w * h > 4096 * 4096 then
			error("The image is too large (" .. w .. "x" .. h .. ").", 0)
		end
		local z = table.concat(idat)
		if #z < 3 then
			error("The PNG has no image data.", 0)
		end
		local raw, rawLen = PngDecoder.inflate(z, 3) -- skip the 2-byte zlib header

		local bitsPerPixel = channels * depth
		local bpp = math.max(1, bitsPerPixel // 8) -- bytes per pixel for filtering
		local stride = (w * bitsPerPixel + 7) // 8
		if rawLen < h * (stride + 1) then
			error("The PNG file ends too early (damaged or not fully saved).", 0)
		end

		-- Unfilter in place into `rows` (stride bytes per row)
		local rows = buffer.create(h * stride)
		for y = 0, h - 1 do
			local filter = buffer.readu8(raw, y * (stride + 1))
			local src = y * (stride + 1) + 1
			local dst = y * stride
			local prev = dst - stride
			for x = 0, stride - 1 do
				local v = buffer.readu8(raw, src + x)
				local a = if x >= bpp then buffer.readu8(rows, dst + x - bpp) else 0
				local b = if y > 0 then buffer.readu8(rows, prev + x) else 0
				if filter == 1 then
					v += a
				elseif filter == 2 then
					v += b
				elseif filter == 3 then
					v += (a + b) // 2
				elseif filter == 4 then
					local c = if y > 0 and x >= bpp then buffer.readu8(rows, prev + x - bpp) else 0
					v += paeth(a, b, c)
				elseif filter ~= 0 then
					error("The PNG has damaged image data (bad filter).", 0)
				end
				buffer.writeu8(rows, dst + x, v % 256)
			end
		end

		-- Expand to RGBA8
		local out = buffer.create(w * h * 4)
		local trnsGrey: number? = nil
		local trnsRgb: { number }? = nil
		if trns and ctype == 0 and #trns >= 2 then
			trnsGrey = string.byte(trns, 1) * 256 + string.byte(trns, 2)
		elseif trns and ctype == 2 and #trns >= 6 then
			trnsRgb = {
				string.byte(trns, 1) * 256 + string.byte(trns, 2),
				string.byte(trns, 3) * 256 + string.byte(trns, 4),
				string.byte(trns, 5) * 256 + string.byte(trns, 6),
			}
		end
		local maxSample = bit32.lshift(1, depth) - 1
		for y = 0, h - 1 do
			local row = y * stride
			for x = 0, w - 1 do
				local r, g, b, a = 0, 0, 0, 255
				if depth < 8 then
					local bitPos = x * depth
					local byte = buffer.readu8(rows, row + bitPos // 8)
					local shift = 8 - depth - (bitPos % 8)
					local s = bit32.band(bit32.rshift(byte, shift), maxSample)
					if ctype == 3 then
						r, g, b = palette[s * 3 + 1] or 0, palette[s * 3 + 2] or 0, palette[s * 3 + 3] or 0
						a = if trns and s < #trns then string.byte(trns, s + 1) else 255
					else
						local v = s * 255 // maxSample
						r, g, b = v, v, v
						a = if trnsGrey == s then 0 else 255
					end
				else
					local step = depth // 8 -- 1 or 2 bytes per sample; take the high byte
					local p = row + x * channels * step
					local function sample(i: number): number
						return buffer.readu8(rows, p + i * step)
					end
					local function full(i: number): number
						return if step == 2 then sample(i) * 256 + buffer.readu8(rows, p + i * step + 1) else sample(i)
					end
					if ctype == 0 then
						r = sample(0)
						g, b = r, r
						a = if trnsGrey == full(0) then 0 else 255
					elseif ctype == 4 then
						r = sample(0)
						g, b = r, r
						a = sample(1)
					elseif ctype == 2 then
						r, g, b = sample(0), sample(1), sample(2)
						if trnsRgb and full(0) == trnsRgb[1] and full(1) == trnsRgb[2] and full(2) == trnsRgb[3] then
							a = 0
						end
					elseif ctype == 6 then
						r, g, b, a = sample(0), sample(1), sample(2), sample(3)
					else -- palette, 8-bit
						local s = sample(0)
						r, g, b = palette[s * 3 + 1] or 0, palette[s * 3 + 2] or 0, palette[s * 3 + 3] or 0
						a = if trns and s < #trns then string.byte(trns, s + 1) else 255
					end
				end
				local o = (y * w + x) * 4
				buffer.writeu8(out, o, r)
				buffer.writeu8(out, o + 1, g)
				buffer.writeu8(out, o + 2, b)
				buffer.writeu8(out, o + 3, a)
			end
		end
		return { w = w, h = h, buffer = out }
	end)
	if ok then
		return result, nil
	end
	return nil, tostring(result)
end

return PngDecoder
