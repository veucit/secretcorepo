local Pairing = require("../src/Core/Pairing")
local Describer = require("../src/Core/Describer")
local HairTypes = require("../src/Core/HairTypes")
local Bounds = require("../src/Core/Bounds")
local Constants = require("../src/Core/Constants")
local Clipping = require("../src/Core/Clipping")
local Economics = require("../src/Core/Economics")
local Tracking = require("../src/Core/Tracking")
local Market = require("../src/Core/Market")

local function inputs(names)
	local out = {}
	for _, n in names do
		table.insert(out, { key = n, name = n })
	end
	return out
end

local function styleNamed(result, name)
	for _, s in result.styles do
		if s.style == name then
			return s
		end
	end
	return nil
end

return function(t)
	local describe, it, expect = t.describe, t.it, t.expect

	describe("Pairing", function()
		it("tokenizes names", function()
			expect(Pairing.tokens("Wolfcut_Hair_Mesh.fbx")).to.deepEqual({ "wolfcut" })
			expect(Pairing.tokens("wolfcut-dark_brown.png")).to.deepEqual({ "wolfcut", "dark", "brown" })
			expect(Pairing.tokens("WolfcutDarkBrown")).to.deepEqual({ "wolfcut", "dark", "brown" })
			expect(Pairing.tokens("bob_v2_final_01.png")).to.deepEqual({ "bob" })
		end)

		it("pairs the example: wolfcut_mesh + wolfcut_black.png, wolfcut_brown.png", function()
			local r = Pairing.pair(inputs({ "wolfcut_mesh" }), inputs({ "wolfcut_black.png", "wolfcut_brown.png" }))
			expect(#r.styles).to.equal(1)
			local s = r.styles[1]
			expect(s.style).to.equal("Wolfcut")
			expect(s.mesh).to.equal("wolfcut_mesh")
			expect(#s.colors).to.equal(2)
			expect(s.colors[1].name).to.equal("Black")
			expect(s.colors[1].texture).to.equal("wolfcut_black.png")
			expect(s.colors[2].name).to.equal("Brown")
		end)

		it("pairs several meshes, longest style wins, multi-word colors", function()
			local r = Pairing.pair(
				inputs({ "bob_mesh", "bob_long_mesh", "space_buns" }),
				inputs({ "bob_black.png", "bob_long_dark_brown.png", "Space-Buns_Pastel_Pink.png", "bob_long_pink.png", "random.png" })
			)
			local bob = styleNamed(r, "Bob")
			local long = styleNamed(r, "Bob Long")
			local buns = styleNamed(r, "Space Buns")
			expect(#bob.colors).to.equal(1)
			expect(bob.colors[1].name).to.equal("Black")
			expect(#long.colors).to.equal(2)
			expect(long.colors[1].name).to.equal("Dark Brown")
			expect(buns.colors[1].name).to.equal("Pastel Pink")
			expect(r.unmatched).to.deepEqual({ "random.png" })
		end)

		it("finds the style anywhere in the name", function()
			local r = Pairing.pair(inputs({ "wolfcut", "bob" }), inputs({ "secretco_wolfcut_pink.png" }))
			expect(styleNamed(r, "Wolfcut").colors[1].name).to.equal("Pink")
		end)

		it("detects base textures and PBR maps", function()
			local r = Pairing.pair(
				inputs({ "wolfcut_mesh" }),
				inputs({ "wolfcut_base.png", "wolfcut_black.png", "wolfcut_black_normal.png", "wolfcut_roughness.png" })
			)
			local s = r.styles[1]
			expect(s.base).to.equal("wolfcut_base.png")
			expect(#s.colors).to.equal(1)
			expect(s.colors[1].normalMap).to.equal("wolfcut_black_normal.png")
			expect(s.colors[1].roughnessMap).to.equal("wolfcut_roughness.png") -- shared map -> every color
		end)

		it("with one mesh, any texture name is a color", function()
			local r = Pairing.pair(inputs({ "hairmesh_final" }), inputs({ "Black.png", "Ginger.png" }))
			expect(#r.styles[1].colors).to.equal(2)
			expect(r.styles[1].colors[2].name).to.equal("Ginger")
		end)

		it("warns about duplicates and empty styles", function()
			local r = Pairing.pair(inputs({ "a_mesh", "b_mesh" }), inputs({ "a_black.png", "A-Black.jpg" }))
			expect(#r.warnings).to.equal(2) -- duplicate Black, and B has no textures
		end)
	end)

	describe("Describer", function()
		local pool = Describer.parsePool("wolfcut, messy, fluffy, y2k, emo, kawaii, aesthetic")
		it("parses the pool", function()
			expect(#pool).to.equal(7)
		end)
		it("rotates keyword windows", function()
			expect(Describer.keywordsFor(pool, 1, 3)).to.deepEqual({ "wolfcut", "messy", "fluffy" })
			expect(Describer.keywordsFor(pool, 2, 3)).to.deepEqual({ "y2k", "emo", "kawaii" })
			expect(Describer.keywordsFor(pool, 3, 3)).to.deepEqual({ "aesthetic", "wolfcut", "messy" })
		end)
		it("rotates order when the window covers the pool", function()
			local a = Describer.keywordsFor({ "a", "b", "c" }, 1, 5)
			local b = Describer.keywordsFor({ "a", "b", "c" }, 2, 5)
			expect(a).to.deepEqual({ "a", "b", "c" })
			expect(b).to.deepEqual({ "b", "c", "a" })
		end)
		it("splits templates on ---", function()
			local list = Describer.splitTemplates("One {Color}\n---\nTwo {Color}\n  ---  \n\n---\nThree")
			expect(#list).to.equal(3)
			expect(list[2]).to.equal("Two {Color}")
		end)
		it("gives every recolor different text", function()
			local templates = Describer.splitTemplates("{Style} in {Color}. {Keywords}\n---\n{Color} {Style} hair - {Keywords}")
			local out = {}
			for i = 1, 8 do
				out[i] = Describer.build({
					templates = templates,
					pool = pool,
					perItem = 3,
					index = i,
					tokens = { Style = "Wolfcut", Color = "Black" }, -- same color on purpose
					maxLength = 1000,
				})
			end
			expect(Describer.duplicateCount(out)).to.equal(0)
		end)
		it("enforces the character limit", function()
			local text, cut = Describer.build({
				templates = { string.rep("long text ", 50) .. "{Keywords}" },
				pool = pool,
				perItem = 2,
				index = 1,
				tokens = {},
				maxLength = 100,
			})
			expect(#text <= 100).to.equal(true)
			expect(cut).to.equal(true)
		end)
	end)

	describe("HairTypes", function()
		local classic = Constants.getBounds("Classic", "Hair", "HairAttachment")
		local raw = Bounds.fromCenterSize({ x = 3, y = -1, z = 2 }, { x = 4, y = 3.2, z = 3.6 }) -- imported off-center & big
		it("scale factor is 1 for Classic, smaller for Rthro", function()
			expect(HairTypes.scaleFactor(classic)).to.equal(1)
			local normal = Constants.getBounds("ProportionsNormal", "Hair", "HairAttachment")
			expect(HairTypes.scaleFactor(normal)).to.be.near(1.87 / 3, 1e-9)
		end)
		for _, p in HairTypes.Presets do
			if p.width > 0 then
				it(p.label .. ": width, top and depth match the preset, then fits bounds", function()
					local step = HairTypes.place(raw, p, 1)
					local size = Bounds.size(step.resultBox)
					expect(size.x).to.be.near(p.width, 1e-9)
					expect(step.resultBox.max.y).to.be.near(p.topAbove, 1e-9)
					expect(Bounds.center(step.resultBox).z).to.be.near(p.back, 1e-9)
					expect(Bounds.center(step.resultBox).x).to.be.near(0, 1e-9)
					local fit = Bounds.computeFit(step.resultBox, classic)
					expect(fit.fits).to.equal(true)
				end)
			end
		end
		it("'None' leaves the item alone", function()
			local step = HairTypes.place(raw, HairTypes.get("None"), 1)
			expect(step.scale).to.equal(1)
			expect(step.translation).to.deepEqual({ x = 0, y = 0, z = 0 })
		end)
		it("remembered tweak reproduces the user's manual result", function()
			local preset = HairTypes.get("Wolfcut")
			local auto = HairTypes.place(raw, preset, 1).resultBox
			local final = Bounds.translate(Bounds.scaleAbout(auto, Bounds.center(auto), 1.1), { x = 0, y = 0.05, z = -0.1 })
			local tweak = HairTypes.tweakFrom(auto, final, 1)
			local again = HairTypes.place(raw, preset, 1, tweak).resultBox
			for _, side in { "min", "max" } do
				for _, a in { "x", "y", "z" } do
					expect(again[side][a]).to.be.near(final[side][a], 1e-9)
				end
			end
		end)
		it("tweak offsets scale with body scale", function()
			local preset = HairTypes.get("Bun")
			local tweak = { scale = 1, offset = { x = 0, y = 0.2, z = 0 } }
			local a = HairTypes.place(raw, preset, 0.5, tweak).resultBox
			local b = HairTypes.place(raw, preset, 0.5).resultBox
			expect(a.max.y - b.max.y).to.be.near(0.1, 1e-9)
		end)
	end)

	describe("Clipping", function()
		local head = { x = 1.2, y = 1.2, z = 1.2 }
		it("maps mesh vertices into part space", function()
			local pts = Clipping.meshToPart({ { x = 0, y = 0, z = 0 }, { x = 10, y = 20, z = 4 } }, { x = 2, y = 2, z = 2 })
			expect(pts[1]).to.deepEqual({ x = -1, y = -1, z = -1 })
			expect(pts[2]).to.deepEqual({ x = 1, y = 1, z = 1 })
		end)
		it("a shell around the head does not clip", function()
			local pts = {}
			for i = 1, 200 do
				local a, b = i * 0.7, i * 1.3
				table.insert(pts, { x = 0.66 * math.cos(a) * math.cos(b), y = 0.66 * math.sin(b), z = 0.66 * math.sin(a) * math.cos(b) })
			end
			local r = Clipping.analyze(pts, head)
			expect(r.clipsHead).to.equal(false)
		end)
		it("flags vertices deep inside the head", function()
			local pts = { { x = 0, y = 0, z = 0 }, { x = 0.1, y = 0.1, z = 0 } }
			for _ = 1, 20 do
				table.insert(pts, { x = 0, y = 0.9, z = 0 })
			end
			local r = Clipping.analyze(pts, head)
			expect(r.inside).to.equal(2)
			expect(r.clipsHead).to.equal(true)
			expect(string.find(r.summary, "clips into head", 1, true) ~= nil).to.equal(true)
		end)
		it("flags bangs over the eyes, not hair at the sides", function()
			local pts = {}
			for _ = 1, 50 do
				table.insert(pts, { x = 0.9, y = 0.9, z = 0 }) -- outside, top-side
			end
			table.insert(pts, { x = 0.1, y = 0.05, z = -0.66 }) -- over the eyes
			local r = Clipping.analyze(pts, head)
			expect(r.face).to.equal(1)
			expect(r.coversFace).to.equal(true)
			local side = Clipping.analyze({ { x = 0.65, y = 0, z = -0.5 } }, head)
			expect(side.face).to.equal(0)
		end)
	end)

	describe("Economics", function()
		it("share: 30% at floor, 70% at 6x, linear between", function()
			expect(Economics.share(65, 65)).to.be.near(0.30, 1e-9)
			expect(Economics.share(390, 65)).to.be.near(0.70, 1e-9)
			expect(Economics.share(227.5, 65)).to.be.near(0.50, 1e-9)
			expect(Economics.share(1000, 65)).to.be.near(0.70, 1e-9)
			expect(Economics.share(10, 65)).to.be.near(0.30, 1e-9)
		end)
		it("break-even for 6 hair recolors at floor", function()
			local r = Economics.breakEven({ variants = 6, price = 65, floor = 65 })
			expect(r.earnPerSale).to.equal(19) -- floor(65 * 0.3) = 19
			expect(r.costPerVariant).to.equal(1080) -- 80 + 1000
			expect(r.salesPerVariant).to.equal(57) -- ceil(1080 / 19)
			expect(r.totalCost).to.equal(6480)
			expect(r.uploadFees).to.equal(480)
			expect(r.totalSales).to.equal(342)
		end)
		it("can leave the advance out", function()
			local r = Economics.breakEven({ variants = 2, price = 100, floor = 50, countAdvance = false })
			expect(r.costPerVariant).to.equal(80)
			expect(r.share).to.be.near(0.38, 1e-9) -- 2x floor
			expect(r.earnPerSale).to.equal(38)
			expect(r.salesPerVariant).to.equal(3)
		end)
		it("handles zero earnings and below-floor prices", function()
			local r = Economics.breakEven({ variants = 1, price = 1, floor = 65 })
			expect(r.earnPerSale).to.equal(0)
			expect(r.salesPerVariant).to.equal(nil)
			expect(r.belowFloor).to.equal(true)
		end)
		it("parses a custom curve", function()
			local c = Economics.parseCurve("1x:30%, 1.3x:37%, 6x: 70%")
			expect(#c).to.equal(3)
			expect(Economics.share(1.3, 1, c)).to.be.near(0.37, 1e-9)
			expect((Economics.parseCurve("nonsense"))).to.equal(nil)
		end)
	end)

	describe("Tracking", function()
		local targets = {
			{ name = "Wolfcut Hair (Black)", color = "Black" },
			{ name = "Wolfcut Hair (Pink)", color = "Pink" },
			{ name = "Bob Hair (Pink)", color = "Pink" },
		}
		it("extracts IDs from urls", function()
			expect(Tracking.extractId("https://www.roblox.com/catalog/123456789/Wolfcut")).to.equal("123456789")
			expect(Tracking.extractId("https://create.roblox.com/dashboard/creations/store/987654321/configure")).to.equal("987654321")
			expect(Tracking.extractId("abc")).to.equal(nil)
		end)
		it("matches by name, by unique color, and in order", function()
			local r = Tracking.parseIds("wolfcut hair (pink) = 222222\n111111\nhttps://www.roblox.com/catalog/333333/Bob", targets)
			expect(r.ids[2]).to.equal("222222")
			expect(r.ids[1]).to.equal("111111")
			expect(r.ids[3]).to.equal("333333")
			expect(#r.errors).to.equal(0)
		end)
		it("rejects ambiguous colors and unknown names", function()
			local r = Tracking.parseIds("Pink = 444444\nGreen = 555555\nBlack: 666666", targets)
			expect(#r.errors).to.equal(2)
			expect(r.ids[1]).to.equal("666666")
		end)
		it("writes RFC 4180 CSV", function()
			local csv = Tracking.csv({
				{ name = 'Bob "Classic", Hair', color = "Black", assetId = "123456", price = 65, date = "2026-12-05" },
				{ name = "Plain", color = "Pink" },
			})
			local lines = string.split(csv, "\n")
			expect(lines[1]).to.equal("Name,Color,Asset ID,Price,Date,URL")
			expect(lines[2]).to.equal('"Bob ""Classic"", Hair",Black,123456,65,2026-12-05,https://www.roblox.com/catalog/123456')
			expect(lines[3]).to.equal("Plain,Pink,,,,")
		end)
	end)

	describe("Market", function()
		it("reads a categories array with aliases", function()
			local s = Market.parse({ categories = { { name = "Hat", median = 90 }, { category = "HairAccessory", medianPrice = "75", floor_price = 65, trendingCount = 412 } } }, "Hair")
			expect(s.median).to.equal(75)
			expect(s.floor).to.equal(65)
			expect(s.trending).to.equal(412)
		end)
		it("reads data-wrapped keyed form", function()
			local s = Market.parse({ data = { Hair = { median = 80, min = 70 } } }, "Hair")
			expect(s.median).to.equal(80)
			expect(s.floor).to.equal(70)
		end)
		it("rejects garbage safely", function()
			expect((Market.parse("nope", "Hair"))).to.equal(nil)
			expect((Market.parse({ Hair = { median = "lots", floor = -5 } }, "Hair"))).to.equal(nil)
			expect((Market.parse({ categories = {} }, "Hair"))).to.equal(nil)
			local _, err = Market.parse({ Hat = { median = 1 } }, "Hair")
			expect(err).to.equal("No data for category Hair")
		end)
	end)
end
