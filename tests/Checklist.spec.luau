local Checklist = require("../src/Core/Checklist")
local Presets = require("../src/Core/Presets")
local ThumbnailMath = require("../src/Core/ThumbnailMath")

local function item(name, status)
	return { name = name, description = "d", color = "c", style = "s", price = 65, status = status }
end

return function(t)
	local describe, it, expect = t.describe, t.it, t.expect

	describe("Checklist.computeStatus", function()
		it("maps validation to status", function()
			expect(Checklist.computeStatus(true, "fail")).to.equal("Uploaded")
			expect(Checklist.computeStatus(false, "fail")).to.equal("Needs fix")
			expect(Checklist.computeStatus(false, "warn")).to.equal("Ready")
			expect(Checklist.computeStatus(false, "pass")).to.equal("Ready")
			expect(Checklist.computeStatus(false, nil)).to.equal("Not checked")
		end)
	end)

	describe("Checklist.nextReady", function()
		local items = { item("a", "Uploaded"), item("b", "Ready"), item("c", "Needs fix"), item("d", "Ready") }
		it("finds the first ready item from the top", function()
			expect(Checklist.nextReady(items, 0)).to.equal(2)
		end)
		it("finds the next one after the current", function()
			expect(Checklist.nextReady(items, 2)).to.equal(4)
		end)
		it("wraps around", function()
			expect(Checklist.nextReady(items, 4)).to.equal(2)
		end)
		it("returns nil when nothing is ready", function()
			expect(Checklist.nextReady({ item("a", "Uploaded") }, 0)).to.equal(nil)
			expect(Checklist.nextReady({}, 0)).to.equal(nil)
		end)
	end)

	describe("Checklist.parsePrice", function()
		it("parses friendly input", function()
			expect(Checklist.parsePrice("65")).to.equal(65)
			expect(Checklist.parsePrice(" 1,000 R$")).to.equal(1000)
		end)
		it("rejects invalid input", function()
			expect(Checklist.parsePrice("-5")).to.equal(nil)
			expect(Checklist.parsePrice("abc")).to.equal(nil)
			expect(Checklist.parsePrice("6.5")).to.equal(nil)
		end)
	end)

	describe("Checklist.exportText", function()
		local items = { item("Bob (Black)", "Ready"), item("Bob (Red)", "Uploaded") }
		it("exports text blocks with counts", function()
			local s = Checklist.exportText(items)
			expect(string.find(s, "2 items (1 ready, 0 need fixes, 1 uploaded)", 1, true) ~= nil).to.equal(true)
			expect(string.find(s, "Name: Bob (Black)", 1, true) ~= nil).to.equal(true)
			expect(string.find(s, "Price: 65 Robux", 1, true) ~= nil).to.equal(true)
		end)
		it("can hide uploaded items", function()
			local s = Checklist.exportText(items, { includeUploaded = false })
			expect(string.find(s, "Bob (Red)", 1, true)).to.equal(nil)
		end)
		it("exports TSV with escaped newlines and tabs", function()
			local it2 = item("X", "Ready")
			it2.description = "line1\nline2\tTab"
			local s = Checklist.exportText({ it2 }, { format = "tsv" })
			local _, tabs = string.gsub(s, "\t", "")
			expect(tabs).to.equal(10) -- 5 per row x 2 rows
			expect(string.find(s, "line1 / line2 Tab", 1, true) ~= nil).to.equal(true)
		end)
	end)

	describe("Presets", function()
		it("normalizes garbage to defaults", function()
			local p = Presets.normalize({ typeKey = "Nope", bodyScale = 5, price = -1, fit = "x", thumbnail = { yaw = "a" } })
			expect(p.typeKey).to.equal("Hair")
			expect(p.attachment).to.equal("HairAttachment")
			expect(p.bodyScale).to.equal("Classic")
			expect(p.price).to.equal(65)
			expect(p.fit.size).to.equal(nil)
			local q2 = Presets.normalize({ fit = { size = { x = 2, y = "bad", z = 3 } } })
			expect(q2.fit.size).to.deepEqual({ x = 2, y = 1, z = 3 })
			expect(p.thumbnail.yaw).to.equal(30)
		end)
		it("keeps valid values and fixes the attachment for the type", function()
			local p = Presets.normalize({ typeKey = "Shoulder", attachment = "HairAttachment", price = 120.7 })
			expect(p.typeKey).to.equal("Shoulder")
			expect(p.attachment).to.equal("NeckAttachment")
			expect(p.price).to.equal(120)
			local q = Presets.normalize({ typeKey = "Waist", attachment = "WaistBackAttachment" })
			expect(q.attachment).to.equal("WaistBackAttachment")
		end)
		it("saves, lists sorted, and removes", function()
			local store = Presets.emptyStore()
			Presets.save(store, "  wavy bob ", { style = "Wavy Bob" })
			Presets.save(store, "Afro Puffs", {})
			expect(Presets.names(store)).to.deepEqual({ "Afro Puffs", "wavy bob" })
			expect(store.lastUsed).to.equal("Afro Puffs")
			expect(store.presets["wavy bob"].style).to.equal("Wavy Bob")
			expect(Presets.remove(store, "Afro Puffs")).to.equal(true)
			expect(store.lastUsed).to.equal(nil)
			expect(Presets.remove(store, "Afro Puffs")).to.equal(false)
		end)
		it("rejects empty names", function()
			expect(function()
				Presets.save(Presets.emptyStore(), "   ", {})
			end).to.throw("empty")
		end)
		it("normalizes a stored blob", function()
			local store = Presets.normalizeStore({ presets = { A = { style = "A" }, [""] = {} }, lastUsed = "B" })
			expect(Presets.names(store)).to.deepEqual({ "A" })
			expect(store.lastUsed).to.equal(nil)
		end)
	end)

	describe("ThumbnailMath", function()
		it("puts a yaw-0 camera straight in front (-Z)", function()
			local e = ThumbnailMath.eye({ x = 0, y = 0, z = 0 }, { x = 2, y = 2, z = 2 }, { yaw = 0, pitch = 0, zoom = 1, fov = 30 })
			expect(e.x).to.be.near(0, 1e-9)
			expect(e.y).to.be.near(0, 1e-9)
			expect(e.z < 0).to.equal(true)
		end)
		it("keeps the same framing ratio for different sizes", function()
			local p = { yaw = 30, pitch = 12, zoom = 1, fov = 30 }
			local d1 = ThumbnailMath.distance({ x = 1, y = 1, z = 1 }, p.fov, p.zoom)
			local d2 = ThumbnailMath.distance({ x = 2, y = 2, z = 2 }, p.fov, p.zoom)
			expect(d2 / d1).to.be.near(2, 1e-9)
		end)
		it("zoom scales distance", function()
			local d1 = ThumbnailMath.distance({ x = 1, y = 1, z = 1 }, 30, 1)
			local d2 = ThumbnailMath.distance({ x = 1, y = 1, z = 1 }, 30, 1.5)
			expect(d2 / d1).to.be.near(1.5, 1e-9)
		end)
		it("tight framing: the hair fills the picture, whatever its size", function()
			local p = { yaw = 28, pitch = 10, zoom = 1, fov = 32, fill = 0.8 }
			local c = { x = 0, y = 0, z = 0 }
			local d1 = ThumbnailMath.tightDistance(c, { x = 2, y = 2, z = 2 }, p)
			local d2 = ThumbnailMath.tightDistance(c, { x = 4, y = 4, z = 4 }, p)
			expect(d2 / d1).to.be.near(2, 1e-9)
			-- straight on, a 2x2 face at 80% of a 32 degree picture
			local front = ThumbnailMath.tightDistance(c, { x = 2, y = 2, z = 0 }, { yaw = 0, pitch = 0, zoom = 1, fov = 32, fill = 0.8 })
			expect(front).to.be.near(1 / (math.tan(math.rad(16)) * 0.8), 1e-6)
		end)
		it("frames exactly: centred, the widest corner at the fill line", function()
			for _, case in {
				{ c = { x = 0, y = 0, z = 0 }, s = { x = 2, y = 2, z = 2 }, yaw = 28, pitch = 10 },
				{ c = { x = 0.3, y = 1.2, z = 0.4 }, s = { x = 2.1, y = 3.4, z = 1.9 }, yaw = 28, pitch = 10 },
				{ c = { x = 0, y = 0.5, z = 0.2 }, s = { x = 2.7, y = 1.5, z = 1.8 }, yaw = 0, pitch = 5 },
				{ c = { x = 0, y = 0, z = 0 }, s = { x = 1.6, y = 1.2, z = 1.7 }, yaw = 150, pitch = 12 },
			} do
				local p = { yaw = case.yaw, pitch = case.pitch, zoom = 1, fov = 32, fill = 0.8 }
				local eye, aim = ThumbnailMath.frame(case.c, case.s, p)
				local umin, umax, vmin, vmax, m = math.huge, -math.huge, math.huge, -math.huge, 0
				for _, q in ThumbnailMath.project(case.c, case.s, eye, aim, 32) do
					umin, umax = math.min(umin, q.u), math.max(umax, q.u)
					vmin, vmax = math.min(vmin, q.v), math.max(vmax, q.v)
					m = math.max(m, math.abs(q.u), math.abs(q.v))
				end
				expect((umin + umax) / 2).to.be.near(0, 1e-4)
				expect((vmin + vmax) / 2).to.be.near(0, 1e-4)
				expect(m).to.be.near(0.8, 1e-3)
			end
		end)
		it("frames exactly at wide angles and steep pitches too", function()
			local c, sz = { x = 0.2, y = 1, z = -0.3 }, { x = 2.1, y = 3.4, z = 1.9 }
			for _, case in {
				{ fov = 70, yaw = 28, pitch = 10 },
				{ fov = 90, yaw = 28, pitch = 10 },
				{ fov = 90, yaw = 150, pitch = 40 },
				{ fov = 32, yaw = 20, pitch = 89 },
				{ fov = 60, yaw = 0, pitch = -89 },
			} do
				local p = { yaw = case.yaw, pitch = case.pitch, zoom = 1, fov = case.fov, fill = 0.8 }
				local eye, aim = ThumbnailMath.frame(c, sz, p)
				local umin, umax, vmin, vmax, m = math.huge, -math.huge, math.huge, -math.huge, 0
				for _, q in ThumbnailMath.project(c, sz, eye, aim, case.fov) do
					umin, umax = math.min(umin, q.u), math.max(umax, q.u)
					vmin, vmax = math.min(vmin, q.v), math.max(vmax, q.v)
					m = math.max(m, math.abs(q.u), math.abs(q.v))
				end
				expect((umin + umax) / 2).to.be.near(0, 1e-3)
				expect((vmin + vmax) / 2).to.be.near(0, 1e-3)
				expect(m).to.be.near(0.8, 2e-3)
				-- never straight down: the camera's "up" is the same one Roblox's lookAt picks
				local look = { x = aim.x - eye.x, y = aim.y - eye.y, z = aim.z - eye.z }
				local len = math.sqrt(look.x ^ 2 + look.y ^ 2 + look.z ^ 2)
				expect(math.abs(look.y / len) < 0.999).to.equal(true)
			end
		end)
		it("frames for Roblox's 70 degree thumbnail camera, and moves old 32 degree presets to it", function()
			expect(ThumbnailMath.BuiltIn[1].fov).to.equal(70)
			local moved = ThumbnailMath.normalize({ name = "Front 3/4", yaw = 28, pitch = 10, zoom = 1, fov = 32, fill = 0.8 })
			expect(moved.fov).to.equal(70)
			expect(moved.pitch).to.equal(ThumbnailMath.BuiltIn[1].pitch) -- today's built-in, whole
			expect(moved.fill).to.equal(ThumbnailMath.BuiltIn[1].fill) -- not the old 0.8
			expect(ThumbnailMath.normalize({ name = "Custom", yaw = 5, pitch = 3, zoom = 1, fov = 32 }).yaw).to.equal(5)
			expect(ThumbnailMath.normalize({ yaw = 28, pitch = 10, zoom = 1, fov = 50, fovChecked = true }).fov).to.equal(50)
			-- the test hair (Handle 1.75 x 0.656 x 1.5): v1.15 put the camera 5.35 studs away; at 70
			-- degrees, 85% fill is about 2 studs (Noah's hand-tuned camera: 1.93)
			local c, sz = { x = 0, y = 0, z = 0 }, { x = 1.75, y = 0.656, z = 1.499 }
			local p = ThumbnailMath.normalize(ThumbnailMath.BuiltIn[1])
			local eye, aim = ThumbnailMath.frame(c, sz, p)
			local dist = math.sqrt((eye.x - aim.x) ^ 2 + (eye.y - aim.y) ^ 2 + (eye.z - aim.z) ^ 2)
			expect(dist < 2.3 and dist > 1.6).to.equal(true)
			local m = 0
			for _, q in ThumbnailMath.project(c, sz, eye, aim, 70) do
				m = math.max(m, math.abs(q.u), math.abs(q.v))
			end
			expect(m).to.be.near(0.85, 2e-3)
			expect(eye.z < 0 and eye.x > 0 and eye.y > 0).to.equal(true) -- in front (-Z), 3/4, a little above
		end)
		it("a lift moves the hair but keeps the fill (never out of the picture)", function()
			local c, sz = { x = 0, y = 0, z = 0 }, { x = 1.55, y = 1.43, z = 1.49 }
			local p = { yaw = 28, pitch = 14, zoom = 1, fov = 70, fill = 0.9, lift = 0.5 }
			local eye, aim = ThumbnailMath.frame(c, sz, p)
			local m = 0
			for _, q in ThumbnailMath.project(c, sz, eye, aim, 70) do
				m = math.max(m, math.abs(q.u), math.abs(q.v))
			end
			expect(m).to.be.near(0.9, 1e-3) -- still the asked-for fill, off centre
			local h = ThumbnailMath.normalize({ name = "Front 3/4", yaw = 28, pitch = 10, zoom = 1, fov = 32, fill = 0.86, lift = 0.04 })
			expect(h.fill).to.equal(0.86) -- a hair type's fill survives the move to FOV 70
			expect(h.lift).to.equal(0.04)
		end)
		it("lift moves the hair up or down in the picture", function()
			local c, sz = { x = 0, y = 0, z = 0 }, { x = 2, y = 4, z = 2 }
			local p = { yaw = 0, pitch = 0, zoom = 1, fov = 32, fill = 0.8, lift = -0.06 }
			local eye, aim = ThumbnailMath.frame(c, sz, p)
			local vmin, vmax = math.huge, -math.huge
			for _, q in ThumbnailMath.project(c, sz, eye, aim, 32) do
				vmin, vmax = math.min(vmin, q.v), math.max(vmax, q.v)
			end
			expect((vmin + vmax) / 2 < 0).to.equal(true) -- lower in the picture
		end)
		it("direction is a unit vector", function()
			local d = ThumbnailMath.direction(37, 22)
			expect(math.sqrt(d.x ^ 2 + d.y ^ 2 + d.z ^ 2)).to.be.near(1, 1e-9)
		end)
	end)
end
