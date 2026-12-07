local fs = require("@lune/fs")
local PngDecoder = require("../src/Core/PngDecoder")
local ObjParser = require("../src/Core/ObjParser")
local Plain = require("../src/Core/Plain")
local HelperQueue = require("../src/Core/HelperQueue")
local Presets = require("../src/Core/Presets")

local FIX = "tests/fixtures/"

local function px(x, y)
	return (x * 17 + y * 3) % 256, (x * 5 + y * 29) % 256, (x * y) % 256, (x + y * 7) % 256
end

-- Count pixels that differ from expect(x, y) -> r, g, b, a
local function mismatches(img, expectFn)
	local bad = 0
	for y = 0, img.h - 1 do
		for x = 0, img.w - 1 do
			local o = (y * img.w + x) * 4
			local r, g, b, a = expectFn(x, y)
			if
				buffer.readu8(img.buffer, o) ~= r
				or buffer.readu8(img.buffer, o + 1) ~= g
				or buffer.readu8(img.buffer, o + 2) ~= b
				or buffer.readu8(img.buffer, o + 3) ~= a
			then
				bad += 1
			end
		end
	end
	return bad
end

local function load(name)
	local img, err = PngDecoder.decode(fs.readFile(FIX .. name))
	assert(img, tostring(err))
	return img
end

