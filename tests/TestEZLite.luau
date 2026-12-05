--[[
	TestEZLite: a tiny TestEZ-compatible runner (describe / it / expect) for Lune.

	Supports the subset of TestEZ's expect API the specs use:
	  expect(v).to.equal(x)        expect(v).never.to.equal(x)
	  expect(v).to.be.near(x, eps) expect(v).to.be.ok()
	  expect(fn).to.throw(msg?)    expect(v).to.be.a("type")
	  expect(v).to.deepEqual(x)    (extension: structural table compare)
]]

local TestEZLite = {}

local function deepEqual(a: any, b: any): boolean
	if type(a) ~= type(b) then
		return false
	end
	if type(a) ~= "table" then
		return a == b
	end
	for k, v in a do
		if not deepEqual(v, b[k]) then
			return false
		end
	end
	for k in b do
		if a[k] == nil then
			return false
		end
	end
	return true
end

local function show(v: any): string
	if type(v) == "string" then
		return string.format("%q", v)
	end
	if type(v) == "table" then
		local parts = {}
		for k, x in v do
			table.insert(parts, tostring(k) .. "=" .. show(x))
		end
		table.sort(parts)
		return "{" .. table.concat(parts, ", ") .. "}"
	end
	return tostring(v)
end

local function makeExpectation(value: any, negated: boolean)
	local e = {}
	local function check(cond: boolean, msg: string)
		if negated then
			cond = not cond
			msg = "NOT " .. msg
		end
		if not cond then
			error("Expectation failed: " .. msg, 3)
		end
	end
	function e.equal(x)
		check(value == x, "expected " .. show(x) .. ", got " .. show(value))
	end
	function e.deepEqual(x)
		check(deepEqual(value, x), "expected " .. show(x) .. ", got " .. show(value))
	end
	function e.near(x, eps)
		local tol = eps or 1e-7
		check(type(value) == "number" and math.abs(value - x) <= tol, "expected ~" .. show(x) .. " (±" .. tol .. "), got " .. show(value))
	end
	function e.ok()
		check(value ~= nil and value ~= false, "expected truthy, got " .. show(value))
	end
	function e.a(t)
		check(type(value) == t, "expected type " .. t .. ", got " .. type(value))
	end
	function e.throw(sub: string?)
		local ok, err = pcall(value)
		local cond = not ok and (sub == nil or string.find(tostring(err), sub, 1, true) ~= nil)
		check(cond, "expected function to throw" .. (sub and (" containing " .. show(sub)) or "") .. (ok and "" or (", got " .. tostring(err))))
	end
	e.to = e
	e.be = e
	if not negated then
		e.never = makeExpectation(value, true)
	end
	return e
end

function TestEZLite.run(specs: { { name: string, fn: (any) -> () } })
	local passed, failed = 0, 0
	local failures = {}
	local stack = {}

	local env = {}
	function env.describe(name: string, fn: () -> ())
		table.insert(stack, name)
		fn()
		table.remove(stack)
	end
	function env.it(name: string, fn: () -> ())
		local full = table.concat(stack, " > ") .. " > " .. name
		local ok, err = pcall(fn)
		if ok then
			passed += 1
		else
			failed += 1
			table.insert(failures, full .. "\n      " .. tostring(err))
		end
	end
	function env.expect(v)
		return makeExpectation(v, false)
	end

	for _, spec in specs do
		table.insert(stack, spec.name)
		local ok, err = pcall(spec.fn, env)
		if not ok then
			failed += 1
			table.insert(failures, spec.name .. " (load error)\n      " .. tostring(err))
		end
		table.remove(stack)
	end

	print(string.format("\n%d passed, %d failed", passed, failed))
	for _, f in failures do
		print("  FAIL " .. f)
	end
	return failed == 0, passed, failed
end

return TestEZLite
