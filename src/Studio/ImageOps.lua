--[[
	ImageOps: EditableImage plumbing.

	Roblox APIs (all wrapped in pcall; failures return nil + a readable error):
	  AssetService:CreateEditableImageAsync(Content)   read an existing Image asset
	  EditableImage:ReadPixelsBuffer / WritePixelsBuffer (RGBA8 buffers)
	  AssetService:CreateEditableImage({ Size = ... }) blank image
	  ImageLabel.ImageContent = Content.fromObject(img) on-screen preview
	  AssetService:CreateAssetAsync(img, Enum.AssetType.Image, params)  upload (plugins / command
	    bar only; Studio may show a confirmation prompt)

	UNCERTAIN (check in Studio):
	  - EditableImage size limit (1024x1024 at the time of writing). Larger textures fail to load
	    and you get an error telling you to use a 1024 base.
	  - Reading an image needs permission to use it (yours or your group's).
	  - Experience setting "Allow Mesh / Image APIs" may need to be on.
]]

local AssetService = game:GetService("AssetService")

local ImageOps = {}

export type Pixels = { buffer: buffer, w: number, h: number }

local function content(id: string): any
	return (Content :: any).fromUri(id)
end

function ImageOps.read(id: string): (Pixels?, string?)
	local ok, result = pcall(function()
		local img = (AssetService :: any):CreateEditableImageAsync(content(id))
		local size = img.Size
		local buf = img:ReadPixelsBuffer(Vector2.zero, size)
		img:Destroy()
		return { buffer = buf, w = size.X, h = size.Y }
	end)
	if ok then
		return result, nil
	end
	return nil,
		"Couldn't read image " .. id .. " (" .. tostring(result) .. "). Check it's an Image ID you own, under the EditableImage size limit, and that Game Settings > Security allows Mesh/Image APIs."
end

function ImageOps.toEditable(px: Pixels): (any?, string?)
	local ok, result = pcall(function()
		local img = (AssetService :: any):CreateEditableImage({ Size = Vector2.new(px.w, px.h) })
		img:WritePixelsBuffer(Vector2.zero, Vector2.new(px.w, px.h), px.buffer)
		return img
	end)
	if ok then
		return result, nil
	end
	return nil, "Couldn't create an EditableImage: " .. tostring(result)
end

-- Show pixels in an ImageLabel. Returns the EditableImage (destroy it when done).
function ImageOps.show(label: ImageLabel, px: Pixels): any?
	local img = ImageOps.toEditable(px)
	if not img then
		return nil
	end
	local ok = pcall(function()
		(label :: any).ImageContent = (Content :: any).fromObject(img)
	end)
	if not ok then
		pcall(function()
			img.Parent = label -- older API: parent the EditableImage to the label
		end)
	end
	return img
end

export type Creator = { creatorType: string, groupId: number }

--[[
	Upload pixels as a new Image asset. Returns "rbxassetid://<id>" or nil + error.
	Only called when you click "Create & upload". Owner = you or your group.
]]
function ImageOps.upload(px: Pixels, name: string, description: string, creator: Creator): (string?, string?)
	local img, err = ImageOps.toEditable(px)
	if not img then
		return nil, err
	end
	local ok, result, assetId = pcall(function()
		local params: { [string]: any } = { Name = name, Description = description }
		if creator.creatorType == "Group" and creator.groupId > 0 then
			params.CreatorId = creator.groupId
			params.CreatorType = Enum.AssetCreatorType.Group
		else
			local StudioService = game:GetService("StudioService")
			params.CreatorId = (StudioService :: any):GetUserId()
			params.CreatorType = Enum.AssetCreatorType.User
		end
		return (AssetService :: any):CreateAssetAsync(img, Enum.AssetType.Image, params)
	end)
	img:Destroy()
	if not ok then
		return nil, "Upload failed: " .. tostring(result)
	end
	if result ~= Enum.CreateAssetResult.Success or not assetId then
		return nil, "Upload not completed: " .. tostring(result)
	end
	return "rbxassetid://" .. tostring(assetId), nil
end

return ImageOps
