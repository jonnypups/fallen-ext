--[[
==============================================================================
 FALLEN SURVIVAL - "EXTENDED"   (companion loader for Fallen Ultimate)
------------------------------------------------------------------------------
 language : Lua (Luau)        target : Roblox / Fallen Survival
 needs    : executor with getgenv, gethui,
            writefile/getcustomasset + crypt.base64 (arrow/sound only)
            optional guard layer: filtergc, getrawmetatable, setrawmetatable,
            hookfunction, islclosure, getupvalues
------------------------------------------------------------------------------
 sources
   fallen_ultimate.lua - Library UI, window injection (when it is running);
                         API surface mirrored by the built-in standalone UI
   b51w714.txt         - self chams / self highlight
   s18mkkb.txt         - ESP arrows, crosshair
   7xtntwv.txt         - tracers, hit sounds
   scorp.lua           - character-hit validation (CreateBlood + CreateHole),
                         hit sound presets + hit marker, crosshair presets,
                         player boxes, NPC / boss boxes, world node/loot ESP
   4xure/opcode        - Dec 2026 current-gen guard bypass layout: filtergc
                         table scan with __index rawget + neutering detector
                         closures that carry the { writeu8, clamp, sub } writer
                         table in their upvalues
------------------------------------------------------------------------------
 flow
   1. menu inject  - fires a start toast immediately, looks for Fallen
                     Ultimate's Library (getgenv().Library, getgenv() key
                     scan, getgc heap scan). If it is running, adds the
                     "Extended" tab to its window with the same Library/theme.
                     If Fallen Ultimate is not running at all (probe Dec 2026:
                     no Library in genv/getgc, no Fallen ScreenGui), builds a
                     built-in standalone window with the same pages/controls
                     instead of waiting forever. RightShift/Insert hides it.
   2. server gate  - features stay off until the player is really inside a
                     Fallen Survival server: game loaded, character alive,
                     game Modules folder present with at least 2 of the 5
                     core modules (ItemClass, VFXModule, ToolInfo, Items,
                     RaycastUtil). SettingsModule no longer exists in the
                     live game and is NOT required.
                     Guard bypass (layer 2): v1.1.x stripped the old bypass as
                     dead; the Dec 2026 opcode source shows the same guard
                     table is still live, now scanned with filtergc and paired
                     with a second layer that neuters detector closures whose
                     upvalues hold the { writeu8, clamp, sub } writer table.
                     Both layers are ported (best-effort, never kicks).
   3. modules      - client side only, nothing is sent to any remote:
                       Self Chams / Self Highlight   (b51w714.txt)
                       ESP Arrows                    (s18mkkb.txt)
                       Tracers                       (7xtntwv.txt)
                       Crosshair + presets           (s18mkkb.txt + scorp.lua)
                       Player Highlights / Boxes     (client only)
                       NPC / Boss Boxes              (scorp.lua model map)
                       World Node / Loot ESP         (scorp.lua model map)
                       Hit Sound / Hit Marker / Hit Tracers
   4. unload       - Library:Unload() tears this down too: connections cut,
                     clones destroyed, transparencies restored, VFXModule
                     functions restored, tab removed.
==============================================================================
]]

local EXT_VERSION = "1.5.0"

-- ============================================================================
-- 0. SHIMS + STATE
-- ============================================================================
local function identity(fn) return fn end
local V_NO_VIRT = (type(LPH_NO_VIRTUALIZE) == "function" and LPH_NO_VIRTUALIZE) or identity
local task_spawn = task.spawn
local task_wait = task.wait

local genv = (type(getgenv) == "function" and getgenv()) or _G

local function notify(text)
    pcall(function()
        local sg = game:GetService("StarterGui")
        sg:SetCore("SendNotification", { Title = "Fallen Extended", Text = tostring(text), Duration = 5 })
    end)
end

if type(genv.FallenExtended) == "table" and genv.FallenExtended.alive then
    notify("Fallen Extended is already loaded")
    return
end

local cloneref_fn = (type(cloneref) == "function" and cloneref) or function(o) return o end
local service_cache = {}
local function svc(name)
    local s = service_cache[name]
    if not s then
        s = cloneref_fn(game:GetService(name))
        service_cache[name] = s
    end
    return s
end

local Players = svc("Players")
local RunService = svc("RunService")
local ReplicatedStorage = svc("ReplicatedStorage")
local Workspace = svc("Workspace")
local Debris = svc("Debris")
local UserInputService = svc("UserInputService")

local lp = nil -- assigned after the server gate

local Ext = {
    version = EXT_VERSION,
    alive = false,
    flags = {},
    library = nil,
    tab = nil,
    connections = {},
    last_error = nil,
    error_count = 0,
}

-- ============================================================================
-- 1. SERVER GATE
-- ============================================================================
-- Live Fallen Survival (Dec 2026) ships Modules with ItemClass, VFXModule,
-- ToolInfo, Items, RaycastUtil. SettingsModule from the May 2026 script is gone,
-- and requiring it deadlocked v1.1.x forever before any UI was built.
local CORE_MODULES = { "ItemClass", "VFXModule", "ToolInfo", "Items", "RaycastUtil" }

local function fallen_modules_count()
    local ok, res = pcall(function()
        local modules = ReplicatedStorage:FindFirstChild("Modules")
        if not modules then return 0 end
        local found = 0
        for i = 1, #CORE_MODULES do
            if modules:FindFirstChild(CORE_MODULES[i]) then found = found + 1 end
        end
        return found
    end)
    if ok and type(res) == "number" then return res end
    return 0
end

local function is_fallen_survival()
    return fallen_modules_count() >= 2
end

local function server_state()
    local ok, ready, why = pcall(function()
        local player = Players.LocalPlayer
        if not player then return false, "LocalPlayer missing" end
        if not game:IsLoaded() then return false, "game not loaded yet" end
        local char = player.Character
        if not char then return false, "character not spawned" end
        if not char:FindFirstChild("HumanoidRootPart") then return false, "HumanoidRootPart missing" end
        if not char:FindFirstChildOfClass("Humanoid") then return false, "Humanoid missing" end
        local count = fallen_modules_count()
        if count < 2 then
            return false, "Fallen modules not ready (" .. tostring(count) .. "/" .. tostring(#CORE_MODULES) .. ")"
        end
        return true, "ok"
    end)
    if not ok then return false, "gate error: " .. tostring(ready) end
    return ready == true, why
end


-- ============================================================================
-- 2. ANTICHEAT GUARD (current generation: Dec 2026 "opcode" source)
--    Two layers, same as the cheat that is currently not getting banned:
--    a) raw-metatable whitelist on the self-referencing AC guard table
--       (filtergc("table") scan; identical entry shapes to the 2026 logger)
--    b) neuters detector closures whose upvalues hold the AC payload writer
--       table { writeu8, clamp, sub } via hookfunction(fn, function() end)
--    The old getgc port missed (a) whenever Fallen Ultimate had already set
--    the metatable and never had (b). Everything is best-effort: missing
--    executor APIs only leave the guard "partial", never kick or crash.
-- ============================================================================
local guard = {
    table_ok = false,
    table_source = nil, -- "installed" (us) or "external" (Fallen Ultimate)
    closures = 0,
    runs = 0,
    last_error = nil,
}

local function guard_entry_allowed(value)
    local id1 = rawget(value, 1)
    local id2 = rawget(value, 2)
    local id4 = rawget(value, 4)
    local len = rawlen(value)
    if not id1 then return false end
    if type(id1) == "table" and len == 2 and rawlen(id1) == 1 and (not rawget(id1, "n")) then
        local inside_val = rawget(id1, 1)
        local outside_val = id2
        return inside_val ~= nil and outside_val ~= nil
            and tonumber(inside_val) ~= nil and tonumber(outside_val) ~= nil
    elseif type(id1) == "number" and rawequal(id1, 2) then
        if len == 1 then return true end
        return len == 4 and rawequal(id4, false)
    elseif type(id1) == "string" and type(id2) == "number" and rawequal(id2, 7) then
        return true
    end
    return false
end

local function guard_writer_upvalue(tbl)
    if type(tbl) ~= "table" then return false end
    local marked, count = {}, 0
    for k in pairs(tbl) do
        if k == "writeu8" or k == "clamp" or k == "sub" then
            if not marked[k] then
                marked[k] = true
                count = count + 1
            end
        end
    end
    return count == 3
end

local function guard_is_logger_table(tbl)
    local has_one, has_self = false, false
    for _, value in pairs(tbl) do
        if type(value) == "number" and rawequal(value, 1) then has_one = true end
        if rawequal(value, tbl) then has_self = true end
    end
    return has_one, has_self
end

local function guard_install_table(tbl)
    return pcall(setrawmetatable, tbl, {
        __newindex = function(self, index, value)
            if index == 1 and type(value) == "table" and not guard_entry_allowed(value) then
                return
            end
            return rawset(self, index, value)
        end,
        __index = function(self, index)
            return rawget(self, index)
        end,
    })
end

local guard_hooked_closures = setmetatable({}, { __mode = "k" })

local function guard_scan_once()
    guard.runs = guard.runs + 1
    if type(filtergc) ~= "function" then
        guard.last_error = "filtergc unavailable"
        return
    end
    local scan_tables = type(getrawmetatable) == "function" and type(setrawmetatable) == "function"
    if scan_tables then
        local ok = pcall(function()
            for _, tbl in filtergc("table", {}) do
                if type(tbl) == "table" then
                    local has_one, has_self = guard_is_logger_table(tbl)
                    if has_one and has_self then
                        local mt = getrawmetatable(tbl)
                        if mt then
                            local ok_mt, newindex = pcall(function() return rawget(mt, "__newindex") end)
                            if ok_mt and type(newindex) == "function" then
                                guard.table_ok = true
                                if guard.table_source == nil then guard.table_source = "external" end
                            end
                        elseif rawget(tbl, 1) == nil then
                            if guard_install_table(tbl) then
                                guard.table_ok = true
                                guard.table_source = "installed"
                            end
                        end
                    end
                end
            end
        end)
        if not ok then guard.last_error = "table scan error" end
    end
    local scan_fns = type(islclosure) == "function" and type(getupvalues) == "function" and type(hookfunction) == "function"
    if scan_fns then
        local hooked_now = 0
        local ok = pcall(function()
            for _, fn in filtergc("function", {}) do
                local is_lua = false
                if not guard_hooked_closures[fn] then
                    local ok_l, res_l = pcall(islclosure, fn)
                    is_lua = ok_l and res_l == true
                end
                if is_lua then
                    local ok_u, ups = pcall(getupvalues, fn)
                    if ok_u and type(ups) == "table" then
                        for _, up in pairs(ups) do
                            if guard_writer_upvalue(up) then
                                local ok_h = pcall(function() hookfunction(fn, function() end) end)
                                if ok_h then
                                    guard_hooked_closures[fn] = true
                                    hooked_now = hooked_now + 1
                                end
                                break
                            end
                        end
                    end
                end
            end
        end)
        if ok then guard.closures = guard.closures + hooked_now else guard.last_error = "closure scan error" end
    end
end

