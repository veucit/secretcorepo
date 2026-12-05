--[[
	Test entry point. Run from the repo root:
	    lune run tests/run
]]

local process = require("@lune/process")
local TestEZLite = require("./TestEZLite")

local specs = {
	{ name = "Bounds", fn = require("./Bounds.spec") },
	{ name = "Template", fn = require("./Template.spec") },
	{ name = "Colors", fn = require("./Colors.spec") },
	{ name = "Validation", fn = require("./Validation.spec") },
	{ name = "Checklist+Presets+Thumbnail", fn = require("./Checklist.spec") },
	{ name = "ColorMath+Names+Palettes+Similarity", fn = require("./ColorMath.spec") },
	{ name = "Automation", fn = require("./Automation.spec") },
}

local ok = TestEZLite.run(specs)
process.exit(if ok then 0 else 1)
