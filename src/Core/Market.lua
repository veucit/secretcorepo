--!strict
--[[
	Market: read the optional public market-trends JSON into a few numbers. Pure.

	UNVERIFIED: the endpoint's response format was not reachable from the build environment,
	so this accepts several common shapes and ignores anything else:
	  { categories = [ { name|category|type = "Hair", median|medianPrice|median_price,
	                     floor|floorPrice|floor_price|minPrice|min, trending|trendingCount|count } ] }
	  { data = <same> }      { Hair = { median = ... } }      [ { category = "Hair", ... } ]
	Only numbers are used; text from the response is never executed or shown unescaped.
]]

local Market = {}

export type Stats = { category: string, median: number?, floor: number?, trending: number?, updated: string? }

local ALIASES = {
	median = { "median", "medianPrice", "median_price", "medianprice" },
	floor = { "floor", "floorPrice", "floor_price", "minPrice", "min_price", "min" },
	trending = { "trending", "trendingCount", "trending_count", "similarTrending", "count" },
	name = { "name", "category", "type", "assetType", "asset_type" },
}

local function pick(t: any, keys: { string }): any
	for _, k in keys do
		if t[k] ~= nil then
			return t[k]
		end
	end
	return nil
end

local function num(v: any, lo: number, hi: number): number?
	local n = if type(v) == "number" then v elseif type(v) == "string" then tonumber(v) else nil
	if n == nil or n ~= n or n < lo or n > hi then
		return nil
	end
	return n
end

-- Category names that count as a match for an accessory type key ("Hair" -> HairAccessory, ...).
function Market.matches(name: string, typeKey: string): boolean
	local n = string.lower((string.gsub(name, "[%s_%-]", "")))
	local k = string.lower(typeKey)
	return n == k or n == k .. "accessory" or n == k .. "accessories" or n == k .. "s"
end

local function fromEntry(e: any, category: string): Stats?
	if type(e) ~= "table" then
		return nil
	end
	local s: Stats = {
		category = category,
		median = num(pick(e, ALIASES.median), 0, 1e7),
		floor = num(pick(e, ALIASES.floor), 0, 1e7),
		trending = num(pick(e, ALIASES.trending), 0, 1e9),
		updated = nil,
	}
	if s.median == nil and s.floor == nil and s.trending == nil then
		return nil
	end
	return s
end

function Market.parse(decoded: any, typeKey: string): (Stats?, string?)
	if type(decoded) ~= "table" then
		return nil, "Response is not JSON data"
	end
	local root = decoded
	if type(root.data) == "table" then
		root = root.data
	end
	local list = if type(root.categories) == "table" then root.categories else root
	-- array form
	if #list > 0 then
		for _, e in list do
			if type(e) == "table" then
				local name = pick(e, ALIASES.name)
				if type(name) == "string" and Market.matches(name, typeKey) then
					local s = fromEntry(e, name)
					if s then
						return s, nil
					end
				end
			end
		end
	end
	-- keyed form
	for k, v in list do
		if type(k) == "string" and Market.matches(k, typeKey) then
			local s = fromEntry(v, k)
			if s then
				return s, nil
			end
		end
	end
	return nil, "No data for category " .. typeKey
end

return Market
