--!strict
--[[
	Economics: upload cost and break-even. Pure. All Robux.

	Creator share curve: by default 30% at the price floor rising linearly to 70% at 6x the floor
	(the curve you asked for). Roblox's docs give one example point ("1.3x floor -> 37%"), which is
	steeper than linear, so the curve is a list of points you can edit in Settings.
	The publishing advance is described by Roblox as refundable/recouped; "countAdvance" lets you
	treat it as a cost (conservative) or not.
]]

local Economics = {}

export type Point = { ratio: number, share: number }

Economics.DEFAULT_CURVE = { { ratio = 1, share = 0.30 }, { ratio = 6, share = 0.70 } } :: { Point }
Economics.UPLOAD_FEE = 80
Economics.DEFAULT_ADVANCE = 1000

function Economics.share(price: number, floor: number, curve: { Point }?): number
	local pts = curve or Economics.DEFAULT_CURVE
	if floor <= 0 then
		return pts[1].share
	end
	local r = price / floor
	if r <= pts[1].ratio then
		return pts[1].share
	end
	for i = 2, #pts do
		local a, b = pts[i - 1], pts[i]
		if r <= b.ratio then
			local t = (r - a.ratio) / (b.ratio - a.ratio)
			return a.share + (b.share - a.share) * t
		end
	end
	return pts[#pts].share
end

export type Input = {
	variants: number,
	price: number,
	floor: number,
	uploadFee: number?,
	advance: number?,
	countAdvance: boolean?,
	curve: { Point }?,
}
export type Result = {
	share: number,
	earnPerSale: number,
	costPerVariant: number,
	totalCost: number,
	uploadFees: number,
	advances: number,
	salesPerVariant: number?, -- nil = never (earns 0 per sale)
	totalSales: number?,
	belowFloor: boolean,
}

function Economics.breakEven(i: Input): Result
	local n = math.max(0, math.floor(i.variants))
	local fee = i.uploadFee or Economics.UPLOAD_FEE
	local adv = if i.countAdvance == false then 0 else (i.advance or Economics.DEFAULT_ADVANCE)
	local share = Economics.share(i.price, i.floor, i.curve)
	local earn = math.floor(i.price * share) -- Roblox pays whole Robux
	local per = fee + adv
	local sales = if earn > 0 then math.ceil(per / earn) else nil
	return {
		share = share,
		earnPerSale = earn,
		costPerVariant = per,
		totalCost = per * n,
		uploadFees = fee * n,
		advances = adv * n,
		salesPerVariant = sales,
		totalSales = if sales then sales * n else nil,
		belowFloor = i.floor > 0 and i.price < i.floor,
	}
end

function Economics.parseCurve(text: string): ({ Point }?, string?)
	local pts = {}
	for a, b in string.gmatch(text, "([%d%.]+)%s*[xX]?%s*[:=]%s*([%d%.]+)%%?") do
		local r, s = tonumber(a), tonumber(b)
		if not r or not s then
			return nil, "bad point " .. a .. ":" .. b
		end
		table.insert(pts, { ratio = r, share = if s > 1 then s / 100 else s })
	end
	if #pts < 1 then
		return nil, "Use points like 1x:30%, 6x:70%"
	end
	table.sort(pts, function(x, y)
		return x.ratio < y.ratio
	end)
	return pts, nil
end

return Economics
