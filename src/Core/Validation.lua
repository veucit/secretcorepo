--!strict
--[[
	Validation: pre-upload rules. Pure.

	The Studio layer (Studio/Inspector.lua) turns an Accessory into a plain `Facts` table;
	`Validation.run(facts, limits)` turns facts into a pass/warn/fail list.

	"warn" means "could not verify here, or probably fine but check" - it does not block Ready.
	"fail" blocks Ready.

	These are pre-checks only. Roblox's own validation (in the Save to Roblox dialog when you pick
	the asset type) is the authority.
]]

local function import(name: string): any
	if script then
		return require((script :: any).Parent[name])
	end
	return (require :: any)("./" .. name)
end

local Bounds = import("Bounds")
local Template = import("Template")
local Constants = import("Constants")

local Validation = {}

type Vec3 = { x: number, y: number, z: number }
type Box = { min: Vec3, max: Vec3 }

export type Status = "pass" | "warn" | "fail"
export type Result = { id: string, label: string, status: Status, detail: string }
export type Texture = { label: string, id: string, width: number?, height: number? }
export type Facts = {
	rootClass: string,
	name: string,
	description: string?,
	handleCount: number,
	handleClass: string?,
	meshSources: number,
	extraParts: { string },
	scripts: { string },
	disallowed: { string },
	schemaMissing: { string }?, -- from Roblox's upload schema (Studio only)
	attachments: { string },
	typeKey: string,
	expectedAttachment: string,
	accessoryType: string?,
	bodyScale: string?,
	itemBox: Box?,
	boundsBox: Box?,
	triangles: number?,
	textures: { Texture },
	material: string?,
	transparency: number?,
	anchored: boolean?,
	massless: boolean?,
	vertexColor: Vec3?,
	hasSurfaceAppearance: boolean,
	hasThumbnail: boolean,
}

local function result(out: { Result }, id: string, label: string, status: Status, detail: string)
	table.insert(out, { id = id, label = label, status = status, detail = detail })
end

