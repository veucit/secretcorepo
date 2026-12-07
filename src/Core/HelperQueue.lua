--!strict
--[[
	HelperQueue: the list the Windows upload helper reads (helper/README.md). Pure.

	Format (JSON):
	  {
	    "format": "secretco-upload-queue", "version": 1,
	    "group": { "name": "Secret Co", "id": 14116203 },
	    "items": [ { "title": ..., "description": ..., "category": "Hair",
	                 "creator": "Secret Co", "groupId": 14116203,
	                 "price": 65, "style": ..., "color": ... } ]
	  }
	"price" is for Noah's reference only: the helper never types a price or puts items on sale.
]]

local HelperQueue = {}

HelperQueue.FORMAT = "secretco-upload-queue"
HelperQueue.VERSION = 1

-- Category label in Studio's avatar item type list, per accessory type key.
HelperQueue.CATEGORY = {
	Hair = "Hair",
	Hat = "Hat",
	Face = "Face",
	Neck = "Neck",
	Shoulder = "Shoulder",
	Front = "Front",
	Back = "Back",
	Waist = "Waist",
}

export type Item = {
	title: string,
	description: string,
	typeKey: string,
	price: number?,
	style: string?,
	color: string?,
}

function HelperQueue.build(items: { Item }, groupName: string, groupId: number): { [string]: any }
	local out = {}
	for _, it in items do
		table.insert(out, {
			title = it.title,
			description = it.description,
			category = HelperQueue.CATEGORY[it.typeKey] or it.typeKey,
			creator = groupName,
			groupId = groupId,
			price = it.price,
			style = it.style or "",
			color = it.color or "",
		})
	end
	return {
		format = HelperQueue.FORMAT,
		version = HelperQueue.VERSION,
		group = { name = groupName, id = groupId },
		items = out,
	}
end

return HelperQueue