return function(t)
	local describe, it, expect = t.describe, t.it, t.expect

	describe("PngDecoder", function()
		it("decodes RGBA with stored (uncompressed) blocks and every filter", function()
			local img = load("rgba8_stored.png")
			expect(img.w).to.equal(13)
			expect(img.h).to.equal(7)
			expect(mismatches(img, px)).to.equal(0)
		end)
		it("decodes fixed-Huffman data", function()
			expect(mismatches(load("rgba8_fast.png"), px)).to.equal(0)
		end)
		it("decodes a larger dynamic-Huffman image split over two IDAT chunks", function()
			local img = load("rgba8_big.png")
			expect(img.w).to.equal(300)
			expect(mismatches(img, px)).to.equal(0)
		end)
		it("decodes RGB (opaque)", function()
			expect(mismatches(load("rgb8.png"), function(x, y)
				local r, g, b = px(x, y)
				return r, g, b, 255
			end)).to.equal(0)
		end)
		it("decodes greyscale and grey+alpha", function()
			expect(mismatches(load("grey8.png"), function(x, y)
				local r = px(x, y)
				return r, r, r, 255
			end)).to.equal(0)
			expect(mismatches(load("greyalpha8.png"), function(x, y)
				local r, _, _, a = px(x, y)
				return r, r, r, a
			end)).to.equal(0)
		end)
		it("decodes 16-bit RGBA (keeps the high byte)", function()
			expect(mismatches(load("rgba16.png"), px)).to.equal(0)
		end)
		it("decodes 2-bit palette images with transparency", function()
			local pal = { { 10, 20, 30, 255 }, { 200, 100, 50, 255 }, { 0, 255, 0, 255 }, { 255, 255, 255, 0 } }
			expect(mismatches(load("palette2.png"), function(x, y)
				local c = pal[(x + y) % 4 + 1]
				return c[1], c[2], c[3], c[4]
			end)).to.equal(0)
		end)
		it("matches Pillow's output for real-encoder files", function()
			for _, name in { "pillow_rgba", "pillow_palette" } do
				local img = load(name .. ".png")
				local ref = fs.readFile(FIX .. name .. ".rgba")
				expect(buffer.tostring(img.buffer) == ref).to.equal(true)
			end
		end)
		it("refuses interlaced PNGs and non-PNGs with a plain message", function()
			local img, err = PngDecoder.decode(fs.readFile(FIX .. "interlaced.png"))
			expect(img).to.equal(nil)
			expect(string.find(err, "interlac", 1, true) ~= nil).to.equal(true)
			local img2, err2 = PngDecoder.decode("\255\216\255JPEG...")
			expect(img2).to.equal(nil)
			expect(err2).to.equal("That file isn't a PNG.")
		end)
		it("reports truncated files instead of crashing", function()
			local bytes = fs.readFile(FIX .. "rgba8_big.png")
			local img, err = PngDecoder.decode(string.sub(bytes, 1, 400))
			expect(img).to.equal(nil)
			expect(type(err)).to.equal("string")
		end)
	end)

	describe("ObjParser", function()
		local cube = table.concat({
			"# test",
			"o Hair_Main",
			"v 0 0 0",
			"v 2 0 0",
			"v 2 3 0",
			"v 0 3 0",
			"vt 0 0",
			"vt 1 0",
			"vt 1 1",
			"vt 0 1",
			"vn 0 0 1",
			"f 1/1/1 2/2/1 3/3/1 4/4/1",
			"g Bangs",
			"f -4/-4 -2/-2 -1/-1",
		}, "\n")
		it("reads positions, UVs (flipped) and fan-triangulates quads", function()
			local m = assert(ObjParser.parse(cube))
			expect(#m.positions).to.equal(4)
			expect(#m.triangles).to.equal(3)
			expect(m.triangles[2][3].v).to.equal(4)
			expect(m.uvs[3].v).to.equal(0) -- OBJ v=1 is Roblox v=0
			expect(m.uvs[1].v).to.equal(1)
		end)
		it("supports negative indices and lists objects/groups", function()
			local m = assert(ObjParser.parse(cube))
			expect(m.triangles[3][1].v).to.equal(1)
			expect(m.triangles[3][3].vt).to.equal(4)
			expect(m.objects).to.deepEqual({ "Hair_Main", "Bangs" })
		end)
		it("works without UVs and with CRLF line endings", function()
			local m = assert(ObjParser.parse("v 0 0 0\r\nv 1 0 0\r\nv 0 1 0\r\nf 1 2 3\r\n"))
			expect(#m.triangles).to.equal(1)
			expect(m.triangles[1][1].vt).to.equal(nil)
		end)
		it("computes size and center", function()
			local m = assert(ObjParser.parse(cube))
			expect(ObjParser.size(m)).to.deepEqual({ x = 2, y = 3, z = 0 })
			expect(ObjParser.center(m)).to.deepEqual({ x = 1, y = 1.5, z = 0 })
		end)
		it("explains bad files in plain words", function()
			local m, err = ObjParser.parse("v 0 0 0\nf 1 2 3\n")
			expect(m).to.equal(nil)
			expect(string.find(err, "doesn't exist", 1, true) ~= nil).to.equal(true)
			local _, err2 = ObjParser.parse("hello")
			expect(err2).to.equal("No mesh found in this file (it has no faces).")
		end)
	end)

	describe("Plain", function()
		it("names colors from texture file names", function()
			expect(Plain.colorFromFile("wolfcut_dark_brown.png", "Wolfcut")).to.equal("Dark Brown")
			expect(Plain.colorFromFile("Black.PNG", "Wolfcut")).to.equal("Black")
			expect(Plain.colorFromFile("wolfcut_hotPink_final_v2.jpg", "Wolfcut")).to.equal("Hot Pink")
			expect(Plain.colorFromFile("wolfcut.png", "Wolfcut")).to.equal("Original")
		end)
		it("names the style from the mesh file", function()
			expect(Plain.styleFromFile("wolfcut_mesh_v3.fbx")).to.equal("Wolfcut")
			expect(Plain.styleFromFile("LongWavy.obj")).to.equal("Long Wavy")
			expect(Plain.styleFromFile("mesh.obj")).to.equal("Hair")
		end)
		it("makes repeated color names unique", function()
			expect(Plain.uniqueColors({ "Black", "Brown", "black" })).to.deepEqual({ "Black", "Brown", "black 2" })
		end)
		it("turns validation results into plain problems with fixes, failures first", function()
			local problems = Plain.problems({
				{ id = "thumbnail", label = "Thumbnail camera", status = "warn", detail = "none" },
				{ id = "bounds", label = "Inside bounds", status = "fail", detail = "+Y by 0.20" },
				{ id = "triangles", label = "Triangles", status = "fail", detail = "5200 triangles (limit 4000)" },
				{ id = "name", label = "Name", status = "pass", detail = "ok" },
			})
			expect(#problems).to.equal(3)
			expect(problems[1].severity).to.equal("fail")
			expect(problems[1].fix).to.equal("fit")
			expect(string.find(problems[1].text, "+Y by 0.20", 1, true) ~= nil).to.equal(true)
			expect(problems[2].fix).to.equal(nil) -- can't fix triangles automatically
			expect(problems[3].fix).to.equal("thumbnail")
			expect(Plain.fixes(problems)).to.deepEqual({ "fit", "thumbnail" })
			expect(Plain.hasFail(problems)).to.equal(true)
		end)
		it("falls back to the raw label for unknown checks", function()
			local p = Plain.problems({ { id = "new", label = "Something", status = "fail", detail = "bad" } })
			expect(p[1].text).to.equal("Something: bad")
		end)
	end)

	describe("HelperQueue", function()
		it("builds the helper's queue with group and category, price only for reference", function()
			local q = HelperQueue.build({
				{ title = "Wolfcut Hair (Black)", description = "d", typeKey = "Hair", price = 65, style = "Wolfcut", color = "Black" },
			}, "Secret Co", 14116203)
			expect(q.format).to.equal("secretco-upload-queue")
			expect(q.group).to.deepEqual({ name = "Secret Co", id = 14116203 })
			expect(q.items[1].category).to.equal("Hair")
			expect(q.items[1].creator).to.equal("Secret Co")
			expect(q.items[1].groupId).to.equal(14116203)
		end)
	end)

	describe("Easy defaults", function()
		it("first run needs no settings: Hair, HairAttachment, Classic, Wolfcut, Secret Co", function()
			local d = Presets.normalize(nil)
			expect(d.typeKey).to.equal("Hair")
			expect(d.attachment).to.equal("HairAttachment")
			expect(d.bodyScale).to.equal("Classic")
			expect(d.hairType).to.equal("Wolfcut")
			expect(d.group).to.equal("Secret Co")
			expect(d.uploadGroupName).to.equal("Secret Co")
			expect(d.uploadGroupId).to.equal(14116203)
			expect(string.find(d.descriptionTemplate, "{Group}", 1, true) ~= nil).to.equal(true)
		end)
	end)
end
