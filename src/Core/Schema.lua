--!strict
--[[
	Schema: the exact instance tree Roblox accepts for a rigid accessory, and the same matching
	Studio's upload check uses ("The following instances are not part of the approved schema and
	should be removed: ..."). Pure (works on plain trees), so it's unit tested.

	Ported from Roblox's UGCValidation (createMeshPartAccessorySchema / createAccessorySchema /
	validateWithSchema / validateInstanceTree):

	  Accessory
	    ThumbnailConfiguration  Configuration (optional)
	      ThumbnailCameraTarget ObjectValue
	      ThumbnailCameraValue  CFrameValue
	    Handle  MeshPart                         | Handle  Part (legacy)
	      <AttachmentName>   Attachment          |   <AttachmentName>   Attachment
	      SurfaceAppearance  SurfaceAppearance?  |   (any name)         SpecialMesh
	      AvatarPartScaleType StringValue?       |   AvatarPartScaleType StringValue?
	      TouchInterest      TouchTransmitter?   |   (any name)         TouchTransmitter?

	Which one applies: MeshPart schema when the Accessory has a MeshPart child, else legacy.
	Nothing else is allowed anywhere - not even an extra Attachment, a SpecialMesh under a
	MeshPart, OriginalSize, or a SurfaceAppearance with another name.
]]

export type Node = { ClassName: string, Name: string, Children: { Node } }
export type SchemaNode = { ClassName: string, Name: string?, _optional: boolean?, _children: { SchemaNode }? }
export type Report = {
	ok: boolean,
	extra: { string }, -- paths (Accessory.Handle.x) of instances Roblox will reject
	extraNodes: { Node },
	missing: { string }, -- plain descriptions of required things that are missing
	banned: { string },
}

local Schema = {}

Schema.BANNED_CLASS_NAMES = {
	Script = true,
	LocalScript = true,
	ModuleScript = true,
	ParticleEmitter = true,
	Fire = true,
	Smoke = true,
	Sparkles = true,
}

local banned = {}
for _, n in
	{
		"Torso",
		"Left Leg",
		"Right Leg",
		"Left Arm",
		"Right Arm",
		"Head",
		"UpperTorso",
		"LowerTorso",
		"LeftUpperLeg",
		"LeftLowerLeg",
		"LeftFoot",
		"RightUpperLeg",
		"RightLowerLeg",
		"RightFoot",
		"LeftUpperArm",
		"LeftLowerArm",
		"LeftHand",
		"RightUpperArm",
		"RightLowerArm",
		"RightHand",
		"HumanoidRootPart",
		"Humanoid",
		"Body Colors",
		"Shirt Graphic",
		"Shirt",
		"Pants",
		"Health",
		"Animate",
	}
do
	banned[n] = true
end
Schema.BANNED_NAMES = banned

local THUMBNAIL: SchemaNode = {
	Name = "ThumbnailConfiguration",
	ClassName = "Configuration",
	_optional = true,
	_children = {
		{ Name = "ThumbnailCameraTarget", ClassName = "ObjectValue" },
		{ Name = "ThumbnailCameraValue", ClassName = "CFrameValue" },
	},
}

function Schema.forAccessory(handleClass: string, attachmentName: string): SchemaNode
	local handleChildren: { SchemaNode }
	if handleClass == "MeshPart" then
		handleChildren = {
			{ Name = attachmentName, ClassName = "Attachment" },
			{ Name = "SurfaceAppearance", ClassName = "SurfaceAppearance", _optional = true },
			{ Name = "AvatarPartScaleType", ClassName = "StringValue", _optional = true },
			{ Name = "TouchInterest", ClassName = "TouchTransmitter", _optional = true },
		}
	else
		handleChildren = {
			{ Name = attachmentName, ClassName = "Attachment" },
			{ ClassName = "SpecialMesh" },
			{ Name = "AvatarPartScaleType", ClassName = "StringValue", _optional = true },
			{ ClassName = "TouchTransmitter", _optional = true },
		}
	end
	return {
		ClassName = "Accessory",
		_children = {
			THUMBNAIL,
			{ Name = "Handle", ClassName = if handleClass == "MeshPart" then "MeshPart" else "Part", _children = handleChildren },
		},
	}
