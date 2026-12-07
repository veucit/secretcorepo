local Schema = require("../src/Core/Schema")

local function n(class, name, children)
	return { ClassName = class, Name = name, Children = children or {} }
end

local function good(handleClass)
	local handleKids = {
		n("Attachment", "HairAttachment"),
		n("StringValue", "AvatarPartScaleType"),
	}
	if handleClass == "Part" then
		table.insert(handleKids, n("SpecialMesh", "Mesh"))
	else
		table.insert(handleKids, n("SurfaceAppearance", "SurfaceAppearance"))
	end
	return n("Accessory", "Hair (Original)", {
		n("Configuration", "ThumbnailConfiguration", {
			n("ObjectValue", "ThumbnailCameraTarget"),
			n("CFrameValue", "ThumbnailCameraValue"),
		}),
		n(handleClass, "Handle", handleKids),
	})
end

local function handleOf(root)
	for _, c in root.Children do
		if c.Name == "Handle" then
			return c
		end
	end
	return nil
end

return function(t)
	local describe, it, expect = t.describe, t.it, t.expect

	describe("Roblox upload schema", function()
		it("accepts a clean MeshPart accessory and a clean legacy one", function()
			expect(Schema.check(good("MeshPart"), "HairAttachment").ok).to.equal(true)
			expect(Schema.check(good("Part"), "HairAttachment").ok).to.equal(true)
		end)

		it("reports the item from Grok Bot's test: a stray 'hair' under the Handle", function()
			local root = good("MeshPart")
			table.insert(handleOf(root).Children, n("SpecialMesh", "hair"))
			local r = Schema.check(root, "HairAttachment")
			expect(r.ok).to.equal(false)
			expect(#r.extra).to.equal(1)
			expect(r.extra[1]).to.equal("Hair (Original).Handle.hair")
		end)

		it("rejects things the old class list allowed", function()
			local root = good("MeshPart")
			local h = handleOf(root)
			table.insert(h.Children, n("Vector3Value", "OriginalSize"))
			table.insert(h.Children, n("Attachment", "HatAttachment"))
			table.insert(root.Children, n("Camera", "ThumbnailCamera"))
			local r = Schema.check(root, "HairAttachment")
			expect(#r.extra).to.equal(3)
		end)

		it("reports only the top of a rejected branch", function()
			local root = good("Part")
			table.insert(handleOf(root).Children, n("Part", "hair", { n("SpecialMesh", "Mesh"), n("Weld", "w") }))
			local r = Schema.check(root, "HairAttachment")
			expect(#r.extra).to.equal(1)
			expect(r.extra[1]).to.equal("Hair (Original).Handle.hair")
		end)

		it("lists missing required parts and banned objects", function()
			local root = n("Accessory", "Hair", { n("MeshPart", "Handle", { n("Script", "Head") }) })
			local r = Schema.check(root, "HairAttachment")
			expect(#r.missing).to.equal(1)
			expect(#r.banned).to.equal(2)
			expect(#r.extra).to.equal(1)
			expect(Schema.check(n("Model", "Hair"), "HairAttachment").ok).to.equal(false)
		end)

		it("a SpecialMesh is fine under a legacy Part but not a MeshPart", function()
			local legacy = Schema.check(good("Part"), "HairAttachment")
			expect(legacy.ok).to.equal(true)
			local root = good("MeshPart")
			table.insert(handleOf(root).Children, n("SpecialMesh", "Mesh"))
			expect(Schema.check(root, "HairAttachment").ok).to.equal(false)
		end)

		it("picks the right fix", function()
			local root = good("MeshPart")
			local h = handleOf(root)
			local sa = n("SurfaceAppearance", "Look")
			h.Children = { n("Attachment", "HatAttachment"), sa }
			expect(Schema.fixFor(h.Children[1], h, "MeshPart", "HairAttachment")).to.equal("rename:HairAttachment")
			expect(Schema.fixFor(sa, h, "MeshPart", "HairAttachment")).to.equal("rename:SurfaceAppearance")
			table.insert(h.Children, n("SurfaceAppearance", "SurfaceAppearance"))
			expect(Schema.fixFor(sa, h, "MeshPart", "HairAttachment")).to.equal("remove")
			table.insert(h.Children, n("Attachment", "HairAttachment"))
			expect(Schema.fixFor(h.Children[1], h, "MeshPart", "HairAttachment")).to.equal("remove")
			expect(Schema.fixFor(n("SpecialMesh", "hair"), h, "MeshPart", "HairAttachment")).to.equal("remove")
		end)
	end)
end
