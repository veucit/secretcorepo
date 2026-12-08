--[[
	BulkImport: many meshes + many textures -> every accessory and recolor in one click.

	Sources (any mix):
	  - Selected Explorer objects (and their descendants): MeshParts / importer Models as meshes;
	    Decal / Texture (.Texture), ImageLabel / ImageButton (.Image), StringValue (.Value) as
	    textures, named by the object's Name.
	  - A pasted list "file name = image id" (e.g. from Asset Manager "Copy ID"):
	        wolfcut_black.png = 123456
	        wolfcut_brown.png = rbxassetid://234567
	Pairing is by name (Core/Pairing). Originals are only read, never modified.
]]

local Core = script.Parent.Parent.Core
local Colors = require(Core.Colors)
local Pairing = require(Core.Pairing)
local Store = require(script.Parent.Store)
local Fitter = require(script.Parent.Fitter)
local AutoFit = require(script.Parent.AutoFit)
local Recolor = require(script.Parent.Recolor)
local AccessoryBuilder = require(script.Parent.AccessoryBuilder)
local VariantGenerator = require(script.Parent.VariantGenerator)

local BulkImport = {}

local GENERIC = { meshpart = true, mesh = true, handle = true, object = true, default = true, model = true, part = true }

local function meshName(mp: MeshPart): string
	local parent = mp.Parent
	if GENERIC[string.lower(mp.Name)] and parent and parent:IsA("Model") then
		return parent.Name
	end
	return mp.Name
end

local function textureId(inst: Instance): string?
	local raw = nil
	if inst:IsA("Decal") then -- includes Texture
		raw = inst.Texture
	elseif inst:IsA("ImageLabel") or inst:IsA("ImageButton") then
		raw = inst.Image
	elseif inst:IsA("StringValue") then
		raw = inst.Value
	end
	return raw and Colors.normalizeAssetId(raw) or nil
end

export type Gathered = {
	meshes: { { key: MeshPart, name: string } },
	textures: { { key: string, name: string } },
	notes: { string },
}

function BulkImport.gather(selection: { Instance }, pasted: string?): Gathered
	local meshes, textures, notes = {}, {}, {}
	local seenMesh, seenTex = {}, {}
	local function consider(inst: Instance)
		if inst:IsA("MeshPart") then
			if not seenMesh[inst] then
				seenMesh[inst] = true
				table.insert(meshes, { key = inst, name = meshName(inst) })
			end
			return
		end
		local id = textureId(inst)
		if id and not seenTex[inst.Name .. id] then
			seenTex[inst.Name .. id] = true
			table.insert(textures, { key = id, name = inst.Name })
		end
	end
	for _, root in selection do
		consider(root)
		for _, d in root:GetDescendants() do
			-- textures inside a mesh (its own SurfaceAppearance, decals) belong to that mesh, skip
			if not (d.Parent and d.Parent:IsA("MeshPart")) then
				consider(d)
			end
		end
	end
	if pasted and pasted ~= "" then
		local lineNo = 0
		for line in string.gmatch(pasted .. "\n", "([^\n]*)\n") do
			lineNo += 1
			local l = string.gsub(line, "^%s*(.-)%s*$", "%1")
			if l == "" or string.sub(l, 1, 1) == "#" then
				continue
			end
			local name, value = string.match(l, "^(.-)%s*=%s*(.+)$")
			local id = value and Colors.normalizeAssetId(value)
			if name and name ~= "" and id then
				table.insert(textures, { key = id, name = name })
			else
				table.insert(notes, `Pasted line {lineNo} ignored (use "file name = image id")`)
			end
		end
	end
	return { meshes = meshes, textures = textures, notes = notes }
end

function BulkImport.plan(g: Gathered): Pairing.Result
	return Pairing.pair(g.meshes, g.textures)
end

