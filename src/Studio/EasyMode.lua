--[[
	EasyMode: "Make everything" in one call, plus one-click fixes and fit tweaks.

	run(): mesh (picked OBJ / selected MeshPart) -> upload picked textures -> master + hair-type
	auto-fit (with the remembered tweak) -> one recolor per texture with names, descriptions and
	thumbnail cameras -> validation, explained in plain words (Core/Plain).

	Everything that changes the place goes through the caller's ChangeHistory recording.
	Picked files and selected originals are only read; image/mesh uploads can't be undone.
]]

local Workspace = game:GetService("Workspace")

local Root = script.Parent.Parent
local Validation = require(Root.Core.Validation)
local HairTypes = require(Root.Core.HairTypes)
local Plain = require(Root.Core.Plain)
local Util = require(script.Parent.Util)
local Store = require(script.Parent.Store)
local Fitter = require(script.Parent.Fitter)
local Recolor = require(script.Parent.Recolor)
local Inspector = require(script.Parent.Inspector)
local Thumbnail = require(script.Parent.Thumbnail)
local AccessoryBuilder = require(script.Parent.AccessoryBuilder)
local BulkImport = require(script.Parent.BulkImport)
local FileImport = require(script.Parent.FileImport)
local SchemaClean = require(script.Parent.SchemaClean)

local EasyMode = {}

EasyMode.IMPORT_FOLDER = "SecretCo UGC Imports"

export type MeshSource = { kind: "file", file: any, name: string } | { kind: "part", part: MeshPart, name: string }
export type TextureSource = { file: any, color: string }
export type State = {
	mesh: MeshSource?,
	textures: { TextureSource },
	style: string,
	hairType: string,
}
export type ItemResult = {
	wrapper: Folder,
	accessory: Accessory,
	color: string,
	problems: { Plain.Problem },
}
export type Deps = {
	limits: { [string]: number },
	cache: FileImport.Cache?,
	tweakFor: ((string) -> any)?,
	progress: ((number, string) -> ())?,
	wait: ((number) -> ())?,
}

local function fitSettings(s)
	return { typeKey = s.typeKey, attachment = s.attachment, bodyScale = s.bodyScale }
end

local function importFolder(): Folder
	local f = Workspace:FindFirstChild(EasyMode.IMPORT_FOLDER)
	if not f then
		f = Instance.new("Folder")
		f.Name = EasyMode.IMPORT_FOLDER
		f.Parent = Workspace
	end
	return f :: Folder
end

