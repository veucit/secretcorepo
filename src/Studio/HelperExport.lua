--[[
	HelperExport: the upload list for the Windows helper (helper/README.md), as JSON text the
	user copies. Built locally with HttpService:JSONEncode - nothing is sent anywhere.
	Lists every prepared item that isn't marked uploaded, in queue order.
]]

local HttpService = game:GetService("HttpService")

local Root = script.Parent.Parent
local HelperQueue = require(Root.Core.HelperQueue)
local Store = require(script.Parent.Store)

local HelperExport = {}

function HelperExport.items(settings)
	local out = {}
	for _, e in Store.listItems() do
		if e.accessory and Store.getMeta(e.wrapper, "Uploaded") ~= true then
			local desc = Store.getMeta(e.wrapper, "Description")
			table.insert(out, {
				title = e.accessory.Name,
				description = if type(desc) == "string" then desc else "",
				typeKey = settings.typeKey,
				price = Store.getMeta(e.wrapper, "Price") or settings.price,
				style = e.style,
				color = e.color,
			})
		end
	end
	return out
end

function HelperExport.json(settings): (string, number)
	local items = HelperExport.items(settings)
	local q = HelperQueue.build(items, settings.uploadGroupName, settings.uploadGroupId)
	return HttpService:JSONEncode(q), #items
end

return HelperExport