-- Text summary of a plan for the UI.
function BulkImport.describe(plan: Pairing.Result): string
	local lines = {}
	for _, s in plan.styles do
		local colors = {}
		for _, c in s.colors do
			table.insert(colors, c.name)
		end
		local extra = if s.base then " + base texture" else ""
		local ownTex = if (#colors == 0 and not s.base and s.mesh.TextureID ~= "") then " (will use the mesh's own texture)" else ""
		table.insert(lines, `• {s.style}: {#colors} color(s){extra}{ownTex}` .. (if #colors > 0 then " - " .. table.concat(colors, ", ") else ""))
	end
	if #plan.unmatched > 0 then
		table.insert(lines, `{#plan.unmatched} texture(s) matched no mesh`)
	end
	for _, w in plan.warnings do
		table.insert(lines, "! " .. w)
	end
	return table.concat(lines, "\n")
end

export type RunReport = { batchId: string, styles: { string }, items: number, warnings: { string }, autoFits: { [string]: any } }

--[[
	Build everything. settings = the working preset (type, scale, templates, hair type...);
	each style gets a copy with its own Style name. tweakFor(hairType) returns the remembered tweak.
	options.generatePalette: styles with only a base texture get palette variants (uploads images).
]]
function BulkImport.run(plan: Pairing.Result, settings, limits, options): RunReport
	local o = options or {}
	local batchId = os.date("!%Y%m%d-%H%M%S") :: string
	local report: RunReport = { batchId = batchId, styles = {}, items = 0, warnings = {}, autoFits = {} }
	for _, w in plan.warnings do
		table.insert(report.warnings, w)
	end
	for _, st in plan.styles do
		local s = table.clone(settings)
		s.style = st.style
		local meshPart: MeshPart = st.mesh
		local fs = { typeKey = s.typeKey, attachment = s.attachment, bodyScale = s.bodyScale }

		local master = AccessoryBuilder.fromMeshPart(meshPart, {
			name = s.style,
			typeKey = s.typeKey,
			attachment = s.attachment,
			bodyScale = s.bodyScale,
		}, nil)
		local wrapper = Store.getMasterWrapper(s.style, true) :: Folder
		for _, old in wrapper:GetChildren() do
			old:Destroy()
		end
		master.Parent = wrapper
		if s.hairType and s.hairType ~= "None" then
			local last, err = AutoFit.apply(master, fs, s.hairType, o.tweakFor and o.tweakFor(s.hairType))
			report.autoFits[st.style] = last
			if err then
				table.insert(report.warnings, st.style .. ": " .. err)
			end
		else
			Fitter.fitInside(master, fs, { center = true, noScale = true })
		end

		local entries = {}
		for _, c in st.colors do
			local e = { name = c.name, colorMap = c.texture }
			e.normalMap = c.normalMap or st.pendingMaps.normalMap
			e.roughnessMap = c.roughnessMap or st.pendingMaps.roughnessMap
			e.metalnessMap = c.metalnessMap or st.pendingMaps.metalnessMap
			table.insert(entries, e)
		end
		if #entries == 0 and st.base and o.generatePalette then
			s.baseTexture = st.base
			local variants, err = VariantGenerator.preview(s)
			if variants then
				local created, errs = VariantGenerator.create(s, variants, { onProgress = o.onProgress })
				entries = created
				for _, e in errs do
					table.insert(report.warnings, st.style .. ": " .. e)
				end
			else
				table.insert(report.warnings, st.style .. ": " .. tostring(err))
			end
		end
		if #entries == 0 then
			local own = st.base or (if meshPart.TextureID ~= "" then meshPart.TextureID else nil)
			if own then
				table.insert(entries, { name = "Original", colorMap = own })
			else
				table.insert(report.warnings, st.style .. ": no textures - master made, no recolors")
			end
		end
		if #entries > 0 then
			local r = Recolor.generate(s, entries, limits, batchId)
			report.items += r.created + r.updated
			for _, w in r.warnings do
				table.insert(report.warnings, st.style .. ": " .. w)
			end
		else
			local folder = Store.getStyleFolder(s.style, false)
			if folder then
				Store.setMeta(folder, "Batch", batchId)
			end
		end
		table.insert(report.styles, st.style)
		if o.onProgress then
			o.onProgress(`Built {st.style} ({#report.styles}/{#plan.styles})`)
		end
	end
	return report
end

return BulkImport
