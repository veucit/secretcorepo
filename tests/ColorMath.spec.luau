local ColorMath = require("../src/Core/ColorMath")
local ColorNames = require("../src/Core/ColorNames")
local Palettes = require("../src/Core/Palettes")
local Similarity = require("../src/Core/Similarity")

local function lab(L, a, b)
	return { L = L, a = a, b = b }
end

-- two-tone texture: left half `c1`, right half `c2`, plus one transparent pixel at 0
local function twoTone(w, h, c1, c2)
	local buf = buffer.create(w * h * 4)
	for i = 0, w * h - 1 do
		local c = if (i % w) < w / 2 then c1 else c2
		buffer.writeu8(buf, i * 4, math.floor(c.r * 255 + 0.5))
		buffer.writeu8(buf, i * 4 + 1, math.floor(c.g * 255 + 0.5))
		buffer.writeu8(buf, i * 4 + 2, math.floor(c.b * 255 + 0.5))
		buffer.writeu8(buf, i * 4 + 3, if i == 0 then 0 else 255)
	end
	return buf
end

return function(t)
	local describe, it, expect = t.describe, t.it, t.expect

	describe("hex / HSL", function()
		it("parses and formats hex", function()
			local c = ColorMath.hexToRgb("#FF8000")
			expect(c.r).to.equal(1)
			expect(c.g).to.be.near(128 / 255, 1e-9)
			expect(ColorMath.rgbToHex(c)).to.equal("#FF8000")
			expect(ColorMath.rgbToHex(ColorMath.hexToRgb("abc"))).to.equal("#AABBCC")
			expect(ColorMath.hexToRgb("#12345")).to.equal(nil)
			expect(ColorMath.hexToRgb("zzzzzz")).to.equal(nil)
		end)
		it("round-trips HSL", function()
			for _, hex in { "#FF0000", "#3B2416", "#C9B6E4", "#808080", "#000000", "#FFFFFF" } do
				local c = ColorMath.hexToRgb(hex)
				local h, s, l = ColorMath.rgbToHsl(c)
				expect(ColorMath.rgbToHex(ColorMath.hslToRgb(h, s, l))).to.equal(hex)
			end
		end)
	end)

	describe("Lab", function()
		it("matches known sRGB -> Lab values", function()
			local white = ColorMath.rgbToLab({ r = 1, g = 1, b = 1 })
			expect(white.L).to.be.near(100, 0.01)
			expect(white.a).to.be.near(0, 0.01)
			local red = ColorMath.rgbToLab({ r = 1, g = 0, b = 0 })
			expect(red.L).to.be.near(53.24, 0.05)
			expect(red.a).to.be.near(80.09, 0.1)
			expect(red.b).to.be.near(67.20, 0.1)
		end)
		it("round-trips Lab", function()
			for _, hex in { "#6B4423", "#F8C8DC", "#1B1F4B", "#D9B26F" } do
				expect(ColorMath.rgbToHex(ColorMath.labToRgb(ColorMath.rgbToLab(ColorMath.hexToRgb(hex))))).to.equal(hex)
			end
		end)
	end)

	describe("deltaE00 (Sharma 2005 test data)", function()
		local cases = {
			{ lab(50, 2.6772, -79.7751), lab(50, 0, -82.7485), 2.0425 },
			{ lab(50, -1.3802, -84.2814), lab(50, 0, -82.7485), 1.0000 },
			{ lab(50, 2.5, 0), lab(73, 25, -18), 27.1492 },
			{ lab(50, 2.5, 0), lab(50, 0, -2.5), 4.3065 },
			{ lab(2.0776, 0.0795, -1.1350), lab(0.9033, -0.0636, -0.5514), 0.9082 },
			{ lab(90.8027, -2.0831, 1.4410), lab(91.1528, -1.6435, 0.0447), 1.4441 },
		}
		for i, c in cases do
			it("case " .. i, function()
				expect(ColorMath.deltaE00(c[1], c[2])).to.be.near(c[3], 1e-4)
				expect(ColorMath.deltaE00(c[2], c[1])).to.be.near(c[3], 1e-4) -- symmetric
			end)
		end
		it("is zero for identical colors", function()
			expect(ColorMath.deltaE00(lab(40, 10, 10), lab(40, 10, 10))).to.equal(0)
		end)
		it("deltaE76 is Euclidean", function()
			expect(ColorMath.deltaE76(lab(0, 0, 0), lab(3, 4, 0))).to.equal(5)
		end)
	end)

	describe("stats / recolor", function()
		local brownA = ColorMath.hexToRgb("#7A5030")
		local brownB = ColorMath.hexToRgb("#4A2E18")
		local base = twoTone(16, 16, brownA, brownB)
		local stats = ColorMath.stats(base, 16, 16)

		it("ignores transparent pixels in stats", function()
			expect(stats.count).to.equal(255)
		end)

		for _, mode in { "keepShading", "colorize" } do
			for _, hex in { "#1E1B1A", "#D9B26F", "#F08CB4", "#EDEBE6" } do
				it(mode .. " lands near " .. hex, function()
					local target = ColorMath.hexToRgb(hex)
					local out = ColorMath.recolorBuffer(base, 16, 16, ColorMath.makeRecolorer(mode, stats.meanLab, target))
					local s = ColorMath.stats(out, 16, 16)
					local tol = if mode == "keepShading" then 6 else 12
					expect(ColorMath.deltaE00(s.meanLab, ColorMath.rgbToLab(target)) < tol).to.equal(true)
				end)
			end
		end

		it("keepShading preserves light/dark order (shading)", function()
			local out = ColorMath.recolorBuffer(base, 16, 16, ColorMath.makeRecolorer("keepShading", stats.meanLab, ColorMath.hexToRgb("#F08CB4")))
			local left = ColorMath.rgbToLab({ r = buffer.readu8(out, 4) / 255, g = buffer.readu8(out, 5) / 255, b = buffer.readu8(out, 6) / 255 })
			local o = (15) * 4
			local right = ColorMath.rgbToLab({ r = buffer.readu8(out, o) / 255, g = buffer.readu8(out, o + 1) / 255, b = buffer.readu8(out, o + 2) / 255 })
			expect(left.L > right.L).to.equal(true) -- brownA (left) was lighter than brownB
		end)

		it("preserves alpha", function()
			local out = ColorMath.recolorBuffer(base, 16, 16, ColorMath.makeRecolorer("keepShading", stats.meanLab, ColorMath.hexToRgb("#1E1B1A")))
			expect(buffer.readu8(out, 3)).to.equal(0)
			expect(buffer.readu8(out, 7)).to.equal(255)
		end)

		it("hueShift keeps lightness", function()
			local f = ColorMath.makeRecolorer("hueShift", stats.meanLab, ColorMath.hexToRgb("#2858B8"))
			local r, g, b = f(brownA.r, brownA.g, brownA.b)
			local _, _, l1 = ColorMath.rgbToHsl(brownA)
			local h2, _, l2 = ColorMath.rgbToHsl({ r = r, g = g, b = b })
			expect(l2).to.be.near(l1, 1e-6)
			expect(h2).to.be.near((ColorMath.rgbToHsl(ColorMath.hexToRgb("#2858B8"))), 0.5)
		end)

		it("yields while processing big buffers", function()
			local yields = 0
			ColorMath.recolorBuffer(base, 16, 16, function(r, g, b)
				return r, g, b
			end, 50, function()
				yields += 1
			end)
			expect(yields).to.equal(5)
		end)

		it("downsamples to the max side", function()
			local big = ColorMath.solid(100, 50, brownA)
			local _, w, h = ColorMath.downsample(big, 100, 50, 20)
			expect(w).to.equal(20)
			expect(h).to.equal(10)
		end)

		it("meanPixelDelta is 0 for identical and large for black vs white", function()
			local a = ColorMath.solid(8, 8, ColorMath.hexToRgb("#000000"))
			local b = ColorMath.solid(8, 8, ColorMath.hexToRgb("#FFFFFF"))
			expect(ColorMath.meanPixelDelta(a, a, 8, 8)).to.equal(0)
			expect(ColorMath.meanPixelDelta(a, b, 8, 8) > 90).to.equal(true)
		end)
	end)

	describe("ColorNames", function()
		it("names palette colors exactly", function()
			expect((ColorNames.nearestHex("#1E1B1A"))).to.equal("Black")
			expect((ColorNames.nearestHex("#F8C8DC"))).to.equal("Pastel Pink")
			expect((ColorNames.nearestHex("#B8AC93"))).to.equal("Ash Blonde")
		end)
		it("names nearby shades sensibly", function()
			expect((ColorNames.nearestHex("#1A1A1C"))).to.equal("Black")
			expect((ColorNames.nearestHex("#D4AE6C"))).to.equal("Blonde")
			local name = ColorNames.nearestHex("#6E4524")
			expect(name).to.equal("Brown")
		end)
		it("every preset palette color names itself (or a close synonym)", function()
			for _, list in Palettes.Presets do
				for _, sw in list do
					local n, d = ColorNames.nearestHex(sw.hex)
					expect(d < 1).to.equal(true)
					expect(n).to.equal(sw.name)
				end
			end
		end)
		it("makes names unique with Light/Dark, then numbers", function()
			local blondeA = ColorMath.rgbToLab(ColorMath.hexToRgb("#D9B26F"))
			local blondeB = ColorMath.rgbToLab(ColorMath.hexToRgb("#CFA866"))
			local names = ColorNames.uniqueNames({ { lab = blondeA }, { lab = blondeB } })
			expect(names[1]).to.equal("Light Blonde")
			expect(names[2]).to.equal("Dark Blonde")
			local same = ColorNames.uniqueNames({ { name = "Pink", lab = blondeA }, { name = "Pink", lab = blondeA }, { name = "pink", lab = blondeA } })
			expect(same[1]).to.equal("Pink")
			expect(same[2]).to.equal("Pink 2")
			expect(same[3]).to.equal("pink 3")
		end)
	end)

	describe("Palettes", function()
		it("has the requested presets", function()
			local basic = Palettes.get("Basic")
			expect(#basic).to.equal(6)
			expect(basic[1].name).to.equal("Black")
			expect(#(Palettes.get("Pastel"))).to.equal(6)
			expect(#(Palettes.get("Goth"))).to.equal(6)
		end)
		it("parses custom hex lists", function()
			local list, errors = Palettes.get("Custom", "#2b1b17, Cherry Cola=#4A0E1A\nfff\n nope ")
			expect(#list).to.equal(3)
			expect(list[1].hex).to.equal("#2B1B17")
			expect(list[1].name).to.equal(nil)
			expect(list[2].name).to.equal("Cherry Cola")
			expect(list[3].hex).to.equal("#FFF")
			expect(#errors).to.equal(1)
		end)
	end)

	describe("Similarity", function()
		local base = lab(35, 12, 20) -- brown
		local labs = {
			lab(10, 1, 1), -- black
			lab(11, 1, 2), -- near-black (dup of 1)
			lab(36, 12, 21), -- ~ base
			lab(70, 40, -5), -- pink
			lab(60, 40, -5), -- pink-ish, 10 away
		}
		local names = { "Black", "Soft Black", "Brown", "Pink", "Rose" }
		local function dist(i, j)
			return ColorMath.deltaE00(if i == 0 then base else labs[i], if j == 0 then base else labs[j])
		end
		local v = Similarity.check(names, dist, { warn = 12, block = 6 }, true)
		it("blocks near-duplicates of an earlier variant", function()
			expect(v[1].level).to.equal("ok")
			expect(v[2].level).to.equal("block")
			expect(v[2].closest).to.equal("Black")
		end)
		it("blocks variants too close to the base", function()
			expect(v[3].level).to.equal("block")
			expect(v[3].closest).to.equal("the base texture")
		end)
		it("warns for close-but-not-identical", function()
			expect(v[4].level).to.equal("ok")
			expect(v[5].level).to.equal("warn")
		end)
		it("counts", function()
			local w, b = Similarity.counts(v)
			expect(w).to.equal(1)
			expect(b).to.equal(2)
		end)
	end)
end
