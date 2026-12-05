--[[
	Pricing tab: upload cost / break-even calculator (offline) and the OPTIONAL market panel.

	The market panel is off by default. When on, Fetch sends one anonymous GET (see
	Studio/MarketClient) - nothing about you or your items is sent.
]]

local Root = script.Parent.Parent.Parent
local Economics = require(Root.Core.Economics)
local Store = require(Root.Studio.Store)
local MarketClient = require(Root.Studio.MarketClient)
local Theme = require(script.Parent.Parent.Theme)
local C = require(script.Parent.Parent.Components)

local PricingTab = {}

local function styleCount(style: string): number
	local n = 0
	for _, e in Store.listItems() do
		if e.style == style and e.accessory then
			n += 1
		end
	end
	return n
end

function PricingTab.build(app, page)
	local s = app.settings
	local p = s.pricing
	local tab = {}
	local variants = math.max(styleCount(s.style), 1)
	local variantsTouched = false

	local calcSec = C.section(
		page,
		"Break-even calculator",
		"Per variant you pay the upload fee, plus the advance if Roblox charges one for this type. Your share of each sale grows with price above the floor."
	)
	local results
	local function num(t: string): number?
		local n = tonumber((string.gsub(t, "[,%s]", "")))
		return if n and n >= 0 then n else nil
	end

	local function recalc()
		local curve, curveErr = Economics.parseCurve(p.curve)
		local r = Economics.breakEven({
			variants = variants,
			price = s.price,
			floor = p.floor,
			uploadFee = p.uploadFee,
			advance = p.advance,
			countAdvance = p.countAdvance,
			curve = curve,
		})
		local lines = {
			string.format("Your share at %d Robux: %.1f%% → you earn %d Robux per sale", s.price, r.share * 100, r.earnPerSale),
			string.format("Cost per variant: %d (fee %d + advance %d)", r.costPerVariant, p.uploadFee, if p.countAdvance then p.advance else 0),
			string.format("Total for %d variant(s): %d Robux", variants, r.totalCost),
			if r.salesPerVariant
				then string.format("Break even: %d sales per variant (%d total)", r.salesPerVariant, r.totalSales or 0)
				else "Break even: never - this price earns 0 Robux per sale",
		}
		if r.belowFloor then
			table.insert(lines, string.format("! %d is below the price floor (%d). Roblox won't let you sell under the floor.", s.price, p.floor))
		end
		if curveErr then
			table.insert(lines, "! Share curve: " .. curveErr .. " (using the default 1x:30%, 6x:70%)")
		end
		results.Text = table.concat(lines, "\n")
		Theme.bind(results, { TextColor3 = if r.belowFloor or not r.salesPerVariant then "Warn" else "MainText" })
	end

	local function numberField(parent, label, get, set)
		return C.field(parent, label, function(h)
			return C.textbox(h, {
				text = tostring(get()),
				width = 90,
				onCommit = function(t)
					local n = num(t)
					if n then
						set(math.floor(n))
						app:changed()
					end
					recalc()
				end,
			})
		end)
	end

	local variantsBox = numberField(calcSec, "Variants", function()
		return variants
	end, function(n)
		variants = n
		variantsTouched = true
	end)
	numberField(calcSec, "Price (Robux)", function()
		return s.price
	end, function(n)
		s.price = n
	end)
	local floorBox = numberField(calcSec, "Price floor", function()
		return p.floor
	end, function(n)
		p.floor = n
	end)
	numberField(calcSec, "Upload fee", function()
		return p.uploadFee
	end, function(n)
		p.uploadFee = n
	end)
	numberField(calcSec, "Advance", function()
		return p.advance
	end, function(n)
		p.advance = n
	end)
	C.checkbox(calcSec, "Count the advance as a cost", p.countAdvance, function(v)
		p.countAdvance = v
		app:changed()
		recalc()
	end)
	C.field(calcSec, "Share curve", function(h)
		return C.textbox(h, {
			text = p.curve,
			mono = true,
			onCommit = function(t)
				p.curve = t
				app:changed()
				recalc()
			end,
		})
	end)
	C.label(
		calcSec,
		"Share curve: price÷floor → your share, straight line between points (default 30% at the floor up to 70% at 6× floor). Check Creator Hub for Roblox's current numbers and edit if they differ.",
		{ dim = true, small = true }
	)
	results = C.label(calcSec, "", { small = true })

	-- Market --------------------------------------------------------------------------------------
	local marketSec = C.section(
		page,
		"Market data (optional, off by default)",
		"Fetches public trend numbers from " .. MarketClient.URL .. " - a third-party site, not Roblox. One plain GET: no account, IDs, item names or settings are sent (the site sees your IP, like any web request)."
	)
	C.checkbox(marketSec, "Allow fetching market data", s.marketEnabled, function(v)
		s.marketEnabled = v
		app:changed()
		if not v then
			MarketClient.clearCache()
		end
	end)
	local marketLabel = C.label(marketSec, "Off.", { small = true, dim = true })
	local lastStats = nil
	local mRow = C.grid(marketSec, 2)
	C.button(mRow, "Fetch", function()
		marketLabel.Text = "Fetching…"
		local stats, err = MarketClient.fetch(s.typeKey, s.marketEnabled)
		lastStats = stats
		if not stats then
			marketLabel.Text = err or "Market data unavailable."
			Theme.bind(marketLabel, { TextColor3 = "Warn" })
			return
		end
		local parts = { stats.category }
		if stats.median then
			table.insert(parts, "median " .. stats.median .. " Robux")
		end
		if stats.floor then
			table.insert(parts, "floor " .. stats.floor .. " Robux")
		end
		if stats.trending then
			table.insert(parts, stats.trending .. " trending")
		end
		if stats.updated then
			table.insert(parts, "updated " .. stats.updated)
		end
		marketLabel.Text = table.concat(parts, " • ")
		Theme.bind(marketLabel, { TextColor3 = "MainText" })
	end)
	C.button(mRow, "Use market floor", function()
		if not lastStats or not lastStats.floor then
			app:status("Fetch market data first (it needs a floor value).", "warn")
			return
		end
		p.floor = math.floor(lastStats.floor)
		floorBox.Text = tostring(p.floor)
		app:changed()
		recalc()
	end)

	function tab.refresh()
		if not variantsTouched then
			variants = math.max(styleCount(s.style), 1)
			variantsBox.Text = tostring(variants)
		end
		recalc()
	end
	recalc()
	return tab
end

return PricingTab