-- The MeshPart to build from. OBJ files are imported once into "SecretCo UGC Imports".
function EasyMode.resolveMesh(src: MeshSource, s, deps: Deps): (MeshPart?, string?)
	if src.kind == "part" then
		local keep = src :: any
		if not src.part.Parent then
			-- gone (e.g. it was inside one of the plugin's items, which every run rebuilds): use the
			-- copy kept in memory from this exact part, never something else that shares the name
			if keep.copy and keep.copyOf == src.part then
				return keep.copy, nil
			end
			return nil, "The hair you selected was deleted. Select it again."
		end
		local ours = Store.getRoot(false)
		if ours and src.part:IsDescendantOf(ours) then
			-- the hair is inside one of the plugin's own items, which this run rebuilds: build from a
			-- fresh copy of it. The copy lives only in memory, so undo and the user's selection stay as
			-- they were.
			local copy = src.part:Clone()
			copy.Anchored = true
			for _, d in copy:GetChildren() do
				if not d:IsA("SurfaceAppearance") then
					d:Destroy()
				end
			end
			keep.copy, keep.copyOf = copy, src.part
			return copy, nil
		end
		return src.part, nil
	end
	local ext = FileImport.extension(src.name)
	if ext ~= "obj" then
		return nil, "FBX files need Studio's importer: Home > Import 3D, then select the hair and click 'Use selected hair'."
	end
	local folder = importFolder()
	local existing = folder:FindFirstChild(s.style)
	if existing and existing:IsA("MeshPart") then
		return existing, nil
	end
	local part, err = FileImport.meshFromObj(src.file, s.style, { creatorType = s.creatorType, groupId = s.groupId }, deps.cache, deps.wait)
	if not part then
		return nil, err
	end
	part.Anchored = true
	part.CFrame = CFrame.new(0, 5, -15)
	part.Parent = folder
	return part, nil
end

function EasyMode.validateItem(acc: Accessory, wrapper: Folder, s, limits): { Plain.Problem }
	local desc = Store.getMeta(wrapper, "Description")
	local facts = Inspector.facts(acc, fitSettings(s), { description = if type(desc) == "string" then desc else nil })
	return Plain.problems(Validation.run(facts, limits))
end

function EasyMode.items(style: string)
	local out = {}
	for _, e in Store.listItems() do
		if e.style == style and e.accessory then
			table.insert(out, e)
		end
	end
	return out
end

function EasyMode.check(s, limits): { ItemResult }
	local results = {}
	for _, e in EasyMode.items(s.style) do
		table.insert(results, {
			wrapper = e.wrapper,
			accessory = e.accessory,
			color = e.color,
			problems = EasyMode.validateItem(e.accessory, e.wrapper, s, limits),
		})
	end
	Inspector.clearCache()
	return results
end

export type Report = { ok: boolean, error: string?, notes: { string }, results: { ItemResult }, autoFit: any? }

function EasyMode.run(state: State, settings, deps: Deps): Report
	local notes = {}
	local function progress(f: number, text: string)
		if deps.progress then
			deps.progress(f, text)
		end
	end
	local function fail(msg: string): Report
		return { ok = false, error = msg, notes = notes, results = {} }
	end
	if not state.mesh then
		return fail("Pick the hair mesh first (step 1).")
	end
	local s = table.clone(settings)
	s.style = if state.style ~= "" then state.style else state.mesh.name
	s.hairType = state.hairType
	s.thumbnail = HairTypes.camera(s.hairType, s.thumbnail) -- framed for this hair type

	progress(0.05, "Reading your hair mesh…")
	local meshPart, meshErr = EasyMode.resolveMesh(state.mesh :: MeshSource, s, deps)
	if not meshPart then
		return fail(meshErr or "Couldn't read the mesh.")
	end

	-- Textures -> Image IDs
	local entries = {}
	local creator = { creatorType = s.creatorType, groupId = s.groupId }
	local names = {}
	for i, t in state.textures do
		names[i] = t.color
	end
	names = Plain.uniqueColors(names)
	for i, t in state.textures do
		progress(0.1 + 0.4 * (i - 1) / math.max(#state.textures, 1), `Uploading color {i} of {#state.textures}…`)
		local id, err, note = FileImport.uploadImage(t.file, s.style .. " " .. names[i], creator, deps.cache)
		if not id then
			return fail(err or ("Couldn't upload " .. t.file.Name))
		end
		if note then
			table.insert(notes, note)
		end
		table.insert(entries, { name = names[i], texture = id })
	end
	if #entries == 0 then
		if meshPart.TextureID == "" then
			return fail("Pick at least one texture (step 2).")
		end
		table.insert(entries, { name = "Original", texture = meshPart.TextureID })
	end

	progress(0.55, "Building the hair and fitting it to the head…")
	-- Colors from an earlier run that aren't in this one (and aren't uploaded) are removed.
	local keep = {}
	for _, e in entries do
		table.insert(keep, { name = e.name })
	end
	for _, wrapper in Recolor.stale(s.style, keep) do
		if Store.getMeta(wrapper, "Uploaded") ~= true then
			wrapper:Destroy()
		end
	end
	local plan = {
		styles = { { mesh = meshPart, style = s.style, colors = entries, base = nil, pendingMaps = {} } },
		unmatched = {},
		warnings = {},
	}
	local report = BulkImport.run(plan :: any, s, deps.limits, { tweakFor = deps.tweakFor })
	for _, w in report.warnings do
		table.insert(notes, w)
	end
	local fitInfo = report.autoFits[s.style]
	if fitInfo and fitInfo.learned then
		table.insert(notes, string.format("Fit starts from %d marketplace %s hairs you had measured.", fitInfo.learned, tostring(s.hairType)))
	end
	if fitInfo and fitInfo.resized then
		table.insert(notes, "The hair's size changed during the fit - tell Claude, it shouldn't.")
	end
	if fitInfo and fitInfo.inside == false then
		table.insert(notes, "The hair is bigger than Roblox's bounds for this type. It was NOT resized: tweak it (or Fit inside bounds) yourself.")
	end

	-- Clean every not-yet-uploaded color against Roblox's upload schema before checking.
	for _, e in EasyMode.items(s.style) do
		if Store.getMeta(e.wrapper, "Uploaded") ~= true then
			if s.hairType then
				Store.setMeta(e.wrapper, "HairType", s.hairType) -- its thumbnail framing (studioctl thumb --reset)
			end
			local h = Util.findHandle(e.accessory)
			if h then
				AccessoryBuilder.resetPhysics(h)
			end
			local note = SchemaClean.summary(e.accessory.Name, SchemaClean.clean(e.accessory, s.attachment))
			if note then
				table.insert(notes, note)
			end
		end
	end

	progress(0.8, "Checking everything…")
	local results = EasyMode.check(s, deps.limits)
	progress(1, "Done")
	return { ok = true, error = nil, notes = notes, results = results, autoFit = report.autoFits[s.style] }
end

-- Fixes --------------------------------------------------------------------------------------

-- Make the item match Roblox's approved upload schema exactly (Core/Schema): renames what
-- can be renamed, removes scripts, extra parts and anything else Studio's upload check rejects.
local function clean(acc: Accessory, attachment: string): number
	local r = SchemaClean.clean(acc, attachment)
	return #r.removed + #r.renamed
end

-- Apply one fix to the item (and the master where the fix is about placement).
function EasyMode.fix(item: ItemResult, fixId: string, s, limits)
	local acc = item.accessory
	local handle = Util.findHandle(acc)
	local fs = fitSettings(s)
	if fixId == "fit" then
		local master = Store.getMaster(s.style)
		if master then
			Fitter.fitInside(master, fs)
		end
		Fitter.fitInside(acc, fs)
	elseif fixId == "clean" then
		clean(acc, s.attachment)
	elseif fixId == "props" and handle then
		AccessoryBuilder.prepareHandle(handle)
	elseif fixId == "texts" then
		Recolor.applyTexts(s, limits)
	elseif fixId == "thumbnail" then
		Thumbnail.apply(acc, s.attachment, HairTypes.camera(s.hairType, s.thumbnail))
	elseif fixId == "attach" and handle then
		AccessoryBuilder.ensureAttachment(handle, s.attachment)
		AccessoryBuilder.setAccessoryType(acc, s.typeKey)
		AccessoryBuilder.setScaleType(handle, s.bodyScale)
	end
	Inspector.clearCache()
	item.problems = EasyMode.validateItem(acc, item.wrapper, s, limits)
end

function EasyMode.fixAll(item: ItemResult, s, limits): number
	local fixes = Plain.fixes(item.problems)
	for _, f in fixes do
		EasyMode.fix(item, f, s, limits)
	end
	return #fixes
end

-- Tweak: same move on the master and every not-yet-uploaded color, so they stay identical.
function EasyMode.tweak(s, op: "move" | "scale" | "rotate", value: any): number
	local targets = {}
	local master = Store.getMaster(s.style)
	if master then
		table.insert(targets, master)
	end
	for _, e in EasyMode.items(s.style) do
		if Store.getMeta(e.wrapper, "Uploaded") ~= true then
			table.insert(targets, e.accessory)
		end
	end
	for _, acc in targets do
		if op == "move" then
			Fitter.nudge(acc, s.attachment, value)
		elseif op == "rotate" then
			Fitter.rotate(acc, s.attachment, value)
		else
			Fitter.scale(acc, value)
		end
	end
	return #targets
end

return EasyMode
