--[[
	SchemaClean: checks an Accessory against Roblox's approved schema (Core/Schema) and cleans
	it so Save to Roblox doesn't stop with "not part of the approved schema".

	Only ever used on the plugin's own staged accessories (copies); your imported mesh and
	textures are never touched. Callers wrap it in ChangeHistory recording, so it can be undone.
]]

local Core = script.Parent.Parent.Core
local Schema = require(Core.Schema)

local SchemaClean = {}

-- Plain tree for Core/Schema, plus node -> Instance map.
function SchemaClean.tree(root: Instance)
	local map = {}
	local parents = {}
	local function build(inst: Instance, parent)
		local node = { ClassName = inst.ClassName, Name = inst.Name, Children = {} }
		map[node] = inst
		parents[node] = parent
		for _, c in inst:GetChildren() do
			table.insert(node.Children, build(c, node))
		end
		return node
	end
	return build(root, nil), map, parents
end

function SchemaClean.report(acc: Instance, attachmentName: string): Schema.Report
	local root = SchemaClean.tree(acc)
	return Schema.check(root, attachmentName)
end

--[[
	Fix what can be fixed: rename a misnamed SurfaceAppearance / attachment, remove everything
	else Roblox rejects. Repeats until clean (a rename can make a sibling extra). Returns
	{ removed = {paths}, renamed = {"path -> name"}, remaining = Report }.
]]
function SchemaClean.clean(acc: Instance, attachmentName: string)
	local removed, renamed, kept = {}, {}, {}
	for _ = 1, 4 do
		local root, map, parents = SchemaClean.tree(acc)
		local rep = Schema.check(root, attachmentName)
		if #rep.extraNodes == 0 then
			break
		end
		local handleClass = "Part"
		for _, c in root.Children do
			if c.ClassName == "MeshPart" then
				handleClass = "MeshPart"
			end
		end
		for i, node in rep.extraNodes do
			local inst = map[node]
			if not inst or not inst.Parent then
				continue
			end
			local fix = Schema.fixFor(node, parents[node], handleClass, attachmentName)
			local newName = string.match(fix, "^rename:(.+)$")
			local parent = inst.Parent
			if
				not newName
				and inst:IsA("Attachment")
				and parent
				and parent ~= acc
				and parent:FindFirstChild(attachmentName) == nil
			then
				newName = attachmentName -- the handle needs its attachment: fix the name instead of removing it
			end
			if newName and inst.Name ~= newName then
				table.insert(renamed, rep.extra[i] .. " -> " .. newName)
				inst.Name = newName
			elseif (parent == acc and inst:IsA("BasePart")) or string.lower(inst.Name) == "handle" then
				-- never delete the item's own part (wrong class or name): leave it for a person to fix
				if not table.find(kept, rep.extra[i]) then
					table.insert(kept, rep.extra[i])
				end
			else
				table.insert(removed, rep.extra[i])
				inst:Destroy()
			end
		end
	end
	return { removed = removed, renamed = renamed, kept = kept, remaining = SchemaClean.report(acc, attachmentName) }
end

-- One line for the status bar / notes.
function SchemaClean.summary(name: string, result): string?
	local n = #result.removed + #result.renamed
	if n == 0 then
		return nil
	end
	local parts = {}
	if #result.removed > 0 then
		table.insert(parts, "removed " .. table.concat(result.removed, ", "))
	end
	if #result.renamed > 0 then
		table.insert(parts, "renamed " .. table.concat(result.renamed, ", "))
	end
	return `{name}: cleaned for Roblox's upload check ({table.concat(parts, "; ")}).`
end

return SchemaClean
