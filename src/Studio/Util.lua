--[[
	Util: small Studio helpers shared by the Studio layer.
]]

local ChangeHistoryService = game:GetService("ChangeHistoryService")

local Util = {}

function Util.toTable(v: Vector3)
	return { x = v.X, y = v.Y, z = v.Z }
end

function Util.toVector3(t): Vector3
	return Vector3.new(t.x, t.y, t.z)
end

function Util.findHandle(accessory: Instance): BasePart?
	local h = accessory:FindFirstChild("Handle")
	if h and h:IsA("BasePart") then
		return h
	end
	return nil
end

function Util.findSpecialMesh(handle: Instance): SpecialMesh?
	return handle:FindFirstChildWhichIsA("SpecialMesh")
end

-- Run fn as one undoable step. Returns fn's results (or false, err).
function Util.record(name: string, fn: () -> ...any): ...any
	local recording = nil
	local okBegin = pcall(function()
		recording = ChangeHistoryService:TryBeginRecording(name)
	end)
	local results = table.pack(pcall(fn))
	if okBegin and recording then
		ChangeHistoryService:FinishRecording(
			recording,
			if results[1] then Enum.FinishRecordingOperation.Commit else Enum.FinishRecordingOperation.Cancel
		)
	else
		pcall(function()
			ChangeHistoryService:SetWaypoint(name)
		end)
	end
	if not results[1] then
		warn("[Secret Co UGC] " .. name .. " failed: " .. tostring(results[2]))
		return false, results[2]
	end
	return table.unpack(results, 2, results.n)
end

-- Unique child name: "Name", "Name 2", "Name 3"...
function Util.uniqueName(parent: Instance, base: string, except: Instance?): string
	local name = base
	local n = 1
	while true do
		local existing = parent:FindFirstChild(name)
		if not existing or existing == except then
			return name
		end
		n += 1
		name = base .. " " .. n
	end
end

function Util.fullName(inst: Instance, root: Instance?): string
	local parts = {}
	local cur: Instance? = inst
	while cur and cur ~= root and cur ~= game do
		table.insert(parts, 1, cur.Name)
		cur = cur.Parent
	end
	return table.concat(parts, ".")
end

-- Path of names from root to inst, for re-finding the same descendant in a clone.
function Util.relativePath(root: Instance, inst: Instance): { string }?
	local parts = {}
	local cur: Instance? = inst
	while cur and cur ~= root do
		table.insert(parts, 1, cur.Name)
		cur = cur.Parent
	end
	if cur ~= root then
		return nil
	end
	return parts
end

function Util.resolvePath(root: Instance, path: { string }): Instance?
	local cur: Instance? = root
	for _, name in path do
		cur = cur and cur:FindFirstChild(name)
	end
	return cur
end

return Util
