--!strict
--[[
	Constants: limits, accessory types and bounds.

	Pure data. No Roblox APIs, so it loads in Studio and in the Lune test runner.

	SOURCES (Roblox Creator Docs, mirrored at github.com/Roblox/creator-docs, read Dec 2026):
	  avatar/rigid-accessories/specifications.md
	    - "Rigid accessories can't exceed 4k triangles."
	    - "Rigid accessory textures for Marketplace assets cannot exceed 2048x2048 resolution."
	    - Bounding boxes per accessory type and body scale (tables below), in studs,
	      "centered on attachment point" unless noted, measured in attachment orientation.
	    - Material Plastic, Transparency 0, VertexColor 1,1,1.
	    - "Your Accessory object does not contain extraneous objects, like Script or additional Part objects."
	    - Attachment names per accessory type (AttachmentNames below).

	NOT VERIFIED (check in Studio / Creator Hub; all are editable in the plugin's settings):
	  - MaxNameLength 50 / MaxDescriptionLength 1000: the docs read did not state these.
	  - Slender Hair depth: docs say "1.892 front, 1.189 behind" but total 2.08, which only adds up as
	    0.892 front. We use 0.892.
	  - Waist bounds are listed once in the docs; we apply them to all three waist attachments.
	  - Exact box placement used by Roblox's validator for non-"*" rows (we assume centered on the attachment).
]]

local Constants = {}

Constants.PLUGIN_NAME = "Secret Co UGC Setup"
Constants.VERSION = "1.0.0"
Constants.SETTINGS_KEY = "SecretCoUGCSetup_v1"

-- Roblox "front" is -Z (a part's LookVector). Boxes are expressed in the attachment's local space.
export type Vec3 = { x: number, y: number, z: number }
export type Box = { min: Vec3, max: Vec3 }

Constants.Limits = {
	MaxTriangles = 4000,
	MaxTextureSize = 2048,
	MaxNameLength = 50, -- unverified, see header
	MaxDescriptionLength = 1000, -- unverified, see header
	DefaultPrice = 65, -- your default; Roblox enforces a dynamic price floor per asset type
	UploadFeeRobux = 80, -- per publish-to-marketplace.md (500 for emissive-mask items)
}

Constants.BodyScales = { "Classic", "ProportionsNormal", "ProportionsSlender" }
Constants.BodyScaleLabels = {
	Classic = "Classic",
	ProportionsNormal = "Normal (Rthro)",
	ProportionsSlender = "Slender (Rthro Narrow)",
}

export type AccessoryTypeInfo = {
	key: string,
	label: string,
	accessoryType: string, -- Enum.AccessoryType item name
	attachments: { string },
}

Constants.AccessoryTypes = {
	{ key = "Hair", label = "Hair", accessoryType = "Hair", attachments = { "HairAttachment" } },
	{ key = "Hat", label = "Hat", accessoryType = "Hat", attachments = { "HatAttachment" } },
	{
		key = "Face",
		label = "Face",
		accessoryType = "Face",
		attachments = { "FaceFrontAttachment", "FaceCenterAttachment" },
	},
	{ key = "Neck", label = "Neck", accessoryType = "Neck", attachments = { "NeckAttachment" } },
	{
		key = "Shoulder",
		label = "Shoulder",
		accessoryType = "Shoulder",
		attachments = {
			"NeckAttachment",
			"LeftCollarAttachment",
			"RightCollarAttachment",
			"LeftShoulderAttachment",
			"RightShoulderAttachment",
		},
	},
	{ key = "Front", label = "Front", accessoryType = "Front", attachments = { "BodyFrontAttachment" } },
	{ key = "Back", label = "Back", accessoryType = "Back", attachments = { "BodyBackAttachment" } },
	{
		key = "Waist",
		label = "Waist",
		accessoryType = "Waist",
		attachments = { "WaistCenterAttachment", "WaistFrontAttachment", "WaistBackAttachment" },
	},
} :: { AccessoryTypeInfo }

function Constants.getAccessoryType(key: string): AccessoryTypeInfo?
	for _, info in Constants.AccessoryTypes do
		if info.key == key then
			return info
		end
	end
	return nil
end

-- Every attachment name that is valid on some rigid accessory.
Constants.ValidAttachmentNames = {} :: { [string]: boolean }
for _, info in Constants.AccessoryTypes do
	for _, name in info.attachments do
		Constants.ValidAttachmentNames[name] = true
	end
end

--[[
	Box builder. width/height/depth in studs. Optional extents override centering:
	  up/down   (Y)  - studs above / below the attachment
	  front/back (Z) - studs in front (-Z) / behind (+Z)
]]
local function box(w: number, h: number, d: number, ext: { up: number?, down: number?, front: number?, back: number? }?): Box
	local e = ext or {}
	local up = e.up or h / 2
	local down = e.down or h / 2
	local front = e.front or d / 2
	local back = e.back or d / 2
	return {
		min = { x = -w / 2, y = -down, z = -front },
		max = { x = w / 2, y = up, z = back },
	}
end
Constants._box = box

-- Bounds[bodyScale][typeKey][attachmentName] = Box
local B = {}

B.Classic = {
	Hat = { HatAttachment = box(3, 4, 3) },
	Hair = { HairAttachment = box(3, 5, 3.5, { up = 2, down = 3, front = 1.5, back = 2 }) },
	Face = { FaceFrontAttachment = box(3, 2, 2), FaceCenterAttachment = box(3, 2, 2) },
	Neck = { NeckAttachment = box(3, 3, 2) },
	Shoulder = {
		NeckAttachment = box(7, 3, 3),
		LeftCollarAttachment = box(3, 3, 3),
		RightCollarAttachment = box(3, 3, 3),
		LeftShoulderAttachment = box(3, 3, 3),
		RightShoulderAttachment = box(3, 3, 3),
	},
	Front = { BodyFrontAttachment = box(3, 3, 3) },
	Back = { BodyBackAttachment = box(10, 7, 4.5, { front = 1.5, back = 3 }) },
	Waist = {
		WaistCenterAttachment = box(4, 3.5, 7, { up = 1.5, down = 2 }),
		WaistFrontAttachment = box(4, 3.5, 7, { up = 1.5, down = 2 }),
		WaistBackAttachment = box(4, 3.5, 7, { up = 1.5, down = 2 }),
	},
}

B.ProportionsNormal = {
	Hat = { HatAttachment = box(1.87, 2.5, 1.87) },
	Hair = { HairAttachment = box(1.87, 3.12, 2.18, { up = 1.25, down = 1.875, front = 0.9375, back = 1.25 }) },
	Face = { FaceFrontAttachment = box(1.87, 1.25, 1.25), FaceCenterAttachment = box(1.87, 1.25, 1.25) },
	Neck = { NeckAttachment = box(2.95, 3.68, 2.16) },
	Shoulder = {
		NeckAttachment = box(6.90, 3.68, 3.24),
		LeftCollarAttachment = box(2.95, 3.68, 3.24),
		RightCollarAttachment = box(2.95, 3.68, 3.24),
		LeftShoulderAttachment = box(2.67, 4.40, 3.09),
		RightShoulderAttachment = box(2.67, 4.40, 3.09),
	},
	Front = { BodyFrontAttachment = box(2.95, 3.68, 3.24) },
	Back = { BodyBackAttachment = box(9.86, 8.59, 4.87, { front = 1.623, back = 3.246 }) },
	Waist = {
		WaistCenterAttachment = box(3.94, 4.29, 7.57, { up = 1.842, down = 2.457 }),
		WaistFrontAttachment = box(3.94, 4.29, 7.57, { up = 1.842, down = 2.457 }),
		WaistBackAttachment = box(3.94, 4.29, 7.57, { up = 1.842, down = 2.457 }),
	},
}

B.ProportionsSlender = {
	Hat = { HatAttachment = box(1.78, 2.5, 1.78) },
	-- docs: "1.892 front" - inconsistent with the 2.08 total; 0.892 used (see header)
	Hair = { HairAttachment = box(1.78, 3.12, 2.08, { up = 1.25, down = 1.875, front = 0.892, back = 1.189 }) },
	Face = { FaceFrontAttachment = box(1.78, 1.25, 1.18), FaceCenterAttachment = box(1.78, 1.25, 1.18) },
	Neck = { NeckAttachment = box(2.59, 3.39, 1.92) },
	Shoulder = {
		NeckAttachment = box(6.05, 3.39, 2.88),
		LeftCollarAttachment = box(2.59, 3.39, 2.88),
		RightCollarAttachment = box(2.59, 3.39, 2.88),
		LeftShoulderAttachment = box(2.37, 3.96, 2.75),
		RightShoulderAttachment = box(2.37, 3.96, 2.75),
	},
	Front = { BodyFrontAttachment = box(2.59, 3.39, 2.88) },
	Back = { BodyBackAttachment = box(8.64, 7.91, 4.32, { front = 1.443, back = 2.886 }) },
	Waist = {
		WaistCenterAttachment = box(3.76, 3.29, 6.73, { up = 1.414, down = 1.885 }),
		WaistFrontAttachment = box(3.76, 3.29, 6.73, { up = 1.414, down = 1.885 }),
		WaistBackAttachment = box(3.76, 3.29, 6.73, { up = 1.414, down = 1.885 }),
	},
}

Constants.Bounds = B

function Constants.getBounds(bodyScale: string, typeKey: string, attachmentName: string): Box?
	local scale = B[bodyScale]
	if not scale then
		return nil
	end
	local byType = scale[typeKey]
	if not byType then
		return nil
	end
	return byType[attachmentName]
end

-- Instances allowed inside an uploadable rigid accessory. Anything else is reported.
Constants.AllowedDescendantClasses = {
	Attachment = true,
	SpecialMesh = true,
	SurfaceAppearance = true,
	StringValue = true, -- AvatarPartScaleType
	Vector3Value = true, -- OriginalSize (written by some Roblox tools)
	Configuration = true, -- ThumbnailConfiguration
	ObjectValue = true, -- ThumbnailConfiguration children
	CFrameValue = true, -- ThumbnailConfiguration children
	NumberValue = true,
	Camera = true, -- legacy ThumbnailCamera
}

Constants.ScriptClasses = { Script = true, LocalScript = true, ModuleScript = true }

-- Studio staging layout
Constants.ROOT_FOLDER = "SecretCo UGC"
Constants.PREVIEW_MODEL = "SecretCo UGC Preview"
Constants.MASTER_FOLDER = "_Master"
Constants.META_PREFIX = "SCU_" -- attributes live on wrapper Folders, never on the Accessory

return Constants