local function list(items: { string }, max: number?): string
	local m = max or 4
	if #items <= m then
		return table.concat(items, ", ")
	end
	local head = table.move(items, 1, m, 1, {})
	return table.concat(head, ", ") .. string.format(" (+%d more)", #items - m)
end

function Validation.run(f: Facts, limits: { [string]: number }?): { Result }
	local L = limits or Constants.Limits
	local out: { Result } = {}

	-- Structure
	if f.rootClass == "Accessory" then
		result(out, "root", "Is an Accessory", "pass", "Accessory")
	else
		result(out, "root", "Is an Accessory", "fail", "Root is a " .. f.rootClass .. "; Marketplace needs an Accessory")
	end

	if f.handleCount == 1 then
		result(out, "handle", "Single Handle", "pass", (f.handleClass or "?") .. " named Handle")
	elseif f.handleCount == 0 then
		result(out, "handle", "Single Handle", "fail", "No part named Handle")
	else
		result(out, "handle", "Single Handle", "fail", f.handleCount .. " parts named Handle")
	end

	if f.meshSources == 1 then
		result(out, "mesh", "Single mesh", "pass", "One mesh")
	elseif f.meshSources == 0 then
		result(out, "mesh", "Single mesh", "fail", "Handle has no mesh (MeshId empty / no SpecialMesh)")
	else
		result(out, "mesh", "Single mesh", "fail", f.meshSources .. " meshes; rigid accessories must be a single mesh")
	end

	-- Attachment
	local valid: { string } = {}
	local hasExpected = false
	for _, a in f.attachments do
		if Constants.ValidAttachmentNames[a] then
			table.insert(valid, a)
		end
		if a == f.expectedAttachment then
			hasExpected = true
		end
	end
	if hasExpected and #valid == 1 then
		result(out, "attachment", "Attachment", "pass", f.expectedAttachment)
	elseif hasExpected then
		result(out, "attachment", "Attachment", "warn", "Several accessory attachments: " .. list(valid) .. " - keep only one")
	elseif #valid > 0 then
		result(out, "attachment", "Attachment", "warn", `Has {list(valid)}, expected {f.expectedAttachment} for {f.typeKey}`)
	else
		result(out, "attachment", "Attachment", "fail", "No accessory attachment on the Handle (expected " .. f.expectedAttachment .. ")")
	end

	local typeInfo = Constants.getAccessoryType(f.typeKey)
	if typeInfo and f.accessoryType then
		if f.accessoryType == typeInfo.accessoryType then
			result(out, "accessoryType", "AccessoryType", "pass", f.accessoryType)
		else
			result(out, "accessoryType", "AccessoryType", "warn", `AccessoryType is {f.accessoryType}, expected {typeInfo.accessoryType}`)
		end
	end

	-- Bounds
	if f.itemBox and f.boundsBox then
		local itemBox = f.itemBox :: Box
		local boundsBox = f.boundsBox :: Box
		if Bounds.contains(boundsBox, itemBox, 1e-3) then
			result(out, "bounds", "Inside bounds", "pass", "Inside the " .. (f.bodyScale or "?") .. " " .. f.typeKey .. " box")
		else
			result(out, "bounds", "Inside bounds", "fail", "Sticks out " .. Bounds.describeOverflow(itemBox, boundsBox, 1e-3) .. " studs")
		end
	else
		result(out, "bounds", "Inside bounds", "warn", "Could not compute (no attachment or unknown type/scale)")
	end

	-- Triangles
	if f.triangles == nil then
		result(out, "triangles", "Triangles <= " .. L.MaxTriangles, "warn", "Could not read the mesh here; check in Roblox's validation")
	elseif (f.triangles :: number) <= L.MaxTriangles then
		result(out, "triangles", "Triangles <= " .. L.MaxTriangles, "pass", tostring(f.triangles))
	else
		result(out, "triangles", "Triangles <= " .. L.MaxTriangles, "fail", `{f.triangles} triangles (limit {L.MaxTriangles})`)
	end

	-- Textures
	local texLabel = "Texture <= " .. L.MaxTextureSize
	if #f.textures == 0 then
		result(out, "texture", texLabel, "warn", "No texture set")
	else
		local bad, unknown, okList = {}, {}, {}
		for _, t in f.textures do
			if t.width and t.height then
				if math.max(t.width :: number, t.height :: number) > L.MaxTextureSize then
					table.insert(bad, `{t.label} {t.width}x{t.height}`)
				else
					table.insert(okList, `{t.label} {t.width}x{t.height}`)
				end
			else
				table.insert(unknown, t.label)
			end
		end
		if #bad > 0 then
			result(out, "texture", texLabel, "fail", "Too large: " .. list(bad))
		elseif #unknown > 0 then
			result(out, "texture", texLabel, "warn", "Size unreadable for " .. list(unknown) .. "; check manually")
		else
			result(out, "texture", texLabel, "pass", list(okList))
		end
	end

	if f.hasSurfaceAppearance and f.handleClass ~= "MeshPart" then
		result(out, "pbr", "SurfaceAppearance on MeshPart", "fail", "SurfaceAppearance only works on a MeshPart Handle")
	end

	-- Extras
	if #f.scripts == 0 then
		result(out, "scripts", "No scripts", "pass", "None")
	else
		result(out, "scripts", "No scripts", "fail", list(f.scripts))
	end

	local extras = table.clone(f.extraParts)
	for _, d in f.disallowed do
		table.insert(extras, d)
	end
	if #extras == 0 then
		result(out, "extras", "No extra parts/objects", "pass", "None")
	else
		result(out, "extras", "No extra parts/objects", "fail", list(extras))
	end

	if f.schemaMissing then
		if #f.schemaMissing == 0 then
			result(out, "schema", "Matches Roblox's upload schema", "pass", "OK")
		else
			result(out, "schema", "Matches Roblox's upload schema", "fail", list(f.schemaMissing))
		end
	end

	-- Marketplace property requirements
	local propIssues = {}
	if f.material and f.material ~= "Plastic" then
		table.insert(propIssues, "Material " .. f.material .. " (needs Plastic)")
	end
	if f.transparency and f.transparency ~= 0 then
		table.insert(propIssues, "Transparency " .. f.transparency .. " (needs 0)")
	end
	if f.anchored then
		table.insert(propIssues, "Anchored is on (needs off)")
	end
	if f.massless then
		table.insert(propIssues, "Massless is on (needs off)")
	end
	local vc = f.vertexColor
	if vc and (math.abs(vc.x - 1) > 1e-4 or math.abs(vc.y - 1) > 1e-4 or math.abs(vc.z - 1) > 1e-4) then
		table.insert(propIssues, "VertexColor not 1,1,1")
	end
	if #propIssues == 0 then
		result(out, "props", "Plastic / opaque / not anchored or massless / VertexColor 1", "pass", "OK")
	else
		result(out, "props", "Plastic / opaque / not anchored or massless / VertexColor 1", "fail", table.concat(propIssues, "; "))
	end

	-- Name
	local name = f.name or ""
	local clean = Template.sanitizeName(name)
	if name == "" then
		result(out, "name", "Name", "fail", "Empty name")
	elseif #name > L.MaxNameLength then
		result(out, "name", "Name", "fail", `{#name} characters (limit {L.MaxNameLength})`)
	elseif clean ~= name then
		result(out, "name", "Name", "warn", "Has characters that may be rejected; suggested: " .. clean)
	else
		result(out, "name", "Name", "pass", `{#name}/{L.MaxNameLength} characters`)
	end

	if f.description ~= nil then
		local d = f.description :: string
		if #d > L.MaxDescriptionLength then
			result(out, "description", "Description", "fail", `{#d} characters (limit {L.MaxDescriptionLength})`)
		elseif d == "" then
			result(out, "description", "Description", "warn", "Empty - search relies on title + description")
		else
			result(out, "description", "Description", "pass", `{#d}/{L.MaxDescriptionLength} characters`)
		end
	end

	if f.bodyScale then
		result(out, "scaleType", "AvatarPartScaleType", "pass", f.bodyScale :: string)
	else
		result(out, "scaleType", "AvatarPartScaleType", "warn", "No AvatarPartScaleType value in Handle (Classic assumed)")
	end

	if f.hasThumbnail then
		result(out, "thumbnail", "Thumbnail camera", "pass", "ThumbnailConfiguration present")
	else
		result(out, "thumbnail", "Thumbnail camera", "warn", "No ThumbnailConfiguration - Roblox will use a default angle")
	end

	return out
end

-- "fail" if any fail, else "warn" if any warn, else "pass".
function Validation.summarize(results: { Result }): (Status, number, number)
	local fails, warns = 0, 0
	for _, r in results do
		if r.status == "fail" then
			fails += 1
		elseif r.status == "warn" then
			warns += 1
		end
	end
	local s: Status = if fails > 0 then "fail" elseif warns > 0 then "warn" else "pass"
	return s, fails, warns
end

function Validation.toText(itemName: string, results: { Result }): string
	local icon = { pass = "[PASS]", warn = "[WARN]", fail = "[FAIL]" }
	local lines = { itemName }
	for _, r in results do
		table.insert(lines, `  {icon[r.status]} {r.label}: {r.detail}`)
	end
	return table.concat(lines, "\n")
end

return Validation
