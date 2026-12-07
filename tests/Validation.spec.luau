local Validation = require("../src/Core/Validation")
local Constants = require("../src/Core/Constants")
local Bounds = require("../src/Core/Bounds")

local function goodFacts()
	return {
		rootClass = "Accessory",
		name = "Wavy Bob Hair (Black)",
		description = "Wavy bob hair in black by Secret Co.",
		handleCount = 1,
		handleClass = "MeshPart",
		meshSources = 1,
		extraParts = {},
		scripts = {},
		disallowed = {},
		attachments = { "HairAttachment" },
		typeKey = "Hair",
		expectedAttachment = "HairAttachment",
		accessoryType = "Hair",
		bodyScale = "Classic",
		itemBox = Bounds.fromCenterSize(Bounds.vec(0, -0.5, 0.2), Bounds.vec(2.5, 3, 2.5)),
		boundsBox = Constants.getBounds("Classic", "Hair", "HairAttachment"),
		triangles = 3200,
		textures = { { label = "TextureID", id = "rbxassetid://1", width = 1024, height = 1024 } },
		material = "Plastic",
		transparency = 0,
		hasSurfaceAppearance = false,
		hasThumbnail = true,
	}
end

local function byId(results, id)
	for _, r in results do
		if r.id == id then
			return r
		end
	end
	return nil
end

return function(t)
	local describe, it, expect = t.describe, t.it, t.expect

	describe("run", function()
		it("passes a well-formed hair accessory", function()
			local results = Validation.run(goodFacts())
			local status, fails, warns = Validation.summarize(results)
			expect(fails).to.equal(0)
			expect(warns).to.equal(0)
			expect(status).to.equal("pass")
		end)

		it("fails over 4,000 triangles", function()
			local f = goodFacts()
			f.triangles = 4001
			expect(byId(Validation.run(f), "triangles").status).to.equal("fail")
			f.triangles = 4000
			expect(byId(Validation.run(f), "triangles").status).to.equal("pass")
		end)

		it("warns when triangles are unknown", function()
			local f = goodFacts()
			f.triangles = nil
			expect(byId(Validation.run(f), "triangles").status).to.equal("warn")
		end)

		it("fails textures over 2048", function()
			local f = goodFacts()
			f.textures = { { label = "ColorMap", id = "x", width = 4096, height = 4096 } }
			local r = byId(Validation.run(f), "texture")
			expect(r.status).to.equal("fail")
			expect(string.find(r.detail, "4096x4096", 1, true) ~= nil).to.equal(true)
		end)

		it("passes exactly 2048 and warns on unknown size", function()
			local f = goodFacts()
			f.textures = { { label = "TextureID", id = "x", width = 2048, height = 2048 } }
			expect(byId(Validation.run(f), "texture").status).to.equal("pass")
			f.textures = { { label = "TextureID", id = "x" } }
			expect(byId(Validation.run(f), "texture").status).to.equal("warn")
		end)

		it("fails out-of-bounds items and says where", function()
			local f = goodFacts()
			f.itemBox = Bounds.fromCenterSize(Bounds.vec(0, 2, 0), Bounds.vec(2, 2, 2)) -- top at 3, limit 2
			local r = byId(Validation.run(f), "bounds")
			expect(r.status).to.equal("fail")
			expect(string.find(r.detail, "+Y by 1.00", 1, true) ~= nil).to.equal(true)
		end)

		it("fails scripts and extra parts", function()
			local f = goodFacts()
			f.scripts = { "Handle.Script" }
			f.extraParts = { "Part" }
			local results = Validation.run(f)
			expect(byId(results, "scripts").status).to.equal("fail")
			expect(byId(results, "extras").status).to.equal("fail")
		end)

		it("fails a missing attachment, warns on the wrong one", function()
			local f = goodFacts()
			f.attachments = {}
			expect(byId(Validation.run(f), "attachment").status).to.equal("fail")
			f.attachments = { "HatAttachment" }
			expect(byId(Validation.run(f), "attachment").status).to.equal("warn")
			f.attachments = { "HairAttachment", "HatAttachment" }
			expect(byId(Validation.run(f), "attachment").status).to.equal("warn")
		end)

		it("fails zero or multiple meshes and handles", function()
			local f = goodFacts()
			f.meshSources = 2
			expect(byId(Validation.run(f), "mesh").status).to.equal("fail")
			f.meshSources = 0
			expect(byId(Validation.run(f), "mesh").status).to.equal("fail")
			f.handleCount = 2
			expect(byId(Validation.run(f), "handle").status).to.equal("fail")
		end)

		it("fails SurfaceAppearance on a non-MeshPart handle", function()
			local f = goodFacts()
			f.handleClass = "Part"
			f.hasSurfaceAppearance = true
			expect(byId(Validation.run(f), "pbr").status).to.equal("fail")
		end)

		it("checks material, transparency and vertex color", function()
			local f = goodFacts()
			f.material = "Neon"
			f.transparency = 0.5
			f.vertexColor = Bounds.vec(1, 0.5, 1)
			local r = byId(Validation.run(f), "props")
			expect(r.status).to.equal("fail")
			expect(string.find(r.detail, "Neon", 1, true) ~= nil).to.equal(true)
			expect(string.find(r.detail, "VertexColor", 1, true) ~= nil).to.equal(true)
		end)

		it("fails an Anchored or Massless handle (Roblox's final review rejects them)", function()
			local f = goodFacts()
			f.anchored = false
			f.massless = false
			expect(byId(Validation.run(f), "props").status).to.equal("pass")
			f.anchored = true
			local r = byId(Validation.run(f), "props")
			expect(r.status).to.equal("fail")
			expect(string.find(r.detail, "Anchored", 1, true) ~= nil).to.equal(true)
			f.anchored = false
			f.massless = true
			r = byId(Validation.run(f), "props")
			expect(r.status).to.equal("fail")
			expect(string.find(r.detail, "Massless", 1, true) ~= nil).to.equal(true)
		end)

		it("checks name length and characters", function()
			local f = goodFacts()
			f.name = string.rep("a", 51)
			expect(byId(Validation.run(f), "name").status).to.equal("fail")
			f.name = "Cute ✨ Hair"
			expect(byId(Validation.run(f), "name").status).to.equal("warn")
			f.name = ""
			expect(byId(Validation.run(f), "name").status).to.equal("fail")
		end)

		it("uses custom limits", function()
			local f = goodFacts()
			local limits = table.clone(Constants.Limits)
			limits.MaxTriangles = 3000
			expect(byId(Validation.run(f, limits), "triangles").status).to.equal("fail")
		end)

		it("warns (does not fail) for missing thumbnail and scale type", function()
			local f = goodFacts()
			f.hasThumbnail = false
			f.bodyScale = nil
			local status, fails = Validation.summarize(Validation.run(f))
			expect(fails).to.equal(0)
			expect(status).to.equal("warn")
		end)
	end)

	describe("toText", function()
		it("formats a readable report", function()
			local text = Validation.toText("Item", Validation.run(goodFacts()))
			expect(string.find(text, "[PASS] Single mesh", 1, true) ~= nil).to.equal(true)
		end)
	end)
end