local function guard_summary()
    local parts = {}
    if guard.table_ok then
        parts[#parts + 1] = "table " .. tostring(guard.table_source or "ok")
    else
        parts[#parts + 1] = "table pending"
    end
    if guard.closures > 0 then
        parts[#parts + 1] = "cells " .. tostring(guard.closures)
    else
        parts[#parts + 1] = "cells pending"
    end
    return "guard: " .. table.concat(parts, " + ")
end

local function update_guard_status()
    local label = Ext.status_label
    if not label then return end
    pcall(function()
        label:ChangeText("Extended v" .. EXT_VERSION .. " | " .. guard_summary() .. " | client-side")
    end)
end

-- ============================================================================
-- 3. SHARED HELPERS
-- ============================================================================
local hui_root = nil
local function get_hui_root()
    if hui_root and hui_root.Parent then return hui_root end
    local root = nil
    if type(gethui) == "function" then
        local ok, res = pcall(gethui)
        if ok and typeof(res) == "Instance" then root = res end
    end
    if not root then root = svc("CoreGui") end
    local folder = Instance.new("Folder")
    folder.Name = "\0"
    local ok = pcall(function() folder.Parent = root end)
    if not ok then
        folder.Parent = lp:WaitForChild("PlayerGui")
    end
    hui_root = folder
    return folder
end

local function new_overlay(order)
    local gui = Instance.new("ScreenGui")
    gui.Name = "\0"
    gui.ResetOnSpawn = false
    gui.IgnoreGuiInset = true
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.DisplayOrder = order
    gui.Enabled = true
    gui.Parent = get_hui_root()
    return gui
end

-- Flag readers. The Library keeps every element in Library.Flags; this table
-- is shared, so we read live. Missing flag = the default from the menu spec.
local function flag(name, default)
    local lib = Ext.library
    local v = nil
    if lib and type(lib.Flags) == "table" then v = lib.Flags[name] end
    if v == nil then v = Ext.flags[name] end
    if v == nil then return default end
    if type(v) == "number" and v ~= v then return default end
    return v
end

local function flag_color(name, default)
    local v = flag(name, nil)
    if typeof(v) == "Color3" then return v end
    if type(v) == "table" and typeof(v.Color) == "Color3" then return v.Color end
    return default
end

-- Team detection ported from fallen_ultimate.lua: ClanController.shared
-- .cachedTeamModels[userId] is truthy when the player is in your clan.
-- ClanController boots after the character, so the table is resolved lazily.
local clan_shared = nil
local last_clan_refresh = 0

local function refresh_clan_shared()
    clan_shared = nil
    if not lp then return end
    pcall(function()
        local ps = lp:FindFirstChild("PlayerScripts")
        local cc = ps and ps:FindFirstChild("ClanController")
        if cc and type(getsenv) == "function" then
            local senv = getsenv(cc)
            if type(senv) == "table" and type(senv.shared) == "table" then
                clan_shared = senv.shared
            end
        end
    end)
end

local function is_teammate(player)
    if type(clan_shared) ~= "table" then
        local now = os.clock()
        if now - last_clan_refresh > 1.5 then
            last_clan_refresh = now
            refresh_clan_shared()
        end
    end
    local cache = type(clan_shared) == "table" and clan_shared.cachedTeamModels or nil
    if type(cache) ~= "table" then return false end
    local ok, res = pcall(function() return cache[player.UserId] end)
    return ok and res ~= nil and res ~= false
end

-- ============================================================================
-- 4. MODULE: SELF CHAMS + SELF HIGHLIGHT   (ported from b51w714.txt)
--    Character BaseParts are cloned into a "\0" model under CurrentCamera,
--    originals are forced to Transparency 1, decals are blanked, and every
--    frame the clones are moved to the originals' CFrame.
-- ============================================================================
local self_vis = {
    candidate = nil,
    model = nil,
    entries = {},
    decals = {},
    highlight = nil,
    dirty = true,
    next_scan = 0,
    descendant_count = -1,
}

local function self_vis_clear()
    local s = self_vis
    for part, info in pairs(s.entries) do
        pcall(function() part.Transparency = info.Original end)
        pcall(function() info.Clone:Destroy() end)
    end
    s.entries = {}
    for decal, original in pairs(s.decals) do
        pcall(function() decal.Transparency = original end)
    end
    s.decals = {}
    if s.model then
        pcall(function() s.model:Destroy() end)
        s.model = nil
    end
    s.candidate = nil
    s.descendant_count = -1
end

local function self_vis_build(char)
    local s = self_vis
    self_vis_clear()
    s.candidate = char
    s.dirty = false
    local cam = Workspace.CurrentCamera
    if not cam then
        s.dirty = true
        return
    end
    local model = Instance.new("Model")
    model.Name = "\0"
    model.Parent = cam
    s.model = model
    local ok = pcall(function()
        local descendants = char:GetDescendants()
        s.descendant_count = #descendants
        for i = 1, #descendants do
            local inst = descendants[i]
            if inst:IsA("BasePart") then
                if inst.Name ~= "HumanoidRootPart" and inst.Transparency < 0.95 then
                    local clone = inst:Clone()
                    if clone then
                        local kids = clone:GetChildren()
                        for j = 1, #kids do
                            local kid = kids[j]
                            if kid:IsA("DataModelMesh") then
                                if kid:IsA("SpecialMesh") then kid.TextureId = "" end
                            else
                                kid:Destroy()
                            end
                        end
                        if clone:IsA("MeshPart") then clone.TextureID = "" end
                        clone.Name = "\0"
                        clone.Anchored = true
                        clone.CanCollide = false
                        clone.CanQuery = false
                        clone.CanTouch = false
                        clone.CastShadow = false
                        clone.Massless = true
                        clone.Transparency = 0
                        clone.LocalTransparencyModifier = 0
                        clone.Parent = model
                        s.entries[inst] = { Clone = clone, Original = inst.Transparency }
                        inst.Transparency = 1
                    end
                end
            elseif inst:IsA("Decal") then
                s.decals[inst] = inst.Transparency
                inst.Transparency = 1
            end
        end
    end)
    if not ok then
        s.dirty = true
    end
end

local function self_vis_update()
    local s = self_vis
    local chams_on = flag("ExtSelfChams", false) == true
    local highlight_on = flag("ExtSelfHighlight", false) == true
    local char = lp.Character

    if chams_on and char and char.Parent then
        local now = os.clock()
        if s.candidate ~= char then
            s.dirty = true
        elseif now >= s.next_scan then
            s.next_scan = now + 0.25
            local ok, count = pcall(function() return #char:GetDescendants() end)
            if ok and count ~= s.descendant_count then s.dirty = true end
        end
        if s.dirty or not s.model or not s.model.Parent then
            self_vis_build(char)
        end

        local material = Enum.Material.Neon
        local material_name = flag("ExtSelfChamsMaterial", "Neon")
        if material_name == "ForceField" then
            material = Enum.Material.ForceField
        elseif material_name == "Glass" then
            material = Enum.Material.Glass
        elseif material_name == "Plastic" then
            material = Enum.Material.Plastic
        end
        local color = flag_color("ExtSelfChamsColor", Color3.fromRGB(145, 190, 215))
        local transparency = tonumber(flag("ExtSelfChamsTransparency", 0)) or 0

        for part, info in pairs(s.entries) do
            local clone = info.Clone
            if clone and clone.Parent then
                clone.CFrame = part.CFrame
                if clone.Material ~= material then clone.Material = material end
                if clone.Color ~= color then clone.Color = color end
                if clone.Transparency ~= transparency then clone.Transparency = transparency end
            end
            if part.Parent and part.Transparency ~= 1 then part.Transparency = 1 end
        end
    elseif s.candidate then
        self_vis_clear()
    end

    if highlight_on and char and char.Parent then
        local h = s.highlight
        if not h or not h.Parent then
            h = Instance.new("Highlight")
            h.Name = "\0"
            h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
            h.Parent = get_hui_root()
            s.highlight = h
        end
        if h.Adornee ~= char then h.Adornee = char end
        h.FillColor = flag_color("ExtSelfHighlightFill", Color3.fromRGB(145, 190, 215))
        h.OutlineColor = flag_color("ExtSelfHighlightOutline", Color3.fromRGB(225, 225, 225))
        h.FillTransparency = 0.55
        h.OutlineTransparency = 0
    elseif s.highlight and s.highlight.Adornee then
        s.highlight.Adornee = nil
    end
end

-- ============================================================================
-- 5. MODULE: PLAYER HIGHLIGHTS (client-side Highlight, nothing replicated)
-- ============================================================================
local esp_highlights = { entries = {} }

local function esp_highlights_update()
    local enabled = flag("ExtPlayerESP", false) == true
    local max_distance = tonumber(flag("ExtPlayerESPDistance", 0)) or 0
    local enemy_color = flag_color("ExtPlayerESPEnemyColor", Color3.fromRGB(220, 80, 80))
    local team_color = flag_color("ExtPlayerESPTeamColor", Color3.fromRGB(90, 200, 120))
    local team_check = flag("ExtTeamCheck", true) == true
    local used = {}

    if enabled then
        local my_char = lp.Character
        local my_hrp = my_char and my_char:FindFirstChild("HumanoidRootPart")
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= lp then
                local char = plr.Character
                local hrp = char and char:FindFirstChild("HumanoidRootPart")
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                if char and hrp and hum and hum.Health > 0 then
                    local distance = 0
                    if my_hrp then distance = (hrp.Position - my_hrp.Position).Magnitude end
                    if max_distance <= 0 or distance <= max_distance then
                        local h = esp_highlights.entries[plr]
                        if not h or not h.Parent then
                            h = Instance.new("Highlight")
                            h.Name = "\0"
                            h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
                            h.Parent = get_hui_root()
                            esp_highlights.entries[plr] = h
                        end
                        if h.Adornee ~= char then h.Adornee = char end
                        local teammate = team_check and is_teammate(plr)
                        h.FillColor = teammate and team_color or enemy_color
                        h.OutlineColor = teammate and team_color or enemy_color
                        h.FillTransparency = teammate and 0.75 or 0.5
                        h.OutlineTransparency = 0
                        used[plr] = true
                    end
                end
            end
        end
    end

    for plr, h in pairs(esp_highlights.entries) do
        if not used[plr] then
            pcall(function() h:Destroy() end)
            esp_highlights.entries[plr] = nil
        end
    end
end

-- ============================================================================
-- 6. MODULE: ESP ARROWS   (ported from s18mkkb.txt)
--    Off-screen players only: an arrow sits on a circle of radius R around
--    the viewport centre, rotated toward the player, with optional health
--    bar, name and distance. Fades in/out with the same exponential curve
--    as the source (1 - exp(-dt * 20)), blink optional.
-- ============================================================================
local ARROW_FONT = Font.new("rbxasset://fonts/families/SourceSansPro.json", Enum.FontWeight.Bold, Enum.FontStyle.Normal)

local arrows = { gui = nil, entries = {}, asset = nil, last_clock = 0 }

local function arrow_asset()
    if arrows.asset then return arrows.asset end
    local b64 = "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAAAXNSR0IArs4c6QAAAARnQU1BAACxjwv8YQUAAAAJcEhZcwAADsIAAA7CARUoSoAAAAAZdEVYdFNvZnR3YXJlAFBhaW50Lk5FVCA1LjEuMTITAUd0AAAAuGVYSWZJSSoACAAAAAUAGgEFAAEAAABKAAAAGwEFAAEAAABSAAAAKAEDAAEAAAACAAAAMQECABEAAABaAAAAaYcEAAEAAABsAAAAAAAAAPJ2AQDoAwAA8nYBAOgDAABQYWludC5ORVQgNS4xLjEyAAADAACQBwAEAAAAMDIzMAGgAwABAAAAAQAAAAWgBAABAAAAlgAAAAAAAAACAAEAAgAEAAAAUjk4AAIABwAEAAAAMDEwMAAAAACDfy8cctDT3wAAAs1JREFUWEfFl01LlFEYhq8zmqRBpOQiIlzUooUhRQQGrvoX9Sfa9yeiH9HSr4XWIqmFjkRUYwaCHyUpBokT+T3OzN3mHuf1OJ860QXDwDnPPM99nnPuOe8L/5kgqQ24AvQAOWAL2AshFOLg8+A6Xa7T4Tq/g6R+4DFwD9gDPgHvgQXgF3AQQijGCRtBUgq4CPQCt4EHwF0L+Qi8DJJeWEA3ULSIdeALkAY+AMtWnAshKC6URFLwCnuAm8B9YBC4A1x38RSQLQn4Dtzw4HEeIA/8AVbdlbS/Vz2eL4lx0XbgMtDnVQ76u8/j7UBI1CgCP4Kkz0A/0JaYTCKfjSyw5I6k3aENx1zzCge94lvuaEdUNEkBmA+SngFPgatxRAWKwIHPxgKQ8fiA97jXe57sZjU2gedIGpA0ISmn5shL2vUnH0/WIeeaAylgERgBfrrdjVKyVVeN7auEXGsYWEwB+8Ab4B1wGEf/Aw5dawrYT/kkr1nRtya70CwCVlxrLYSgFEAIIQfMAK+AnfhXLWQHeA3MuOaJ07oJjAJfbZFWU3DuUdeCpAD/92eAcXu+1WSdO5O8Z2K/bgMTvguOornzcOScE65xzAkBvnRKttxo0YGUc40Ai/HFFncA23KqhbY8Ybt48pSAyJYr5+zCKdvFAacEULZlugW23HGOdMl2MRUFmE1gDJg/oy0L/u1Y0nYxVQW0wJYVbRdTVYA5qy2r2i6mpgBbZsmHqFFblmw3DCzFtoupKcCUbPm2QVseOrai7WLqCrB11r2i5TpdkGOGgfVKtoupK4CyLWd9k9Xa023HzFaz3ZmR1CZpSNJ0lUewvOeG/BLSEA11gLIt52ytrXjeY+PAXC3bxTQswGwDkxVsWbLdZJ0tOj+SOiU9kZSRtOdPxmOdcXw9qr00VMVvQd3AI+Chc0z7wTbbyMlP0rQAyiIuAJc8tAscNVsc4C/SjL/0p/F+nQAAAABJRU5ErkJggg=="
    local ok, asset = pcall(function()
        local decoder = nil
        if type(crypt) == "table" and type(crypt.base64) == "table" and type(crypt.base64.decode) == "function" then
            decoder = crypt.base64.decode
        elseif type(syn) == "table" and type(syn.crypt) == "table" and type(syn.crypt.base64) == "table" and type(syn.crypt.base64.decode) == "function" then
            decoder = syn.crypt.base64.decode
        elseif type(crypt) == "table" and type(crypt.base64decode) == "function" then
            decoder = crypt.base64decode
        end
        assert(type(decoder) == "function", "no base64 decoder")
        if type(isfolder) == "function" and not isfolder("fallen_ext") then makefolder("fallen_ext") end
        local path = "fallen_ext/glow_arrow.png"
        if type(isfile) ~= "function" or not isfile(path) then
            writefile(path, decoder(b64))
        end
        local getasset = (type(getsynasset) == "function" and getsynasset) or getcustomasset
        return getasset(path)
    end)
    if ok and type(asset) == "string" then
        arrows.asset = asset
    else
        arrows.asset = "rbxassetid://109614583945453" -- library arrow icon, fallback
    end
    return arrows.asset
end

local function make_overlay_label(parent, anchor, y_alignment)
    local label = Instance.new("TextLabel")
    label.Name = "\0"
    label.AnchorPoint = anchor
    label.AutomaticSize = Enum.AutomaticSize.XY
    label.Size = UDim2.fromOffset(0, 0)
    label.BackgroundTransparency = 1
    label.FontFace = ARROW_FONT
    label.TextXAlignment = Enum.TextXAlignment.Center
    label.TextYAlignment = y_alignment
    label.Text = ""
    label.Visible = false
    label.Parent = parent
    local stroke = Instance.new("UIStroke")
    stroke.LineJoinMode = Enum.LineJoinMode.Miter
    stroke.Thickness = 1
    stroke.Color = Color3.fromRGB(18, 18, 18)
    stroke.Parent = label
    return label, stroke
end

local function arrow_entry_get(player)
    local e = arrows.entries[player]
    if e then return e end
    if not arrows.gui or not arrows.gui.Parent then
        arrows.gui = new_overlay(1000)
    end

    local holder = Instance.new("Frame")
    holder.Name = "\0"
    holder.AnchorPoint = Vector2.new(0.5, 0.5)
    holder.Size = UDim2.fromOffset(0, 0)
    holder.BackgroundTransparency = 1
    holder.Visible = false
    holder.Parent = arrows.gui

    local arrow = Instance.new("ImageLabel")
    arrow.Name = "\0"
    arrow.AnchorPoint = Vector2.new(0.5, 0.5)
    arrow.Position = UDim2.fromScale(0.5, 0.5)
    arrow.BackgroundTransparency = 1
    arrow.Image = arrow_asset()
    arrow.Size = UDim2.fromOffset(14, 14)
    arrow.Parent = holder

    local health = Instance.new("Frame")
    health.Name = "\0"
    health.AnchorPoint = Vector2.new(1, 0.5)
    health.Position = UDim2.fromOffset(-11, 0)
    health.Size = UDim2.fromOffset(3, 14)
    health.BackgroundColor3 = Color3.fromRGB(18, 18, 18)
    health.BorderSizePixel = 0
    health.Visible = false
    health.Parent = holder

    local health_stroke = Instance.new("UIStroke")
    health_stroke.LineJoinMode = Enum.LineJoinMode.Miter
    health_stroke.Thickness = 1
    health_stroke.Color = Color3.fromRGB(18, 18, 18)
    health_stroke.Parent = health

    local fill = Instance.new("Frame")
    fill.Name = "\0"
    fill.AnchorPoint = Vector2.new(0.5, 1)
    fill.Position = UDim2.fromScale(0.5, 1)
    fill.Size = UDim2.fromScale(1, 1)
    fill.BorderSizePixel = 0
    fill.BackgroundColor3 = Color3.new(1, 1, 1)
    fill.ZIndex = 2
    fill.Parent = health

    local fill_gradient = Instance.new("UIGradient")
    fill_gradient.Rotation = 90
    fill_gradient.Color = ColorSequence.new(Color3.fromRGB(120, 200, 130), Color3.fromRGB(220, 95, 95))
    fill_gradient.Parent = fill

    local name_label, name_stroke = make_overlay_label(holder, Vector2.new(0.5, 1), Enum.TextYAlignment.Bottom)
    local dist_label, dist_stroke = make_overlay_label(holder, Vector2.new(0.5, 0), Enum.TextYAlignment.Top)
    name_label.Text = player.Name

    e = {
        holder = holder,
        arrow = arrow,
        health = health,
        health_stroke = health_stroke,
        fill = fill,
        fill_gradient = fill_gradient,
        name_label = name_label,
        name_stroke = name_stroke,
        dist_label = dist_label,
        dist_stroke = dist_stroke,
        fade = 0,
        visible = false,
        size = -1,
        meters = -1,
        thickness = -1,
        health_size = -1,
        health_top = nil,
        health_bottom = nil,
    }
    arrows.entries[player] = e
    return e
end

local function arrow_entry_destroy(player)
    local e = arrows.entries[player]
    if e then
        arrows.entries[player] = nil
        pcall(function() e.holder:Destroy() end)
    end
end

local function arrows_update()
    local enabled = flag("ExtArrows", false) == true
    local now = os.clock()
    local dt = now - (arrows.last_clock or now)
    if dt < 0 then dt = 0 end
    if dt > 0.25 then dt = 0.25 end
    arrows.last_clock = now
    local smooth = 1 - math.exp(-dt * 20)

    if not enabled then
        for _, e in pairs(arrows.entries) do
            if e.visible then
                e.visible = false
                e.holder.Visible = false
                e.fade = 0
            end
        end
        return
    end

    local cam = Workspace.CurrentCamera
    if not cam then return end
    local vp = cam.ViewportSize
    local cx, cy = vp.X * 0.5, vp.Y * 0.5

    local radius = tonumber(flag("ExtArrowsRadius", 150)) or 150
    local size = math.floor(tonumber(flag("ExtArrowsSize", 14)) or 14)
    local max_distance = tonumber(flag("ExtArrowsMaxDistance", 0)) or 0
    local color = flag_color("ExtArrowsColor", Color3.fromRGB(220, 90, 90))
    local team_check = flag("ExtTeamCheck", true) == true
    local blink_on = flag("ExtArrowsBlink", false) == true
    local blink = 1
    if blink_on then
        blink = 0.35 + 0.65 * (math.sin(now * 6) + 1) / 2
    end
    local show_health = flag("ExtArrowsHealth", true) == true
    local health_top = flag_color("ExtArrowsHealthColor", Color3.fromRGB(120, 200, 130))
    local health_bottom = flag_color("ExtArrowsHealthColor2", Color3.fromRGB(220, 95, 95))
    local health_thickness = math.floor(tonumber(flag("ExtArrowsHealthThickness", 3)) or 3)
    local show_name = flag("ExtArrowsName", true) == true
    local name_size = math.floor(tonumber(flag("ExtArrowsNameSize", 12)) or 12)
    local show_distance = flag("ExtArrowsDistance", true) == true

    local my_char = lp.Character
    local my_hrp = my_char and my_char:FindFirstChild("HumanoidRootPart")

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= lp then
            local char = plr.Character
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            local hum = char and char:FindFirstChildOfClass("Humanoid")
            local e = arrows.entries[plr]

            if not e and hrp and hum and hum.Health > 0 then
                e = arrow_entry_get(plr)
            end

            if e then
                local target = 0
                if hrp and hum and hum.Health > 0 then
                    local skip = team_check and is_teammate(plr)
                    local distance = 0
                    if my_hrp then distance = (hrp.Position - my_hrp.Position).Magnitude end
                    if not skip and (max_distance <= 0 or distance <= max_distance) then
                        local screen_pos, on_screen = cam:WorldToViewportPoint(hrp.Position)
                        if screen_pos.Z > 0 and not on_screen then
                            target = 1
                            local dx, dy = screen_pos.X - cx, screen_pos.Y - cy
                            local length = math.max(math.sqrt(dx * dx + dy * dy), 0.0001)
                            local ux, uy = dx / length, dy / length
                            e.holder.Position = UDim2.fromOffset(cx + ux * radius, cy + uy * radius)
                            e.arrow.Rotation = math.deg(math.atan2(ux, -uy)) + 180

                            if e.size ~= size then
                                e.size = size
                                e.arrow.Size = UDim2.fromOffset(size, size)
                                e.health.Position = UDim2.fromOffset(-(size * 0.5) - 4, 0)
                                e.name_label.Position = UDim2.new(0.5, 0, 0, -(size * 0.5) - 4)
                                e.dist_label.Position = UDim2.new(0.5, 0, 1, (size * 0.5) + 4)
                            end

                            if show_health then
                                local frac = math.clamp(hum.Health / math.max(hum.MaxHealth, 0.0001), 0, 1)
                                if e.thickness ~= health_thickness or e.health_size ~= size then
                                    e.thickness = health_thickness
                                    e.health_size = size
                                    e.health.Size = UDim2.fromOffset(health_thickness, size)
                                end
                                if e.health_top ~= health_top or e.health_bottom ~= health_bottom then
                                    e.health_top = health_top
                                    e.health_bottom = health_bottom
                                    e.fill_gradient.Color = ColorSequence.new(health_top, health_bottom)
                                end
                                e.fill.Size = UDim2.fromScale(1, frac)
                                e.health.Visible = true
                            else
                                e.health.Visible = false
                            end

                            if show_name then
                                e.name_label.TextSize = name_size
                                e.name_label.Visible = true
                            else
                                e.name_label.Visible = false
                            end

                            if show_distance then
                                local meters = math.floor(distance)
                                if e.meters ~= meters then
                                    e.meters = meters
                                    e.dist_label.Text = meters .. "m"
                                end
                                e.dist_label.TextSize = name_size
                                e.dist_label.Visible = true
                            else
                                e.dist_label.Visible = false
                            end
                        end
                    end
                end

                if e.fade ~= target then
                    e.fade = e.fade + (target - e.fade) * smooth
                    if e.fade > 0.996 then
                        e.fade = 1
                    elseif e.fade < 0.004 then
                        e.fade = 0
                    end
                end

                local alpha = e.fade * blink
                if alpha <= 0.004 then
                    if e.visible then
                        e.visible = false
                        e.holder.Visible = false
                    end
                else
                    if not e.visible then
                        e.visible = true
                        e.holder.Visible = true
                    end
                    local fade_tr = 1 - alpha
                    e.arrow.ImageTransparency = fade_tr
                    e.arrow.ImageColor3 = color
                    e.name_label.TextColor3 = Color3.fromRGB(225, 225, 225)
                    e.name_label.TextTransparency = fade_tr
                    e.name_stroke.Transparency = fade_tr
                    e.dist_label.TextColor3 = Color3.fromRGB(200, 200, 200)
                    e.dist_label.TextTransparency = fade_tr
                    e.dist_stroke.Transparency = fade_tr
                    e.health.BackgroundTransparency = fade_tr
                    e.fill.BackgroundTransparency = fade_tr
                    e.health_stroke.Transparency = fade_tr
                end
            end
        end
    end
end

-- ============================================================================
-- 7. MODULE: BOX ESP (players + NPC / boss)   (box math from scorp.lua)
--     Thin Frames per box: black outer line, colored inner line, health bar,
--     name and distance. Static box projects torso up/down; Dynamic wraps
--     the body parts. NPC names are the scorp.lua Military / Events map.
-- ============================================================================
local boxes = { gui = nil, entries = {} }

local function project_point(cam, world_pos)
    local sp = cam:WorldToViewportPoint(world_pos)
    if sp.Z > 0.01 then
        return Vector2.new(sp.X, sp.Y)
    end
    return nil
end

local function box_bounds(cam, char, bound_type)
    if bound_type == "Dynamic" then
        local min_x, min_y = math.huge, math.huge
        local max_x, max_y = -math.huge, -math.huge
        local any = false
        for _, part in ipairs(char:GetChildren()) do
            if part:IsA("BasePart") then
                local name = part.Name
                if name == "Head" or name:find("Torso") or name:find("Arm")
                    or name:find("Hand") or name:find("Leg") or name:find("Foot") then
                    local cf = part.CFrame
                    local size = part.Size
                    local hx, hy, hz = size.X * 0.5, size.Y * 0.5, size.Z * 0.5
                    local corners = {
                        Vector3.new(hx, hy, hz), Vector3.new(-hx, hy, hz),
                        Vector3.new(hx, -hy, hz), Vector3.new(-hx, -hy, hz),
                        Vector3.new(hx, hy, -hz), Vector3.new(-hx, hy, -hz),
                        Vector3.new(hx, -hy, -hz), Vector3.new(-hx, -hy, -hz),
                    }
                    for i = 1, 8 do
                        local sp = project_point(cam, cf * corners[i])
                        if sp then
                            if sp.X < min_x then min_x = sp.X end
                            if sp.Y < min_y then min_y = sp.Y end
                            if sp.X > max_x then max_x = sp.X end
                            if sp.Y > max_y then max_y = sp.Y end
                            any = true
                        end
                    end
                end
            end
        end
        if not any then return nil, nil, false end
        local w = max_x - min_x
        local h = max_y - min_y
        if w < 1 or h < 1 then return nil, nil, false end
        return Vector2.new(min_x, min_y), Vector2.new(w, h), true
    end

    local torso = char:FindFirstChild("HumanoidRootPart")
        or char:FindFirstChild("HumanoidRootPart", true)
        or char:FindFirstChild("UpperTorso")
        or char:FindFirstChild("Torso")
    if not torso then return nil, nil, false end
    local cf = torso.CFrame
    local pos = torso.Position
    local top = project_point(cam, pos + cf.UpVector * 2)
    local bottom = project_point(cam, pos - cf.UpVector * 2.8)
    if not top or not bottom then return nil, nil, false end
    local height = math.abs(bottom.Y - top.Y)
    if height < 1 then return nil, nil, false end
    local width = height / 1.2
    return Vector2.new((top.X + bottom.X) * 0.5 - width * 0.5, math.min(top.Y, bottom.Y)), Vector2.new(width, height), true
end

local function size_box_sides(sides, w, h, t, style)
    if style == "Corner" then
        local cw = math.clamp(w / 3, 6, 25)
        local ch = math.clamp(h / 4, 6, 25)
        sides[1].Position = UDim2.fromOffset(0, 0); sides[1].Size = UDim2.fromOffset(cw, t)
        sides[2].Position = UDim2.fromOffset(0, 0); sides[2].Size = UDim2.fromOffset(t, ch)
        sides[3].Position = UDim2.fromOffset(w - cw, 0); sides[3].Size = UDim2.fromOffset(cw, t)
        sides[4].Position = UDim2.fromOffset(w - t, 0); sides[4].Size = UDim2.fromOffset(t, ch)
        sides[5].Position = UDim2.fromOffset(0, h - t); sides[5].Size = UDim2.fromOffset(cw, t)
        sides[6].Position = UDim2.fromOffset(0, h - ch); sides[6].Size = UDim2.fromOffset(t, ch)
        sides[7].Position = UDim2.fromOffset(w - cw, h - t); sides[7].Size = UDim2.fromOffset(cw, t)
        sides[8].Position = UDim2.fromOffset(w - t, h - ch); sides[8].Size = UDim2.fromOffset(t, ch)
    else
        sides[1].Position = UDim2.fromOffset(0, 0); sides[1].Size = UDim2.fromOffset(w, t)
        sides[2].Position = UDim2.fromOffset(0, 0); sides[2].Size = UDim2.fromOffset(t, h)
        sides[3].Position = UDim2.fromOffset(0, 0); sides[3].Size = UDim2.fromOffset(0, 0)
        sides[4].Position = UDim2.fromOffset(w - t, 0); sides[4].Size = UDim2.fromOffset(t, h)
        sides[5].Position = UDim2.fromOffset(0, h - t); sides[5].Size = UDim2.fromOffset(w, t)
        sides[6].Position = UDim2.fromOffset(0, 0); sides[6].Size = UDim2.fromOffset(0, 0)
        sides[7].Position = UDim2.fromOffset(0, 0); sides[7].Size = UDim2.fromOffset(0, 0)
        sides[8].Position = UDim2.fromOffset(0, 0); sides[8].Size = UDim2.fromOffset(0, 0)
    end
end

local function box_side_set(parent, color)
    local group = Instance.new("Frame")
    group.Name = "\0"
    group.BackgroundTransparency = 1
    group.BorderSizePixel = 0
    group.Size = UDim2.fromScale(1, 1)
    group.Parent = parent
    local sides = {}
    for i = 1, 8 do
        local side = Instance.new("Frame")
        side.Name = "\0"
        side.BorderSizePixel = 0
        side.BackgroundColor3 = color
        side.Parent = group
        sides[i] = side
    end
    return group, sides
end

local function box_esp_entry(char, class)
    if not boxes.gui or not boxes.gui.Parent then
        boxes.gui = new_overlay(998)
    end
    local holder = Instance.new("Frame")
    holder.Name = "\0"
    holder.BackgroundTransparency = 1
    holder.BorderSizePixel = 0
    holder.Visible = false
    holder.Parent = boxes.gui

    local outer_box, outer_sides = box_side_set(holder, Color3.new(0, 0, 0))
    local inner_box, inner_sides = box_side_set(holder, Color3.new(1, 1, 1))

    local health_back = Instance.new("Frame")
    health_back.Name = "\0"
    health_back.BackgroundColor3 = Color3.new(0, 0, 0)
    health_back.BorderSizePixel = 0
    health_back.Parent = holder

    local health_inner = Instance.new("Frame")
    health_inner.Name = "\0"
    health_inner.BackgroundColor3 = Color3.fromRGB(35, 35, 35)
    health_inner.BorderSizePixel = 0
    health_inner.Parent = health_back

    local health_fill = Instance.new("Frame")
    health_fill.Name = "\0"
    health_fill.AnchorPoint = Vector2.new(0, 1)
    health_fill.Position = UDim2.fromScale(0, 1)
    health_fill.Size = UDim2.fromScale(1, 1)
    health_fill.BackgroundColor3 = Color3.new(1, 1, 1)
    health_fill.BorderSizePixel = 0
    health_fill.Parent = health_inner

    local health_gradient = Instance.new("UIGradient")
    health_gradient.Rotation = 90
    health_gradient.Color = ColorSequence.new(Color3.fromRGB(120, 210, 120), Color3.fromRGB(220, 70, 70))
    health_gradient.Parent = health_fill

    local function make_text()
        local label = Instance.new("TextLabel")
        label.Name = "\0"
        label.BackgroundTransparency = 1
        label.FontFace = ARROW_FONT
        label.TextSize = 11
        label.TextColor3 = Color3.new(1, 1, 1)
        label.TextStrokeColor3 = Color3.fromRGB(15, 15, 15)
        label.TextStrokeTransparency = 0
        label.TextXAlignment = Enum.TextXAlignment.Center
        label.TextYAlignment = Enum.TextYAlignment.Center
        label.Text = ""
        label.Parent = holder
        return label
    end

    local e = {
        char = char,
        class = class,
        holder = holder,
        outer_box = outer_box,
        outer_sides = outer_sides,
        inner_box = inner_box,
        inner_sides = inner_sides,
        health_back = health_back,
        health_inner = health_inner,
        health_fill = health_fill,
        name_text = make_text(),
        dist_text = make_text(),
    }
    boxes.entries[char] = e
    return e
end

local function box_esp_destroy(char)
    local e = boxes.entries[char]
    if e then
        boxes.entries[char] = nil
        pcall(function() e.holder:Destroy() end)
    end
end

local function box_esp_render(char, class, cam, color, health_frac, distance, display_name)
    local e = boxes.entries[char]
    if not e or e.class ~= class then
        if e then box_esp_destroy(char) end
        e = box_esp_entry(char, class)
    end
    local style = flag("ExtBoxesStyle", "Full")
    local pos, size, ok = box_bounds(cam, char, style)
    if not ok then
        e.holder.Visible = false
        return
    end

    local outline = 1
    local bar_w = 4
    local gap = 4
    local reserved_left = bar_w + gap + outline

    e.holder.Position = UDim2.fromOffset(math.floor(pos.X - reserved_left), math.floor(pos.Y))
    e.holder.Visible = true

    e.outer_box.Position = UDim2.fromOffset(-outline, -outline)
    e.outer_box.Size = UDim2.fromOffset(size.X + outline * 2, size.Y + outline * 2)
    size_box_sides(e.outer_sides, size.X + outline * 2, size.Y + outline * 2, outline, style)

    e.inner_box.Position = UDim2.fromOffset(0, 0)
    e.inner_box.Size = UDim2.fromOffset(size.X, size.Y)
    size_box_sides(e.inner_sides, size.X, size.Y, 1.5, style)
    for i = 1, 8 do
        e.inner_sides[i].BackgroundColor3 = color
    end

    local label_w = math.max(size.X, 96)
    local label_x = reserved_left + (size.X - label_w) * 0.5
    e.name_text.Position = UDim2.fromOffset(label_x, -16)
    e.name_text.Size = UDim2.fromOffset(label_w, 14)
    e.name_text.Text = display_name
    e.name_text.Visible = flag("ExtBoxesName", true) == true

    e.dist_text.Position = UDim2.fromOffset(label_x, size.Y + 4)
    e.dist_text.Size = UDim2.fromOffset(label_w, 14)
    e.dist_text.Text = tostring(math.floor(distance + 0.5)) .. "m"
    e.dist_text.Visible = flag("ExtBoxesDistance", true) == true

    e.health_back.Visible = flag("ExtBoxesHealth", true) == true
    e.health_back.Position = UDim2.fromOffset(0, 0)
    e.health_back.Size = UDim2.fromOffset(bar_w, size.Y)
    e.health_inner.Position = UDim2.fromOffset(1, 1)
    e.health_inner.Size = UDim2.fromOffset(bar_w - 2, math.max(size.Y - 2, 1))
    e.health_fill.Size = UDim2.fromScale(1, math.clamp(health_frac or 1, 0, 1))
end

local NPC_TYPES = {
    Brutus = "Boss", Bruno = "Boss", BTR = "Boss", Boris = "Boss",
    Soldier = "AI", MilitaryHitbox = "AI",
}
local npc_esp = { models = {}, next_scan = 0 }

local function refresh_npcs(force)
    local now = os.clock()
    if not force and now < npc_esp.next_scan then return end
    npc_esp.next_scan = now + 0.5
    local found = {}
    local function add_model(model)
        if model and model:IsA("Model") and NPC_TYPES[model.Name] then
            found[model] = NPC_TYPES[model.Name]
        end
    end
    pcall(function()
        local military = Workspace:FindFirstChild("Military")
        if military then
            for _, child in ipairs(military:GetChildren()) do
                if child:IsA("Model") then
                    add_model(child)
                else
                    for _, model in ipairs(child:GetChildren()) do add_model(model) end
                end
            end
        end
        local events = Workspace:FindFirstChild("Events")
        if events then
            for _, obj in ipairs(events:GetChildren()) do
                if obj.Name == "BTR" then add_model(obj) end
            end
        end
        local animals = Workspace:FindFirstChild("Animals")
        local visuals = animals and animals:FindFirstChild("MilitaryVisuals")
        if visuals then
            for _, model in ipairs(visuals:GetChildren()) do add_model(model) end
        end
    end)
    npc_esp.models = found
end

local function boxes_update()
    local player_on = flag("ExtBoxESP", false) == true
    local npc_on = flag("ExtNpcESP", false) == true
    if not player_on and not npc_on then
        if next(boxes.entries) ~= nil then
            for char, _ in pairs(boxes.entries) do box_esp_destroy(char) end
        end
        return
    end
    local cam = Workspace.CurrentCamera
    if not cam then return end
    local cam_pos = cam.CFrame.Position
    local used = {}
    local team_check = flag("ExtTeamCheck", true) == true

    if player_on then
        local max_distance = tonumber(flag("ExtBoxesMaxDistance", 1500)) or 1500
        local enemy_color = flag_color("ExtBoxesEnemyColor", Color3.fromRGB(220, 80, 80))
        local team_color = flag_color("ExtBoxesTeamColor", Color3.fromRGB(90, 200, 120))
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= lp then
                local char = plr.Character
                local hrp = char and char:FindFirstChild("HumanoidRootPart")
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                if char and hrp and hum and hum.Health > 0 then
                    local teammate = is_teammate(plr)
                    local distance = (cam_pos - hrp.Position).Magnitude
                    if not (team_check and teammate) and (max_distance <= 0 or distance <= max_distance) then
                        box_esp_render(char, "Player", cam, teammate and team_color or enemy_color,
                            hum.Health / math.max(hum.MaxHealth, 0.001), distance, plr.Name)
                        used[char] = true
                    end
                end
            end
        end
    end

    if npc_on then
        refresh_npcs(false)
        local max_distance = tonumber(flag("ExtNpcMaxDistance", 1200)) or 1200
        local boss_color = flag_color("ExtNpcBossColor", Color3.fromRGB(180, 110, 255))
        local ai_color = flag_color("ExtNpcAIColor", Color3.fromRGB(255, 170, 80))
        for model, class in pairs(npc_esp.models) do
            if model.Parent then
                local hrp = model:FindFirstChild("HumanoidRootPart") or model:FindFirstChild("HumanoidRootPart", true)
                if hrp and hrp.Position.Y > -1000 and model:GetAttribute("Loaded") ~= false then
                    local distance = (cam_pos - hrp.Position).Magnitude
                    if max_distance <= 0 or distance <= max_distance then
                        local frac = 1
                        local hum = model:FindFirstChildOfClass("Humanoid")
                        if hum and hum.MaxHealth > 0 then
                            frac = hum.Health / hum.MaxHealth
                        else
                            local hp = model:GetAttribute("Health")
                            local mhp = model:GetAttribute("MaxHealth")
                            if type(hp) == "number" and type(mhp) == "number" and mhp > 0 then
                                frac = hp / mhp
                            end
                        end
                        box_esp_render(model, class, cam, class == "Boss" and boss_color or ai_color, frac, distance, model.Name)
                        used[model] = true
                    end
                end
            end
        end
    end

    for char, _ in pairs(boxes.entries) do
        if not used[char] then box_esp_destroy(char) end
    end
end

-- ============================================================================
-- 8. MODULE: WORLD ESP (resource nodes, containers, drops)   (scorp.lua map)
--     Text labels over Nodes / Bases / Drops; names are normalised the same
--     way as scorp.lua so "Iron_Node", "MetalNode", "Stone Node" all match.
-- ============================================================================
local NODE_FLAG_MAP = {
    Stone = "Stone", StoneNode = "Stone", Stone_Node = "Stone", ["Stone Node"] = "Stone",
    Metal = "Metal", MetalNode = "Metal", Metal_Node = "Metal", ["Metal Node"] = "Metal",
    Iron = "Metal", IronNode = "Metal", Iron_Node = "Metal", ["Iron Node"] = "Metal",
    IronOre = "Metal", Iron_Ore = "Metal", ["Iron Ore"] = "Metal",
    Phosphate = "Phosphate", PhosphateNode = "Phosphate", Phosphate_Node = "Phosphate", ["Phosphate Node"] = "Phosphate",
    PhosphateOre = "Phosphate", Phosphate_Ore = "Phosphate", ["Phosphate Ore"] = "Phosphate",
}
local BASE_FLAG_MAP = {
    ["Care Package"] = "Care Package", CarePackage = "Care Package", Care_Package = "Care Package",
    ["Body Bag"] = "Body Bag", BodyBag = "Body Bag", Body_Bag = "Body Bag", Corpse = "Body Bag",
    ["Salvaged Flycopter"] = "Salvaged Flycopter", SalvagedFlycopter = "Salvaged Flycopter",
    Salvaged_Flycopter = "Salvaged Flycopter", Flycopter = "Salvaged Flycopter",
    ["Auto Turret"] = "Auto Turret", AutoTurret = "Auto Turret", Auto_Turret = "Auto Turret",
    ["Shotgun Turret"] = "Shotgun Turret", ShotgunTurret = "Shotgun Turret", Shotgun_Turret = "Shotgun Turret",
    ["Timed Crate"] = "Care Package", TimedCrate = "Care Package", Sleeper = "Body Bag",
}
local function normalize_name(name)
    return string.lower(string.gsub(string.gsub(name, "%s+", ""), "_", ""))
end
local BASE_FLAG_MAP_LOWER = {}
for k, v in pairs(BASE_FLAG_MAP) do BASE_FLAG_MAP_LOWER[normalize_name(k)] = v end

local function get_node_flag(name)
    if type(name) ~= "string" then return nil end
    if NODE_FLAG_MAP[name] then return NODE_FLAG_MAP[name] end
    local base = name:gsub("_Node$", ""):gsub("Node$", ""):gsub("_Ore$", ""):gsub("Ore$", ""):gsub("%s+", ""):gsub("_", "")
    return NODE_FLAG_MAP[base]
end

local function get_base_flag(name)
    if type(name) ~= "string" then return nil end
    if BASE_FLAG_MAP[name] then return BASE_FLAG_MAP[name] end
    if name:match("'s [Bb]ody$") then return "Body Bag" end
    return BASE_FLAG_MAP_LOWER[normalize_name(name)]
end

local world_esp = { gui = nil, entries = {}, next_scan = 0 }

local function world_label_get(obj)
    local e = world_esp.entries[obj]
    if e then return e end
    if not world_esp.gui or not world_esp.gui.Parent then
        world_esp.gui = new_overlay(997)
    end
    local label, stroke = make_overlay_label(world_esp.gui, Vector2.new(0.5, 0.5), Enum.TextYAlignment.Center)
    label.TextSize = 12
    e = { label = label, stroke = stroke, display = "", category = "resource", text_cache = "" }
    world_esp.entries[obj] = e
    return e
end

local function world_scan()
    local seen = {}
    local count = 0
    local function add(obj, display, category)
        if not obj or not obj.Parent or seen[obj] or count >= 320 then return end
        seen[obj] = true
        local e = world_label_get(obj)
        e.display = display
        e.category = category
        count = count + 1
    end
    pcall(function()
        local nodes = Workspace:FindFirstChild("Nodes")
        if nodes then
            for _, d in ipairs(nodes:GetDescendants()) do
                if d:IsA("Model") or d:IsA("BasePart") then
                    local flag_name = get_node_flag(d.Name)
                    if flag_name then
                        add(d, flag_name == "Metal" and "Iron" or flag_name, "resource")
                    end
                end
            end
        end
        local bases = Workspace:FindFirstChild("Bases")
        if bases then
            for _, d in ipairs(bases:GetDescendants()) do
                if d:IsA("Model") or d:IsA("BasePart") then
                    local flag_name = get_base_flag(d.Name)
                    if flag_name then add(d, flag_name, "container") end
                end
            end
        end
        local drops = Workspace:FindFirstChild("Drops")
        if drops then
            for _, d in ipairs(drops:GetChildren()) do
                if d:IsA("Model") or d:IsA("BasePart") then
                    local name = string.gsub(d.Name, "_", " ")
                    if #name > 26 then name = string.sub(name, 1, 26) .. "..." end
                    add(d, name, "drop")
                end
            end
        end
        for _, d in ipairs(Workspace:GetChildren()) do
            if d:IsA("Model") and (d.Name:match("_Node$") or d.Name:match("Node$")) then
                local flag_name = get_node_flag(d.Name)
                if flag_name then
                    add(d, flag_name == "Metal" and "Iron" or flag_name, "resource")
                end
            end
        end
    end)
    for obj, e in pairs(world_esp.entries) do
        if not seen[obj] then
            world_esp.entries[obj] = nil
            pcall(function() e.label:Destroy() end)
        end
    end
end

local function world_position(obj)
    if obj:IsA("BasePart") then return obj.Position end
    local ok, pivot = pcall(function() return obj:GetPivot().Position end)
    if ok and pivot then return pivot end
    local primary = obj.PrimaryPart
    return primary and primary.Position or nil
end

local function world_update()
    local enabled = flag("ExtWorldESP", false) == true
    if not enabled then
        if world_esp.gui and world_esp.gui.Enabled then world_esp.gui.Enabled = false end
        return
    end
    local cam = Workspace.CurrentCamera
    if not cam then return end
    if not world_esp.gui or not world_esp.gui.Parent then
        world_esp.gui = new_overlay(997)
    end
    if not world_esp.gui.Enabled then world_esp.gui.Enabled = true end
    local now = os.clock()
    if now >= world_esp.next_scan then
        world_esp.next_scan = now + 0.75
        world_scan()
    end

    local show_res = flag("ExtWorldResources", true) == true
    local show_con = flag("ExtWorldContainers", true) == true
    local show_drop = flag("ExtWorldDrops", true) == true
    local max_distance = tonumber(flag("ExtWorldMaxDistance", 800)) or 800
    local show_distance = flag("ExtWorldShowDistance", true) == true
    local res_color = flag_color("ExtWorldResourceColor", Color3.fromRGB(170, 220, 130))
    local con_color = flag_color("ExtWorldContainerColor", Color3.fromRGB(240, 200, 90))
    local drop_color = flag_color("ExtWorldDropColor", Color3.fromRGB(150, 200, 255))
    local cam_pos = cam.CFrame.Position
    local vp = cam.ViewportSize

    for obj, e in pairs(world_esp.entries) do
        local cat = e.category
        local cat_on = (cat == "resource" and show_res) or (cat == "container" and show_con) or (cat == "drop" and show_drop)
        local pos = (cat_on and obj.Parent) and world_position(obj) or nil
        local shown = false
        if pos then
            local distance = (cam_pos - pos).Magnitude
            if max_distance <= 0 or distance <= max_distance then
                local sp = cam:WorldToViewportPoint(pos)
                if sp.Z > 0.01 and sp.X >= -80 and sp.X <= vp.X + 80 and sp.Y >= -60 and sp.Y <= vp.Y + 60 then
                    local text = show_distance and (e.display .. "  " .. tostring(math.floor(distance + 0.5)) .. "m") or e.display
                    if e.text_cache ~= text then
                        e.text_cache = text
                        e.label.Text = text
                    end
                    e.label.Position = UDim2.fromOffset(sp.X, sp.Y)
                    e.label.Visible = true
                    local color = res_color
                    if cat == "container" then color = con_color elseif cat == "drop" then color = drop_color end
                    if e.label.TextColor3 ~= color then e.label.TextColor3 = color end
                    shown = true
                end
            end
        end
        if not shown and e.label.Visible then e.label.Visible = false end
    end
end

-- ============================================================================
-- 9. MODULE: TRACERS   (ported from 7xtntwv.txt, screen "Line" style)
--    Line from the tracer origin (bottom centre / screen centre) to every
--    visible player, gradient color, UIGradient along the line.
-- ============================================================================
local tracers = { gui = nil, entries = {} }

local function tracer_entry_get(player)
    local e = tracers.entries[player]
    if e then return e end
    if not tracers.gui or not tracers.gui.Parent then
        tracers.gui = new_overlay(999)
    end
    local line = Instance.new("Frame")
    line.Name = "\0"
    line.AnchorPoint = Vector2.new(0, 0.5)
    line.BorderSizePixel = 0
    line.BackgroundColor3 = Color3.new(1, 1, 1)
    line.Visible = false
    line.ZIndex = 1
    line.Parent = tracers.gui
    local gradient = Instance.new("UIGradient")
    gradient.Parent = line
    e = { line = line, gradient = gradient }
    tracers.entries[player] = e
    return e
end

local function tracers_update()
    local enabled = flag("ExtTracers", false) == true
    if not enabled then
        for _, e in pairs(tracers.entries) do
            if e.line.Visible then e.line.Visible = false end
        end
        return
    end
    local cam = Workspace.CurrentCamera
    if not cam then return end
    local vp = cam.ViewportSize
    local origin_mode = flag("ExtTracersOrigin", "Bottom")
    local ox, oy = vp.X * 0.5, vp.Y
    if origin_mode == "Center" then oy = vp.Y * 0.5 end

    local color_a = flag_color("ExtTracersColor", Color3.fromRGB(166, 147, 243))
    local color_b = flag_color("ExtTracersColorEnd", color_a)
    local gradient_on = flag("ExtTracersGradient", true) == true
    local thickness = tonumber(flag("ExtTracersThickness", 1)) or 1
    local max_distance = tonumber(flag("ExtTracersDistance", 0)) or 0
    local team_check = flag("ExtTeamCheck", true) == true

    local my_char = lp.Character
    local my_hrp = my_char and my_char:FindFirstChild("HumanoidRootPart")
    local used = {}

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= lp and not (team_check and is_teammate(plr)) then
            local char = plr.Character
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            local hum = char and char:FindFirstChildOfClass("Humanoid")
            local head = char and char:FindFirstChild("Head")
            if hrp and hum and hum.Health > 0 then
                local distance = 0
                if my_hrp then distance = (hrp.Position - my_hrp.Position).Magnitude end
                if max_distance <= 0 or distance <= max_distance then
                    local target_pos = (head and head.Position) or hrp.Position
                    local screen_pos, on_screen = cam:WorldToViewportPoint(target_pos)
                    if screen_pos.Z > 0 and on_screen then
                        local dx, dy = screen_pos.X - ox, screen_pos.Y - oy
                        local length = math.sqrt(dx * dx + dy * dy)
                        if length >= 1 then
                            local e = tracer_entry_get(plr)
                            e.line.Visible = true
                            e.line.Position = UDim2.fromOffset(ox, oy)
                            e.line.Size = UDim2.fromOffset(length, thickness)
                            e.line.Rotation = math.deg(math.atan2(dy, dx))
                            e.line.BackgroundColor3 = color_a
                            if gradient_on and color_a ~= color_b then
                                e.gradient.Color = ColorSequence.new(color_a, color_b)
                            else
                                e.gradient.Color = ColorSequence.new(color_a)
                            end
                            used[plr] = true
                        end
                    end
                end
            end
        end
    end

    for plr, e in pairs(tracers.entries) do
        if not used[plr] and e.line.Visible then e.line.Visible = false end
    end
end

-- ============================================================================
-- 10. MODULE: CROSSHAIR   (s18mkkb base + scorp.lua presets / spin / outline)
--    Eight line Frames with a black backing Frame each, plus a center dot.
--    Presets: Cross, Circle, Hexagram, Star of David, Dot, Custom.
-- ============================================================================
local crosshair = { gui = nil, outlines = {}, lines = {}, dot_outline = nil, dot = nil, rotation = 0 }

local function crosshair_create()
    if crosshair.gui and crosshair.gui.Parent then return end
    local gui = new_overlay(1001)
    crosshair.gui = gui
    crosshair.outlines = {}
    crosshair.lines = {}
    for i = 1, 8 do
        local outline = Instance.new("Frame")
        outline.Name = "\0"
        outline.AnchorPoint = Vector2.new(0.5, 0.5)
        outline.BorderSizePixel = 0
        outline.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
        outline.Visible = false
        outline.ZIndex = 1
        outline.Parent = gui
        crosshair.outlines[i] = outline

        local line = Instance.new("Frame")
        line.Name = "\0"
        line.AnchorPoint = Vector2.new(0.5, 0.5)
        line.BorderSizePixel = 0
        line.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
        line.Visible = false
        line.ZIndex = 2
        line.Parent = gui
        crosshair.lines[i] = line
    end
    local dot_outline = Instance.new("Frame")
    dot_outline.Name = "\0"
    dot_outline.AnchorPoint = Vector2.new(0.5, 0.5)
    dot_outline.BorderSizePixel = 0
    dot_outline.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
    dot_outline.Visible = false
    dot_outline.ZIndex = 3
    dot_outline.Parent = gui
    crosshair.dot_outline = dot_outline

    local dot = Instance.new("Frame")
    dot.Name = "\0"
    dot.AnchorPoint = Vector2.new(0.5, 0.5)
    dot.BorderSizePixel = 0
    dot.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
    dot.Visible = false
    dot.ZIndex = 4
    dot.Parent = gui
    crosshair.dot = dot
end

local function crosshair_update(dt)
    local enabled = flag("ExtCrosshair", false) == true
    if not enabled then
        if crosshair.gui and crosshair.gui.Enabled then crosshair.gui.Enabled = false end
        return
    end
    crosshair_create()
    local gui = crosshair.gui
    if not gui.Enabled then gui.Enabled = true end
    local cam = Workspace.CurrentCamera
    if not cam then return end
    local vp = cam.ViewportSize
    local center = Vector2.new(vp.X * 0.5, vp.Y * 0.5)
    if flag("ExtCrosshairPosition", "Center") == "Mouse" then
        local m = UserInputService:GetMouseLocation()
        center = Vector2.new(m.X, m.Y)
    end

    local spin_on = flag("ExtCrosshairSpin", false) == true
    local spin_speed = tonumber(flag("ExtCrosshairSpinSpeed", 1)) or 1
    if spin_on then
        crosshair.rotation = (crosshair.rotation + spin_speed * (dt or 0) * 60) % 360
    else
        crosshair.rotation = 0
    end
    local spin = crosshair.rotation

    local preset = flag("ExtCrosshairPreset", "Cross")
    local color = flag_color("ExtCrosshairColor", Color3.fromRGB(255, 255, 255))
    local transp = math.clamp(tonumber(flag("ExtCrosshairTransparency", 0)) or 0, 0, 1)
    local outline_on = flag("ExtCrosshairOutline", true) == true
    local outline_color = flag_color("ExtCrosshairOutlineColor", Color3.fromRGB(0, 0, 0))
    local sides = math.clamp(math.floor(tonumber(flag("ExtCrosshairSides", 4)) or 4), 1, 8)
    local len = math.max(tonumber(flag("ExtCrosshairLength", 8)) or 8, 1)
    local wid = math.max(tonumber(flag("ExtCrosshairThickness", 2)) or 2, 1)
    local gap = math.max(tonumber(flag("ExtCrosshairGap", 5)) or 5, 0)
    local dot_size = math.max(tonumber(flag("ExtCrosshairDotSize", 2)) or 2, 1)

    local function set_line(i, cx, cy, w, h, angle, visible)
        local line = crosshair.lines[i]
        local outline = crosshair.outlines[i]
        if not line or not outline then return end
        if not visible then
            line.Visible = false
            outline.Visible = false
            return
        end
        line.Visible = true
        line.Size = UDim2.fromOffset(w, h)
        line.Position = UDim2.fromOffset(cx, cy)
        line.Rotation = angle
        line.BackgroundColor3 = color
        line.BackgroundTransparency = transp
        outline.Visible = outline_on
        if outline_on then
            outline.Size = UDim2.fromOffset(w + 2, h + 2)
            outline.Position = UDim2.fromOffset(cx, cy)
            outline.Rotation = angle
            outline.BackgroundColor3 = outline_color
            outline.BackgroundTransparency = transp
        end
    end

    local show_dot = (preset == "Dot") or flag("ExtCrosshairDot", false) == true
    local dot = crosshair.dot
    local dot_outline = crosshair.dot_outline
    dot.Visible = show_dot
    dot_outline.Visible = show_dot and outline_on
    if show_dot then
        dot.Size = UDim2.fromOffset(dot_size, dot_size)
        dot.Position = UDim2.fromOffset(center.X, center.Y)
        dot.BackgroundColor3 = color
        dot.BackgroundTransparency = transp
        dot_outline.Size = UDim2.fromOffset(dot_size + 2, dot_size + 2)
        dot_outline.Position = UDim2.fromOffset(center.X, center.Y)
        dot_outline.BackgroundColor3 = outline_color
        dot_outline.BackgroundTransparency = transp
    end

    if preset == "Dot" then
        for i = 1, 8 do set_line(i, 0, 0, 0, 0, 0, false) end
        return
    end

    if preset == "Star of David" then
        local radius = len + gap
        local thick = wid
        local points = {
            { x = 0, y = -radius }, { x = radius * 0.866, y = radius * 0.5 }, { x = -radius * 0.866, y = radius * 0.5 },
            { x = 0, y = radius }, { x = -radius * 0.866, y = -radius * 0.5 }, { x = radius * 0.866, y = -radius * 0.5 },
        }
        local segments = { { 1, 2 }, { 2, 3 }, { 3, 1 }, { 4, 5 }, { 5, 6 }, { 6, 4 } }
        for i = 1, 6 do
            local seg = segments[i]
            local p1, p2 = points[seg[1]], points[seg[2]]
            local dx, dy = p2.x - p1.x, p2.y - p1.y
            local dist = math.sqrt(dx * dx + dy * dy)
            local angle = math.deg(math.atan2(dy, dx)) + spin
            local mx, my = (p1.x + p2.x) * 0.5, (p1.y + p2.y) * 0.5
            if spin ~= 0 then
                local sr, cr = math.sin(math.rad(spin)), math.cos(math.rad(spin))
                mx, my = mx * cr - my * sr, mx * sr + my * cr
            end
            set_line(i, center.X + mx, center.Y + my, dist, thick, angle, true)
        end
        for i = 7, 8 do set_line(i, 0, 0, 0, 0, 0, false) end
        return
    end

    if preset == "Cross" then
        sides = 4
    elseif preset == "Hexagram" then
        sides = 6
    elseif preset == "Circle" then
        sides = 8
    end

    for i = 1, 8 do
        if i <= sides then
            local angle_deg = -90 + ((i - 1) * (360 / sides)) + spin
            local rad = math.rad(angle_deg)
            local dist = gap + len * 0.5
            local cx = center.X + math.cos(rad) * dist
            local cy = center.Y + math.sin(rad) * dist
            set_line(i, cx, cy, len, wid, angle_deg, true)
        else
            set_line(i, 0, 0, 0, 0, 0, false)
        end
    end
end

-- ============================================================================
-- 11. MODULE: HIT SOUNDS + HIT MARKER + HIT TRACERS
--    Hooked: VFXModule.CreateBlood and VFXModule.CreateHole. A call whose
--    traceback has no "function HitVFX" and whose target is a character / AI
--    hitbox is our own bullet. A 40 ms debounce collapses Blood+Hole pairs.
--    Sound presets and character-hit check are ported from scorp.lua.
-- ============================================================================
local HIT_TRACEBACK_MARK = "function HitVFX"

local HITSOUNDS = {
    Cod = { custom = true, vol = 1, pitch = 1 },
    Minecraft = { id = "73369656122118", vol = 1, pitch = 1 },
    ["Minecraft Bow"] = { id = "72656167409567", vol = 1, pitch = 1 },
    ["Minecraft XP"] = { id = "101023147710668", vol = 1, pitch = 1 },
    ["Minecraft Drop"] = { id = "90752223133261", vol = 1, pitch = 1 },
    ["CSGO Headshot"] = { id = "93671116663771", vol = 1, pitch = 1 },
    ["CSGO Kill"] = { id = "7269900245", vol = 1, pitch = 1 },
    ["Rust Headshot"] = { id = "127036469955037", vol = 1, pitch = 1 },
    ["Fortnite Headshot"] = { id = "136947670419465", vol = 1, pitch = 1 },
    Telegram = { id = "6696469190", vol = 1, pitch = 1 },
    Gamesense = { id = "4817809188", vol = 1, pitch = 1 },
    Primordial = { id = "97511223764004", vol = 1, pitch = 1 },
}
local HITSOUND_NAMES = {
    "Cod", "Minecraft", "Minecraft Bow", "Minecraft XP", "Minecraft Drop",
    "CSGO Headshot", "CSGO Kill", "Rust Headshot", "Fortnite Headshot",
    "Telegram", "Gamesense", "Primordial",
}

local hit_sound = { custom_asset = nil, custom_tried = false, pools = {} }

local function decode_base64(b64)
    local decoder = nil
    if type(crypt) == "table" then
        if type(crypt.base64) == "table" and type(crypt.base64.decode) == "function" then
            decoder = crypt.base64.decode
        elseif type(crypt.base64decode) == "function" then
            decoder = crypt.base64decode
        end
    end
    if not decoder and type(syn) == "table" and type(syn.crypt) == "table"
        and type(syn.crypt.base64) == "table" and type(syn.crypt.base64.decode) == "function" then
        decoder = syn.crypt.base64.decode
    end
    if not decoder and type(base64) == "table" and type(base64.decode) == "function" then
        decoder = base64.decode
    end
    if type(decoder) ~= "function" then return nil end
    local ok, data = pcall(decoder, b64)
    if ok and type(data) == "string" then return data end
    return nil
end

local function get_custom_asset(path, b64, fallback)
    local ok, asset = pcall(function()
        local data = decode_base64(b64)
        assert(type(data) == "string", "no base64 decoder")
        if type(isfolder) == "function" and not isfolder("fallen_ext") then makefolder("fallen_ext") end
        if type(isfile) ~= "function" or not isfile(path) then
            writefile(path, data)
        end
        local getasset = (type(getsynasset) == "function" and getsynasset) or getcustomasset
        assert(type(getasset) == "function", "no custom asset api")
        local res = getasset(path)
        assert(type(res) == "string" and #res > 0, "empty asset path")
        return res
    end)
    if ok and type(asset) == "string" then return asset end
    return fallback
end

local function prepare_cod_sound()
    if hit_sound.custom_tried then return hit_sound.custom_asset end
    hit_sound.custom_tried = true
    hit_sound.custom_asset = get_custom_asset("fallen_ext/hitsound_cod.mp3", "SUQzAwAAAAAARVRQRTEAAAAKAAAAU2FsdmF0b3JlVENPTgAAAAYAAABPdGhlclRYWFgAAAAXAAAAU29mdHdhcmUATGF2ZjU3LjgzLjEwMP/7kMQAAAAAAAAAAAAAAAAAAAAAAFhpbmcAAAAPAAAAAwAABu0AnZ2dnZ2dnZ2dnZ2dnZ2dnZ2dnZ2dnZ2dnZ2dnZ2dnZ2d7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs////////////////////////////////////////////AAAAUExBTUUzLjEwMAS5AAAAAAAAAAAVICQGkUEAAeAAAAbtyaACzwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAP/70MQAAAnM90/0EoAj/DMwfzeEQGdneKmJn8AkAAeAAAIAx5AkA5zud+c5znO+c/nOf/n6nD7iABgcXP8mv//6nPIHw+d/0IQnQ6BwAAADjhGHyhzygJg+H854gBB3KBgSAhuPVRW5tJVtDok2VUWQEUWkwDgY4B2OGkjAQJGcugEBY0OmaDhEOg4DHAAICA43MFJQMQGBDBegRIS3IhP0wBKxnEIUNORjBBmKAB3LbtxZxEfGojBg5kFy98IR3fcGlxipSOO9DsOROuXebst6McfyTMkb+vNwxep93oxVkKm+Fi2XweF7pZLJunU0bypyl7DGUpvNvcsRSPy8UEjRLJPUxnc30ft9Hkp7+NnKevbqxjn597Y1zDkEyqHIW7FLbl92WU9PHI3aws2MMKGvD8o5YnJizZ1YsZ/37d6OTjl27fKens59x7/aSpEqsnuWb9rmofln/+lD4Yf/upSJxAomRERHVKY1dEi+OoVhIQmuoIAQqkS5FABs4wQJkrjiwE4K4wJwSArbEiymIOfIfKfW6IAQwjsZRLRizes6j0VBJFNDGCzDEMs3cKaziScamRfdJHGH3Xh1H5lTvwI7MDuij6pi/yRtNWi8hfWZsP9AMffqumDEn6Zjuze7nSU16vdjOMNzMxI0MYk0tFWtTUvZRL7NN3leW8yt95uzyq3ZdTkyluTlVo1GsqlNrC/yrWx7SxDcolcopr8HWZvT9NKdK3MtllkolVHXh6mrdvY42dWbk9rOlt1aDOW9xpbe9VLNRwZl/WU4Q1PTUWlspww+tisiLFb///+Wys7qyqQ7d40HUERpYW2TCakraZBoaspColhljJhONTSprS7gWo08FCwssMws1/+qioqKiosxQsLCx1rakioqKmqSLCwsLNeqt7MLCwsLLyoqKioqKs18MULCxJoqKiq1DKqqq+3/////DLX8qKiofOKhyHoqoiUDQd5YO+oGQCCowGjuIgZqTEFNRTMuMTAwqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqTEFNRTMuMTAwqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqr/+5DE8AAfQZt/+awAghkl6f+wgACqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqr/+xDE1gPAAAGkAAAAIAAANIAAAASqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqg==", "rbxassetid://73369656122118")
    return hit_sound.custom_asset
end

local function play_hitsound()
    local name = flag("ExtHitsound", "Cod")
    local entry = HITSOUNDS[name]
    if not entry then
        name = "Cod"
        entry = HITSOUNDS.Cod
    end
    local pool = hit_sound.pools[name]
    if not pool then
        local sound_id = entry.id and ("rbxassetid://" .. entry.id) or prepare_cod_sound()
        if not sound_id then return end
        pool = { sounds = {}, index = 1 }
        for i = 1, 6 do
            local s = Instance.new("Sound")
            s.SoundId = sound_id
            s.PlaybackSpeed = entry.pitch or 1
            s.Parent = svc("SoundService")
            pool.sounds[i] = s
        end
        hit_sound.pools[name] = pool
    end
    local s = pool.sounds[pool.index]
    pool.index = (pool.index % #pool.sounds) + 1
    if not s or not s.Parent then return end
    s.Volume = math.clamp((entry.vol or 1) * (tonumber(flag("ExtHitsoundVolume", 0.5)) or 0.5), 0, 10)
    s.PlaybackSpeed = entry.pitch or 1
    s.TimePosition = 0
    s:Play()
end

local function destroy_hitsounds()
    for _, pool in pairs(hit_sound.pools) do
        for i = 1, #pool.sounds do
            pcall(function() pool.sounds[i]:Destroy() end)
        end
    end
    hit_sound.pools = {}
end

local hit_marker = { gui = nil, label = nil, token = 0 }

local function show_hitmarker()
    if not hit_marker.gui or not hit_marker.gui.Parent then
        local gui = new_overlay(1002)
        local label = Instance.new("TextLabel")
        label.Name = "\0"
        label.AnchorPoint = Vector2.new(0.5, 0.5)
        label.Position = UDim2.new(0.5, 0, 0.5, 38)
        label.Size = UDim2.fromOffset(120, 22)
        label.BackgroundTransparency = 1
        label.FontFace = ARROW_FONT
        label.Text = "Hit"
        label.TextSize = 18
        label.TextColor3 = Color3.new(1, 1, 1)
        label.TextStrokeColor3 = Color3.fromRGB(10, 10, 10)
        label.TextStrokeTransparency = 0
        label.Visible = false
        label.Parent = gui
        hit_marker.gui = gui
        hit_marker.label = label
    end
    local label = hit_marker.label
    label.TextColor3 = flag_color("ExtHitMarkerColor", Color3.fromRGB(255, 255, 255))
    label.Visible = true
    hit_marker.token = hit_marker.token + 1
    local token = hit_marker.token
    task.delay(0.35, function()
        if hit_marker.token == token and hit_marker.label then
            hit_marker.label.Visible = false
        end
    end)
end

local function spawn_hit_tracer(position)
    local char = lp.Character
    local head = char and char:FindFirstChild("Head")
    if not head then return end
    local color = flag_color("ExtHitTracerColor", Color3.fromRGB(233, 66, 245))
    local duration = tonumber(flag("ExtHitTracerDuration", 0.35)) or 0.35

    local anchor = Instance.new("Part")
    anchor.Name = "\0"
    anchor.Anchored = true
    anchor.CanCollide = false
    anchor.CanQuery = false
    anchor.CanTouch = false
    anchor.Transparency = 1
    anchor.Size = Vector3.new(0.05, 0.05, 0.05)
    anchor.Position = position
    anchor.Parent = Workspace

    local a0 = Instance.new("Attachment")
    a0.Name = "\0"
    a0.Parent = head
    a0.WorldCFrame = CFrame.new(head.Position)
    local a1 = Instance.new("Attachment")
    a1.Name = "\0"
    a1.Parent = anchor
    a1.WorldCFrame = CFrame.new(position)

    local beam = Instance.new("Beam")
    beam.Name = "\0"
    beam.Attachment0 = a0
    beam.Attachment1 = a1
    beam.Color = ColorSequence.new(color)
    beam.Width0 = 0.15
    beam.Width1 = 0.15
    beam.FaceCamera = true
    beam.LightEmission = 1
    beam.LightInfluence = 0
    beam.Transparency = NumberSequence.new(0)
    beam.Parent = anchor

    Debris:AddItem(anchor, duration)
    Debris:AddItem(a0, duration)
end

local hit_hook = { installed = false, hooks = {}, last_trigger = 0 }

local function is_character_hit(hit)
    if typeof(hit) == "RaycastResult" then hit = hit.Instance end
    if typeof(hit) ~= "Instance" then return false end
    local model = hit:IsA("Model") and hit or hit:FindFirstAncestorOfClass("Model")
    if not model then return false end
    if model:FindFirstChildOfClass("Humanoid") then return true end
    if model:GetAttribute("Loaded") ~= nil then return true end
    return model.Name == "MilitaryHitbox"
end

local function handle_local_hit(hit, position, traceback_text)
    if type(traceback_text) ~= "string" or string.find(traceback_text, HIT_TRACEBACK_MARK, 1, true) then
        return
    end
    if not is_character_hit(hit) then return end
    local now = os.clock()
    if now - hit_hook.last_trigger < 0.04 then return end
    hit_hook.last_trigger = now
    pcall(function()
        if flag("ExtHitsounds", false) == true then play_hitsound() end
        if flag("ExtHitMarker", false) == true then show_hitmarker() end
        if flag("ExtHitTracers", false) == true and typeof(position) == "Vector3" then
            spawn_hit_tracer(position)
        end
    end)
end

local function install_hit_hook()
    if hit_hook.installed then return true end
    hit_hook.hooks = {}
    local ok, res = pcall(function()
        local modules = ReplicatedStorage:FindFirstChild("Modules")
        local module_script = modules and modules:FindFirstChild("VFXModule")
        if not module_script then return false end
        local vfx = require(module_script)
        if type(vfx) ~= "table" then return false end
        for _, key in ipairs({ "CreateBlood", "CreateHole" }) do
            local original = vfx[key]
            if type(original) == "function" then
                local wrapper
                wrapper = function(self, ...)
                    local args = { ... }
                    local ok_tb, tb = pcall(debug.traceback)
                    if ok_tb then
                        handle_local_hit(args[1], args[2], tb)
                    end
                    return original(self, ...)
                end
                vfx[key] = wrapper
                table.insert(hit_hook.hooks, { module = vfx, key = key, original = original, wrapper = wrapper })
            end
        end
        return #hit_hook.hooks > 0
    end)
    hit_hook.installed = #hit_hook.hooks > 0
    return hit_hook.installed
end

local function uninstall_hit_hook()
    for _, h in ipairs(hit_hook.hooks) do
        pcall(function()
            if h.module[h.key] == h.wrapper then
                h.module[h.key] = h.original
            end
        end)
    end
    hit_hook.hooks = {}
    hit_hook.installed = false
end

-- ============================================================================
-- 11b. STANDALONE UI (used when Fallen Ultimate itself is not running)
-- ============================================================================
-- Probe result (Dec 2026): getgenv().Library nil, no Library table in 9266
-- getgc tables, no Fallen ScreenGui. Fallen Ultimate is simply not loaded in
-- the session, and its May 2026 build cannot boot in the current game (waits
-- for removed SettingsModule / AssetContainer). This small library implements
-- the same surface build_menu() uses:
--   lib.Window:AddTab -> tab:AddPage -> page:AddSection -> AddToggle / AddSlider
--   / AddDropdown / AddColorPicker / AddLabel / AddButton, backed by lib.Flags,
--   plus Notify / Unload and the ScreenGui under gethui (cleaned by cleanup()).
local function build_standalone_library()
    local ACCENT = Color3.fromRGB(166, 147, 243)
    local BG = Color3.fromRGB(13, 13, 18)
    local CARD = Color3.fromRGB(23, 23, 32)
    local STROKE = Color3.fromRGB(42, 42, 58)
    local TEXT = Color3.fromRGB(234, 234, 240)
    local MUTED = Color3.fromRGB(148, 148, 166)
    local PALETTE = {
        Color3.fromRGB(255, 255, 255), Color3.fromRGB(210, 210, 220), Color3.fromRGB(140, 140, 155), Color3.fromRGB(70, 70, 85),
        Color3.fromRGB(0, 0, 0), Color3.fromRGB(255, 80, 80), Color3.fromRGB(220, 50, 50), Color3.fromRGB(150, 25, 25),
        Color3.fromRGB(255, 170, 80), Color3.fromRGB(255, 210, 90), Color3.fromRGB(240, 240, 120), Color3.fromRGB(200, 160, 60),
        Color3.fromRGB(90, 200, 120), Color3.fromRGB(120, 220, 130), Color3.fromRGB(60, 170, 90), Color3.fromRGB(30, 110, 60),
        Color3.fromRGB(90, 170, 255), Color3.fromRGB(150, 200, 255), Color3.fromRGB(60, 120, 220), Color3.fromRGB(35, 70, 150),
        Color3.fromRGB(166, 147, 243), Color3.fromRGB(200, 130, 255), Color3.fromRGB(233, 66, 245), Color3.fromRGB(255, 120, 190),
        Color3.fromRGB(80, 230, 230), Color3.fromRGB(145, 190, 215), Color3.fromRGB(255, 160, 160), Color3.fromRGB(60, 60, 120),
        Color3.fromRGB(180, 110, 255), Color3.fromRGB(255, 140, 60), Color3.fromRGB(120, 255, 200), Color3.fromRGB(255, 240, 200),
    }

    local lib = { Directory = "FallenExtendedStandalone", Flags = {} }
    local gui = new_overlay(750)
    gui.Name = "FallenExtendedMenu"

    local conn_n = 0
    local function keep(conn)
        conn_n = conn_n + 1
        Ext.connections["standalone_" .. tostring(conn_n)] = conn
        return conn
    end

    local function corner(parent, radius)
        local c = Instance.new("UICorner")
        c.CornerRadius = UDim.new(0, radius)
        c.Parent = parent
        return c
    end

    local function stroke(parent, color, thickness)
        local s = Instance.new("UIStroke")
        s.Color = color
        s.Thickness = thickness or 1
        s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
        s.Parent = parent
        return s
    end

    local function make_label(parent, text, size, color, bold)
        local l = Instance.new("TextLabel")
        l.BackgroundTransparency = 1
        l.Text = text
        l.TextColor3 = color or TEXT
        l.Font = bold and Enum.Font.SourceSansBold or Enum.Font.SourceSans
        l.TextSize = size or 13
        l.TextXAlignment = Enum.TextXAlignment.Left
        l.TextYAlignment = Enum.TextYAlignment.Center
        l.Parent = parent
        return l
    end

    local viewport = (Workspace.CurrentCamera and Workspace.CurrentCamera.ViewportSize) or Vector2.new(1280, 720)
    local win_w = math.min(780, math.max(340, viewport.X - 24))
    local win_h = math.min(660, math.max(340, viewport.Y - 24))

    local main = Instance.new("Frame")
    main.Name = "Window"
    main.Size = UDim2.fromOffset(win_w, win_h)
    main.Position = UDim2.new(0.5, -win_w / 2, 0.5, -win_h / 2)
    main.BackgroundColor3 = BG
    main.BorderSizePixel = 0
    main.Parent = gui
    corner(main, 10)
    stroke(main, STROKE, 1)

    local titlebar = Instance.new("Frame")
    titlebar.Name = "TitleBar"
    titlebar.Size = UDim2.new(1, 0, 0, 44)
    titlebar.BackgroundTransparency = 1
    titlebar.Active = true
    titlebar.Parent = main

    local dot = Instance.new("Frame")
    dot.Size = UDim2.fromOffset(8, 8)
    dot.Position = UDim2.new(0, 16, 0.5, -4)
    dot.BackgroundColor3 = ACCENT
    dot.BorderSizePixel = 0
    corner(dot, 4)
    dot.Parent = titlebar

    local title = make_label(titlebar, "Fallen Extended v" .. EXT_VERSION, 15, TEXT, true)
    title.Position = UDim2.new(0, 32, 0, 0)
    title.Size = UDim2.new(0.5, 0, 1, 0)

    local hint = make_label(titlebar, "standalone | RightShift hide/show", 12, MUTED, false)
    hint.AnchorPoint = Vector2.new(1, 0)
    hint.Position = UDim2.new(1, -46, 0, 0)
    hint.Size = UDim2.new(0, 240, 1, 0)
    hint.TextXAlignment = Enum.TextXAlignment.Right

    local hide = Instance.new("TextButton")
    hide.Size = UDim2.fromOffset(28, 24)
    hide.AnchorPoint = Vector2.new(1, 0.5)
    hide.Position = UDim2.new(1, -10, 0.5, 0)
    hide.BackgroundColor3 = Color3.fromRGB(38, 38, 52)
    hide.BorderSizePixel = 0
    hide.Text = "-"
    hide.TextColor3 = TEXT
    hide.Font = Enum.Font.SourceSansBold
    hide.TextSize = 16
    hide.AutoButtonColor = false
    corner(hide, 6)
    hide.Parent = titlebar
    hide.MouseButton1Click:Connect(function()
        gui.Enabled = false
    end)

    local top_line = Instance.new("Frame")
    top_line.Size = UDim2.new(1, 0, 0, 1)
    top_line.Position = UDim2.new(0, 0, 0, 44)
    top_line.BackgroundColor3 = STROKE
    top_line.BorderSizePixel = 0
    top_line.Parent = main

    local tabbar = Instance.new("Frame")
    tabbar.Size = UDim2.new(1, -16, 0, 32)
    tabbar.Position = UDim2.new(0, 8, 0, 48)
    tabbar.BackgroundTransparency = 1
    tabbar.Parent = main
    local tablayout = Instance.new("UIListLayout")
    tablayout.FillDirection = Enum.FillDirection.Horizontal
    tablayout.VerticalAlignment = Enum.VerticalAlignment.Center
    tablayout.Padding = UDim.new(0, 6)
    tablayout.SortOrder = Enum.SortOrder.LayoutOrder
    tablayout.Parent = tabbar

    local pagebar = Instance.new("Frame")
    pagebar.Size = UDim2.new(1, -16, 0, 28)
    pagebar.Position = UDim2.new(0, 8, 0, 84)
    pagebar.BackgroundTransparency = 1
    pagebar.Parent = main
    local pagelayout = Instance.new("UIListLayout")
    pagelayout.FillDirection = Enum.FillDirection.Horizontal
    pagelayout.VerticalAlignment = Enum.VerticalAlignment.Center
    pagelayout.Padding = UDim.new(0, 6)
    pagelayout.SortOrder = Enum.SortOrder.LayoutOrder
    pagelayout.Parent = pagebar

    local pages_holder = Instance.new("Frame")
    pages_holder.Size = UDim2.new(1, -14, 1, -122)
    pages_holder.Position = UDim2.new(0, 7, 0, 116)
    pages_holder.BackgroundTransparency = 1
    pages_holder.Parent = main

    -- Dragging the window by its title bar.
    local dragging, drag_start, start_pos = false, nil, nil
    keep(titlebar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            drag_start = input.Position
            start_pos = main.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                end
            end)
        end
    end))
    keep(UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - drag_start
            main.Position = UDim2.new(start_pos.X.Scale, start_pos.X.Offset + delta.X, start_pos.Y.Scale, start_pos.Y.Offset + delta.Y)
        end
    end))

    -- RightShift (or Insert) hides/shows the standalone window.
    keep(UserInputService.InputBegan:Connect(function(input, game_processed)
        if game_processed then return end
        if input.KeyCode == Enum.KeyCode.RightShift or input.KeyCode == Enum.KeyCode.Insert then
            gui.Enabled = not gui.Enabled
        end
    end))

    -- ------------------------------------------------------------------
    -- Page methods: pages own two scrolling columns, sections live in them.
    -- ------------------------------------------------------------------
    local page_methods = {}

    function page_methods:AddSection(sdata)
        sdata = sdata or {}
        local side = (sdata.Side == 2) and 2 or 1
        local column = self._columns[side]
        self._section_count[side] = self._section_count[side] + 1

        local section = Instance.new("Frame")
        section.Name = tostring(sdata.Title or "Section")
        section.Size = UDim2.new(1, -10, 0, 0)
        section.AutomaticSize = Enum.AutomaticSize.Y
        section.BackgroundColor3 = CARD
        section.BorderSizePixel = 0
        section.LayoutOrder = self._section_count[side]
        corner(section, 8)
        stroke(section, STROKE, 1)
        section.Parent = column

        local pad = Instance.new("UIPadding")
        pad.PaddingTop = UDim.new(0, 8)
        pad.PaddingBottom = UDim.new(0, 8)
        pad.PaddingLeft = UDim.new(0, 10)
        pad.PaddingRight = UDim.new(0, 10)
        pad.Parent = section

        local layout = Instance.new("UIListLayout")
        layout.FillDirection = Enum.FillDirection.Vertical
        layout.SortOrder = Enum.SortOrder.LayoutOrder
        layout.Padding = UDim.new(0, 5)
        layout.Parent = section

        local header = make_label(section, tostring(sdata.Title or "Section"), 13, ACCENT, true)
        header.Size = UDim2.new(1, 0, 0, 20)
        header.LayoutOrder = 0

        local order = 0
        local function next_row(height)
            order = order + 1
            local r = Instance.new("Frame")
            r.Size = UDim2.new(1, 0, 0, height)
            r.BackgroundTransparency = 1
            r.Active = true
            r.LayoutOrder = order
            r.Parent = section
            return r
        end

        local sec = {}

        function sec:AddToggle(data)
            data = data or {}
            local row = next_row(28)
            local text = make_label(row, tostring(data.Text or "Toggle"), 13, TEXT, false)
            text.Size = UDim2.new(1, -48, 1, 0)
            text.Position = UDim2.new(0, 0, 0, 0)

            local sw = Instance.new("Frame")
            sw.Size = UDim2.fromOffset(36, 20)
            sw.AnchorPoint = Vector2.new(1, 0.5)
            sw.Position = UDim2.new(1, 0, 0.5, 0)
            sw.BorderSizePixel = 0
            corner(sw, 10)
            sw.Parent = row

            local knob = Instance.new("Frame")
            knob.Size = UDim2.fromOffset(16, 16)
            knob.AnchorPoint = Vector2.new(0, 0.5)
            knob.BorderSizePixel = 0
            knob.BackgroundColor3 = Color3.fromRGB(240, 240, 246)
            corner(knob, 8)
            knob.Parent = sw

            local value = data.Default and true or false
            local function render()
                sw.BackgroundColor3 = value and ACCENT or Color3.fromRGB(50, 50, 68)
                knob.Position = UDim2.new(0, value and 18 or 2, 0.5, 0)
            end
            local function set_value(v)
                value = v and true or false
                if data.Flag then lib.Flags[data.Flag] = value end
                render()
            end
            if data.Flag then lib.Flags[data.Flag] = value end
            render()
            row.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                    set_value(not value)
                end
            end)
            return { Set = set_value, Get = function() return value end, Instance = row }
        end

        function sec:AddSlider(data)
            data = data or {}
            local min_v = tonumber(data.Min) or 0
            local max_v = tonumber(data.Max) or 1
            if max_v <= min_v then max_v = min_v + 1 end
            local rounding = tonumber(data.Rounding) or 0
            local row = next_row(42)
            local text = make_label(row, tostring(data.Text or "Slider"), 13, TEXT, false)
            text.Size = UDim2.new(1, -70, 0, 18)
            text.Position = UDim2.new(0, 0, 0, 0)

            local val_lbl = make_label(row, "", 12, ACCENT, true)
            val_lbl.Size = UDim2.new(0, 66, 0, 18)
            val_lbl.Position = UDim2.new(1, -66, 0, 0)
            val_lbl.TextXAlignment = Enum.TextXAlignment.Right

            local track = Instance.new("Frame")
            track.Size = UDim2.new(1, 0, 0, 10)
            track.Position = UDim2.new(0, 0, 0, 24)
            track.BackgroundColor3 = Color3.fromRGB(44, 44, 62)
            track.BorderSizePixel = 0
            track.Active = true
            corner(track, 5)
            track.Parent = row

            local fill = Instance.new("Frame")
            fill.Size = UDim2.new(0, 0, 1, 0)
            fill.BackgroundColor3 = ACCENT
            fill.BorderSizePixel = 0
            corner(fill, 5)
            fill.Parent = track

            local function snap(v)
                v = math.clamp(v, min_v, max_v)
                if rounding > 0 then
                    v = math.floor((v - min_v) / rounding + 0.5) * rounding + min_v
                    if v > max_v then v = max_v end
                    if v < min_v then v = min_v end
                end
                return v
            end
            local function fmt_num(v)
                if math.abs(v - math.floor(v + 0.5)) < 0.0001 then
                    return tostring(math.floor(v + 0.5))
                end
                return tostring(tonumber(string.format("%.2f", v)))
            end
            local value = snap(tonumber(data.Default) or min_v)
            local function render()
                local t = (value - min_v) / (max_v - min_v)
                fill.Size = UDim2.new(t, 0, 1, 0)
                val_lbl.Text = fmt_num(value)
            end
            local function set_value(v)
                value = snap(v)
                if data.Flag then lib.Flags[data.Flag] = value end
                render()
            end
            if data.Flag then lib.Flags[data.Flag] = value end
            render()

            local sliding = false
            local function update_from_x(x)
                local ax = track.AbsolutePosition.X
                local aw = track.AbsoluteSize.X
                if aw <= 0 then return end
                local t = math.clamp((x - ax) / aw, 0, 1)
                set_value(min_v + (max_v - min_v) * t)
            end
            track.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                    sliding = true
                    update_from_x(input.Position.X)
                end
            end)
            keep(UserInputService.InputChanged:Connect(function(input)
                if sliding and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
                    update_from_x(input.Position.X)
                end
            end))
            keep(UserInputService.InputEnded:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                    sliding = false
                end
            end))
            return { Set = set_value, Get = function() return value end, Instance = row }
        end

        function sec:AddDropdown(data)
            data = data or {}
            local values = {}
            local source = data.Values or data.Options or {}
            if type(source) == "table" then
                for k, v in pairs(source) do
                    if type(k) == "number" then
                        values[#values + 1] = tostring(v)
                    end
                end
                if #values == 0 then
                    for _, v in pairs(source) do
                        values[#values + 1] = tostring(v)
                    end
                end
            end
            if #values == 0 then values = { "None" } end

            local row = next_row(28)
            local text = make_label(row, tostring(data.Text or "Dropdown"), 13, TEXT, false)
            text.Size = UDim2.new(1, -112, 1, 0)
            text.Position = UDim2.new(0, 0, 0, 0)

            local current_lbl = make_label(row, "", 12, ACCENT, true)
            current_lbl.Size = UDim2.new(0, 112, 1, 0)
            current_lbl.Position = UDim2.new(1, -112, 0, 0)
            current_lbl.TextXAlignment = Enum.TextXAlignment.Right

            local list = Instance.new("Frame")
            list.BackgroundColor3 = Color3.fromRGB(15, 15, 22)
            list.BorderSizePixel = 0
            list.Visible = false
            order = order + 1
            list.LayoutOrder = order
            list.Size = UDim2.new(1, 0, 0, #values * 26 + (#values - 1) * 2 + 8)
            corner(list, 6)
            stroke(list, STROKE, 1)
            list.Parent = section

            local list_layout = Instance.new("UIListLayout")
            list_layout.FillDirection = Enum.FillDirection.Vertical
            list_layout.SortOrder = Enum.SortOrder.LayoutOrder
            list_layout.Padding = UDim.new(0, 2)
            list_layout.Parent = list

            local list_pad = Instance.new("UIPadding")
            list_pad.PaddingTop = UDim.new(0, 4)
            list_pad.PaddingBottom = UDim.new(0, 4)
            list_pad.PaddingLeft = UDim.new(0, 4)
            list_pad.PaddingRight = UDim.new(0, 4)
            list_pad.Parent = list

            local value = values[1]
            if data.Default ~= nil then
                for i = 1, #values do
                    if values[i] == tostring(data.Default) then
                        value = values[i]
                        break
                    end
                end
            end
            local function set_value(v, write_flag)
                value = tostring(v)
                current_lbl.Text = value .. "  v"
                if write_flag ~= false and data.Flag then lib.Flags[data.Flag] = value end
            end
            if data.Flag then lib.Flags[data.Flag] = value end
            set_value(value, false)

            for i = 1, #values do
                local opt = values[i]
                local btn = Instance.new("TextButton")
                btn.Size = UDim2.new(1, 0, 0, 26)
                btn.BackgroundColor3 = Color3.fromRGB(22, 22, 32)
                btn.BorderSizePixel = 0
                btn.AutoButtonColor = false
                btn.Text = opt
                btn.TextColor3 = TEXT
                btn.Font = Enum.Font.SourceSans
                btn.TextSize = 12
                btn.TextXAlignment = Enum.TextXAlignment.Left
                btn.LayoutOrder = i
                corner(btn, 4)
                btn.Parent = list
                btn.MouseButton1Click:Connect(function()
                    set_value(opt)
                    list.Visible = false
                end)
            end
            row.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                    list.Visible = not list.Visible
                end
            end)
            return { Set = set_value, Get = function() return value end, Instance = row }
        end

        function sec:AddColorPicker(data)
            data = data or {}
            local default_color = (typeof(data.Default) == "Color3" and data.Default) or Color3.fromRGB(255, 255, 255)
            local row = next_row(28)
            local text = make_label(row, tostring(data.Text or "Color"), 13, TEXT, false)
            text.Size = UDim2.new(1, -52, 1, 0)
            text.Position = UDim2.new(0, 0, 0, 0)

            local swatch = Instance.new("TextButton")
            swatch.Size = UDim2.fromOffset(40, 18)
            swatch.AnchorPoint = Vector2.new(1, 0.5)
            swatch.Position = UDim2.new(1, 0, 0.5, 0)
            swatch.Text = ""
            swatch.BorderSizePixel = 0
            swatch.BackgroundColor3 = default_color
            swatch.AutoButtonColor = false
            corner(swatch, 4)
            stroke(swatch, Color3.fromRGB(70, 70, 90), 1)
            swatch.Parent = row

            local palette_frame = Instance.new("Frame")
            palette_frame.BackgroundColor3 = Color3.fromRGB(15, 15, 22)
            palette_frame.BorderSizePixel = 0
            palette_frame.Visible = false
            local rows = math.ceil(#PALETTE / 8)
            palette_frame.Size = UDim2.new(0, 228, 0, rows * 22 + 8)
            order = order + 1
            palette_frame.LayoutOrder = order
            corner(palette_frame, 6)
            stroke(palette_frame, STROKE, 1)
            palette_frame.Parent = section

            local grid = Instance.new("UIGridLayout")
            grid.CellSize = UDim2.fromOffset(24, 18)
            grid.CellPadding = UDim2.fromOffset(4, 4)
            grid.SortOrder = Enum.SortOrder.LayoutOrder
            grid.Parent = palette_frame

            local pal_pad = Instance.new("UIPadding")
            pal_pad.PaddingTop = UDim.new(0, 4)
            pal_pad.PaddingBottom = UDim.new(0, 4)
            pal_pad.PaddingLeft = UDim.new(0, 4)
            pal_pad.PaddingRight = UDim.new(0, 4)
            pal_pad.Parent = palette_frame

            if data.Flag then lib.Flags[data.Flag] = default_color end
            for i = 1, #PALETTE do
                local color = PALETTE[i]
                local btn = Instance.new("TextButton")
                btn.Text = ""
                btn.BorderSizePixel = 0
                btn.AutoButtonColor = false
                btn.BackgroundColor3 = color
                btn.LayoutOrder = i
                corner(btn, 3)
                btn.Parent = palette_frame
                btn.MouseButton1Click:Connect(function()
                    swatch.BackgroundColor3 = color
                    if data.Flag then lib.Flags[data.Flag] = color end
                    palette_frame.Visible = false
                end)
            end
            swatch.MouseButton1Click:Connect(function()
                palette_frame.Visible = not palette_frame.Visible
            end)
            return { Instance = row }
        end

        function sec:AddLabel(data)
            data = data or {}
            local lbl = make_label(section, tostring(data.Text or ""), 12, MUTED, false)
            lbl.LayoutOrder = order + 1
            order = order + 1
            lbl.Size = UDim2.new(1, 0, 0, 0)
            lbl.AutomaticSize = Enum.AutomaticSize.Y
            lbl.TextWrapped = true
            lbl.TextYAlignment = Enum.TextYAlignment.Top
            return {
                Instance = lbl,
                ChangeText = function(self, new_text)
                    lbl.Text = tostring(new_text)
                end,
            }
        end

        function sec:AddButton(data)
            data = data or {}
            local btn = Instance.new("TextButton")
            order = order + 1
            btn.LayoutOrder = order
            btn.Size = UDim2.new(1, 0, 0, 30)
            btn.BackgroundColor3 = Color3.fromRGB(42, 36, 72)
            btn.BorderSizePixel = 0
            btn.AutoButtonColor = false
            btn.Text = tostring(data.Text or "Button")
            btn.TextColor3 = ACCENT
            btn.Font = Enum.Font.SourceSansBold
            btn.TextSize = 13
            corner(btn, 6)
            btn.Parent = section
            btn.MouseButton1Click:Connect(function()
                if type(data.Func) == "function" then pcall(data.Func) end
            end)
            return { Instance = btn }
        end

        return sec
    end

    -- ------------------------------------------------------------------
    -- Tab methods: tabs own page buttons, pages live in the tab's holder.
    -- ------------------------------------------------------------------
    local tab_methods = {}
    local all_tabs = {}

    function tab_methods:_selectPage(page)
        for _, p in ipairs(self.Pages) do
            local active = (p == page)
            p.Frame.Visible = active
            p._button.BackgroundColor3 = active and Color3.fromRGB(38, 34, 62) or Color3.fromRGB(24, 24, 34)
            p._button.TextColor3 = active and ACCENT or MUTED
        end
    end

    function tab_methods:AddPage(pdata)
        pdata = pdata or {}
        local page_btn = Instance.new("TextButton")
        page_btn.Size = UDim2.new(0, 96, 1, 0)
        page_btn.BackgroundColor3 = Color3.fromRGB(24, 24, 34)
        page_btn.BorderSizePixel = 0
        page_btn.AutoButtonColor = false
        page_btn.Text = tostring(pdata.Title or "Page")
        page_btn.TextColor3 = MUTED
        page_btn.Font = Enum.Font.SourceSansBold
        page_btn.TextSize = 13
        page_btn.LayoutOrder = #self.Pages + 1
        corner(page_btn, 6)
        page_btn.Parent = pagebar

        local frame = Instance.new("Frame")
        frame.Size = UDim2.new(1, 0, 1, 0)
        frame.BackgroundTransparency = 1
        frame.Visible = false
        frame.Parent = self._pagesFrame

        local function make_column(side)
            local sf = Instance.new("ScrollingFrame")
            sf.BackgroundTransparency = 1
            sf.BorderSizePixel = 0
            sf.ScrollBarThickness = 5
            sf.ScrollBarImageColor3 = ACCENT
            sf.CanvasSize = UDim2.new(0, 0, 0, 0)
            sf.AutomaticCanvasSize = Enum.AutomaticSize.Y
            sf.ClipsDescendants = true
            if side == 1 then
                sf.Position = UDim2.new(0, 0, 0, 0)
                sf.Size = UDim2.new(0.5, -6, 1, 0)
            else
                sf.Position = UDim2.new(0.5, 6, 0, 0)
                sf.Size = UDim2.new(0.5, -6, 1, 0)
            end
            sf.Parent = frame
            local col_layout = Instance.new("UIListLayout")
            col_layout.FillDirection = Enum.FillDirection.Vertical
            col_layout.SortOrder = Enum.SortOrder.LayoutOrder
            col_layout.Padding = UDim.new(0, 10)
            col_layout.Parent = sf
            return sf
        end

        local page = setmetatable({
            Title = tostring(pdata.Title or "Page"),
            Frame = frame,
            Columns = pdata.Columns or 2,
            _columns = { make_column(1), make_column(2) },
            _section_count = { 0, 0 },
            _button = page_btn,
        }, { __index = page_methods })
        self.Pages[#self.Pages + 1] = page
        page_btn.MouseButton1Click:Connect(function()
            self:_selectPage(page)
        end)
        if #self.Pages == 1 then
            self:_selectPage(page)
        end
        return page
    end

    function lib:AddTab(data)
        data = data or {}
        local tab_btn = Instance.new("TextButton")
        tab_btn.Size = UDim2.new(0, 110, 1, 0)
        tab_btn.BackgroundColor3 = Color3.fromRGB(30, 28, 46)
        tab_btn.BorderSizePixel = 0
        tab_btn.AutoButtonColor = false
        tab_btn.Text = tostring(data.Title or "Tab")
        tab_btn.TextColor3 = ACCENT
        tab_btn.Font = Enum.Font.SourceSansBold
        tab_btn.TextSize = 14
        tab_btn.LayoutOrder = #all_tabs + 1
        corner(tab_btn, 6)
        tab_btn.Parent = tabbar

        local pages_frame = Instance.new("Frame")
        pages_frame.Size = UDim2.new(1, 0, 1, 0)
        pages_frame.BackgroundTransparency = 1
        pages_frame.Parent = pages_holder

        local tab = setmetatable({
            Title = tostring(data.Title or "Tab"),
            Pages = {},
            _pagesFrame = pages_frame,
            Items = {
                Button = { Instance = tab_btn },
                Pages = { Instance = pages_frame },
            },
        }, { __index = tab_methods })
        all_tabs[#all_tabs + 1] = tab
        tab_btn.MouseButton1Click:Connect(function()
            for _, t in ipairs(all_tabs) do
                local active = (t == tab)
                t._pagesFrame.Visible = active
                t.Items.Button.Instance.BackgroundColor3 = active and Color3.fromRGB(30, 28, 46) or Color3.fromRGB(20, 20, 28)
                t.Items.Button.Instance.TextColor3 = active and ACCENT or MUTED
            end
            if tab.Pages[1] then tab:_selectPage(tab.Pages[1]) end
        end)
        return tab
    end

    lib.Window = setmetatable({ Title = "Fallen Extended", Build = "standalone" }, { __index = lib })

    function lib:Notify(data)
        data = data or {}
        local text = tostring(data.Title or "Extended")
        if data.Text then text = text .. " - " .. tostring(data.Text) end
        notify(text)
    end

    function lib:Unload()
        if gui then pcall(function() gui:Destroy() end) end
    end

    return lib
end

-- ============================================================================
-- 12. MENU INJECTION  (Fallen Ultimate's Library, new tab "Extended")
-- ============================================================================
local function build_menu(lib)
    local ok_tab, tab_res = pcall(function()
        return lib.Window:AddTab({ Title = "Extended", Icon = "rbxassetid://101410207355204" })
    end)
    if not ok_tab or type(tab_res) ~= "table" then
        return false, "AddTab failed: " .. tostring(tab_res)
    end
    local tab = tab_res
    Ext.tab = tab

    local failures = {}
    local function part(name, fn)
        local ok, err = pcall(fn)
        if not ok then
            failures[#failures + 1] = tostring(name) .. ": " .. tostring(err)
            warn("[FallenExt] menu part '" .. tostring(name) .. "' failed: " .. tostring(err))
        end
    end

    part("Visuals", function()
    local visual = tab:AddPage({ Title = "Visuals", Columns = 2 })

    local self_section = visual:AddSection({ Title = "Self", Side = 1 })
    self_section:AddToggle({ Text = "Self Chams", Flag = "ExtSelfChams", Default = false })
    self_section:AddColorPicker({ Text = "Chams Color", Flag = "ExtSelfChamsColor", Default = Color3.fromRGB(145, 190, 215), Transparency = 0 })
    self_section:AddDropdown({ Text = "Chams Material", Flag = "ExtSelfChamsMaterial", Values = { "Neon", "ForceField", "Glass", "Plastic" }, Default = "Neon" })
    self_section:AddSlider({ Text = "Chams Transparency", Flag = "ExtSelfChamsTransparency", Min = 0, Max = 1, Default = 0, Rounding = 0.05 })
    self_section:AddToggle({ Text = "Self Highlight", Flag = "ExtSelfHighlight", Default = false })
    self_section:AddColorPicker({ Text = "Highlight Fill", Flag = "ExtSelfHighlightFill", Default = Color3.fromRGB(145, 190, 215), Transparency = 0 })
    self_section:AddColorPicker({ Text = "Highlight Outline", Flag = "ExtSelfHighlightOutline", Default = Color3.fromRGB(225, 225, 225), Transparency = 0 })

    local arrow_section = visual:AddSection({ Title = "Arrows", Side = 2 })
    arrow_section:AddToggle({ Text = "ESP Arrows", Flag = "ExtArrows", Default = false })
    arrow_section:AddSlider({ Text = "Arrow Radius", Flag = "ExtArrowsRadius", Min = 40, Max = 600, Default = 150, Rounding = 1 })
    arrow_section:AddSlider({ Text = "Arrow Size", Flag = "ExtArrowsSize", Min = 8, Max = 48, Default = 14, Rounding = 1 })
    arrow_section:AddColorPicker({ Text = "Arrow Color", Flag = "ExtArrowsColor", Default = Color3.fromRGB(220, 90, 90), Transparency = 0 })
    arrow_section:AddToggle({ Text = "Arrow Health Bar", Flag = "ExtArrowsHealth", Default = true })
    arrow_section:AddColorPicker({ Text = "Health Top", Flag = "ExtArrowsHealthColor", Default = Color3.fromRGB(120, 200, 130), Transparency = 0 })
    arrow_section:AddColorPicker({ Text = "Health Bottom", Flag = "ExtArrowsHealthColor2", Default = Color3.fromRGB(220, 95, 95), Transparency = 0 })
    arrow_section:AddSlider({ Text = "Health Bar Width", Flag = "ExtArrowsHealthThickness", Min = 1, Max = 10, Default = 3, Rounding = 1 })
    arrow_section:AddToggle({ Text = "Arrow Name", Flag = "ExtArrowsName", Default = true })
    arrow_section:AddSlider({ Text = "Name Size", Flag = "ExtArrowsNameSize", Min = 8, Max = 24, Default = 12, Rounding = 1 })
    arrow_section:AddToggle({ Text = "Arrow Distance", Flag = "ExtArrowsDistance", Default = true })
    arrow_section:AddToggle({ Text = "Arrow Blink", Flag = "ExtArrowsBlink", Default = false })
    arrow_section:AddSlider({ Text = "Arrow Max Distance (0 = off)", Flag = "ExtArrowsMaxDistance", Min = 0, Max = 3000, Default = 0, Rounding = 10 })

    end)

    part("Overlay", function()
    local overlay = tab:AddPage({ Title = "Overlay", Columns = 2 })

    local players_section = overlay:AddSection({ Title = "Players", Side = 1 })
    players_section:AddToggle({ Text = "Player Highlights", Flag = "ExtPlayerESP", Default = false })
    players_section:AddColorPicker({ Text = "Enemy Color", Flag = "ExtPlayerESPEnemyColor", Default = Color3.fromRGB(220, 80, 80), Transparency = 0 })
    players_section:AddColorPicker({ Text = "Teammate Color", Flag = "ExtPlayerESPTeamColor", Default = Color3.fromRGB(90, 200, 120), Transparency = 0 })
    players_section:AddSlider({ Text = "Highlight Max Distance (0 = off)", Flag = "ExtPlayerESPDistance", Min = 0, Max = 3000, Default = 0, Rounding = 10 })
    players_section:AddToggle({ Text = "Team Check (clan)", Flag = "ExtTeamCheck", Default = true })

    local player_boxes = overlay:AddSection({ Title = "Player Boxes", Side = 1 })
    player_boxes:AddToggle({ Text = "Box ESP", Flag = "ExtBoxESP", Default = false })
    player_boxes:AddDropdown({ Text = "Box Style", Flag = "ExtBoxesStyle", Values = { "Full", "Corner" }, Default = "Full" })
    player_boxes:AddSlider({ Text = "Box Max Distance (0 = off)", Flag = "ExtBoxesMaxDistance", Min = 0, Max = 3000, Default = 1500, Rounding = 10 })
    player_boxes:AddToggle({ Text = "Box Health Bar", Flag = "ExtBoxesHealth", Default = true })
    player_boxes:AddToggle({ Text = "Box Name", Flag = "ExtBoxesName", Default = true })
    player_boxes:AddToggle({ Text = "Box Distance", Flag = "ExtBoxesDistance", Default = true })
    player_boxes:AddColorPicker({ Text = "Enemy Box Color", Flag = "ExtBoxesEnemyColor", Default = Color3.fromRGB(220, 80, 80), Transparency = 0 })
    player_boxes:AddColorPicker({ Text = "Teammate Box Color", Flag = "ExtBoxesTeamColor", Default = Color3.fromRGB(90, 200, 120), Transparency = 0 })

    local npc_section = overlay:AddSection({ Title = "NPC / Boss", Side = 2 })
    npc_section:AddToggle({ Text = "NPC / Boss Box ESP", Flag = "ExtNpcESP", Default = false })
    npc_section:AddColorPicker({ Text = "Boss Color", Flag = "ExtNpcBossColor", Default = Color3.fromRGB(180, 110, 255), Transparency = 0 })
    npc_section:AddColorPicker({ Text = "AI Color", Flag = "ExtNpcAIColor", Default = Color3.fromRGB(255, 170, 80), Transparency = 0 })
    npc_section:AddSlider({ Text = "NPC Max Distance (0 = off)", Flag = "ExtNpcMaxDistance", Min = 0, Max = 3000, Default = 1200, Rounding = 10 })

    local tracer_section = overlay:AddSection({ Title = "Tracers", Side = 2 })
    tracer_section:AddToggle({ Text = "Tracers", Flag = "ExtTracers", Default = false })
    tracer_section:AddColorPicker({ Text = "Tracer Color", Flag = "ExtTracersColor", Default = Color3.fromRGB(166, 147, 243), Transparency = 0 })
    tracer_section:AddColorPicker({ Text = "Tracer Color End", Flag = "ExtTracersColorEnd", Default = Color3.fromRGB(166, 147, 243), Transparency = 0 })
    tracer_section:AddToggle({ Text = "Tracer Gradient", Flag = "ExtTracersGradient", Default = true })
    tracer_section:AddSlider({ Text = "Tracer Thickness", Flag = "ExtTracersThickness", Min = 1, Max = 5, Default = 1, Rounding = 1 })
    tracer_section:AddSlider({ Text = "Tracer Max Distance (0 = off)", Flag = "ExtTracersDistance", Min = 0, Max = 3000, Default = 0, Rounding = 10 })
    tracer_section:AddDropdown({ Text = "Tracer Origin", Flag = "ExtTracersOrigin", Values = { "Bottom", "Center" }, Default = "Bottom" })

    local world_section = overlay:AddSection({ Title = "World", Side = 1 })
    world_section:AddToggle({ Text = "World ESP", Flag = "ExtWorldESP", Default = false })
    world_section:AddToggle({ Text = "Resource Nodes (Stone / Iron / Phosphate)", Flag = "ExtWorldResources", Default = true })
    world_section:AddToggle({ Text = "Containers / Turrets", Flag = "ExtWorldContainers", Default = true })
    world_section:AddToggle({ Text = "Drops", Flag = "ExtWorldDrops", Default = true })
    world_section:AddSlider({ Text = "World Max Distance (0 = off)", Flag = "ExtWorldMaxDistance", Min = 0, Max = 3000, Default = 800, Rounding = 10 })
    world_section:AddToggle({ Text = "World Distance Text", Flag = "ExtWorldShowDistance", Default = true })
    world_section:AddColorPicker({ Text = "Resource Color", Flag = "ExtWorldResourceColor", Default = Color3.fromRGB(170, 220, 130), Transparency = 0 })
    world_section:AddColorPicker({ Text = "Container Color", Flag = "ExtWorldContainerColor", Default = Color3.fromRGB(240, 200, 90), Transparency = 0 })
    world_section:AddColorPicker({ Text = "Drop Color", Flag = "ExtWorldDropColor", Default = Color3.fromRGB(150, 200, 255), Transparency = 0 })

    end)

    part("Utility", function()
    local utility = tab:AddPage({ Title = "Utility", Columns = 2 })

    local cross_section = utility:AddSection({ Title = "Crosshair", Side = 1 })
    cross_section:AddToggle({ Text = "Crosshair", Flag = "ExtCrosshair", Default = false })
    cross_section:AddDropdown({ Text = "Preset", Flag = "ExtCrosshairPreset", Values = { "Cross", "Circle", "Hexagram", "Star of David", "Dot", "Custom" }, Default = "Cross" })
    cross_section:AddDropdown({ Text = "Position", Flag = "ExtCrosshairPosition", Values = { "Center", "Mouse" }, Default = "Center" })
    cross_section:AddSlider({ Text = "Length", Flag = "ExtCrosshairLength", Min = 1, Max = 40, Default = 8, Rounding = 1 })
    cross_section:AddSlider({ Text = "Thickness", Flag = "ExtCrosshairThickness", Min = 1, Max = 10, Default = 2, Rounding = 1 })
    cross_section:AddSlider({ Text = "Gap", Flag = "ExtCrosshairGap", Min = 0, Max = 40, Default = 5, Rounding = 1 })
    cross_section:AddSlider({ Text = "Custom Sides", Flag = "ExtCrosshairSides", Min = 1, Max = 8, Default = 4, Rounding = 1 })
    cross_section:AddToggle({ Text = "Spin", Flag = "ExtCrosshairSpin", Default = false })
    cross_section:AddSlider({ Text = "Spin Speed", Flag = "ExtCrosshairSpinSpeed", Min = 0.1, Max = 5, Default = 1, Rounding = 0.1 })
    cross_section:AddToggle({ Text = "Center Dot", Flag = "ExtCrosshairDot", Default = false })
    cross_section:AddSlider({ Text = "Dot Size", Flag = "ExtCrosshairDotSize", Min = 1, Max = 16, Default = 2, Rounding = 1 })
    cross_section:AddColorPicker({ Text = "Color", Flag = "ExtCrosshairColor", Default = Color3.fromRGB(255, 255, 255), Transparency = 0 })
    cross_section:AddToggle({ Text = "Outline", Flag = "ExtCrosshairOutline", Default = true })
    cross_section:AddColorPicker({ Text = "Outline Color", Flag = "ExtCrosshairOutlineColor", Default = Color3.fromRGB(0, 0, 0), Transparency = 0 })
    cross_section:AddSlider({ Text = "Transparency", Flag = "ExtCrosshairTransparency", Min = 0, Max = 1, Default = 0, Rounding = 0.05 })

    local hit_section = utility:AddSection({ Title = "Hit Feedback", Side = 2 })
    hit_section:AddToggle({ Text = "Hit Sounds", Flag = "ExtHitsounds", Default = false })
    hit_section:AddDropdown({ Text = "Hit Sound", Flag = "ExtHitsound", Values = HITSOUND_NAMES, Default = "Cod" })
    hit_section:AddSlider({ Text = "Hit Sound Volume", Flag = "ExtHitsoundVolume", Min = 0, Max = 2, Default = 0.5, Rounding = 0.1 })
    hit_section:AddToggle({ Text = "\"Hit\" Marker Text", Flag = "ExtHitMarker", Default = false })
    hit_section:AddColorPicker({ Text = "Marker Color", Flag = "ExtHitMarkerColor", Default = Color3.fromRGB(255, 255, 255), Transparency = 0 })
    hit_section:AddToggle({ Text = "Hit Tracers", Flag = "ExtHitTracers", Default = false })
    hit_section:AddColorPicker({ Text = "Hit Tracer Color", Flag = "ExtHitTracerColor", Default = Color3.fromRGB(233, 66, 245), Transparency = 0 })
    hit_section:AddSlider({ Text = "Hit Tracer Duration", Flag = "ExtHitTracerDuration", Min = 0.1, Max = 2, Default = 0.35, Rounding = 0.05 })

    local status_section = utility:AddSection({ Title = "Status", Side = 2 })
    Ext.status_label = status_section:AddLabel({ Text = "Extended v" .. EXT_VERSION .. " | " .. guard_summary() .. " | client-side" })
    end)

    Ext.menu_failures = failures
    return true, failures
end

-- Finds Fallen Ultimate's Library. v1.3.0 only looked at getgenv().Library and
-- toasts showed that key is nil in some executors/builds even while the menu is
-- open, so now fall back to scanning getgenv() values and the GC heap (getgc)
-- for the Library table itself (Directory "UltimateV3", Flags, Window, AddTab,
-- AddPage, Unload).
local last_gc_reason = "getgc not scanned yet"

local function library_validate(lib)
    if type(lib) ~= "table" then return false, "not a table" end
    local ok_w, window = pcall(function() return lib.Window end)
    if not ok_w or type(window) ~= "table" then return false, "Library.Window missing" end
    local ok_i, items = pcall(function() return window.Items end)
    if not ok_i or type(items) ~= "table" then return false, "Library.Window.Items missing" end
    local ok_t, add_tab = pcall(function() return lib.AddTab end)
    if not ok_t or type(add_tab) ~= "function" then return false, "Library.AddTab missing" end
    local ok_p, add_page = pcall(function() return lib.AddPage end)
    if not ok_p or type(add_page) ~= "function" then return false, "Library.AddPage missing" end
    return true, "ok"
end

local function raw_looks_like_library(t)
    if type(t) ~= "table" then return false end
    local add_tab = rawget(t, "AddTab")
    local add_page = rawget(t, "AddPage")
    if type(add_tab) ~= "function" or type(add_page) ~= "function" then
        return rawget(t, "Directory") == "UltimateV3" and type(rawget(t, "Window")) == "table"
    end
    return type(rawget(t, "Flags")) == "table" and type(rawget(t, "Window")) == "table"
end

local function gc_find_library()
    if type(getgc) ~= "function" then return nil, "getgc unavailable" end
    local ok_list, list = pcall(getgc, true)
    if not ok_list or type(list) ~= "table" then
        ok_list, list = pcall(getgc)
    end
    if not ok_list or type(list) ~= "table" then return nil, "getgc call failed" end
    local best, best_score, seen, candidates = nil, 0, 0, 0
    for i = 1, #list do
        local t = list[i]
        if type(t) == "table" then
            seen = seen + 1
            if raw_looks_like_library(t) then
                candidates = candidates + 1
                local score = 0
                if rawget(t, "Directory") == "UltimateV3" then score = score + 8 end
                local win = rawget(t, "Window")
                if type(win) == "table" then
                    local title = rawget(win, "Title")
                    if type(title) == "string" and string.find(title, "Ultimate", 1, true) then score = score + 4 end
                end
                if type(rawget(t, "CreateWindow")) == "function" then score = score + 2 end
                if type(rawget(t, "Notify")) == "function" then score = score + 1 end
                if score > best_score then best, best_score = t, score end
                if best_score >= 12 then break end
            end
        end
    end
    if best then
        return best, "getgc scan: candidate score " .. tostring(best_score) .. " (" .. tostring(candidates) .. " found)"
    end
    return nil, "getgc scan: no Library table among " .. tostring(seen) .. " tables"
end

local function library_env_lookup()
    local direct = rawget(genv, "Library")
    if type(direct) == "table" then
        local ok, why = library_validate(direct)
        if ok then return direct, "getgenv().Library" end
    end
    local lu = rawget(genv, "FallenUltimate")
    if type(lu) == "table" then
        local ok_l, inner = pcall(function() return lu.Library end)
        if ok_l and type(inner) == "table" then
            local ok, why = library_validate(inner)
            if ok then return inner, "getgenv().FallenUltimate.Library" end
        end
    end
    local ok_scan, found = pcall(function()
        for k, v in pairs(genv) do
            if type(v) == "table" and v ~= direct and raw_looks_like_library(v) then
                local ok_v, why = library_validate(v)
                if ok_v then return v, k end
            end
        end
        return nil, nil
    end)
    if ok_scan and type(found) == "table" then return found, "getgenv() key scan" end
    return nil, nil
end

-- Returns Library when Fallen Ultimate's window is ready, else nil + reason.
-- allow_gc throttles the getgc heap scan (it walks every table).
local function discover_library(allow_gc)
    local lib, src = library_env_lookup()
    if lib then return lib, src end
    if allow_gc then
        local gc_lib, gc_why = gc_find_library()
        last_gc_reason = tostring(gc_why)
        if gc_lib then return gc_lib, "getgc scan" end
    end
    return nil, "getgenv().Library is nil; " .. tostring(last_gc_reason)
end

-- ============================================================================
-- 13. CLEANUP
-- ============================================================================
local function cleanup()
    if not Ext.alive then return end
    Ext.alive = false
    for _, conn in pairs(Ext.connections) do pcall(function() conn:Disconnect() end) end
    Ext.connections = {}

    uninstall_hit_hook()
    destroy_hitsounds()
    hit_marker.token = hit_marker.token + 1
    if hit_marker.gui then
        pcall(function() hit_marker.gui:Destroy() end)
        hit_marker.gui = nil
        hit_marker.label = nil
    end

    pcall(self_vis_clear)
    if self_vis.highlight then
        pcall(function() self_vis.highlight:Destroy() end)
        self_vis.highlight = nil
    end
    for _, h in pairs(esp_highlights.entries) do pcall(function() h:Destroy() end) end
    esp_highlights.entries = {}
    for char, _ in pairs(boxes.entries) do box_esp_destroy(char) end
    for obj, e in pairs(world_esp.entries) do pcall(function() e.label:Destroy() end) end
    world_esp.entries = {}
    for _, e in pairs(arrows.entries) do pcall(function() e.holder:Destroy() end) end
    arrows.entries = {}
    for _, e in pairs(tracers.entries) do pcall(function() e.line:Destroy() end) end
    tracers.entries = {}

    if boxes.gui then pcall(function() boxes.gui:Destroy() end) boxes.gui = nil end
    if world_esp.gui then pcall(function() world_esp.gui:Destroy() end) world_esp.gui = nil end
    if arrows.gui then pcall(function() arrows.gui:Destroy() end) arrows.gui = nil end
    if tracers.gui then pcall(function() tracers.gui:Destroy() end) tracers.gui = nil end
    if crosshair.gui then pcall(function() crosshair.gui:Destroy() end) crosshair.gui = nil end
    crosshair.outlines = {}
    crosshair.lines = {}
    crosshair.dot = nil
    crosshair.dot_outline = nil
    if hui_root then pcall(function() hui_root:Destroy() end) hui_root = nil end

    if Ext.tab then
        pcall(function()
            if Ext.tab.Items and Ext.tab.Items.Button and Ext.tab.Items.Button.Instance then Ext.tab.Items.Button.Instance:Destroy() end
            if Ext.tab.Items and Ext.tab.Items.Pages and Ext.tab.Items.Pages.Instance then Ext.tab.Items.Pages.Instance:Destroy() end
            if type(Ext.tab.Destroy) == "function" then Ext.tab:Destroy() end
        end)
        Ext.tab = nil
    end
    if genv.FallenExtended == Ext then genv.FallenExtended = nil end
end

-- ============================================================================
-- 14. BOOT
-- ============================================================================
local function boot_warn(msg)
    Ext.last_error = tostring(msg)
    warn("[FallenExt] " .. tostring(msg))
end

notify("Fallen Extended v" .. EXT_VERSION .. " starting")

-- 1) Prefer Fallen Ultimate's Library when it is actually running. The Dec 2026
--    probe showed it usually is NOT loaded at all: getgenv().Library nil, no
--    Library table among 9266 getgc tables, no Fallen ScreenGui. Its May 2026
--    build cannot boot in the current game anyway (waits for removed
--    SettingsModule / AssetContainer). So poll quickly and, if no real Library
--    appears, build the built-in standalone window instead of waiting 3 min.
local lib, lib_why = nil, "not checked"
local lib_start = os.clock()
local last_gc_try = -100
while os.clock() - lib_start < 5 do
    local allow_gc = (os.clock() - lib_start) >= 1 and (os.clock() - last_gc_try) >= 2
    if allow_gc then last_gc_try = os.clock() end
    lib, lib_why = discover_library(allow_gc)
    if lib then break end
    task_wait(0.2)
end
local discover_why = lib_why
local standalone = false
if not lib then
    local ok_own, own_res = pcall(build_standalone_library)
    if ok_own and type(own_res) == "table" then
        lib = own_res
        standalone = true
        Ext.standalone = true
        boot_warn("Fallen Ultimate not found (" .. tostring(discover_why) .. ") - built-in standalone menu built")
        notify("Fallen Extended v" .. EXT_VERSION .. ": Fallen Ultimate not running - standalone menu built")
    else
        boot_warn("standalone menu failed: " .. tostring(own_res))
        notify("Fallen Extended: standalone menu failed: " .. tostring(own_res))
        return
    end
end
Ext.library = lib
Ext.library_source = standalone and "standalone" or discover_why
Ext.alive = true
genv.FallenExtended = Ext
if not standalone and discover_why ~= "getgenv().Library" then
    boot_warn("Library found via " .. tostring(discover_why))
    notify("Fallen Extended: Library found via " .. tostring(discover_why))
end

-- Fallen's unload must take us down with it.
local old_unload = rawget(lib, "Unload")
if type(old_unload) == "function" then
    lib.Unload = function(self, ...)
        pcall(cleanup)
        return old_unload(self, ...)
    end
end

local ok_menu, menu_res = pcall(build_menu, lib)
if not ok_menu then
    boot_warn("menu injection failed: " .. tostring(menu_res))
    notify("Fallen Extended: menu injection failed: " .. tostring(menu_res))
    cleanup()
    return
end
if type(menu_res) == "table" and #menu_res > 0 then
    boot_warn("menu built with " .. tostring(#menu_res) .. " failed part(s): " .. tostring(menu_res[1]))
    notify("Extended tab added with errors: " .. tostring(menu_res[1]))
else
    if standalone then
        boot_warn("standalone menu built (tab 'Extended')")
        notify("Fallen Extended v" .. EXT_VERSION .. ": standalone menu ready")
    else
        boot_warn("tab 'Extended' injected into Fallen Ultimate")
        notify("Fallen Extended v" .. EXT_VERSION .. ": tab 'Extended' added to Fallen Ultimate")
    end
end

-- Guard bypass: both layers, retried while the AC scripts spin up. Never
-- blocks the boot, never kicks; the Status label reflects what got installed.
task_spawn(function()
    if type(filtergc) ~= "function" then
        boot_warn("guard: filtergc unavailable, bypass skipped (executor without filtergc)")
        update_guard_status()
        return
    end
    local guard_deadline = os.clock() + 120
    while Ext.alive and os.clock() < guard_deadline do
        local ok_scan, scan_err = pcall(guard_scan_once)
        if not ok_scan then guard.last_error = tostring(scan_err) end
        update_guard_status()
        if guard.table_ok and guard.closures > 0 then break end
        task_wait(guard.runs <= 10 and 2 or 5)
    end
    update_guard_status()
    boot_warn("guard: " .. guard_summary() .. (guard.last_error and (" (" .. tostring(guard.last_error) .. ")") or ""))
end)

-- 2) Features stay off until we are really in a Fallen Survival round.
local ready, gate_why = server_state()
local gate_start = os.clock()
local gate_notified = false
while not ready do
    task_wait(0.25)
    ready, gate_why = server_state()
    local elapsed = os.clock() - gate_start
    if not ready and elapsed >= 20 and not gate_notified then
        gate_notified = true
        boot_warn("server gate waiting: " .. tostring(gate_why))
        notify("Fallen Extended: tab ready, waiting for server (" .. tostring(gate_why) .. ")")
    end
end

lp = Players.LocalPlayer
refresh_clan_shared()

install_hit_hook()

Ext.connections.render = RunService.RenderStepped:Connect(function(dt)
    if not Ext.alive then return end
    local ok, err = pcall(function()
        self_vis_update()
        esp_highlights_update()
        boxes_update()
        world_update()
        arrows_update()
        tracers_update()
        crosshair_update(dt)
    end)
    if not ok then
        Ext.error_count = Ext.error_count + 1
        Ext.last_error = tostring(err)
        if Ext.error_count == 1 then
            warn("[FallenExt] render error: " .. Ext.last_error)
        end
    end
end)

Ext.connections.player_removing = Players.PlayerRemoving:Connect(function(player)
    arrow_entry_destroy(player)
    local h = esp_highlights.entries[player]
    if h then
        pcall(function() h:Destroy() end)
        esp_highlights.entries[player] = nil
    end
    local te = tracers.entries[player]
    if te then
        pcall(function() te.line:Destroy() end)
        tracers.entries[player] = nil
    end
    if player.Character then box_esp_destroy(player.Character) end
end)

-- ClanController can reload between rounds; refresh its shared table quietly.
task_spawn(function()
    while Ext.alive do
        task_wait(5)
        if Ext.alive then refresh_clan_shared() end
    end
end)

-- VFXModule may not be require-able on the very first tick; retry quietly.
task_spawn(function()
    for i = 1, 60 do
        if hit_hook.installed or not Ext.alive then break end
        if install_hit_hook() then break end
        task_wait(1)
    end
    if Ext.alive and not hit_hook.installed then
        boot_warn("VFXModule hit hook not installed (hit sounds/marker/hit tracers will idle)")
    end
end)

if standalone then
    notify("Fallen Extended v" .. EXT_VERSION .. " active: standalone menu ready")
else
    notify("Fallen Extended v" .. EXT_VERSION .. " active: tab 'Extended' ready")
end
pcall(function()
    lib:Notify({ Title = "Extended v" .. EXT_VERSION .. " active", Lifetime = 4 })
end)