end

-- Pick the schema the way Studio does.
function Schema.forTree(root: Node, attachmentName: string): SchemaNode
	for _, c in root.Children do
		if c.ClassName == "MeshPart" then
			return Schema.forAccessory("MeshPart", attachmentName)
		end
	end
	return Schema.forAccessory("Part", attachmentName)
end

local function matches(s: SchemaNode, n: Node): boolean
	return n.ClassName == s.ClassName and (s.Name == nil or s.Name == n.Name)
end

-- Same greedy matching as Roblox's validateWithSchemaHelper, but it keeps going after a
-- failure so it can list everything at once.
local function walk(s: SchemaNode, n: Node, path: string, authorized: { [Node]: boolean }, missing: { string }): boolean
	if not matches(s, n) then
		return false
	end
	authorized[n] = true
	for _, cs in s._children or {} do
		local found = false
		for _, child in n.Children do
			if not authorized[child] and matches(cs, child) then
				found = walk(cs, child, path .. "." .. child.Name, authorized, missing) or found
				if found then
					break
				end
			end
		end
		if not found and not cs._optional then
			table.insert(missing, `{path}: needs a {cs.ClassName}` .. (if cs.Name then ` called "{cs.Name}"` else ""))
		end
	end
	return true
end

function Schema.check(root: Node, attachmentName: string): Report
	local schema = Schema.forTree(root, attachmentName)
	local authorized: { [Node]: boolean } = {}
	local missing: { string } = {}
	if not walk(schema, root, root.Name, authorized, missing) then
		table.insert(missing, `The top must be an Accessory (it's a {root.ClassName}).`)
	end
	local extra, extraNodes, bannedOut = {}, {}, {}
	local function visit(n: Node, path: string, parentAuthorized: boolean)
		if Schema.BANNED_CLASS_NAMES[n.ClassName] then
			table.insert(bannedOut, `{path} is a {n.ClassName}`)
		end
		if Schema.BANNED_NAMES[n.Name] then
			table.insert(bannedOut, `{path} has a name Roblox doesn't allow`)
		end
		local isOk = authorized[n] == true
		-- Only report the top of each rejected branch (removing it removes its children).
		if not isOk and parentAuthorized then
			table.insert(extra, path)
			table.insert(extraNodes, n)
		end
		for _, c in n.Children do
			visit(c, path .. "." .. c.Name, isOk)
		end
	end
	for _, c in root.Children do
		visit(c, root.Name .. "." .. c.Name, authorized[root] == true)
	end
	return {
		ok = #extra == 0 and #missing == 0 and #bannedOut == 0,
		extra = extra,
		extraNodes = extraNodes,
		missing = missing,
		banned = bannedOut,
	}
end

--[[
	What the cleanup should do with a rejected node, given the handle class:
	  "rename:<name>"  fixable by renaming (a lone SurfaceAppearance with another name, the
	                   only Attachment when the right-named one is missing)
	  "remove"         anything else
]]
function Schema.fixFor(n: Node, parent: Node?, handleClass: string, attachmentName: string?): string
	if n.ClassName == "Attachment" and attachmentName and parent and parent.Name == "Handle" then
		local others = 0
		for _, sib in parent.Children do
			if sib.ClassName == "Attachment" and sib ~= n then
				others += 1
			end
		end
		if others == 0 then
			return "rename:" .. attachmentName
		end
		return "remove"
	end
	if
		n.ClassName == "SurfaceAppearance"
		and handleClass == "MeshPart"
		and parent
		and parent.Name == "Handle"
	then
		for _, sib in parent.Children do
			if sib ~= n and sib.Name == "SurfaceAppearance" and sib.ClassName == "SurfaceAppearance" then
				return "remove"
			end
		end
		return "rename:SurfaceAppearance"
	end
	if n.ClassName == "TouchTransmitter" and handleClass == "MeshPart" and parent and parent.Name == "Handle" then
		return "rename:TouchInterest"
	end
	return "remove"
end

return Schema
