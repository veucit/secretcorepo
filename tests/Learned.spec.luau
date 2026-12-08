local Learned = require("../src/Core/Learned")
local HairTypes = require("../src/Core/HairTypes")

local function box(minx, miny, minz, maxx, maxy, maxz)
	return { min = { x = minx, y = miny, z = minz }, max = { x = maxx, y = maxy, z = maxz } }
end

local function sample(id, width, topAbove, back, height)
	return { id = id, width = width, topAbove = topAbove, back = back, height = height or 1.6, depth = 1.8 }
end

return function(t)
	local describe, it, expect = t.describe, t.it, t.expect

	describe("measure", function()
		it("reads width, top and how far back from the attachment-space box", function()
			local m = Learned.measure(box(-0.9, -1.2, -0.7, 0.9, 0.35, 1.1))
			expect(m.width).to.be.near(1.8, 1e-6)
			expect(m.topAbove).to.be.near(0.35, 1e-6)
			expect(m.back).to.be.near(0.2, 1e-6)
			expect(m.height).to.be.near(1.55, 1e-6)
			expect(m.depth).to.be.near(1.8, 1e-6)
		end)
		it("calls a hair-sized box plausible and a hat or a sword not", function()
			expect(Learned.implausible(Learned.measure(box(-0.9, -1.2, -0.7, 0.9, 0.35, 1.1)))).to.equal(nil)
			expect(Learned.implausible(Learned.measure(box(-5, -1, -1, 5, 1, 1)))).to.be.ok()
			expect(Learned.implausible({ width = 1 })).to.be.ok()
		end)
	end)

	describe("aggregate", function()
		it("takes medians", function()
			local p = Learned.aggregate({ sample(1, 1.6, 0.3, 0.1), sample(2, 1.8, 0.4, 0.2), sample(3, 1.7, 0.35, 0.15) })
			expect(p.n).to.equal(3)
			expect(p.width.median).to.be.near(1.7, 1e-6)
			expect(p.topAbove.median).to.be.near(0.35, 1e-6)
			expect(p.back.median).to.be.near(0.15, 1e-6)
		end)
		it("drops an outlier", function()
			local p = Learned.aggregate({
				sample(1, 1.6, 0.3, 0.1),
				sample(2, 1.8, 0.4, 0.2),
				sample(3, 1.7, 0.35, 0.15),
				sample(4, 1.75, 0.33, 0.12),
				sample(5, 4.9, 2.5, 2.0),
			})
			expect(p.n).to.equal(4)
			expect(table.find(p.used, 5)).to.equal(nil)
			expect(p.dropped).to.deepEqual({ 5 })
			expect(p.width.median < 1.8).to.equal(true)
		end)
		it("keeps the natural spread of real hairs (Noah's 5 Wolfcuts from 1.18)", function()
			local p = Learned.aggregate({
				sample(7733146978, 1.95, 0.22, 0.05),
				sample(15089852977, 2.15, 0.44, 0.01),
				sample(15728271241, 2.24, 0.65, 0.07),
				sample(17274655265, 2.46, 0.46, 0.03),
				sample(15775264457, 2.04, 0.47, 0.11),
			})
			expect(p.n).to.equal(5)
			expect(#p.dropped).to.equal(0)
			expect(p.topAbove.median).to.be.near(0.46, 1e-6)
			expect(p.back.median).to.be.near(0.05, 1e-6)
		end)
		it("is nil with no samples", function()
			expect(Learned.aggregate({})).to.equal(nil)
		end)
	end)

	describe("add", function()
		it("replaces the same id and caps the list", function()
			local l = Learned.add({ sample(1, 1, 0, 0) }, sample(1, 2, 0, 0))
			expect(#l).to.equal(1)
			expect(l[1].width).to.equal(2)
			for i = 2, Learned.MAX_SAMPLES + 5 do
				l = Learned.add(l, sample(i, 1, 0, 0))
			end
			expect(#l).to.equal(Learned.MAX_SAMPLES)
			expect(l[#l].id).to.equal(Learned.MAX_SAMPLES + 5)
		end)
	end)

	describe("preset", function()
		local base = HairTypes.get("Wolfcut")
		it("keeps the built-in numbers below 3 hairs", function()
			local p, used = Learned.preset(base, Learned.aggregate({ sample(1, 1.6, 0.3, 0.1), sample(2, 1.6, 0.3, 0.1) }))
			expect(used).to.equal(false)
			expect(p.width).to.equal(base.width)
		end)
		it("uses the learned medians from 3 hairs, keeping the camera", function()
			local prof = Learned.aggregate({ sample(1, 1.6, 0.3, 0.1), sample(2, 1.8, 0.4, 0.2), sample(3, 1.7, 0.35, 0.15) })
			local p, used = Learned.preset(base, prof)
			expect(used).to.equal(true)
			expect(p.width).to.be.near(1.7, 1e-6)
			expect(p.topAbove).to.be.near(0.35, 1e-6)
			expect(p.back).to.be.near(0.15, 1e-6)
			expect(p.camera).to.equal(base.camera)
			expect(base.width).to.equal(1.75) -- the built-in preset is untouched
		end)
		it("never changes None", function()
			local prof = Learned.aggregate({ sample(1, 1.6, 0.3, 0.1), sample(2, 1.8, 0.4, 0.2), sample(3, 1.7, 0.35, 0.15) })
			local _, used = Learned.preset(HairTypes.get("None"), prof)
			expect(used).to.equal(false)
		end)
	end)

	describe("parseIds", function()
		it("reads ids from text and catalog links", function()
			local ids = Learned.parseIds("123456, 7654321 https://www.roblox.com/catalog/9876543210/Cute-Hair 123456 12")
			expect(ids).to.deepEqual({ 123456, 7654321, 9876543210 })
		end)
	end)
end
