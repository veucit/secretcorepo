--[[
	MarketClient: OPTIONAL public market data, only when you turn the toggle on and click Fetch.

	Privacy: a single anonymous HTTPS GET to the URL below. No query string, no headers, no body -
	nothing about you, your group or your items is sent. (Like any web request, the server sees
	your IP address.) The response is parsed for numbers only (Core/Market).

	This is a third-party, unofficial source (not Roblox). Its response format could not be
	verified when this was written; if it changes, the panel just says "unavailable".
	Studio asks you to allow the domain the first time.
]]

local HttpService = game:GetService("HttpService")

local Core = script.Parent.Parent.Core
local Market = require(Core.Market)

local MarketClient = {}

MarketClient.URL = "https://ipguard.tech/api/public/trends/market"
MarketClient.CACHE_SECONDS = 600

local cache: { at: number, body: any }? = nil

function MarketClient.fetch(typeKey: string, enabled: boolean): (Market.Stats?, string?)
	if not enabled then
		return nil, "Market data is off (toggle it on to fetch)."
	end
	if not cache or os.clock() - cache.at > MarketClient.CACHE_SECONDS then
		local ok, response = pcall(function()
			return HttpService:RequestAsync({ Url = MarketClient.URL, Method = "GET" })
		end)
		if not ok then
			local msg = tostring(response)
			if string.find(msg, "not enabled", 1, true) or string.find(msg, "denied", 1, true) or string.find(msg, "permission", 1, true) then
				return nil, "Studio blocked the request - allow this plugin's HTTP access to ipguard.tech when prompted (or in Plugin Management)."
			end
			return nil, "Market data unavailable (" .. msg .. ")"
		end
		if not response.Success then
			return nil, "Market data unavailable (HTTP " .. tostring(response.StatusCode) .. ")"
		end
		local okJson, decoded = pcall(function()
			return HttpService:JSONDecode(response.Body)
		end)
		if not okJson then
			return nil, "Market data unavailable (response wasn't JSON)"
		end
		cache = { at = os.clock(), body = decoded }
	end
	return Market.parse((cache :: any).body, typeKey)
end

function MarketClient.clearCache()
	cache = nil
end

return MarketClient
