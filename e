pcall(function()
    loadstring(game:HttpGet("https://raw.githubusercontent.com/Pixeluted/adoniscries/refs/heads/main/Source.lua"))()
end)

local ActiveTheme = "AmberGlow"
local Rayfield

--ConsoleCopy (Ring buffer capturing last 200 print lines for clipboard copy)
local _consoleBuf = {}
local _consoleCap = 200
local _origPrint  = print
print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do
        parts[i] = tostring(select(i, ...))
    end
    local line = table.concat(parts, "\t")
    table.insert(_consoleBuf, line)
    if #_consoleBuf > _consoleCap then table.remove(_consoleBuf, 1) end
    _origPrint(...)
end

local Players            = game:GetService("Players")
local UserInputService   = game:GetService("UserInputService")
local VIM                = game:GetService("VirtualInputManager")
local RunService         = game:GetService("RunService")
local PathfindingService = game:GetService("PathfindingService")

local Player    = Players.LocalPlayer
local PlayerGui = Player:WaitForChild("PlayerGui")

local CFG = {
    clickOffsets       = Vector2.new(0, 50),
    battleLoopWait     = 0.03,
    nextBattleCooldown = 0.05,
    postBattleDelay    = 0.1,
    catchDelay         = 0.5,
    debugMode          = false,
    scanRemotesOnStart = true,
}

local State = {
    botActive          = false,
    autoFindActive     = false,
    autoFightActive    = false,
    autoRunActive      = false,
    autoCatchActive    = false,
    autoFishActive     = false,
    selectedRod        = "Old Rod",
    inBattle           = false,
    lastBattleSeen     = false,
    totalEncounters    = 0,
    shinyEncounters    = 0,
    specialEncounters  = 0,
    variantCaughtCount = 0,
    desiredEncounters  = 0,
    doorPosition       = nil,
    discoveredRemotes  = {},
    encounterHistory   = {},
    moveUsageStats     = {0, 0, 0, 0},
    remoteSpyActive    = false,
    lastShinyName      = "none",
    shinyCaughtCount   = 0,
    legendCaughtCount  = 0,
    capturedBattleRemote = nil,
    capturedBattleArgs   = {},
    capturedAlolanRemote = nil,
    capturedAlolanArgs   = nil,
}

local startTime = tick()
local wildBattleRemote = nil

local Live = {
    inBattle        = false,
    inputReady      = false,
    foeName         = "none",
    isShiny         = false,
    isVariant       = false,
    isLegendary     = false,
    isHA            = false,
    data            = {},
    settled         = false,
    variantChecked  = false,
    _battleStart       = 0,
    _variantSince      = 0,
    _inputReadySince   = 0,
    _captureRateAt     = 0,   -- tick() when captureRate first appeared (foe data object ready)
    _readyToRecord     = false, -- true once captureRate loaded + 0.5s grace for shiny to flip
    _recordedNames     = {},   -- set of names recorded this battle (supports doubles/trainers)
}

local AutoHealEnabled = false

-- ======= AutoHealBase detection / de-hash (inlined from AutoHealBase.lua) =======
local RS_AH = game:GetService("ReplicatedStorage")

local AutoHealCaptured = {
    remote = nil,
    remoteId = nil,
    token = nil,
    hash1 = nil,
    hash2 = nil,
    command = "getPartyPokeBalls"
}

local AUTOHEAL_MANUAL_REMOTE_ID = "07d1f1cd6b813ce7ef5d4668bc4192c773983d88d88bb3117d23a1a8b6500ca2"
local AUTOHEAL_MANUAL_TOKEN     = "Vs9e3!#/2IWSu_>)(gsk"
local AUTOHEAL_MANUAL_HASH1     = "0ead225880d2a24148ccb1c4f63afe763a16fc13d96fe5ab0d5bf557adc450fc"
local AUTOHEAL_MANUAL_HASH2     = "2cc3b368ddec51e5cf48d540b7be71f539889e5e24d0f915205811384d581906"

local function ah_isTokenString(s)
    if typeof(s) ~= "string" then return false end
    if #s < 5 or #s > 50 then return false end
    if s:match("%W") then return true end
    if s:match("%u") and s:match("%l") then return true end
    return false
end

local function ah_isHash64Hex(s)
    if typeof(s) ~= "string" then return false end
    return #s == 64 and s:match("^[0-9a-fA-F]+$") ~= nil
end

local function ah_isTargetCommand(s)
    if typeof(s) ~= "string" then return false end
    return s == "getPartyPokeBalls" or s:find("PartyPokeBalls") or s:find("getParty")
end

local function ah_getRemoteById(id)
    local ok, rem = pcall(function()
        return RS_AH:WaitForChild("Remote"):WaitForChild(id, 1)
    end)
    if ok and rem then return rem end
    return nil
end

local ah_hooked = false
local ah_oldNamecall

local function ah_tryHookNamecall()
    if ah_hooked then return true end
    if type(hookmetamethod) == "function" then
        pcall(function()
            ah_oldNamecall = hookmetamethod(game, "__namecall", function(self, ...)
                local method = getnamecallmethod()
                if method == "FireServer" or method == "InvokeServer" then
                    local args = {...}
                    if args and #args >= 4 and ah_isTargetCommand(args[4]) then
                        local remoteName = tostring(self)
                        AutoHealCaptured.remote   = self
                        AutoHealCaptured.remoteId = remoteName
                        if ah_isTokenString(args[1]) then
                            AutoHealCaptured.token = args[1]
                        end
                        if ah_isHash64Hex(args[2]) then
                            AutoHealCaptured.hash1 = args[2]
                        end
                        if ah_isHash64Hex(args[3]) then
                            AutoHealCaptured.hash2 = args[3]
                        end
                        print("[AutoCapture] Found target remote call!")
                        print("  Remote ID:", remoteName)
                        print("  Token:", AutoHealCaptured.token)
                        print("  Hash1:", AutoHealCaptured.hash1)
                        print("  Hash2:", AutoHealCaptured.hash2)
                    end
                end
                return ah_oldNamecall(self, ...)
            end)
            ah_hooked = true
        end)
    else
        pcall(function()
            local mt = getrawmetatable(game)
            ah_oldNamecall = mt.__namecall
            setreadonly(mt, false)
            mt.__namecall = function(self, ...)
                local method = getnamecallmethod()
                if method == "FireServer" or method == "InvokeServer" then
                    local args = {...}
                    if args and #args >= 4 and ah_isTargetCommand(args[4]) then
                        AutoHealCaptured.remote   = self
                        AutoHealCaptured.remoteId = tostring(self)
                        if ah_isTokenString(args[1]) then
                            AutoHealCaptured.token = args[1]
                        end
                        if ah_isHash64Hex(args[2]) then
                            AutoHealCaptured.hash1 = args[2]
                        end
                        if ah_isHash64Hex(args[3]) then
                            AutoHealCaptured.hash2 = args[3]
                        end
                    end
                end
                return ah_oldNamecall(self, ...)
            end
            setreadonly(mt, true)
            ah_hooked = true
        end)
    end
    return ah_hooked
end

local function ah_scanGCForValues()
    if not (type(getgc) == "function" and type(getconstants) == "function") then
        return
    end
    print("[Scanning] Looking for values in memory...")
    for _, v in ipairs(getgc(true)) do
        if typeof(v) == "function" and islclosure(v) then
            local ok, consts = pcall(getconstants, v)
            if ok and type(consts) == "table" then
                for _, c in ipairs(consts) do
                    if not AutoHealCaptured.token and ah_isTokenString(c) and not ah_isHash64Hex(c) then
                        AutoHealCaptured.token = c
                        print("[Scan] Found potential token:", c)
                    end
                    if not AutoHealCaptured.hash1 and ah_isHash64Hex(c) then
                        AutoHealCaptured.hash1 = c
                        print("[Scan] Found potential hash1:", c:sub(1,10).."...")
                    elseif AutoHealCaptured.hash1 and not AutoHealCaptured.hash2 and ah_isHash64Hex(c) and c ~= AutoHealCaptured.hash1 then
                        AutoHealCaptured.hash2 = c
                        print("[Scan] Found potential hash2:", c:sub(1,10).."...")
                    end
                end
            end
        end
    end
    local remote = ah_getRemoteById(AUTOHEAL_MANUAL_REMOTE_ID)
    if remote then
        AutoHealCaptured.remote = remote
        AutoHealCaptured.remoteId = AUTOHEAL_MANUAL_REMOTE_ID
        print("[Scan] Found remote by manual ID")
    end
end

local function ah_executeRemoteCall()
    if not AutoHealCaptured.remote then
        AutoHealCaptured.remote = ah_getRemoteById(AUTOHEAL_MANUAL_REMOTE_ID)
    end
    local token  = AutoHealCaptured.token or AUTOHEAL_MANUAL_TOKEN
    local hash1  = AutoHealCaptured.hash1 or AUTOHEAL_MANUAL_HASH1
    local hash2  = AutoHealCaptured.hash2 or AUTOHEAL_MANUAL_HASH2
    local remote = AutoHealCaptured.remote
    if not remote then
        return false, "Remote not found!"
    end
    if not token or not hash1 or not hash2 then
        return false, "Missing token or hashes!"
    end
    local args = {
        token,
        hash1,
        hash2,
        "getPartyPokeBalls"
    }
    local success, result = pcall(function()
        return remote:InvokeServer(unpack(args))
    end)
    if success then
        print("[Execute] Remote called successfully!")
        print("[Execute] Result:", typeof(result) == "table" and "Table received" or tostring(result))
        return true, result
    else
        return false, "Execution failed: " .. tostring(result)
    end
end

-- Kick off the same detection/de-hash flow as AutoHealBase.lua
task.spawn(function()
    task.wait(1)
    pcall(ah_tryHookNamecall)
    pcall(ah_scanGCForValues)
end)

-- Core heal executor (no toggle check) so we can reuse it
local function TriggerHealNow()
    task.spawn(function()
        task.wait(0.3)
        ah_executeRemoteCall()
    end)
end

-- Used by the auto-heal toggle: only fires when enabled
local function GlobalAutoHeal()
    if not AutoHealEnabled then return end
    TriggerHealNow()
end

local KeepPokemon = {}

-- Positions confirmed from workspace scan:
--   LabLoader NPC  @(785.9, 406.1, 406.7)
--   Nurse NPC      @(814.6, 406.0, 402.4)
--   Dummy spawns near thingthing model @(790.1, 406.1, 412.5)
--   POS_NURSE_STOP = 9 units in front of nurse (same Z, lower X) so pathfinding
--   stops at the desk rather than pathing behind it.
local ExpFarm = {
    active        = false,
    inBattleMode  = false,
    restSlot      = 3,
    loopCount     = 0,
    POS_LABLOADER = Vector3.new(785.9, 406.1, 406.7),
    POS_DUMMY     = Vector3.new(790.1, 406.1, 412.5),
    POS_NURSE_STOP= Vector3.new(807.0, 406.0, 406.0),
}
local ExpFarmStatusLbl = nil

local Main
for _, v in pairs(getgc(true)) do
    if typeof(v) == "table" and rawget(v, "DataManager") then
        Main = v
        break
    end
end

-- ============================================================
--  EXPLOIT UTILITIES  (single shared layer for the whole bot)
-- ============================================================

-- Fire every Lua connection on a GuiButton signal without needing screen coords.
-- Falls back to VIM centre-click if no Lua connections exist (CoreGui buttons).
local function fireButton(btn)
    if not btn then return false end
    local fired = false
    -- Try MouseButton1Click connections first
    pcall(function()
        for _, c in pairs(getconnections(btn.MouseButton1Click)) do
            c:Fire(); fired = true
        end
    end)
    if not fired then
        pcall(function()
            for _, c in pairs(getconnections(btn.Activated)) do
                c:Fire(); fired = true
            end
        end)
    end
    -- Last-resort: VIM click at button centre (no external position needed)
    if not fired then
        pcall(function()
            local p = btn.AbsolutePosition
            local s = btn.AbsoluteSize
            if s.X <= 0 or s.Y <= 0 then return end
            local x = p.X + s.X / 2
            local y = p.Y + s.Y / 2 + 50
            VIM:SendMouseButtonEvent(x, y, 0, true,  game, 0)
            task.wait(0.04)
            VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
            fired = true
        end)
    end
    return fired
end

-- Quickly opens the left menu then Pokemon party once on script start.
local function QuickOpenPokemonPartyOnce()

    local function click(btn)
        if not btn then return end
        for _,v in pairs(getconnections(btn.MouseButton1Click)) do
            v:Fire()
        end
    end

    -- Open Party
    local partyBtn = PlayerGui.MainGui.Menu.MainContainer:FindFirstChild("Party", true)

    if partyBtn then
        click(partyBtn)
        task.wait(1)
    end

    -- Close Party
    local cancelBtn = PlayerGui.MainGui.PartyBackdrop:FindFirstChild("CancelButton", true)

    if cancelBtn then
        click(cancelBtn)
    end
end


-- Find a GuiButton inside a named container within MainGui.BattleGui.
local function getBattleBtn(parentName)
    local btn = nil

    pcall(function()
        local bg = PlayerGui:FindFirstChild("MainGui")
        bg = bg and bg:FindFirstChild("BattleGui")

        if not bg or not bg.Visible then return end

        local par = bg:FindFirstChild(parentName)
        if not par then return end

        btn = par:FindFirstChildWhichIsA("ImageButton")
           or par:FindFirstChild("Button")
    end)

    return btn
end

-- Find a GuiButton inside a named container within MainGui.BattleGui.
local function getBattleBtn(parentName)
    local btn = nil
    pcall(function()
        local bg = PlayerGui:FindFirstChild("MainGui")
        bg = bg and bg:FindFirstChild("BattleGui")
        if not bg or not bg.Visible then return end
        local par = bg:FindFirstChild(parentName)
        if not par then return end
        btn = par:FindFirstChildWhichIsA("ImageButton")
           or par:FindFirstChild("Button")
    end)
    return btn
end

-- Fire a battle GUI button. Waits for the button to stop animating (2 stable frames)
-- before firing so we don't click mid-slide (e.g. Fight button entering at Y=-217).
local function clickBattleButton(parentName, waitSecs)
    waitSecs = waitSecs or 3
    local deadline    = tick() + waitSecs
    local stableCount = 0
    local lastCY      = nil
    while tick() < deadline do
        local btn = getBattleBtn(parentName)
        if btn and btn.AbsoluteSize.X > 0 then
            local cy = btn.AbsolutePosition.Y + btn.AbsoluteSize.Y / 2
            if lastCY ~= nil and math.abs(cy - lastCY) <= 1 then
                stableCount = stableCount + 1
            else
                stableCount = 0
            end
            lastCY = cy
            if stableCount >= 2 then
                return fireButton(btn)
            end
        else
            stableCount = 0
            lastCY = nil
        end
        task.wait(0.04)
    end
    return false
end

local function clickRunButton()
    local ok, result = pcall(function()
        local btn = getBattleBtn("Run")
        if not btn then return false end
        return fireButton(btn)
    end)
    return ok and result == true
end

local function clickGui(guiObj)
    if not guiObj then return false end
    local btn = guiObj
    if not (btn:IsA("ImageButton") or btn:IsA("TextButton")) then
        btn = guiObj:FindFirstChild("Button") or guiObj:FindFirstChildWhichIsA("ImageButton")
           or guiObj:FindFirstChildWhichIsA("TextButton") or guiObj
    end
    return fireButton(btn)
end

local function getCenterPosition(guiObj)
    if not guiObj then return 0, 0 end
    local ok, pos, size = pcall(function()
        return guiObj.AbsolutePosition, guiObj.AbsoluteSize
    end)
    if not ok or not pos or not size then return 0, 0 end
    return math.floor(pos.X + size.X / 2), math.floor(pos.Y + size.Y / 2)
end

local function safeGet(t, ...)
    local cur = t
    for _, k in ipairs({...}) do
        if cur == nil then return nil end
        if type(cur) ~= "table" then return nil end
        local val = rawget(cur, k)
        if val == nil and type(k) == "number" then
            val = rawget(cur, tostring(k))
        elseif val == nil and type(k) == "string" then
            local n = tonumber(k)
            if n then val = rawget(cur, n) end
        end
        if val == nil then val = cur[k] end
        cur = val
    end
    return cur
end

local function deepFind(t, predicate, depth)
    if depth == nil then depth = 0 end
    if depth > 6 or type(t) ~= "table" then return nil end
    for _, v in pairs(t) do
        if predicate(v) then return v end
        local found = deepFind(v, predicate, depth + 1)
        if found then return found end
    end
    return nil
end

local function deepFindAll(t, predicate, results, depth)
    results = results or {}
    if depth == nil then depth = 0 end
    if depth > 5 or type(t) ~= "table" then return results end
    for k, v in pairs(t) do
        if predicate(k, v) then table.insert(results, {key=k, val=v}) end
        deepFindAll(v, predicate, results, depth + 1)
    end
    return results
end

local function notify(title, content, duration)
    pcall(function()
        Rayfield:Notify({Title = title, Content = content, Duration = duration or 4})
    end)
end

local LetterMap = {}
local function keyForOffset(ox, oy)
    return string.format("%d,%d", math.floor(ox + 0.5), math.floor(oy + 0.5))
end
local function buildLetterMap()
    local lc = {
        {2,84,"a"},{27,83,"b"},{55,84,"c"},{77,83,"d"},{106,84,"e"},
        {131,84,"f"},{150,84,"g"},{177,84,"h"},{204,84,"i"},{228,84,"k"},
        {253,84,"l"},{264,84,"m"},{304,84,"n"},{331,84,"o"},{359,84,"p"},
        {415,84,"r"},{434,84,"s"},{455,84,"t"},{474,84,"u"},{498,84,"v"},
        {525,84,"w"},{589,84,"y"},{613,84,"z"},{248,84,"j"},{387,84,"q"},
        {551,84,"x"},
    }
    local uc = {
        {3,14,"A"},{38,14,"B"},{66,14,"C"},{99,14,"D"},{132,14,"E"},
        {161,14,"F"},{188,14,"G"},{224,14,"H"},{258,14,"I"},{269,14,"J"},
        {295,14,"K"},{328,14,"L"},{352,14,"M"},{395,14,"N"},{432,14,"O"},
        {470,14,"P"},{497,14,"Q"},{537,14,"R"},{566,14,"S"},{591,14,"T"},
        {619,14,"U"},{651,14,"V"},{684,14,"W"},{718,14,"X"},{756,14,"Y"},
        {793,14,"Z"},
    }
    local sp = {{273,153,"♂"},{307,152,"♀"},{121,222,"'"}}
    for _, e in ipairs(lc) do LetterMap[keyForOffset(e[1],e[2])] = e[3] end
    for _, e in ipairs(uc) do LetterMap[keyForOffset(e[1],e[2])] = e[3] end
    for _, e in ipairs(sp) do LetterMap[keyForOffset(e[1],e[2])] = e[3] end
end
buildLetterMap()

local function getPokemonNameFromGui()
    local ok, name = pcall(function()
        local backGui = PlayerGui:FindFirstChild("BackGui", true)
        if not backGui then return nil end
        local foeHealth = backGui:FindFirstChild("FoeHealthGui", true)
        if not foeHealth then return nil end
        local nameContainer = foeHealth:FindFirstChild("NameContainer", true)
        if not nameContainer then return nil end
        local frame = nameContainer:FindFirstChild("Frame", true)
        if not frame then return nil end
        local n = ""
        for _, v in ipairs(frame:GetChildren()) do
            if v:IsA("ImageLabel") and v.ImageRectOffset then
                local k = keyForOffset(v.ImageRectOffset.X, v.ImageRectOffset.Y)
                n = n .. (LetterMap[k] or "")
            end
        end
        return n ~= "" and n:lower() or nil
    end)
    return (ok and name) or nil
end

local function getPath(inst)
    if not inst then return "nil" end
    local ok, p = pcall(function()
        local path = inst.Name
        local par  = inst.Parent
        while par and par ~= game do path = par.Name.."."..path; par = par.Parent end
        return "game."..path
    end)
    return ok and p or tostring(inst)
end

-- __namecall hook: intercepts all FireServer/InvokeServer calls globally.
-- Captures: battle move remote, Alolan arcade remote, pokeball throw remote,
--           nurse heal remote, wild encounter trigger.
-- Also powers the Remote Spy verbose logging mode.
local function setupBattleCapture()
    local ok, mt = pcall(getrawmetatable, game)
    if not ok or not mt then return end
    local oldNamecall = mt.__namecall
    pcall(setreadonly, mt, false)
    mt.__namecall = newcclosure(function(self, ...)
        local method = getnamecallmethod()
        if method == "FireServer" or method == "InvokeServer" then
            local args = {...}
            local selfName = pcall(function() return self.Name end) and self.Name or ""

            -- Battle move selection (arg[5]=="choose", arg[6]=="p1")
            if args[5] == "choose" and args[6] == "p1" then
                State.capturedBattleRemote = self
                State.capturedBattleArgs   = args
            end

            -- Alolan arcade reward
            if args[4] == "AlolanReward" then
                State.capturedAlolanRemote = self
                State.capturedAlolanArgs   = {args[1], args[2], args[3], args[4]}
            end

            -- Pokeball throw: arg[1] is usually the ball name string
            if type(args[1]) == "string" and args[1]:lower():find("ball") then
                State.capturedBattleRemote = State.capturedBattleRemote or self
            end

            -- Nurse / heal remote detection (kept only for logging; capture is handled by AutoHealBase inlined logic)
            if type(args[1]) == "string" and (args[1]:lower():find("heal") or selfName:lower():find("heal") or selfName:lower():find("nurse")) then
                print("[RemoteCapture] Nurse/Heal remote: " .. getPath(self))
            end

            -- Wild encounter trigger
            if type(args[1]) == "string" and (args[1]:lower():find("wild") or args[1]:lower():find("encounter")) then
                wildBattleRemote = self
                print("[RemoteCapture] Wild encounter remote: " .. getPath(self))
            end

            -- Remote Spy verbose output
            if State.remoteSpyActive then
                print("[RemoteSpy]", method, getPath(self))
                for i, v in ipairs(args) do
                    local vt = type(v)
                    if vt == "table" then
                        local keys = {}
                        for k in pairs(v) do table.insert(keys, tostring(k)) end
                        print("  arg"..i.." = TABLE{"..table.concat(keys,","):sub(1,120).."}")
                    else
                        print("  arg"..i.." = ["..vt.."] "..tostring(v))
                    end
                end
            end
        end
        return oldNamecall(self, ...)
    end)
    pcall(setreadonly, mt, true)
end
pcall(setupBattleCapture)

local Utility = {}

function Utility.GetFullPath(instance)
    if not instance then return "nil" end
    local path   = instance.Name
    local parent = instance.Parent
    while parent and parent ~= game do
        path   = parent.Name .. "." .. path
        parent = parent.Parent
    end
    return "game." .. path
end

function Utility.StringContains(text, keyword)
    if not text or not keyword then return false end
    return string.find(string.lower(text), string.lower(keyword)) ~= nil
end

local RemoteScanner = {}

function RemoteScanner.ScanAll()
    local found = {}
    for _, v in ipairs(game:GetDescendants()) do
        if v:IsA("RemoteEvent") or v:IsA("RemoteFunction")
        or v:IsA("BindableEvent") or v:IsA("BindableFunction") then
            table.insert(found, {
                name     = v.Name,
                class    = v.ClassName,
                path     = Utility.GetFullPath(v),
                instance = v,
            })
        end
    end
    State.discoveredRemotes = found
    return found
end

function RemoteScanner.SearchPath(keyword)
    print("\n===== PATH SEARCH: " .. tostring(keyword) .. " =====")
    for _, inst in ipairs(game:GetDescendants()) do
        if Utility.StringContains(inst.Name, keyword) then
            print(Utility.GetFullPath(inst))
        end
    end
    print("===== SEARCH COMPLETE =====\n")
end

function RemoteScanner.FindByKeyword(keyword)
    keyword = keyword:lower()
    local results = {}
    for _, r in ipairs(State.discoveredRemotes) do
        if r.name:lower():find(keyword, 1, true)
        or r.path:lower():find(keyword, 1, true) then
            table.insert(results, r)
        end
    end
    return results
end

function RemoteScanner.BuildRemoteMap()
    local map = {}
    for _, r in ipairs(State.discoveredRemotes) do
        local cat = "Other"
        local n   = r.name:lower()
        if n:find("battle") or n:find("fight") or n:find("combat") then
            cat = "Battle"
        elseif n:find("catch") or n:find("ball") or n:find("poke") then
            cat = "Catch"
        elseif n:find("heal") or n:find("hp") or n:find("rest") then
            cat = "Heal"
        elseif n:find("walk") or n:find("move") or n:find("path") or n:find("map") then
            cat = "Movement"
        elseif n:find("spawn") or n:find("wild") or n:find("encounter") then
            cat = "Encounter"
        end
        if not map[cat] then map[cat] = {} end
        table.insert(map[cat], r)
    end
    return map
end

local RemoteSpy = {
    Start = function() State.remoteSpyActive = true  end,
    Stop  = function() State.remoteSpyActive = false end,
}

local BattleDebugger = {}

local function tryReadActivePokemon(cb)
    local paths = {
        {"p1","active",1}, {"p1","active","1"},
        {"mySide","active",1},
        {"p1","pokemon",1},
        {"sides",1,"active",1},
    }
    for _, path in ipairs(paths) do
        local v = safeGet(cb, table.unpack(path))
        if v and type(v) == "table" and (v.hp ~= nil or v.species ~= nil) then
            return v
        end
    end
    return deepFind(cb, function(v)
        return type(v) == "table" and v.species ~= nil and v.hp ~= nil
    end) or {}
end

local function tryReadAllPlayerPokemon(cb)
    local players = {}
    local seen    = {}
    local function addPlayer(poke)
        if type(poke) ~= "table" then return end
        if poke.exists == false then return end
        if poke.hp == nil and poke.species == nil then return end
        if seen[poke] then return end
        seen[poke] = true
        table.insert(players, poke)
    end
    pcall(function()
        if Main and Main.Battle and type(Main.Battle.getPokemon) == "function" then
            for _, ident in ipairs({"p1a","p1b","p1"}) do
                local ok, poke = pcall(Main.Battle.getPokemon, ident)
                if ok then addPlayer(poke) end
            end
        end
    end)
    if #players == 0 then
        pcall(function()
            local p1side = cb.p1 or (cb.sides and cb.sides[1]) or cb.mySide
            if type(p1side) == "table" then
                local arr = p1side.active or p1side.pokemon
                if type(arr) == "table" then
                    for i = 1, 2 do addPlayer(arr[i] or arr[tostring(i)]) end
                end
            end
        end)
    end
    if #players == 0 then
        local first = tryReadActivePokemon(cb)
        if next(first) ~= nil then table.insert(players, first) end
    end
    return players
end

local function tryReadFoePokemon(cb)
    local paths = {
        {"p2","active",1},       {"p2","active","1"},
        {"yourSide","active",1},
        {"p1","foe","active",1}, {"p1","foe","active","1"},
        {"p2","pokemon",1},
        {"sides",2,"active",1},
        {"p1","foe","pokemon",1},
    }
    for _, path in ipairs(paths) do
        local v = safeGet(cb, table.unpack(path))
        if v and type(v) == "table" and (v.hp ~= nil or v.species ~= nil) then
            return v
        end
    end
    return deepFind(cb, function(v)
        return type(v) == "table" and v.species ~= nil and v.hp ~= nil and v.isOpponent == true
    end) or {}
end

local function tryReadAllFoePokemon(cb)
    local foes = {}
    local seen  = {}

    local function addFoe(poke)
        if type(poke) ~= "table" then return end
        if poke.exists == false then return end
        if poke.hp == nil and poke.species == nil then return end
        if seen[poke] then return end
        seen[poke] = true
        table.insert(foes, poke)
    end

    -- Primary: use the game's own getPokemon() with foe slot idents.
    -- Singles = "p2" or "p2a"; doubles = "p2a"+"p2b"; hordes = "p2a".."p2e".
    pcall(function()
        if Main and Main.Battle and type(Main.Battle.getPokemon) == "function" then
            for _, ident in ipairs({"p2a","p2b","p2c","p2d","p2e","p2"}) do
                local ok, poke = pcall(Main.Battle.getPokemon, ident)
                if ok then addFoe(poke) end
            end
        end
    end)

    -- Fallback: walk whatever active/pokemon arrays exist on the foe side.
    if #foes == 0 then
        pcall(function()
            local p2side = cb.p2 or (cb.sides and cb.sides[2])
            if type(p2side) == "table" then
                local arr = p2side.active or p2side.pokemon
                if type(arr) == "table" then
                    for i = 1, 6 do
                        addFoe(arr[i] or arr[tostring(i)])
                    end
                end
            end
        end)
    end

    -- Last resort: single-foe reader.
    if #foes == 0 then
        local first = tryReadFoePokemon(cb)
        if next(first) ~= nil then table.insert(foes, first) end
    end

    return foes
end

local function tryReadRequestMoves(cb)
    local sources = {
        cb.lastRequest,
        cb.mySide and type(cb.mySide) == "table" and cb.mySide.lastRequest,
        cb.mySide and type(cb.mySide) == "table" and cb.mySide.request,
        cb.p1 and type(cb.p1) == "table" and cb.p1.lastRequest,
        cb.p1 and type(cb.p1) == "table" and cb.p1.request,
        cb.fulfillingRequest,
    }
    for _, req in ipairs(sources) do
        if type(req) == "table" then
            local active = req.active
            if type(active) == "table" and type(active[1]) == "table" then
                local mvs = active[1].moves
                if type(mvs) == "table" and #mvs > 0 then
                    return mvs
                end
            end
        end
    end
    return nil
end

local function tableToMoveArray(t)
    if type(t) ~= "table" then return {} end
    local arr = {}
    if #t > 0 then
        for _, v in ipairs(t) do
            if type(v) == "table" then table.insert(arr, v) end
        end
        if #arr > 0 then return arr end
    end
    for k, v in pairs(t) do
        if type(v) == "table" then
            v._moveId = k
            table.insert(arr, v)
        end
    end
    return arr
end

local function looksLikeMovesTable(t)
    if type(t) ~= "table" then return false end
    local count = 0
    for _, v in pairs(t) do
        if type(v) == "table" then
            local hasMoveLike = v.pp ~= nil or v.maxPP ~= nil or v.totalPP ~= nil
                or v.id ~= nil or v.name ~= nil or v.move ~= nil
                or v.power ~= nil or v.basePower ~= nil
            if hasMoveLike then return true end
        end
        count = count + 1
        if count > 12 then return false end
    end
    return false
end

local function tryReadMoves(active)
    for _, key in ipairs({"moves","moveSet","moveset","moveList","knownMoves","learnedMoves","moveslots","slots"}) do
        local mv = active[key]
        if type(mv) == "table" then
            local arr = tableToMoveArray(mv)
            if #arr > 0 then return arr end
        end
    end
    local numbered = {}
    for i = 1, 4 do
        for _, pat in ipairs({"move","Move","slot","Slot","m","skill","Skill"}) do
            local mv = active[pat..i]
            if type(mv) == "table" then
                mv._moveId = mv._moveId or i
                table.insert(numbered, mv)
                break
            end
        end
    end
    if #numbered > 0 then return numbered end
    local found = deepFind(active, function(t)
        if type(t) ~= "table" then return false end
        local count, tableCount = 0, 0
        for _, v in pairs(t) do
            count = count + 1
            if type(v) == "table" then tableCount = tableCount + 1 end
            if count > 8 then return false end
        end
        return tableCount >= 1 and tableCount <= 6 and tableCount == count
    end)
    if found then return tableToMoveArray(found) end
    return {}
end

local function getMoveNameFromId(id, mv)
    if type(id) == "string" and #id > 0 and not tonumber(id) then return id end
    for _, key in ipairs({"name","moveName","displayName","move","moveId","label","title","key","alias","identifier"}) do
        local v = rawget(mv, key) or mv[key]
        if type(v) == "string" and #v > 0 and not tonumber(v) then return v end
    end
    for k, v in pairs(mv) do
        if type(v) == "string" and #v > 1 and not tonumber(v) and type(k) == "string" then
            if k:lower():find("name") or k:lower():find("move") or k:lower():find("label") then
                return v
            end
        end
    end
    if Main then
        local ok, name = pcall(function()
            for _, dbKey in ipairs({"MoveData","Moves","Data","MoveDB","moveData","moves"}) do
                local db = Main[dbKey]
                if type(db) == "table" then
                    local entry = rawget(db, id) or db[id]
                    if type(entry) == "table" then
                        local n = entry.name or entry.displayName or entry.moveName or entry.title
                        if type(n) == "string" and #n > 0 then return n end
                    end
                    if db.moves then
                        local entry2 = rawget(db.moves, id) or db.moves[id]
                        if type(entry2) == "table" then
                            local n = entry2.name or entry2.displayName
                            if type(n) == "string" and #n > 0 then return n end
                        end
                    end
                end
            end
        end)
        if ok and name then return name end
    end
    local sid = tostring(id)
    return "Move#" .. sid:sub(-5)
end

function BattleDebugger.GetLiveBattleData()
    local data = {
        active       = false,
        playerHP     = 0, playerMaxHP = 0,
        playerEnergy = 0,
        foeHP        = 0, foeMaxHP    = 0,
        foeName      = "none",
        foeShiny        = false,
        foeHiddenAbility = nil,
        foeGradient  = nil,
        foeReskin    = nil,
        foeLevel     = 0,
        playerName   = "none",
        playerLevel  = 0,
        turn         = 0,
        speed1       = 0,
        speed2       = 0,
        weatherID    = "none",
        moves        = {},
        rawPlayerActive = nil,
        rawFoeActive    = nil,
    }

    if not Main or not Main.Battle or not Main.Battle.currentBattle then
        return data
    end

    pcall(function()
        local cb = Main.Battle.currentBattle
        data.active = true
        data.turn   = cb.turn or 0

        local p1active = tryReadActivePokemon(cb)
        local p1foe    = tryReadFoePokemon(cb)

        data.rawPlayerActive = p1active
        data.rawFoeActive    = p1foe

        data.playerHP     = p1active.hp or 0
        data.playerMaxHP  = p1active.maxhp or p1active.maxHP or 0
        data.playerEnergy = p1active.energy or 0
        data.playerName   = type(p1active.species) == "string" and p1active.species:lower() or "none"
        data.playerLevel  = p1active.level or 0
        data.speed1       = p1active.spdStat or p1active.speed or 0

        data.foeHP    = p1foe.hp or 0
        data.foeMaxHP = p1foe.maxhp or p1foe.maxHP or 0
        data.foeName  = type(p1foe.species) == "string" and p1foe.species:lower() or "none"
        data.foeLevel = p1foe.level or 0
        data.speed2   = p1foe.spdStat or p1foe.speed or 0

        data.foeShiny     = not not p1foe.shiny
        data.foeLegendary = type(p1foe.captureRate) == "number" and p1foe.captureRate <= 5
        local function strField(v) return type(v) == "string" and v ~= "" and v or nil end
        data.foeGradient      = strField(p1foe.gradient)
        data.foeReskin        = strField(p1foe.reskin)
        data.foeHiddenAbility = strField(p1foe.hiddenAbility)
        data.rawFoePokemon = p1foe

        -- Read all foes for double/horde battles
        local allRaw = tryReadAllFoePokemon(cb)
        data.allFoes = {}
        for _, foe in ipairs(allRaw) do
            if type(foe) == "table" and (foe.hp ~= nil or foe.species ~= nil) then
                table.insert(data.allFoes, {
                    name          = type(foe.species) == "string" and foe.species:lower() or "none",
                    hp            = foe.hp or 0,
                    maxHP         = foe.maxhp or foe.maxHP or 0,
                    level         = foe.level or 0,
                    shiny         = not not foe.shiny,
                    legendary     = type(foe.captureRate) == "number" and foe.captureRate <= 5,
                    gradient      = strField(foe.gradient),
                    reskin        = strField(foe.reskin),
                    hiddenAbility = strField(foe.hiddenAbility),
                    raw           = foe,
                })
            end
        end

        -- Read all player pokemon for doubles display
        local allPlayerRaw = tryReadAllPlayerPokemon(cb)
        data.allPlayers = {}
        for _, p in ipairs(allPlayerRaw) do
            if type(p) == "table" and (p.hp ~= nil or p.species ~= nil) then
                table.insert(data.allPlayers, {
                    name  = type(p.species) == "string" and p.species:lower() or "none",
                    hp    = p.hp or 0,
                    maxHP = p.maxhp or p.maxHP or 0,
                    level = p.level or 0,
                })
            end
        end

        data.weatherID = type(cb.weather) == "string" and cb.weather ~= "" and cb.weather or "none"

        local reqMoves = tryReadRequestMoves(cb)
        if reqMoves then
            for i, mv in ipairs(reqMoves) do
                data.moves[i] = {
                    name     = mv.move or mv.id or ("Move "..i),
                    pp       = mv.pp or 0,
                    maxPP    = mv.maxpp or mv.maxPP or 0,
                    power    = mv.basePower or mv.power or 0,
                    accuracy = mv.accuracy or 100,
                    category = mv.category or "?",
                    type     = mv.type or "normal",
                    priority = mv.priority or 0,
                    enabled  = mv.disabled ~= true,
                    rawObj   = mv,
                }
            end
        else
            local rawMoves = tryReadMoves(p1active)
            for i, mv in ipairs(rawMoves) do
                if type(mv) == "table" then
                    local moveId = mv._moveId or mv.id or mv.move or i
                    data.moves[i] = {
                        name     = getMoveNameFromId(moveId, mv),
                        pp       = mv.pp or mv.currentPP or mv.ppLeft or 0,
                        maxPP    = mv.maxpp or mv.maxPP or mv.totalPP or 0,
                        power    = mv.power or mv.basePower or 0,
                        accuracy = mv.accuracy or 100,
                        category = mv.category or "?",
                        type     = mv.type or "normal",
                        priority = mv.priority or 0,
                        enabled  = mv.disabled ~= true and mv.enabled ~= false,
                        rawObj   = mv,
                    }
                end
            end
        end
    end)

    -- If the single-foe path returned nothing but allFoes has data, sync from slot 1
    if (data.foeName == "none" or data.foeName == "") and type(data.allFoes) == "table" and #data.allFoes > 0 then
        local f = data.allFoes[1]
        data.foeName          = f.name
        data.foeHP            = f.hp
        data.foeMaxHP         = f.maxHP
        data.foeLevel         = f.level
        data.foeShiny         = f.shiny
        data.foeLegendary     = f.legendary
        data.foeGradient      = f.gradient
        data.foeReskin        = f.reskin
        data.foeHiddenAbility = f.hiddenAbility
        if f.raw then data.rawFoePokemon = f.raw end
    end

    if data.foeName == "none" or data.foeName == "" then
        local guiName = getPokemonNameFromGui()
        if guiName and guiName ~= "" then
            data.foeName = guiName
        end
    end

    return data
end

function BattleDebugger.DumpToConsole()
    if not Main or not Main.Battle or not Main.Battle.currentBattle then
        print("[Debug] No active battle found")
        return
    end
    local cb = Main.Battle.currentBattle
    print("===== BATTLE STATE DUMP =====")
    local function dump(t, prefix, d)
        if d > 4 then return end
        for k, v in pairs(t) do
            local vt = type(v)
            if vt == "table" then
                print(prefix .. tostring(k) .. " = {#" .. tostring(#v) .. "}")
                if d < 3 then dump(v, prefix .. "  ", d + 1) end
            else
                print(prefix .. tostring(k) .. " = " .. tostring(v))
            end
        end
    end
    dump(cb, "  ", 0)
    print("===== END DUMP =====")
end

local TypeChart = {
    Normal   = {Rock=0.5, Ghost=0, Steel=0.5},
    Fire     = {Fire=0.5, Water=0.5, Grass=2, Ice=2, Bug=2, Rock=0.5, Dragon=0.5, Steel=2},
    Water    = {Fire=2, Water=0.5, Grass=0.5, Ground=2, Rock=2, Dragon=0.5},
    Grass    = {Fire=0.5, Water=2, Grass=0.5, Poison=0.5, Ground=2, Flying=0.5, Bug=0.5, Rock=2, Dragon=0.5, Steel=0.5},
    Electric = {Water=2, Grass=0.5, Electric=0.5, Ground=0, Flying=2, Dragon=0.5},
    Ice      = {Fire=0.5, Water=0.5, Grass=2, Ice=0.5, Ground=2, Flying=2, Dragon=2, Steel=0.5},
    Fighting = {Normal=2, Ice=2, Poison=0.5, Flying=0.5, Psychic=0.5, Bug=0.5, Rock=2, Ghost=0, Dark=2, Steel=2, Fairy=0.5},
    Poison   = {Grass=2, Poison=0.5, Ground=0.5, Rock=0.5, Ghost=0.5, Steel=0, Fairy=2},
    Ground   = {Fire=2, Grass=0.5, Electric=2, Poison=2, Flying=0, Bug=0.5, Rock=2, Steel=2},
    Flying   = {Grass=2, Electric=0.5, Fighting=2, Bug=2, Rock=0.5, Steel=0.5},
    Psychic  = {Fighting=2, Poison=2, Psychic=0.5, Dark=0, Steel=0.5},
    Bug      = {Fire=0.5, Grass=2, Fighting=0.5, Flying=0.5, Psychic=2, Ghost=0.5, Dark=2, Steel=0.5, Fairy=0.5},
    Rock     = {Fire=2, Ice=2, Fighting=0.5, Ground=0.5, Flying=2, Bug=2, Steel=0.5},
    Ghost    = {Normal=0, Psychic=2, Ghost=2, Dark=0.5},
    Dragon   = {Dragon=2, Steel=0.5, Fairy=0},
    Dark     = {Fighting=0.5, Psychic=2, Ghost=2, Dark=0.5, Fairy=0.5},
    Steel    = {Fire=0.5, Water=0.5, Electric=0.5, Ice=2, Rock=2, Steel=0.5, Fairy=2},
    Fairy    = {Fire=0.5, Fighting=2, Poison=0.5, Dragon=2, Dark=2, Steel=0.5},
}

local function normalizeType(s)
    if type(s) ~= "string" or s == "" then return "" end
    return s:sub(1,1):upper() .. s:sub(2):lower()
end

local function calcTypeEffectiveness(moveType, foeTypesArray)
    if not moveType or not foeTypesArray then return 1 end
    local chart = TypeChart[normalizeType(moveType)] or {}
    local mult  = 1
    for _, defType in ipairs(foeTypesArray) do
        mult = mult * (chart[normalizeType(defType)] or 1)
    end
    return mult
end

local VALID_TYPES = {
    normal=true, fire=true, water=true, electric=true, grass=true, ice=true,
    fighting=true, poison=true, ground=true, flying=true, psychic=true,
    bug=true, rock=true, ghost=true, dragon=true, dark=true, steel=true, fairy=true,
}

local function getFoeTypes(data)
    local types = {}
    local seen  = {}
    local function tryAdd(v)
        local s
        if type(v) == "string" then
            s = v
        elseif type(v) == "table" then
            s = v.name or v.id or v.type or (type(v[1]) == "string" and v[1])
        end
        if type(s) == "string" and s ~= "" and VALID_TYPES[s:lower()] then
            local n = normalizeType(s)
            if not seen[n] then seen[n] = true; table.insert(types, n) end
        end
    end
    pcall(function()
        local foe = data.rawFoeActive
        if type(foe) ~= "table" then return end
        local t = foe.types
        if type(t) ~= "table" then return end
        for i = 0, 4 do
            local v = rawget(t, i)
            if v == nil then if i > 0 then break end
            else tryAdd(v) end
        end
        if #types > 0 then return end
        for i = 1, 4 do
            local v = t[i]
            if v == nil then break end
            tryAdd(v)
        end
        if #types > 0 then return end
        for k, v in pairs(t) do
            tryAdd(v)
            if type(k) == "string" then tryAdd(k) end
        end
        if #types > 0 then return end
        for i = 1, 4 do
            local ok, v = pcall(function() return t[i] end)
            if not ok or v == nil then break end
            local s = tostring(v)
            if VALID_TYPES[s:lower()] then tryAdd(s) end
        end
    end)
    if #types == 0 then
        pcall(function()
            local foe = data.rawFoeActive
            if type(foe) ~= "table" then return end
            for _, key in ipairs({"type1","type2","Type1","Type2"}) do
                local v = foe[key]
                if type(v) == "string" and v ~= "" and VALID_TYPES[v:lower()] then
                    local n = normalizeType(v)
                    if not seen[n] then seen[n] = true; table.insert(types, n) end
                end
            end
        end)
    end
    if #types == 0 then
        pcall(function()
            local foe = data.rawFoeActive
            if type(foe) ~= "table" then return end
            local sid = foe.speciesid
                     or (type(foe.species) == "string" and foe.species:lower())
            if not sid then return end
            local specData
            for _, tbl in ipairs({Main and Main.GameData, Main and Main.Pokemon}) do
                if type(tbl) == "table" then
                    local s = tbl[sid] or tbl[sid:lower()]
                    if type(s) == "table" and type(s.types) == "table" then
                        specData = s; break
                    end
                end
            end
            if specData then
                for _, v in ipairs(specData.types) do tryAdd(v) end
            end
        end)
    end
    return types
end

local function readGameEffective(mv)
    if not mv then return nil end
    local e = mv.rawObj and mv.rawObj.effective
    if e == nil then return nil end
    if type(e) == "number" then return e end
    if e == false then return 0 end
    if type(e) ~= "table" then return nil end
    for _, k in ipairs({"total","multiplier","mult","factor"}) do
        local ok, val = pcall(rawget, e, k)
        if ok and type(val) == "number" then return val end
        ok, val = pcall(function() return e[k] end)
        if ok and type(val) == "number" then return val end
    end
    local product = nil
    pcall(function()
        for i = 1, 6 do
            local ok, val = pcall(rawget, e, i)
            if ok and type(val) == "number" then
                product = product and product * val or val
            elseif ok and val == nil then break end
        end
        if product ~= nil then return end
        for _, v in pairs(e) do
            if type(v) == "number" then
                product = product and product * v or v
            end
        end
    end)
    return product
end

function BattleDebugger.GetMoveEffectiveness(moveType, foe)
    local foeTypes = {}
    pcall(function()
        if type(foe) == "table" then
            if foe.rawFoeActive and foe.rawFoeActive.types then
                for _, v in ipairs(foe.rawFoeActive.types) do
                    if type(v) == "string" then table.insert(foeTypes, v) end
                end
            elseif foe.type1 then
                table.insert(foeTypes, foe.type1)
                if foe.type2 then table.insert(foeTypes, foe.type2) end
            end
        end
    end)
    if #foeTypes > 0 then
        return calcTypeEffectiveness(moveType, foeTypes)
    end
    return 1
end

local EncounterTracker = {}

function EncounterTracker.Record(name, isShiny, caught, isVariant, isLegendary)
    if not State.encounterHistory[name] then
        State.encounterHistory[name] = {
            name = name, count = 0, shiny = 0, variant = 0, legendary = 0,
            caught = 0, specialTier = 0, specialCombo = "none",
            lastEncounter = 0,
        }
    end
    local e = State.encounterHistory[name]
    if not caught then
        e.count   = e.count + 1
        State.totalEncounters = State.totalEncounters + 1
    end
    e.lastEncounter = tick()

    if isShiny and not caught     then e.shiny     = e.shiny     + 1 end
    if isVariant and not caught   then e.variant   = e.variant   + 1 end
    if isLegendary and not caught then e.legendary = e.legendary + 1 end

    if caught then e.caught = e.caught + 1 end

    if isShiny and not caught then
        State.shinyEncounters = State.shinyEncounters + 1
    end
    if (isShiny or isVariant or isLegendary) and not caught then
        State.specialEncounters = State.specialEncounters + 1
    end

    local newTier = (isShiny and 1 or 0) + (isVariant and 1 or 0) + (isLegendary and 1 or 0)
    if newTier > 0 and newTier >= e.specialTier then
        e.specialTier  = newTier
        e.specialCombo = (isShiny and "s" or "") .. (isVariant and "v" or "") .. (isLegendary and "l" or "")
    end
end

function EncounterTracker.Summary()
    local list = {}
    for _, v in pairs(State.encounterHistory) do
        table.insert(list, v)
    end
    table.sort(list, function(a,b)
        if a.lastEncounter ~= b.lastEncounter then
            return a.lastEncounter > b.lastEncounter
        end
        return a.name < b.name
    end)

    local lines = {}
    for _, v in ipairs(list) do
        table.insert(lines, string.format("%-14s x%d  S:%d V:%d L:%d  C:%d  T:%d SC:%s",
            v.name, v.count,
            v.shiny or 0, v.variant or 0, v.legendary or 0, v.caught or 0,
            v.specialTier or 0, v.specialCombo or "none"))
    end
    return #lines > 0 and table.concat(lines, "\n") or "No encounters yet"
end

local spriteCache = {}
local SPRITE_FOLDER = "PokemonBot"
pcall(function()
    if not isfolder(SPRITE_FOLDER) then makefolder(SPRITE_FOLDER) end
end)
local function LoadPokemonSprite(name)
    if not name then return "rbxassetid://7072718367" end
    name = string.lower(name)
    name = name:gsub("%s", "")
    name = name:gsub("[^%w%-]", "")
    if spriteCache[name] then return spriteCache[name] end
    local url  = "https://img.pokemondb.net/sprites/scarlet-violet/icon/" .. name .. ".png"
    local file = SPRITE_FOLDER .. "/poke_" .. name .. ".png"
    if not isfile(file) then
        local success, result = pcall(function() return game:HttpGet(url) end)
        if success and result then writefile(file, result) end
    end
    local asset
    if isfile(file) then
        asset = getcustomasset(file)
    else
        asset = "rbxassetid://7072718367"
    end
    spriteCache[name] = asset
    return asset
end

local function ShowEncounterPopup()
    if game.CoreGui:FindFirstChild("EncounterPopup") then
        game.CoreGui.EncounterPopup:Destroy()
    end

    local gui = Instance.new("ScreenGui")
    gui.Name = "EncounterPopup"
    gui.ResetOnSpawn = false
    gui.Parent = game.CoreGui

    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0, 340, 0, 420)
    frame.Position = UDim2.new(0.38, 0, 0.2, 0)
    frame.BackgroundColor3 = Color3.fromRGB(12, 8, 28)
    frame.BorderSizePixel = 0
    frame.Active = true
    frame.Draggable = true
    frame.Parent = gui

    local frameCorner = Instance.new("UICorner")
    frameCorner.CornerRadius = UDim.new(0, 12)
    frameCorner.Parent = frame

    local frameGrad = Instance.new("UIGradient")
    frameGrad.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0,   Color3.fromRGB(20, 10, 45)),
        ColorSequenceKeypoint.new(0.35, Color3.fromRGB(10, 25, 60)),
        ColorSequenceKeypoint.new(0.7, Color3.fromRGB(25, 10, 50)),
        ColorSequenceKeypoint.new(1,   Color3.fromRGB(10, 18, 42)),
    })
    frameGrad.Rotation = 135
    frameGrad.Parent = frame

    local title = Instance.new("Frame")
    title.Size = UDim2.new(1,0,0,38)
    title.BackgroundColor3 = Color3.fromRGB(50,20,100)
    title.Parent = frame

    local titleCorner = Instance.new("UICorner")
    titleCorner.CornerRadius = UDim.new(0,12)
    titleCorner.Parent = title

    local titleGrad = Instance.new("UIGradient")
    titleGrad.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0,Color3.fromRGB(90,30,170)),
        ColorSequenceKeypoint.new(0.5,Color3.fromRGB(30,90,200)),
        ColorSequenceKeypoint.new(1,Color3.fromRGB(90,30,170)),
    })
    titleGrad.Rotation = 90
    titleGrad.Parent = title

    -- FIX 5: Removed duplicate titleCorner/titleGrad block that appeared after titleText.
    -- FIX 5b: Renamed UIListLayout for titleContainer to titleLayout to avoid shadowing scroll's layout.
    local titleContainer = Instance.new("Frame")
    titleContainer.Size = UDim2.new(1,-50,1,0)
    titleContainer.Position = UDim2.new(0,10,0,0)
    titleContainer.BackgroundTransparency = 1
    titleContainer.Parent = title

    local titleLayout = Instance.new("UIListLayout")
    titleLayout.FillDirection = Enum.FillDirection.Horizontal
    titleLayout.VerticalAlignment = Enum.VerticalAlignment.Center
    titleLayout.Padding = UDim.new(0,6)
    titleLayout.Parent = titleContainer

    local function loadIcon()
        local url = "https://img.pokemondb.net/sprites/items/beast-ball.png"
        local file = SPRITE_FOLDER.."/beast_ball.png"
        if not isfile(file) then
            local ok,data = pcall(function() return game:HttpGet(url) end)
            if ok and data then writefile(file,data) end
        end
        if isfile(file) then return getcustomasset(file) else return url end
    end

    local icon = Instance.new("ImageLabel")
    icon.Size = UDim2.new(0,24,0,24)
    icon.BackgroundTransparency = 1
    icon.Image = loadIcon()
    icon.Parent = titleContainer

    local titleText = Instance.new("TextLabel")
    titleText.Size = UDim2.new(1,0,1,0)
    titleText.BackgroundTransparency = 1
    titleText.Text = "Encounter Counter"
    titleText.TextColor3 = Color3.new(1,1,1)
    titleText.Font = Enum.Font.SourceSansBold
    titleText.TextSize = 16
    titleText.TextXAlignment = Enum.TextXAlignment.Left
    titleText.Parent = titleContainer

    local close = Instance.new("TextButton")
    close.Size = UDim2.new(0, 30, 0, 30)
    close.Position = UDim2.new(1, -34, 0, 4)
    close.Text = "X"
    close.BackgroundColor3 = Color3.fromRGB(180, 50, 50)
    close.TextColor3 = Color3.new(1, 1, 1)
    close.Font = Enum.Font.GothamBold
    close.TextSize = 13
    close.Parent = frame
    local closeCorner = Instance.new("UICorner")
    closeCorner.CornerRadius = UDim.new(0, 6)
    closeCorner.Parent = close

    local total = Instance.new("TextLabel")
    total.Size = UDim2.new(1, -12, 0, 26)
    total.Position = UDim2.new(0, 8, 0, 42)
    total.BackgroundTransparency = 1
    total.TextColor3 = Color3.fromRGB(220, 220, 220)
    total.Font = Enum.Font.GothamBold
    total.TextSize = 13
    total.TextXAlignment = Enum.TextXAlignment.Left
    total.Text = "Total Encounters: 0"
    total.Parent = frame

    local divider = Instance.new("Frame")
    divider.Size = UDim2.new(1, -16, 0, 1)
    divider.Position = UDim2.new(0, 8, 0, 70)
    divider.BackgroundColor3 = Color3.fromRGB(70, 50, 120)
    divider.BorderSizePixel = 0
    divider.Parent = frame

    local activeFilter = "all"
    local filterBar = Instance.new("Frame")
    filterBar.Size = UDim2.new(1, -16, 0, 26)
    filterBar.Position = UDim2.new(0, 8, 0, 74)
    filterBar.BackgroundTransparency = 1
    filterBar.Parent = frame

    local filterLayout = Instance.new("UIListLayout")
    filterLayout.FillDirection = Enum.FillDirection.Horizontal
    filterLayout.Padding = UDim.new(0, 4)
    filterLayout.Parent = filterBar

    local filterDefs = {
        { label = "All",      key = "all",       activeCol = Color3.fromRGB(90,60,160) },
        { label = "★ Shiny",  key = "shiny",     activeCol = Color3.fromRGB(180,140,20) },
        { label = "◈ Variant",key = "variant",   activeCol = Color3.fromRGB(20,110,160) },
        { label = "★ Legend", key = "legendary", activeCol = Color3.fromRGB(160,40,100) },
    }
    local filterBtns = {}
    local function refreshFilterColors()
        for _, fd in ipairs(filterDefs) do
            local btn = filterBtns[fd.key]
            if btn then
                btn.BackgroundColor3 = (activeFilter == fd.key) and fd.activeCol or Color3.fromRGB(30, 20, 55)
            end
        end
    end
    for _, fd in ipairs(filterDefs) do
        local btn = Instance.new("TextButton")
        btn.Size = UDim2.new(0, 70, 1, 0)
        btn.BackgroundColor3 = Color3.fromRGB(30, 20, 55)
        btn.TextColor3 = Color3.new(1, 1, 1)
        btn.Font = Enum.Font.SourceSansBold
        btn.TextSize = 10
        btn.Text = fd.label
        btn.Parent = filterBar
        local btnCorner = Instance.new("UICorner")
        btnCorner.CornerRadius = UDim.new(0, 5)
        btnCorner.Parent = btn
        filterBtns[fd.key] = btn
        btn.MouseButton1Click:Connect(function()
            activeFilter = fd.key
            refreshFilterColors()
        end)
    end
    refreshFilterColors()

    local divider2 = Instance.new("Frame")
    divider2.Size = UDim2.new(1, -16, 0, 1)
    divider2.Position = UDim2.new(0, 8, 0, 102)
    divider2.BackgroundColor3 = Color3.fromRGB(70, 50, 120)
    divider2.BorderSizePixel = 0
    divider2.Parent = frame

    local scroll = Instance.new("ScrollingFrame")
    scroll.Size = UDim2.new(1, -4, 1, -106)
    scroll.Position = UDim2.new(0, 2, 0, 104)
    scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
    scroll.BackgroundTransparency = 1
    scroll.ScrollBarThickness = 5
    scroll.ScrollBarImageColor3 = Color3.fromRGB(90, 60, 160)
    scroll.Parent = frame

    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 4)
    layout.Parent = scroll

    local function CreateRow(textLine)
        if textLine == "" or textLine == "No encounters yet" then return end
        local pokemon = textLine:match("^([%w%-]+)")
        if not pokemon then return end
        local xCount     = tonumber(textLine:match("x(%d+)")) or 0
        local s          = tonumber(textLine:match("S:(%d+)")) or 0
        local v          = tonumber(textLine:match("V:(%d+)")) or 0
        local l          = tonumber(textLine:match("L:(%d+)")) or 0
        local c          = tonumber(textLine:match("C:(%d+)")) or 0
        local tier  = tonumber(textLine:match("T:(%d+)")) or 0
        local combo = textLine:match("SC:(%a+)") or "none"

        local row = Instance.new("Frame")
        row.Size = UDim2.new(1, -8, 0, 56)
        row.BackgroundTransparency = 1
        row.Parent = scroll

        local iconClip = Instance.new("Frame")
        iconClip.Size = UDim2.new(0, 44, 0, 33)
        iconClip.Position = UDim2.new(0, 6, 0, 12)
        iconClip.BackgroundTransparency = 1
        iconClip.ClipsDescendants = true
        iconClip.Parent = row

        local rowIcon = Instance.new("ImageLabel")
        rowIcon.Size = UDim2.new(0, 44, 0, 44)
        rowIcon.Position = UDim2.new(0, 0, 0, -11)
        rowIcon.BackgroundTransparency = 1
        rowIcon.Image = "rbxassetid://7072718367"
        rowIcon.Parent = iconClip

        task.spawn(function()
            rowIcon.Image = LoadPokemonSprite(pokemon)
        end)

        local C_SHINY   = Color3.fromRGB(255, 215, 80)
        local C_VARIANT = Color3.fromRGB(130, 220, 255)
        local C_LEGEND  = Color3.fromRGB(255, 140, 200)
        local C_DEFAULT = Color3.fromRGB(240, 240, 240)

        local nameLbl = Instance.new("TextLabel")
        nameLbl.Size = UDim2.new(0, 0, 0, 27)
        nameLbl.AutomaticSize = Enum.AutomaticSize.X
        nameLbl.Position = UDim2.new(0, 56, 0, 5)
        nameLbl.BackgroundTransparency = 1
        nameLbl.TextXAlignment = Enum.TextXAlignment.Left
        nameLbl.Font = Enum.Font.GothamBold
        nameLbl.TextSize = 14
        nameLbl.Text = pokemon:sub(1,1):upper()..pokemon:sub(2) .. "   x" .. xCount
        nameLbl.Parent = row

        if tier >= 2 then
            nameLbl.TextColor3 = Color3.new(1, 1, 1)
            local grad = Instance.new("UIGradient")
            grad.Rotation = 0
            if tier == 3 then
                grad.Color = ColorSequence.new({
                    ColorSequenceKeypoint.new(0,   C_SHINY),
                    ColorSequenceKeypoint.new(0.5, C_VARIANT),
                    ColorSequenceKeypoint.new(1,   C_LEGEND),
                })
            elseif combo:find("s") and combo:find("v") then
                grad.Color = ColorSequence.new({ColorSequenceKeypoint.new(0, C_SHINY), ColorSequenceKeypoint.new(1, C_VARIANT)})
            elseif combo:find("s") and combo:find("l") then
                grad.Color = ColorSequence.new({ColorSequenceKeypoint.new(0, C_SHINY), ColorSequenceKeypoint.new(1, C_LEGEND)})
            else
                grad.Color = ColorSequence.new({ColorSequenceKeypoint.new(0, C_VARIANT), ColorSequenceKeypoint.new(1, C_LEGEND)})
            end
            grad.Parent = nameLbl
        else
            if     combo:find("s") then nameLbl.TextColor3 = C_SHINY
            elseif combo:find("v") then nameLbl.TextColor3 = C_VARIANT
            elseif combo:find("l") then nameLbl.TextColor3 = C_LEGEND
            else                        nameLbl.TextColor3 = C_DEFAULT
            end
        end

        local statsLbl = Instance.new("TextLabel")
        statsLbl.Size = UDim2.new(1, -58, 0, 20)
        statsLbl.Position = UDim2.new(0, 56, 0, 32)
        statsLbl.BackgroundTransparency = 1
        statsLbl.TextXAlignment = Enum.TextXAlignment.Left
        statsLbl.Font = Enum.Font.Code
        statsLbl.TextSize = 12
        statsLbl.TextColor3 = Color3.fromRGB(200, 200, 200)
        statsLbl.RichText = true
        local function colorStat(label, val, r, g, b)
            if val > 0 then
                return string.format('<font color="rgb(%d,%d,%d)">%s:%d</font>', r, g, b, label, val)
            end
            return label .. ":" .. tostring(val)
        end
        statsLbl.Text = string.format("%s  %s  %s  C:%d",
            colorStat("S", s, 255, 215, 80),
            colorStat("V", v, 130, 220, 255),
            colorStat("L", l, 255, 140, 200),
            c)
        statsLbl.Parent = row
    end

    close.MouseButton1Click:Connect(function() gui:Destroy() end)

    task.spawn(function()
        local colours = {
            { Color3.fromRGB(20,10,45),  Color3.fromRGB(10,25,60),  Color3.fromRGB(25,10,50),  Color3.fromRGB(10,18,42) },
            { Color3.fromRGB(10,20,65),  Color3.fromRGB(20,50,85),  Color3.fromRGB(10,40,72),  Color3.fromRGB(15,28,62) },
            { Color3.fromRGB(12,28,55),  Color3.fromRGB(48,18,80),  Color3.fromRGB(18,14,65),  Color3.fromRGB(10,22,55) },
            { Color3.fromRGB(28,10,60),  Color3.fromRGB(10,20,52),  Color3.fromRGB(38,10,68),  Color3.fromRGB(14,14,52) },
        }
        local titleCols = {
            { Color3.fromRGB(90,30,170),  Color3.fromRGB(30,90,200),  Color3.fromRGB(90,30,170) },
            { Color3.fromRGB(30,110,200), Color3.fromRGB(90,30,170),  Color3.fromRGB(30,110,200) },
            { Color3.fromRGB(70,20,150),  Color3.fromRGB(20,70,180),  Color3.fromRGB(110,45,190) },
            { Color3.fromRGB(45,130,210), Color3.fromRGB(110,35,180), Color3.fromRGB(45,130,210) },
        }
        local step, rot = 0, 135
        local function lerpc(a, b, f)
            return Color3.new(a.R+(b.R-a.R)*f, a.G+(b.G-a.G)*f, a.B+(b.B-a.B)*f)
        end
        while gui.Parent do
            rot = (rot + 0.5) % 360
            frameGrad.Rotation = rot
            titleGrad.Rotation = (rot * 0.6) % 360
            local ci  = math.floor(step / 120) % #colours + 1
            local ci2 = ci % #colours + 1
            local t   = (step % 120) / 120
            local c, c2   = colours[ci],   colours[ci2]
            local tc, tc2 = titleCols[ci], titleCols[ci2]
            frameGrad.Color = ColorSequence.new({
                ColorSequenceKeypoint.new(0,    lerpc(c[1],c2[1],t)),
                ColorSequenceKeypoint.new(0.35, lerpc(c[2],c2[2],t)),
                ColorSequenceKeypoint.new(0.7,  lerpc(c[3],c2[3],t)),
                ColorSequenceKeypoint.new(1,    lerpc(c[4],c2[4],t)),
            })
            titleGrad.Color = ColorSequence.new({
                ColorSequenceKeypoint.new(0,   lerpc(tc[1],tc2[1],t)),
                ColorSequenceKeypoint.new(0.5, lerpc(tc[2],tc2[2],t)),
                ColorSequenceKeypoint.new(1,   lerpc(tc[3],tc2[3],t)),
            })
            step = step + 1
            task.wait(0.033)
        end
    end)

    task.spawn(function()
        while gui.Parent do
            total.Text = "Total Encounters: " .. State.totalEncounters
            for _, child in pairs(scroll:GetChildren()) do
                if child:IsA("Frame") then child:Destroy() end
            end
            local summary = EncounterTracker.Summary()
            for line in string.gmatch(summary, "[^\n]+") do
                if activeFilter == "all" then
                    CreateRow(line)
                elseif activeFilter == "shiny" then
                    local sv = tonumber(line:match("S:(%d+)")) or 0
                    if sv > 0 then CreateRow(line) end
                elseif activeFilter == "variant" then
                    local vv = tonumber(line:match("V:(%d+)")) or 0
                    if vv > 0 then CreateRow(line) end
                elseif activeFilter == "legendary" then
                    local lv = tonumber(line:match("L:(%d+)")) or 0
                    if lv > 0 then CreateRow(line) end
                end
            end
            scroll.CanvasSize = UDim2.new(0, 0, 0, layout.AbsoluteContentSize.Y + 10)
            task.wait(1)
        end
    end)
end

local MovePowerDB = {
    tackle=40, scratch=40, pound=40, cut=50, slash=70, hyperbeam=150,
    return_=102, facade=70, doubleedge=120, bodyslam=85, retaliate=70,
    rapidspin=50, headbutt=70, takedown=90, trumpcard=200, quickattack=40,
    extremespeed=80, thrash=120, outrage=120, razorwind=80,
    nightslash=70, crunch=80, pursuit=40, foulplay=95, darkpulse=80,
    suckerpunch=70, knockoff=65, bite=60, assurance=60, thief=60,
    payback=50, embargo=0, taunt=0, torment=0,
    psychocut=70, psybeam=65, psychic=90, futuresight=120, confusion=50,
    zenheadbutt=80, extrasensory=80, lusterpurge=70, mistball=70,
    megahorn=120, xscissor=80, bugbuzz=90, signalbeam=75, uturn=70,
    pinmissile=25, silverwind=60, bugbite=60, leechlife=80,
    closecombat=120, drainpunch=75, focuspunch=150, dynamicpunch=100,
    superpower=120, brickbreak=75, lowkick=0, lowsweep=65, revenge=60,
    karatechop=50, crosschop=100, rocktomb=60, vitalthrow=70,
    hammerarm=100, machpunch=40, vacuumwave=40, detect=0, protect=0,
    bravebird=120, aerialace=60, airslash=75, hurricane=110, wingattack=60,
    fly=90, pluck=60, tailwind=0, roost=0, peck=35, drillpeck=80,
    surf=90, waterfall=80, dive=80, hydropump=110, scald=80, aquatail=90,
    aquajet=40, watergun=40, muddywater=90, clamp=35, crabhammer=100,
    flamethrower=90, fireblast=110, flareblitz=120, heatwave=95, overheat=130,
    firepunch=75, firespin=35, willowisp=0, inferno=100, ember=40,
    sacredfire=100, blastburn=150, mysticalfire=75, burnup=130, vcreate=180,
    heartstamp=60, lavaplume=80, magmastorm=100, eruption=150, fierydance=80,
    leafblade=90, solarbeam=120, energyball=90, seedbomb=80, woodhammer=120,
    gigadrain=75, leechseed=0, spore=0, sleeppowder=0, stunspore=0,
    leafstorm=130, razorleaf=55, vinewhip=45, powerwhip=120,
    thunderbolt=90, thunder=110, discharge=80, voltswitch=70, thunderwave=0,
    spark=65, wildcharge=90, thundershock=40, electroweb=55,
    icebeam=90, blizzard=110, iceshard=40, avalanche=60, icepunch=75,
    freezedry=70, powdersnow=40, glaciate=65, iciclespear=25,
    rockslide=75, stoneedge=100, rockblast=25, ancientpower=60,
    stealthrock=0, smackdown=50, headsmash=150, rockthrow=50,
    earthquake=100, earthpower=90, mudbomb=65, highhorsepower=95,
    drillrun=80, bulldoze=60, mudshot=55, bonemerang=50,
    sludgebomb=90, sludgewave=95, poisonjab=80, gunkshot=120,
    toxic=0, toxicspikes=0, venoshock=65, poisonsting=15, acidspray=40,
    ironhead=80, meteormash=90, flashcannon=80, steelwing=70,
    bulletpunch=40, irondefense=0, autotomize=0,
    dragonpulse=85, dracometeor=130, dragonrush=100, dragonclaw=80,
    twister=40, dragonbreath=60, spacialrend=100, roaroftime=150,
    shadowball=80, shadowclaw=70, shadowforce=120, phantomforce=90,
    shadowsneak=40, curse=0, confuseray=0, hex=65, ominouswind=60,
    splash=0, growl=0, leer=0, stringshot=0, teleport=0, recover=0,
    softboiled=0, rest=0, explosion=250, selfdestruct=200,
    swift=60, frustration=102, doubleslap=15, cometpunch=18,
    furyattack=15, horndrill=0, doublekick=30, boneclub=65,
}

local function getMovePower(mv)
    if not mv then return 0 end
    local p = mv.power or mv.basePower or 0
    if p > 0 then return p end
    local function dbLookup(str)
        if not str then return nil end
        local key = str:lower():gsub("[^a-z0-9]","")
        return MovePowerDB[key]
    end
    local v = dbLookup(mv.id);   if v then return v end
    v = dbLookup(mv.move);       if v then return v end
    v = dbLookup(mv.name);       if v then return v end
    if type(mv.rawObj) == "table" then
        v = dbLookup(mv.rawObj.id) or dbLookup(mv.rawObj.move)
        if v then return v end
    end
    pcall(function()
        local id = mv.id or mv.move or mv.name or ""
        for _, tbl in ipairs({Main and Main.GameData, Main and Main.Constants}) do
            if type(tbl) == "table" then
                local entry = tbl[id] or tbl[id:lower()] or tbl[id:gsub(" ","")]
                if type(entry) == "table" then
                    local pwr = entry.basePower or entry.power or entry.bp or 0
                    if pwr > 0 then p = pwr end
                end
            end
        end
    end)
    return p
end

local BattleAI = {}

function BattleAI.ScoreMoves(battleData)
    local scored = {}
    local foeTypes = getFoeTypes(battleData)
    for i, mv in ipairs(battleData.moves) do
        if mv.pp > 0 and mv.enabled and mv.category ~= "Status" then
            local power = getMovePower(mv)
            local eff
            if #foeTypes > 0 then
                eff = calcTypeEffectiveness(mv.type, foeTypes)
            else
                eff = readGameEffective(mv) or 1
            end
            local score = power * eff
            table.insert(scored, {index = i, score = score, power = power, eff = eff, move = mv})
        end
    end
    table.sort(scored, function(a, b) return a.score > b.score end)
    return scored
end

function BattleAI.ChooseBestMove(battleData, allowedIndices)
    local scored = BattleAI.ScoreMoves(battleData)
    if allowedIndices and #allowedIndices > 0 then
        local filtered = {}
        for _, s in ipairs(scored) do
            for _, idx in ipairs(allowedIndices) do
                if s.index == idx then table.insert(filtered, s); break end
            end
        end
        scored = filtered
    end
    return scored[1]
end

function BattleAI.ExecuteMoveByIndex(moveIndex, moveRawObj)
    local ok = false
    pcall(function()
        if Main and Main.Battle and Main.Battle.useMove then
            Main.Battle.useMove(Main.Battle, moveIndex)
            ok = true
        end
    end)
    if not ok then
        pcall(function()
            if Main and Main.Battle and Main.Battle.fulfillRequest then
                Main.Battle.fulfillRequest(Main.Battle, "/choose move "..moveIndex)
                ok = true
            end
        end)
    end
    if not ok then
        pcall(function()
            local cb = Main and Main.Battle and Main.Battle.currentBattle
            if cb then
                if     cb.chooseMove then cb:chooseMove(moveIndex);  ok = true
                elseif cb.selectMove then cb:selectMove(moveIndex);  ok = true
                elseif cb.submitMove then cb:submitMove(moveIndex);  ok = true
                end
            end
        end)
    end
    if not ok and State.capturedBattleRemote and #State.capturedBattleArgs >= 6 then
        pcall(function()
            local args = State.capturedBattleArgs
            local cb   = Main and Main.Battle and Main.Battle.currentBattle
            local moveObj = moveRawObj
            if not moveObj and cb then
                local active = tryReadActivePokemon(cb)
                local moves  = tryReadMoves(active)
                moveObj = moves[moveIndex]
            end
            if not moveObj then return end
            State.capturedBattleRemote:FireServer(
                args[1], args[2], args[3], args[4],
                "choose", "p1",
                moveObj, 1
            )
            ok = true
        end)
    end
    if not ok then
        for _, r in ipairs(RemoteScanner.FindByKeyword("move")) do
            pcall(function()
                if r.class == "RemoteEvent" then r.instance:FireServer(moveIndex); ok = true end
            end)
            if ok then break end
        end
    end
    return ok
end

local AutoCatch = {}

local BallPriority = {
    "MasterBall","BeastBall","DreamBall","CherishBall",
    "UltraBall","QuickBall","DuskBall","TimerBall","RepeatBall",
    "NetBall","DiveBall","NestBall","HealBall","LuxuryBall","PremierBall",
    "FastBall","LevelBall","LureBall","HeavyBall","LoveBall","FriendBall","MoonBall",
    "SafariBall","SportBall","ParkBall","StrangeBall",
    "GreatBall","PokeBall"
}

function AutoCatch.GetInventoryBalls()
    local balls = {}
    pcall(function()
        if Main and Main.Player and Main.Player.bag then
            for _, item in ipairs(Main.Player.bag) do
                local n = (item.id or item.name or ""):lower()
                if n:find("ball") then
                    table.insert(balls, {
                        name  = item.id or item.name,
                        count = item.count or item.quantity or 1,
                    })
                end
            end
        end
    end)
    return balls
end

function AutoCatch.ChooseBall(forceName)
    if forceName and forceName ~= "" and forceName ~= "Auto" then
        for _, b in ipairs(AutoCatch.GetInventoryBalls()) do
            if b.name:lower() == forceName:lower() and b.count > 0 then return b.name end
        end
    end
    local inv = {}
    for _, b in ipairs(AutoCatch.GetInventoryBalls()) do inv[b.name] = b.count end
    for _, bp in ipairs(BallPriority) do
        if inv[bp] and inv[bp] > 0 then return bp end
    end
    return "PokeBall"
end

function AutoCatch.ThrowBall(ballName)
    local ok = false
    pcall(function()
        if Main and Main.Battle then
            if     Main.Battle.throwBall then Main.Battle.throwBall(Main.Battle, ballName); ok = true
            elseif Main.Battle.useBall   then Main.Battle.useBall(Main.Battle, ballName);   ok = true
            elseif Main.Battle.catch     then Main.Battle.catch(Main.Battle, ballName);     ok = true
            elseif Main.Battle.currentBattle then
                local cb = Main.Battle.currentBattle
                if     cb.throwBall then cb:throwBall(ballName); ok = true
                elseif cb.useBall   then cb:useBall(ballName);   ok = true
                elseif cb.catch     then cb:catch(ballName);     ok = true
                end
            end
        end
    end)
    if not ok then
        local remotes = RemoteScanner.FindByKeyword("catch")
        if #remotes == 0 then remotes = RemoteScanner.FindByKeyword("ball") end
        for _, r in ipairs(remotes) do
            pcall(function()
                if r.class == "RemoteEvent" then r.instance:FireServer(ballName); ok = true
                elseif r.class == "RemoteFunction" then r.instance:InvokeServer(ballName); ok = true
                end
            end)
            if ok then break end
        end
    end
    return ok
end

local function startWildBattle()
    local started = false
    pcall(function()
        if Main and Main.Battle and Main.DataManager then
            local chunk = Main.DataManager.currentChunk
            if chunk and chunk.regionData and chunk.regionData.Grass then
                Main.Battle.doWildBattle(Main.Battle, chunk.regionData.Grass, {})
                started = true
            end
        end
    end)
    if not started then
        if wildBattleRemote then
            pcall(function()
                if wildBattleRemote.FireServer then
                    wildBattleRemote:FireServer()
                elseif wildBattleRemote.InvokeServer then
                    wildBattleRemote:InvokeServer()
                end
                started = true
            end)
        end
    end
    if not started then
        for _, r in ipairs(RemoteScanner.FindByKeyword("wild")) do
            pcall(function()
                if r.class == "RemoteEvent" then
                    wildBattleRemote = r.instance
                    r.instance:FireServer()
                    started = true
                elseif r.class == "RemoteFunction" then
                    wildBattleRemote = r.instance
                    r.instance:InvokeServer()
                    started = true
                end
            end)
            if started then break end
        end
    end
    return started
end

local function runFromBattle()
    local ran = false
    pcall(function()
        if Main and Main.Battle then
            if     Main.Battle.run  then Main.Battle.run(Main.Battle);  ran = true
            elseif Main.Battle.flee then Main.Battle.flee(Main.Battle); ran = true
            elseif Main.Battle.currentBattle then
                local cb = Main.Battle.currentBattle
                if     cb.run  then cb:run();  ran = true
                elseif cb.flee then cb:flee(); ran = true
                end
            end
        end
    end)
    return ran
end

local function getDigitFromImage(img)
    if not img or not img.ImageRectOffset or not img.ImageRectSize then return 0 end
    local dw = img.ImageRectSize.X
    if dw == 0 then return 0 end
    return math.floor(img.ImageRectOffset.X / dw + 0.5)
end

local function getPPFromGui(moveGui)
    if not moveGui then return 0, 0 end
    local ppContainer = moveGui:FindFirstChild("PPContainer", true)
    if not ppContainer then return 0, 0 end
    local ppFrame = ppContainer:FindFirstChild("Frame") or ppContainer
    if not ppFrame then return 0, 0 end
    local function readDigit(n)
        local child = ppFrame:FindFirstChild(tostring(n))
        if not child or not child:IsA("ImageLabel") then return 0 end
        local ok = true
        pcall(function()
            local ox, oy = child.ImageRectOffset.X, child.ImageRectOffset.Y
            local sx, sy = child.ImageRectSize.X, child.ImageRectSize.Y
            if sx ~= 0 and sy ~= 0 then
                local normX, normY = ox / sx, oy / sy
                if math.abs(normY - (-0.027)) < 0.02 and normX >= 0.56 and normX <= 0.6 then
                    ok = false
                end
            end
        end)
        return ok and getDigitFromImage(child) or 0
    end
    local count = 0
    for _, c in ipairs(ppFrame:GetChildren()) do
        if c:IsA("ImageLabel") or c:IsA("ImageButton") then count = count + 1 end
    end
    local d3, d4, d5, d6, d7 = readDigit(3), readDigit(4), readDigit(5), readDigit(6), readDigit(7)
    if count == 7 then return d3 * 10 + d4, d6 * 10 + d7
    elseif count == 6 then return d3, d5 * 10 + d6
    elseif count == 5 then return d3, d5
    else return d3 * 10 + d4, d6 * 10 + d7 end
end

local function readGuiEffectiveness(moveGui)
    if not moveGui then return nil end
    local result = nil
    pcall(function()
        local eff = moveGui:FindFirstChild("Effectiveness", true)
        if not eff or not eff:IsA("ImageLabel") then return end
        if not eff.Visible then result = 1; return end
        local ox = eff.ImageRectOffset.X
        local oy = eff.ImageRectOffset.Y
        if math.abs(ox - 300) < 1 and math.abs(oy - 0)   < 1 then result = 4   return end
        if math.abs(ox - 300) < 1 and math.abs(oy - 300) < 1 then result = 2   return end
        if math.abs(ox - 0)   < 1 and math.abs(oy - 300) < 1 then result = 0.5 return end
        if math.abs(ox - 0)   < 1 and math.abs(oy - 0)   < 1 then result = 0   return end
    end)
    return result
end

local function getMoveGuiContainer(moveIndex)
    local result = nil
    pcall(function()
        local bg = PlayerGui:FindFirstChild("MainGui")
        bg = bg and bg:FindFirstChild("BattleGui")
        if bg then result = bg:FindFirstChild("Move" .. moveIndex) end
    end)
    return result
end



Rayfield = loadstring(game:HttpGet("https://sirius.menu/rayfield"))()

local Window = Rayfield:CreateWindow({
    Name             = "PokeBot  v6.9",
    LoadingTitle     = "Pokemon AutoBot",
    LoadingSubtitle  = "By HerSeeker7",
    Theme            = ActiveTheme,
    ToggleUIKeybind  = "K",
})

local TabMain = Window:CreateTab("Main", "home")
TabMain:CreateSection("Bot Controls")

local AutoFindToggle = TabMain:CreateToggle({
    Name = "AutoFind (force wild encounters)", CurrentValue = false, Flag = "AutoFindToggle",
    Callback = function(val) State.autoFindActive = val end,
})

local AutoFishToggle = TabMain:CreateToggle({
    Name = "AutoFish (fish for wild pokemon)", CurrentValue = false, Flag = "AutoFishToggle",
    Callback = function(val) State.autoFishActive = val end,
})

TabMain:CreateDropdown({
    Name = "Fishing Rod",
    Options = {"Old Rod", "Good Rod"},
    CurrentOption = {"Old Rod"},
    MultipleOptions = false,
    Flag = "RodSelector",
    Callback = function(opts)
        State.selectedRod = opts[1] or "Old Rod"
    end,
})

local AutoHealEnabled = false

local function PokemonCenterExists()
    for _, obj in pairs(workspace:GetChildren()) do
        if obj.Name:match("chunk") then
            if obj:FindFirstChild("Pokemon Center", true) then
                return true
            end
        end
    end
    return false
end

-- Toggle UI
TabMain:CreateToggle({
    Name = "Auto Heal (After Any Battle)",
    CurrentValue = false,
    Flag = "AutoHealToggle",
    Callback = function(Value)
        AutoHealEnabled = Value
    end
})

-- Auto Heal loop
task.spawn(function()
    while task.wait(2) do
        if AutoHealEnabled then
            local exists = PokemonCenterExists()

            if exists then
                if lastState ~= true then
                    print("Pokemon Center found → Auto Heal ready")
                    lastState = true
                end

                -- heal code here

            else
                if lastState ~= false then
                    print("No Pokemon Center in this area")
                    lastState = false
                end
            end
        end
    end
end)

TabMain:CreateButton({
    Name = "Heal Party Now",
    Callback = function()
        -- Manual one-click heal using the same remote as Auto Heal
        TriggerHealNow()
    end,
})

TabMain:CreateParagraph({
    Title = "Auto Heal Setup",
    Content = "Before using Auto Heal, open your Pokemon party once and then close the UI. This allows the script to detect the remote correctly."
})

local AutoFightToggle = TabMain:CreateToggle({
    Name = "AutoFight (fight non-desired pokemon)", CurrentValue = false, Flag = "AutoFightToggle",
    Callback = function(val)
        State.autoFightActive = val
        State.botActive = val or State.autoRunActive or State.autoCatchActive
    end,
})

local AutoRunToggle = TabMain:CreateToggle({
    Name = "AutoRun (run from non-desired pokemon)", CurrentValue = false, Flag = "AutoRunToggle",
    Callback = function(val)
        State.autoRunActive = val
        State.botActive = val or State.autoFightActive or State.autoCatchActive
    end,
})

local SelectedMoves = {1,2,3,4}
local UseAIAuto = true
TabMain:CreateDropdown({
    Name = "Move Selection Mode",
    Options = {"Battle AI (Best 1-4)","Move 1 Only","Move 2 Only","Move 3 Only","Move 4 Only","Moves 1+2","Moves 1+2+3"},
    CurrentOption = {"Battle AI (Best 1-4)"},
    MultipleOptions = false,
    Flag = "MoveSelector",
    Callback = function(opts)
        local s = opts[1] or "Battle AI (Best 1-4)"
        if s == "Battle AI (Best 1-4)" then
            SelectedMoves = {1,2,3,4}; UseAIAuto = true
        elseif s == "Move 1 Only" then
            SelectedMoves = {1}; UseAIAuto = false
        elseif s == "Move 2 Only" then
            SelectedMoves = {2}; UseAIAuto = false
        elseif s == "Move 3 Only" then
            SelectedMoves = {3}; UseAIAuto = false
        elseif s == "Move 4 Only" then
            SelectedMoves = {4}; UseAIAuto = false
        elseif s == "Moves 1+2" then
            SelectedMoves = {1,2}; UseAIAuto = false
        elseif s == "Moves 1+2+3" then
            SelectedMoves = {1,2,3}; UseAIAuto = false
        end
    end,
})

TabMain:CreateSection("Arcade")
local AlolanStatusLbl = TabMain:CreateLabel("Alolan Remote: not captured yet — lose a game once to capture")
TabMain:CreateButton({
    Name = "Free Tix (In Arcade Only)",
    Callback = function()
        local remote = State.capturedAlolanRemote
        local cargs  = State.capturedAlolanArgs
        if not remote or not cargs then
            notify("Arcade", "Remote not captured yet! Lose an Alolan game once first.", 4)
            return
        end
        local tix = math.random(200, 500)
        remote:InvokeServer(cargs[1], cargs[2], cargs[3], cargs[4], tix)
        notify("Arcade", "Claimed " .. tix .. " tix!", 3)
    end,
})
task.spawn(function()
    local captured = false
    while true do
        task.wait(1)
        if State.capturedAlolanRemote and not captured then
            captured = true
            pcall(function()
                AlolanStatusLbl:Set("Alolan Remote: CAPTURED ✓ — Free Tix ready!")
            end)
            notify("Arcade", "Alolan remote captured! Free Tix button is ready.", 4)
        end
    end
end)

TabMain:CreateSection("Anthian EXP Farm")

TabMain:CreateParagraph({
    Title = "EXP Farm Setup",
    Content = "You must have a pokemon with Sturdy passive and Rest Move learned then select the move slot rest is in and enter the anthian lab before starting"
})

local ef_doSetup, ef_doFightLoop
local ExpFarmToggle
ExpFarmToggle = TabMain:CreateToggle({
    Name = "Auto EXP Farm (Anthian Lab)", CurrentValue = false, Flag = "ExpFarmToggle",
    Callback = function(val)
        ExpFarm.active = val
        if val then
            task.spawn(function()
                ExpFarm.loopCount = 0
                if ef_doSetup() then
                    ef_doFightLoop()
                else
                    ExpFarm.active = false
                    pcall(function() ExpFarmToggle:Set(false) end)
                end
            end)
        else
            ExpFarm.active       = false
            ExpFarm.inBattleMode = false
        end
    end,
})
TabMain:CreateSlider({
    Name = "Rest Move Slot", Range = {1, 4}, Increment = 1, CurrentValue = 3,
    Suffix = "", Flag = "RestSlot",
    Callback = function(val) ExpFarm.restSlot = val end,
})
ExpFarmStatusLbl = TabMain:CreateLabel("EXP Farm: Idle | Battles: 0")

local TabCatch = Window:CreateTab("AutoCatch", "crosshair")
TabCatch:CreateSection("Catch Settings")

local AutoCatchToggle = TabCatch:CreateToggle({
    Name = "AutoCatch (throw balls at desired pokemon)", CurrentValue = false, Flag = "AutoCatchToggle",
    Callback = function(val)
        State.autoCatchActive = val
        State.botActive = val or State.autoFightActive or State.autoRunActive
    end,
})

local SelectedBall   = "PokeBall"
local PrimaryBall    = "None"
local PrimaryBallMax = 3
local FallbackBall   = "UltraBall"

local BALL_OPTIONS = {
    "None",
    "PokeBall","GreatBall","UltraBall","MasterBall",
    "QuickBall","RepeatBall","TimerBall","DuskBall",
    "NetBall","DiveBall","NestBall","HealBall",
    "LuxuryBall","PremierBall",
    "FastBall","LevelBall","LureBall","HeavyBall","LoveBall","FriendBall","MoonBall",
    "DreamBall","BeastBall","CherishBall",
    "SafariBall","SportBall","ParkBall","StrangeBall"
}

TabCatch:CreateSection("Primary Ball (throws first)")

TabCatch:CreateDropdown({
    Name = "Primary Ball",
    Flag = "PrimaryBallSelector",
    Options = BALL_OPTIONS,
    CurrentOption = {"None"},
    MultipleOptions = false,
    Callback = function(opts) PrimaryBall = opts[1] or "None" end,
})

TabCatch:CreateInput({
    Name = "Primary Ball Throws", PlaceholderText = "3", Flag = "PrimaryBallMax",
    RemoveTextAfterFocusLost = false,
    Callback = function(val) PrimaryBallMax = tonumber(val) or 3 end,
})

TabCatch:CreateDropdown({
    Name = "Fallback Ball (after primary limit)",
    Flag = "FallbackBallSelector",
    Options = BALL_OPTIONS,
    CurrentOption = {"UltraBall"},
    MultipleOptions = false,
    Callback = function(opts) FallbackBall = opts[1] or "UltraBall" end,
})

TabCatch:CreateInput({
    Name = "Catch Delay (seconds)", PlaceholderText = "0.3", Flag = "CatchDelay",
    RemoveTextAfterFocusLost = false,
    Callback = function(val) CFG.catchDelay = tonumber(val) or 0.8 end,
})

TabCatch:CreateSection("Shiny Hunter")

local ShinyToggle = TabCatch:CreateToggle({
    Name = "Catch All Shinies", CurrentValue = true, Flag = "ShinyToggle",
    Callback = function(_) end,
})

local VariantToggle = TabCatch:CreateToggle({
    Name = "Catch Variants (gradient / reskin / alpha)", CurrentValue = true, Flag = "VariantToggle",
    Callback = function(_) end,
})

local HiddenAbilityToggle = TabCatch:CreateToggle({
    Name = "Catch Hidden Ability Pokemon (may flag regular abilities)", CurrentValue = false, Flag = "HiddenAbilityToggle",
    Callback = function(_) end,
})

local LegendToggle = TabCatch:CreateToggle({
    Name = "Catch All Legends (legendary / mythical / event)", CurrentValue = true, Flag = "LegendToggle",
    Callback = function(_) end,
})

local ShinyCountLbl  = TabCatch:CreateLabel("Shinies Caught: 0")
local ShinyLatestLbl = TabCatch:CreateLabel("Latest Shiny: none")

TabCatch:CreateSection("Keep Pokemon List")
local KeepListLbl = TabCatch:CreateLabel("Keeping: (none)")

local function refreshKeepLabel()
    local names = {}
    for k in pairs(KeepPokemon) do table.insert(names, k) end
    table.sort(names)
    if #names == 0 then
        KeepListLbl:Set("Keeping: (none)")
    else
        KeepListLbl:Set("Keeping: " .. table.concat(names, ", "))
    end
end

TabCatch:CreateInput({
    Name = "Add Pokemon (exact name, e.g. Pikachu)",
    PlaceholderText = "Pokemon name...",
    Flag = "KeepPokemonInput",
    RemoveTextAfterFocusLost = false,
    Callback = function(val)
        local name = val:lower():match("^%s*(.-)%s*$")
        if name and name ~= "" then
            KeepPokemon[name] = true
            notify("KeepList", "Added: " .. name, 3)
            refreshKeepLabel()
        end
    end,
})

TabCatch:CreateButton({
    Name = "Remove Last Added / Clear All",
    Callback = function()
        KeepPokemon = {}
        refreshKeepLabel()
        notify("KeepList", "Keep list cleared.", 3)
    end,
})

local TabBattle = Window:CreateTab("Battle", "sword")
TabBattle:CreateSection("Live State")
local BLblActive    = TabBattle:CreateLabel("Active: No")
local BLblTurn      = TabBattle:CreateLabel("Turn: 0 | Weather: ---")
local BLblPlayer    = TabBattle:CreateLabel("Player: ---")
local BLblFoe       = TabBattle:CreateLabel("Foe: ---")
local BLblShinyLive = TabBattle:CreateLabel("Shiny: No")
local BLblShiny     = TabBattle:CreateLabel("Variant: No")
local BLblHA        = TabBattle:CreateLabel("Hidden Ability: No")
local BLblLegend    = TabBattle:CreateLabel("Legendary/Event: No")

TabBattle:CreateSection("Move Data (Live)")
local PPLbls = {
    TabBattle:CreateLabel("Move 1: ---  PP: 0/0  Pwr: 0"),
    TabBattle:CreateLabel("Move 2: ---  PP: 0/0  Pwr: 0"),
    TabBattle:CreateLabel("Move 3: ---  PP: 0/0  Pwr: 0"),
    TabBattle:CreateLabel("Move 4: ---  PP: 0/0  Pwr: 0"),
}

TabBattle:CreateSection("Battle AI")
local AIChoiceLbl = TabBattle:CreateLabel("Best Move: ---")

local TabStats = Window:CreateTab("Statistics", "list")
TabStats:CreateSection("Session Totals")
local StTotalLbl     = TabStats:CreateLabel("Total Encounters: 0")
local StRateMinLbl   = TabStats:CreateLabel("Enc/min: 0.0")
local StRateHourLbl  = TabStats:CreateLabel("Enc/hr: 0.0")
local StSpecialLbl   = TabStats:CreateLabel("Special Encounters: 0")
local StShiniesLbl   = TabStats:CreateLabel("Shinies Caught: 0")
local StLegendLbl    = TabStats:CreateLabel("Legends Caught: 0")
local StVarCaughtLbl = TabStats:CreateLabel("Variants Caught: 0")
local StDesiredLbl   = TabStats:CreateLabel("Desired Caught: 0")
local StSpeciesLbl   = TabStats:CreateLabel("Species Seen: 0")
local StLatestLbl    = TabStats:CreateLabel("Latest Special: none")

TabStats:CreateButton({
    Name = "All Encounters  (opens live popup)",
    Callback = function() ShowEncounterPopup() end,
})

local TabMisc = Window:CreateTab("Misc", 4483362458)

local function getRoot()
    local player = game:GetService("Players").LocalPlayer
    local char = player.Character or player.CharacterAdded:Wait()
    return char:WaitForChild("HumanoidRootPart")
end

-- Find current chunk (chunk that has #Item)
local function getCurrentChunk()
    for _,v in pairs(workspace:GetChildren()) do
        if v.Name:match("chunk") then
            if v:FindFirstChild("#Item", true) then
                return v
            end
        end
    end
end

TabMisc:CreateButton({
    Name = "Collect Pokeballs Items(One Item per Click)",
    Callback = function()

        local root = getRoot()
        if not root then return end

        local startCFrame = root.CFrame
        local chunk = getCurrentChunk()

        if not chunk then
            warn("No items in chunk")
            return
        end

        for _,v in pairs(chunk:GetDescendants()) do
            if v.Name == "#Item" then
                local part = v:FindFirstChildWhichIsA("BasePart")
                if part then
                    root.CFrame = part.CFrame + Vector3.new(0,3,0)
                    task.wait(0.25)
                end
            end
        end

        -- teleport back
        root.CFrame = startCFrame
    end
})

local TabTools = Window:CreateTab("Tools", "radio")
TabTools:CreateSection("Remote Scanner")
local RemoteCountLbl = TabTools:CreateLabel("Remotes Found: 0")
local RemoteMapLbl   = TabTools:CreateLabel("Not scanned yet")

TabTools:CreateButton({
    Name = "Scan All Remotes",
    Callback = function()
        local found = RemoteScanner.ScanAll()
        RemoteCountLbl:Set("Remotes Found: " .. #found)
        local map   = RemoteScanner.BuildRemoteMap()
        local lines = {}
        for cat, list in pairs(map) do table.insert(lines, cat .. " (" .. #list .. ")") end
        table.sort(lines)
        RemoteMapLbl:Set(table.concat(lines, " | "))
        notify("Scanner", "Found " .. #found .. " remotes.", 3)
    end,
})

TabTools:CreateButton({
    Name = "Show All Remotes (console / F9)",
    Callback = function()
        local n = 0
        for _, r in ipairs(State.discoveredRemotes) do print(r.class .. ": " .. r.path); n = n + 1 end
        RemoteMapLbl:Set("Printed " .. n .. " remotes to console.")
    end,
})

TabTools:CreateButton({
    Name = "Show Captured Battle Remote",
    Callback = function()
        if State.capturedBattleRemote then
            local p = getPath(State.capturedBattleRemote)
            RemoteMapLbl:Set("CAPTURED: " .. p:sub(-50) .. "\n" .. #State.capturedBattleArgs .. " args")
            notify("Captured", p:sub(-40) .. " — " .. #State.capturedBattleArgs .. " args", 5)
        else
            RemoteMapLbl:Set("Not captured yet.\nMake a move in battle to auto-capture.")
        end
    end,
})

TabTools:CreateSection("Battle Debug")

TabTools:CreateButton({
    Name = "Dump Foe Pokemon Fields (find variant field)",
    Callback = function()
        local data = Live.data
        local raw = data.rawFoePokemon
        if not raw then notify("Debug", "No active battle.", 3) return end
        local lines = {}
        pcall(function()
            for k, v in pairs(raw) do
                local vt = type(v)
                if vt == "boolean" or vt == "number" or vt == "string" then
                    table.insert(lines, k .. " = " .. tostring(v))
                end
            end
        end)
        table.sort(lines)
        print("=== FOE FIELDS ===")
        for _, l in ipairs(lines) do print(l) end
        notify("Debug", "Foe fields printed to console (" .. #lines .. " fields)", 4)
    end,
})

TabTools:CreateButton({
    Name = "Dump Battle State (console / F9)",
    Callback = function()
        BattleDebugger.DumpToConsole()
        RemoteMapLbl:Set("Battle state dumped. Open console (F9).")
    end,
})

TabTools:CreateButton({
    Name = "Print Move Data (console / F9)",
    Callback = function()
        local data = Live.data
        if not data.active then RemoteMapLbl:Set("No active battle."); return end
        print("=== MOVE DATA ===")
        for i, mv in ipairs(data.moves) do
            print(string.format("[Move%d] %s  pp=%d/%d  pwr=%d  type=%s  cat=%s  enabled=%s",
                i, mv.name, mv.pp, mv.maxPP, mv.power, mv.type, mv.category, tostring(mv.enabled)))
        end
        print("=== END ===")
        RemoteMapLbl:Set("Printed " .. #data.moves .. " moves to console.")
    end,
})

TabTools:CreateButton({
    Name = "Dump lastRequest Moves (console / F9)",
    Callback = function()
        local cb = Main and Main.Battle and Main.Battle.currentBattle
        if not cb then RemoteMapLbl:Set("No active battle."); return end
        local req = cb.lastRequest
        if req and req.active and req.active[1] and req.active[1].moves then
            local mvs = req.active[1].moves
            print("=== lastRequest MOVES (" .. #mvs .. ") ===")
            for i, mv in ipairs(mvs) do
                print(string.format("  [%d] move=%s  id=%s  pp=%s/%s  disabled=%s",
                    i, tostring(mv.move), tostring(mv.id),
                    tostring(mv.pp), tostring(mv.maxpp), tostring(mv.disabled)))
            end
            print("=== END ===")
            RemoteMapLbl:Set(#mvs .. " moves in lastRequest. Check F9.")
        else
            print("=== lastRequest (no moves found) ===")
            if type(req) == "table" then
                for k, v in pairs(req) do print("  " .. tostring(k) .. " = " .. type(v)) end
            else
                print("  type:", type(req))
            end
            RemoteMapLbl:Set("lastRequest has no moves. Check F9.")
        end
    end,
})

TabTools:CreateSection("Console")
TabTools:CreateButton({
    Name = "Copy Last 200 Console Lines to Clipboard",
    Callback = function()
        if #_consoleBuf == 0 then
            RemoteMapLbl:Set("Console buffer is empty.")
            return
        end
        local text = table.concat(_consoleBuf, "\n")
        setclipboard(text)
        RemoteMapLbl:Set("Copied " .. #_consoleBuf .. " lines to clipboard.")
    end,
})
TabTools:CreateButton({
    Name = "Clear Console Buffer",
    Callback = function()
        _consoleBuf = {}
        RemoteMapLbl:Set("Console buffer cleared.")
    end,
})

TabTools:CreateSection("Remote Spy")
TabTools:CreateToggle({
    Name = "Remote Spy (verbose console output)", CurrentValue = false, Flag = "SpyToggle",
    Callback = function(val) State.remoteSpyActive = val end,
})

TabTools:CreateSection("Path Search")
TabTools:CreateInput({
    Name = "Search Keyword (presses Enter to search)", PlaceholderText = "e.g. pokemon, heal, battle",
    Flag = "PathSearch", RemoveTextAfterFocusLost = false,
    Callback = function(val)
        if val and val ~= "" then RemoteScanner.SearchPath(val) end
    end,
})

local TabSettings = Window:CreateTab("Settings", "settings")
TabSettings:CreateSection("Theme")
TabSettings:CreateLabel("Active Theme: " .. ActiveTheme .. "  |  Bot Version: v3.7")
TabSettings:CreateLabel("To change theme: edit ActiveTheme at line 18 of the script, then re-run.")
TabSettings:CreateLabel("Theme choices: Default | Amethyst | Aqua | Green | Light | Ocean | Pink | Serenity")

TabSettings:CreateSection("General")
TabSettings:CreateToggle({
    Name = "Debug Mode (console prints)", CurrentValue = true, Flag = "DebugMode",
    Callback = function(val) CFG.debugMode = val end,
})
TabSettings:CreateToggle({
    Name = "Scan Remotes on Startup", CurrentValue = true, Flag = "ScanOnStart",
    Callback = function(val) CFG.scanRemotesOnStart = val end,
})
TabSettings:CreateSlider({
    Name = "Battle Loop Speed (ms)", Range = {10, 500}, Increment = 10,
    CurrentValue = 30, Suffix = "ms", Flag = "BattleLoopWait",
    Callback = function(val) CFG.battleLoopWait = val / 1000 end,
})
TabSettings:CreateSlider({
    Name = "Next-battle cooldown (ms)", Range = {0, 500}, Increment = 10,
    CurrentValue = 50, Suffix = "ms", Flag = "NextBattleCool",
    Callback = function(val) CFG.nextBattleCooldown = val / 1000 end,
})
TabSettings:CreateSlider({
    Name = "Post-fire delay (ms)", Range = {0, 500}, Increment = 10,
    CurrentValue = 100, Suffix = "ms", Flag = "PostBattleDelay",
    Callback = function(val) CFG.postBattleDelay = val / 1000 end,
})

local function updateBattleDisplay()
    local data = Live.data
    pcall(function() BLblActive:Set("Active: " .. (data.active and "YES" or "No")) end)
    if not data.active then
        pcall(function()
            BLblTurn:Set("Turn: 0 | Weather: ---")
            BLblPlayer:Set("Player: ---")
            BLblFoe:Set("Foe: ---")
            BLblShinyLive:Set("Shiny: No")
            BLblShiny:Set("Variant: No")
            BLblHA:Set("Hidden Ability: No")
            BLblLegend:Set("Legendary/Event: No")
            AIChoiceLbl:Set("Best Move: ---")
            for i = 1, 4 do PPLbls[i]:Set("Move " .. i .. ": ---  PP: 0/0  Pwr: 0") end
        end)
        return
    end
    pcall(function()
        BLblTurn:Set(("Turn: %d | Weather: %s"):format(data.turn, data.weatherID))
        if type(data.allPlayers) == "table" and #data.allPlayers > 1 then
            local pparts = {}
            for _, p in ipairs(data.allPlayers) do
                table.insert(pparts, ("%s Lv%d %d/%d"):format(p.name, p.level, p.hp, p.maxHP))
            end
            BLblPlayer:Set("Player: " .. table.concat(pparts, "  |  "))
        else
            BLblPlayer:Set(("Player: %-12s Lv%-3d  HP %d/%d  E:%d"):format(
                data.playerName, data.playerLevel,
                data.playerHP, data.playerMaxHP, data.playerEnergy))
        end
        local foeTypes = getFoeTypes(data)
        local foeTypesStr = #foeTypes > 0 and table.concat(foeTypes, "/") or "unknown"
        -- Build foe display — show all slots for doubles/hordes
        if type(data.allFoes) == "table" and #data.allFoes > 1 then
            local parts = {}
            for _, foe in ipairs(data.allFoes) do
                table.insert(parts, ("%s Lv%d %d/%d"):format(foe.name, foe.level, foe.hp, foe.maxHP))
            end
            BLblFoe:Set("Foe: " .. table.concat(parts, "  |  "))
        else
            BLblFoe:Set(("Foe: %-12s Lv%-3d  HP %d/%d  [%s]"):format(
                data.foeName, data.foeLevel, data.foeHP, data.foeMaxHP, foeTypesStr))
        end
        -- Special flags: OR across all foes
        local anyShiny, anyLegend, anyVariant, anyHA = false, false, false, nil
        if type(data.allFoes) == "table" and #data.allFoes > 0 then
            for _, foe in ipairs(data.allFoes) do
                if foe.shiny     then anyShiny   = true end
                if foe.legendary then anyLegend  = true end
                if foe.gradient or foe.reskin then anyVariant = true end
                if foe.hiddenAbility then anyHA = foe.hiddenAbility end
            end
        else
            anyShiny   = data.foeShiny
            anyLegend  = data.foeLegendary
            anyVariant = data.foeGradient ~= nil or data.foeReskin ~= nil
            anyHA      = data.foeHiddenAbility
        end
        BLblShinyLive:Set("Shiny: " .. (anyShiny and "YES ★ SHINY!" or "No"))
        local variantParts = {}
        if data.foeGradient then table.insert(variantParts, data.foeGradient) end
        if data.foeReskin   then table.insert(variantParts, data.foeReskin) end
        local variantStr2 = (anyVariant and (#variantParts > 0 and table.concat(variantParts, " | ") or "Yes")) or "No"
        BLblShiny:Set("Variant: " .. variantStr2)
        BLblHA:Set("Hidden Ability: " .. (anyHA or "No"))
        BLblLegend:Set("Legendary/Event: " .. (anyLegend and "YES ★ LEGENDARY!" or "No"))
        for i = 1, 4 do
            local mv = data.moves[i]
            if mv then
                local pwr = getMovePower(mv)
                local isStatus = mv.category == "Status"
                local eff
                if not isStatus then
                    if #foeTypes > 0 then eff = calcTypeEffectiveness(mv.type, foeTypes) end
                    if eff == nil then eff = readGameEffective(mv) end
                    if eff == nil then eff = readGuiEffectiveness(getMoveGuiContainer(i)) end
                    eff = eff or 1
                end
                local effStr
                if isStatus then effStr = "Status"
                elseif eff == nil then effStr = "?"
                elseif eff == 0 then effStr = "Imm"
                elseif eff >= 4 then effStr = "4x"
                elseif eff >= 2 then effStr = "2x"
                elseif eff < 1  then effStr = "0.5x"
                else effStr = "1x" end
                PPLbls[i]:Set(("Move %d: %-14s  PP:%d/%d  Pwr:%d  [%s]"):format(
                    i, mv.name, mv.pp, mv.maxPP, pwr, effStr))
            else
                PPLbls[i]:Set("Move " .. i .. ": ---  PP: 0/0  Pwr: 0")
            end
        end
        local best = BattleAI.ChooseBestMove(data, SelectedMoves)
        if best then
            AIChoiceLbl:Set(("Best: [%d] %s  score=%.1f"):format(
                best.index, best.move.name, best.score))
        else
            AIChoiceLbl:Set("Best Move: Waiting for data...")
        end
    end)
end

task.spawn(function()
    local tick2 = 0
    while true do
        task.wait(0.5)
        pcall(updateBattleDisplay)
        pcall(function()
            ShinyCountLbl:Set("Shinies Caught: " .. State.shinyCaughtCount)
            ShinyLatestLbl:Set("Latest Shiny: "  .. State.lastShinyName)
        end)
        tick2 = tick2 + 1
        if tick2 >= 2 then
            tick2 = 0
            pcall(function()
                local sc = 0
                for _ in pairs(State.encounterHistory) do sc = sc + 1 end
                StTotalLbl:Set("Total Encounters: " .. State.totalEncounters)
                do
                    local elapsed = tick() - startTime
                    if elapsed > 0 then
                        local perMin  = State.totalEncounters / (elapsed / 60)
                        local perHour = State.totalEncounters / (elapsed / 3600)
                        StRateMinLbl:Set("Enc/min: " .. string.format("%.1f", perMin))
                        StRateHourLbl:Set("Enc/hr: " .. string.format("%.1f", perHour))
                    else
                        StRateMinLbl:Set("Enc/min: 0.0")
                        StRateHourLbl:Set("Enc/hr: 0.0")
                    end
                end
                StSpecialLbl:Set("Special Encounters: " .. State.specialEncounters)
                StShiniesLbl:Set("Shinies Caught: "     .. State.shinyCaughtCount)
                StLegendLbl:Set("Legends Caught: "      .. State.legendCaughtCount)
                StVarCaughtLbl:Set("Variants Caught: "  .. State.variantCaughtCount)
                StDesiredLbl:Set("Desired Caught: "     .. State.desiredEncounters)
                StSpeciesLbl:Set("Species Seen: "       .. sc)
                StLatestLbl:Set("Latest Special: "      .. State.lastShinyName)

            end)
        end
    end
end)

UserInputService.InputBegan:Connect(function(key, proc)
    if key.KeyCode == Enum.KeyCode.E and not proc then
        State.botActive        = false
        State.autoFindActive   = false
        State.autoFightActive  = false
        State.autoRunActive    = false
        State.autoCatchActive  = false
        State.autoFishActive   = false
        pcall(function() AutoFindToggle:Set(false) end)
        pcall(function() AutoFishToggle:Set(false) end)
        pcall(function() AutoFightToggle:Set(false) end)
        pcall(function() AutoRunToggle:Set(false) end)
        pcall(function() AutoCatchToggle:Set(false) end)
        notify("Bot", "Ejected (E key)", 2)
    end
end)

local function isFightButtonRendered()
    local ok, result = pcall(function()
        local bg = PlayerGui:FindFirstChild("MainGui")
        bg = bg and bg:FindFirstChild("BattleGui")
        if not bg then return false end
        local fight = bg:FindFirstChild("Fight")
        if not fight then return false end
        local btn = fight:FindFirstChildWhichIsA("ImageButton")
        return btn ~= nil and btn.AbsoluteSize.X > 0 and btn.AbsoluteSize.Y > 0
    end)
    return ok and result == true
end

local function isInBattle()
    local ok, result = pcall(function()
        if not Main or not Main.Battle or not Main.Battle.currentBattle then return false end
        local cb = Main.Battle.currentBattle
        if type(cb) ~= "table" then return false end
        if cb.done == true then return false end
        return true
    end)
    if ok and result then return true end
    return isFightButtonRendered()
end

local function waitForBattleEnd(maxWait)
    maxWait = maxWait or 15
    local t0 = tick()
    repeat task.wait(0.05) until not Live.inBattle or (tick() - t0 >= maxWait)
end

local function waitForBattleReady(maxWait)
    maxWait = maxWait or 20
    local t0 = tick()
    while tick() - t0 < maxWait do
        task.wait(0.05)
        if not Live.inBattle then return false end
        if isFightButtonRendered() then return true end
    end
    return false
end

local function readBallNameFromButton(btn)
    local result = ""
    pcall(function()
        local function scanFrame(frame)
            local children = frame:GetChildren()
            local numbered = {}
            for _, c in ipairs(children) do
                local n = tonumber(c.Name)
                if n and c:IsA("ImageLabel") then
                    table.insert(numbered, {n = n, lbl = c})
                end
            end
            if #numbered > 0 then
                table.sort(numbered, function(a, b) return a.n < b.n end)
                for _, entry in ipairs(numbered) do
                    local k = keyForOffset(entry.lbl.ImageRectOffset.X, entry.lbl.ImageRectOffset.Y)
                    result = result .. (LetterMap[k] or "")
                end
            else
                for _, c in ipairs(children) do
                    if c:IsA("Frame") then scanFrame(c) end
                end
            end
        end
        for _, c in ipairs(btn:GetChildren()) do
            if c:IsA("Frame") then scanFrame(c) end
        end
    end)
    return result
end

local function clickBallInBagGui(ballOverride)
    local deadline = tick() + 2
    while tick() < deadline do
        local clicked = false
        pcall(function()
            local bagBackdrop = PlayerGui.MainGui.BagBackdrop
            if not bagBackdrop.Visible then return end
            local want    = (ballOverride or SelectedBall):lower():gsub("%s+", "")
            local matched = nil
            local firstBall = nil
            local function trulyVisible(v)
                local p = v.Parent
                while p and p ~= bagBackdrop do
                    local ok, vis = pcall(function() return p.Visible end)
                    if ok and vis == false then return false end
                    p = p.Parent
                end
                return true
            end
            local bagTop = bagBackdrop.AbsolutePosition.Y
            for _, v in ipairs(bagBackdrop:GetDescendants()) do
                if v:IsA("ImageButton")
                    and v.AbsoluteSize.X > 80
                    and v.AbsoluteSize.Y > 80
                    and v.Visible
                    and v:FindFirstChild("ItemIcon") ~= nil
                    and trulyVisible(v)
                    and v.AbsolutePosition.Y > bagTop + 60
                then
                    local name = readBallNameFromButton(v):lower():gsub("%s+", "")
                    if name ~= "" then
                        if not firstBall then firstBall = {btn = v, name = name} end
                        if name == want or want:find(name, 1, true) then
                            matched = v; break
                        end
                    end
                end
            end
            local target = matched or (firstBall and firstBall.btn)
            if not target then return end
            if not bagBackdrop.Visible then return end
            local pos  = target.AbsolutePosition
            local size = target.AbsoluteSize
            local cx   = pos.X + size.X / 2
            local cy   = pos.Y + size.Y / 2 + 50
            VIM:SendMouseButtonEvent(cx, cy, 0, true,  game, 0)
            task.wait(0.05)
            VIM:SendMouseButtonEvent(cx, cy, 0, false, game, 0)
            clicked = true
        end)
        if clicked then return true end
        task.wait(0.05)
    end
    return false
end

local function clickUseButton()
    local t0 = tick()
    while tick() - t0 < 2 do
        task.wait(0.05)
        local done = false
        pcall(function()
            local bagBackdrop = PlayerGui.MainGui:FindFirstChild("BagBackdrop")
            if not bagBackdrop then return end
            local detailsContainer = bagBackdrop:FindFirstChild("BattleDetailsContainer", true)
            if not detailsContainer or not detailsContainer.Visible then return end
            local candidates = {}
            for _, v in ipairs(detailsContainer:GetDescendants()) do
                if v:IsA("ImageButton") and v.Visible
                    and v.AbsoluteSize.X > 40 and v.AbsoluteSize.Y > 20
                then
                    local decoded = readBallNameFromButton(v):lower():gsub("%s+", "")
                    table.insert(candidates, {btn = v, text = decoded, x = v.AbsolutePosition.X})
                end
            end
            if #candidates == 0 then return end
            local target = nil
            for _, c in ipairs(candidates) do
                if c.text == "use" or c.text:find("use") then target = c.btn; break end
            end
            if not target then
                table.sort(candidates, function(a, b) return a.x < b.x end)
                target = candidates[1].btn
            end
            local pos  = target.AbsolutePosition
            local size = target.AbsoluteSize
            local cx   = pos.X + size.X / 2
            local cy   = pos.Y + size.Y / 2 + 50
            VIM:SendMouseButtonEvent(cx, cy, 0, true,  game, 0)
            task.wait(0.05)
            VIM:SendMouseButtonEvent(cx, cy, 0, false, game, 0)
            done = true
        end)
        if done then return end
    end
end

local function performCatchFlow(foeName)
    notify("Auto Catch", "Catching: " .. (foeName or "?"), 3)
    local firstTurn   = true
    local throwCount  = 0
    local function isBagOpen()
        local ok, result = pcall(function()
            return PlayerGui.MainGui.BagBackdrop.Visible == true
        end)
        return ok and result == true
    end
    local function chooseBall()
        if PrimaryBall ~= "None" and throwCount < PrimaryBallMax then
            return PrimaryBall
        elseif FallbackBall ~= "None" then
            return FallbackBall
        end
        return SelectedBall
    end
    while Live.inBattle and State.botActive do
        if not firstTurn then
            if not waitForBattleReady(15) then break end
            if not Live.inBattle or not State.botActive then break end
        end
        firstTurn = false
        local bagOpen = false
        for _ = 1, 3 do
            clickBattleButton("Bag", 5)
            local t0 = tick()
            while tick() - t0 < 1 do
                task.wait(0.08)
                if isBagOpen() then bagOpen = true; break end
            end
            if bagOpen then break end
        end
        if not bagOpen then task.wait(0.1); continue end
        if not Live.inBattle or not State.botActive then break end
        task.wait(0.05)
        if not isBagOpen() then continue end
        local ball = chooseBall()
        clickBallInBagGui(ball)
        throwCount = throwCount + 1
        task.wait(0.05)
        clickUseButton()
        task.wait(0.3)
    end
end

--AutoFight (Double battle target selector - Move1=left enemy, Move3=right enemy, Move2 always hidden)
local function clickDoubleTarget()
    task.wait(0.05)

    local function findTargetFrame()
        local bg = PlayerGui:FindFirstChild("MainGui")
        bg = bg and bg:FindFirstChild("BattleGui")
        if not bg then return nil end
        for _, child in ipairs(bg:GetChildren()) do
            if child:IsA("Frame") and child:FindFirstChild("Move1") then
                return child
            end
        end
        return nil
    end

    -- A slot is active if it exists and is visible.
    local function slotActive(targetFrame, slotName)
        local slot = targetFrame:FindFirstChild(slotName)
        return slot ~= nil and slot.Visible == true
    end

    -- VIM click using the inner Button's AbsolutePosition/Size (most reliable coords).
    local function vimClickSlot(targetFrame, slotName)
        local slot = targetFrame:FindFirstChild(slotName)
        if not slot or not slot.Visible then return false end
        local btn = slot:FindFirstChildWhichIsA("ImageButton")
        local pos, sz
        if btn and btn.AbsoluteSize.X > 0 then
            pos, sz = btn.AbsolutePosition, btn.AbsoluteSize
        else
            pos, sz = slot.AbsolutePosition, slot.AbsoluteSize
        end
        if sz.X <= 0 or sz.Y <= 0 then return false end
        local cx = pos.X + sz.X / 2
        local cy = pos.Y + sz.Y / 2
        VIM:SendMouseMoveEvent(cx, cy, game)
        task.wait(0.05)
        VIM:SendMouseButtonEvent(cx, cy, 0, true,  game, 0)
        task.wait(0.05)
        VIM:SendMouseButtonEvent(cx, cy, 0, false, game, 0)
        return true
    end

    local function tryClick(targetFrame)
        local foeCount = 0
        pcall(function()
            local d = Live and Live.data
            if d and type(d.allFoes) == "table" then foeCount = #d.allFoes end
        end)

        if foeCount >= 2 then
            -- Both alive: click Move3 (right enemy, shows type-effectiveness arrows)
            return vimClickSlot(targetFrame, "Move3")
        else
            -- 1 foe remaining: click whichever of Move1/Move3 is still visible
            if slotActive(targetFrame, "Move1") then return vimClickSlot(targetFrame, "Move1") end
            if slotActive(targetFrame, "Move3") then return vimClickSlot(targetFrame, "Move3") end
        end
        return false
    end

    -- Quick exit for single battles: target frame only exists during double target selection.
    local tf = nil
    pcall(function() tf = findTargetFrame() end)
    if not tf then return false end

    -- Poll up to 3s for panel slots to become active.
    local deadline = tick() + 3.0
    while tick() < deadline do
        local clicked = false
        pcall(function()
            local targetFrame = findTargetFrame()
            if not targetFrame then return end
            clicked = tryClick(targetFrame)
        end)
        if clicked then return true end
        task.wait(0.05)
    end
    return false
end

local function getDesiredFoe()
    local lastData = Live.data
    local foeName  = (Live.foeName ~= "none" and Live.foeName ~= "") and Live.foeName or "unknown"
    local allFoes = (lastData and type(lastData.allFoes) == "table" and #lastData.allFoes > 0)
        and lastData.allFoes
        or {{ name = foeName, shiny = Live.isShiny, legendary = Live.isLegendary,
              gradient = lastData and lastData.foeGradient, reskin = lastData and lastData.foeReskin,
              hiddenAbility = lastData and lastData.foeHiddenAbility }}
    for _, foe in ipairs(allFoes) do
        local fn       = (foe.name and foe.name ~= "" and foe.name ~= "none") and foe.name or "unknown"
        local fShiny   = foe.shiny
        local fLegend  = foe.legendary
        local fVariant = foe.gradient ~= nil or foe.reskin ~= nil
        local fHA      = foe.hiddenAbility ~= nil
        local cShiny   = fShiny   and ShinyToggle.CurrentValue
        local cVariant = fVariant and VariantToggle.CurrentValue
        local cHA      = fHA      and HiddenAbilityToggle.CurrentValue
        local cLegend  = fLegend  and LegendToggle.CurrentValue
        if KeepPokemon[fn] or cShiny or cVariant or cHA or cLegend then
            return { name=fn, shiny=fShiny, variant=fVariant, legendary=fLegend,
                     catchShiny=cShiny, catchVariant=cVariant, catchHA=cHA, catchLegend=cLegend }
        end
    end
    return nil
end

local function performFightFlow()
    local firstTurn = true
    while Live.inBattle and State.botActive do
        if not firstTurn then
            if not waitForBattleReady(15) then break end
            if not Live.inBattle or not State.botActive then break end
        end
        firstTurn = false
        local recheck = getDesiredFoe()
        if recheck then
            if State.autoCatchActive then
                local dataEnd = tick() + 2.0
                while Live.inBattle and tick() < dataEnd do
                    if Live._readyToRecord then break end
                    task.wait(0.05)
                end
                State.desiredEncounters = State.desiredEncounters + 1
                if recheck.catchShiny   then State.shinyCaughtCount   = State.shinyCaughtCount   + 1 end
                if recheck.catchVariant then State.variantCaughtCount = State.variantCaughtCount + 1 end
                if recheck.catchLegend  then State.legendCaughtCount  = State.legendCaughtCount  + 1 end
                EncounterTracker.Record(recheck.name, recheck.shiny, true, recheck.variant, recheck.legendary)
                performCatchFlow(recheck.name)
            else
                notify("Desired Pokemon!", recheck.name .. " encountered — AutoCatch is off", 6)
                State.botActive = false
            end
            return
        end
        if not clickBattleButton("Fight", 10) then break end
        local mpEnd = tick() + 5
        repeat
            task.wait(0.04)
            local ready = false
            pcall(function()
                local bg = PlayerGui:FindFirstChild("MainGui")
                bg = bg and bg:FindFirstChild("BattleGui")
                local m1 = bg and bg:FindFirstChild("Move1")
                local btn = m1 and m1:FindFirstChildWhichIsA("ImageButton")
                ready = btn ~= nil and btn.AbsoluteSize.X > 0
            end)
            if ready then break end
        until not Live.inBattle or tick() >= mpEnd
        if not Live.inBattle or not State.botActive then break end
        local data      = Live.data
        local foeTypes  = getFoeTypes(data)
        local bestIdx   = SelectedMoves[1] or 1
        local bestScore = -1
        for _, m in ipairs(SelectedMoves) do
            local mv = data.moves[m]
            if mv and (mv.pp or 0) > 0 and mv.category ~= "Status" then
                local power = getMovePower(mv)
                local eff
                if #foeTypes > 0 then eff = calcTypeEffectiveness(mv.type, foeTypes) end
                if eff == nil then eff = readGameEffective(mv) end
                if eff == nil then eff = readGuiEffectiveness(getMoveGuiContainer(m)) end
                eff = eff or 1
                if eff == 0 then continue end
                local score = power * eff
                if score > bestScore then bestScore = score; bestIdx = m end
            end
        end
        if bestScore <= 0 then
            for _, m in ipairs(SelectedMoves) do
                local mv = data.moves[m]
                if mv and (mv.pp or 0) > 0 then bestIdx = m; break end
            end
        end
        State.moveUsageStats[bestIdx] = (State.moveUsageStats[bestIdx] or 0) + 1
        clickBattleButton("Move" .. bestIdx)
        task.wait(0.05)
        clickDoubleTarget()
        task.wait(0.05)
    end
end

--AutoFight (Battle handler - waits for battle data then routes to fight, catch, or run)
local function handleBattle()
    if not Live.inBattle then return end

    -- Wait for buttons to be clickable
    local t0 = tick()
    while not Live.inputReady do
        task.wait(0.05)
        if not Live.inBattle then return end
        if tick() - t0 > 15 then return end
    end

    -- Wait for variantChecked + (for autoRun only) _readyToRecord so shiny is settled
    -- AutoFight doesn't need _readyToRecord and skipping it avoids a 7s stall on trainer battles
    local nt = tick()
    while Live.inBattle do
        local nameOk      = Live.foeName ~= "none" and Live.foeName ~= ""
        local shinyReady  = not State.autoRunActive or Live._readyToRecord
        if nameOk and Live.variantChecked and shinyReady then break end
        task.wait(0.05)
        if tick() - nt > 7 then break end
    end

    -- Notify every foe
    local lastData = Live.data
    local foeName  = (Live.foeName ~= "none" and Live.foeName ~= "") and Live.foeName or "unknown"
    local allFoes = (lastData and type(lastData.allFoes) == "table" and #lastData.allFoes > 0)
        and lastData.allFoes
        or {{ name = foeName, shiny = Live.isShiny, legendary = Live.isLegendary,
              gradient = lastData and lastData.foeGradient, reskin = lastData and lastData.foeReskin,
              hiddenAbility = lastData and lastData.foeHiddenAbility }}
    for _, foe in ipairs(allFoes) do
        local fn       = (foe.name and foe.name ~= "" and foe.name ~= "none") and foe.name or "unknown"
        local fShiny   = foe.shiny
        local fLegend  = foe.legendary
        local fVariant = foe.gradient ~= nil or foe.reskin ~= nil
        local fHA      = foe.hiddenAbility ~= nil
        if fShiny and State.lastShinyName ~= fn then
            State.lastShinyName = fn
            notify("SHINY FOUND!", "★ " .. fn .. " is shiny!", 8)
        end
        if fLegend then notify("LEGENDARY!", "★ " .. fn .. " is a legendary/event!", 10) end
        if fVariant then
            local vparts = {}
            if foe.gradient then table.insert(vparts, "g:"..foe.gradient) end
            if foe.reskin   then table.insert(vparts, "r:"..foe.reskin)   end
            notify("VARIANT FOUND!", table.concat(vparts,"+").." "..fn.."!", 10)
        end
        if fHA and HiddenAbilityToggle.CurrentValue then
            notify("HIDDEN ABILITY!", tostring(foe.hiddenAbility) .. " " .. fn .. "!", 8)
        end
    end

    local desiredFoe = getDesiredFoe()

    if desiredFoe and State.autoCatchActive then
        local dataEnd = tick() + 2.0
        while Live.inBattle and tick() < dataEnd do
            if Live._readyToRecord then break end
            task.wait(0.05)
        end
        State.desiredEncounters = State.desiredEncounters + 1
        if desiredFoe.catchShiny   then State.shinyCaughtCount   = State.shinyCaughtCount   + 1 end
        if desiredFoe.catchVariant then State.variantCaughtCount = State.variantCaughtCount + 1 end
        if desiredFoe.catchLegend  then State.legendCaughtCount  = State.legendCaughtCount  + 1 end
        EncounterTracker.Record(desiredFoe.name, desiredFoe.shiny, true, desiredFoe.variant, desiredFoe.legendary)
        performCatchFlow(desiredFoe.name)
    elseif desiredFoe then
        notify("Desired Pokemon!", desiredFoe.name .. " encountered — AutoCatch is off", 6)
        State.botActive = false
    elseif State.autoRunActive then
        local runDeadline = tick() + 10
        while Live.inBattle and tick() < runDeadline do
            clickRunButton()
            task.wait(0.05)
        end
        waitForBattleEnd(5)
    elseif State.autoFightActive then
        performFightFlow()
    end
end

--DetectionLoop (Passive variant/shiny/encounter detection - runs every heartbeat during battle)
local SETTLE_TIME        = 1.0
local VARIANT_CONFIRM    = 0.5   -- seconds variant flags must persist to confirm
local VARIANT_WAIT       = 1.2   -- seconds after inputReady before declaring "no variant"

task.spawn(function()
    while true do
        RunService.Heartbeat:Wait()
        local nowInBattle = isInBattle()

        if nowInBattle and not Live.inBattle then
            Live.inBattle            = true
            Live.foeName             = "none"
            Live.isShiny             = false
            Live.isVariant           = false
            Live.isLegendary         = false
            Live.isHA                = false
            Live.settled             = false
            Live.variantChecked      = false
            Live.inputReady          = false
            Live._battleStart        = tick()
            Live._variantSince       = 0
            Live._inputReadySince    = 0
            Live._captureRateAt      = 0
            Live._readyToRecord      = false
            Live._recordedNames      = {}
            Live.data                = {}
        end

        if not nowInBattle and Live.inBattle then
            Live.inBattle   = false
            Live.settled    = false
            Live.inputReady = false
        end

        if not Live.inBattle then continue end

        if not Live.inputReady then
            Live.inputReady = isFightButtonRendered()
            if not Live.inputReady then
                local cb = Main and Main.Battle and Main.Battle.currentBattle
                if cb then
                    Live.inputReady = (cb.readyForInputFlag == true)
                                   or (cb.state == "input")
                end
            end
            if Live.inputReady then Live._inputReadySince = tick() end
        end

        local d = BattleDebugger.GetLiveBattleData()
        Live.data = d

        -- Update foeName from allFoes[1] first (most reliable in doubles), then fallback
        local allFoesD = (type(d.allFoes) == "table" and #d.allFoes > 0) and d.allFoes or nil
        if allFoesD and allFoesD[1].name and allFoesD[1].name ~= "none" and allFoesD[1].name ~= "" then
            Live.foeName = allFoesD[1].name
        elseif d.foeName and d.foeName ~= "none" and d.foeName ~= "" then
            Live.foeName = d.foeName
        elseif Live.foeName == "none" then
            local gn = getPokemonNameFromGui()
            if gn and gn ~= "" then Live.foeName = gn end
        end

        -- OR shiny/legendary/HA across every foe slot
        if allFoesD then
            for _, foe in ipairs(allFoesD) do
                if foe.shiny     then Live.isShiny    = true end
                if foe.legendary then Live.isLegendary = true end
                if foe.hiddenAbility then Live.isHA   = true end
            end
        else
            if d.foeShiny     then Live.isShiny    = true end
            if d.foeLegendary then Live.isLegendary = true end
            Live.isHA = d.foeHiddenAbility ~= nil
        end

        if not Live.inputReady then
            Live._variantSince = 0
        else
            -- Check variant across all foe slots
            local hasV = (d.foeGradient ~= nil or d.foeReskin ~= nil)
            if not hasV and allFoesD then
                for _, foe in ipairs(allFoesD) do
                    if foe.gradient ~= nil or foe.reskin ~= nil then hasV = true; break end
                end
            end
            if hasV then
                if Live._variantSince == 0 then
                    Live._variantSince = tick()
                elseif tick() - Live._variantSince >= VARIANT_CONFIRM then
                    Live.isVariant = true
                end
            else
                Live._variantSince = 0
                Live.isVariant     = false
            end
        end

        if not Live.variantChecked and Live.inputReady and Live._inputReadySince > 0 then
            if Live.isVariant then
                Live.variantChecked = true
            elseif Live._variantSince == 0 and tick() - Live._inputReadySince >= VARIANT_WAIT then
                -- No variant flags seen at all after full wait window — not a variant
                Live.variantChecked = true
            end
        end

        if not Live.settled and tick() - Live._battleStart >= SETTLE_TIME then
            Live.settled = true
        end

        -- Track when captureRate first appears on ANY foe (signals foe data is populated).
        -- shiny may still update from false→true for ~0.5s after this point.
        if not Live._readyToRecord then
            local raw = d.rawFoePokemon
            -- Also check allFoes entries for captureRate (doubles/horde)
            if not (raw and type(raw.captureRate) == "number") and allFoesD then
                for _, foe in ipairs(allFoesD) do
                    if foe.raw and type(foe.raw.captureRate) == "number" then
                        raw = foe.raw; break
                    end
                end
            end
            if raw and type(raw.captureRate) == "number" then
                if Live._captureRateAt == 0 then
                    Live._captureRateAt = tick()
                elseif tick() - Live._captureRateAt >= 0.5 then
                    -- 0.5s grace has passed — shiny/legendary have had time to flip
                    Live._readyToRecord = true
                end
            end
        end

        -- Passive recording: record every foe (all slots) when data is ready.
        -- Uses a name-set so trainer send-outs and double-battle partners are counted separately.
        if Live._readyToRecord then
            local botActive = State.autoFightActive or State.autoRunActive or State.autoCatchActive
            local foeList = (d and type(d.allFoes) == "table" and #d.allFoes > 0)
                and d.allFoes
                or (Live.foeName ~= "none" and Live.foeName ~= ""
                    and {{ name=Live.foeName, shiny=Live.isShiny, legendary=Live.isLegendary,
                            gradient=d and d.foeGradient, reskin=d and d.foeReskin,
                            hiddenAbility=d and d.foeHiddenAbility }})
                or {}
            for _, foe in ipairs(foeList) do
                local fn = (foe.name and foe.name ~= "" and foe.name ~= "none") and foe.name or nil
                if fn and not Live._recordedNames[fn] then
                    Live._recordedNames[fn] = true
                    local fShiny   = foe.shiny
                    local fLegend  = foe.legendary
                    local fVariant = foe.gradient ~= nil or foe.reskin ~= nil
                    EncounterTracker.Record(fn, fShiny, false, fVariant, fLegend)
                    if not botActive then
                        if fShiny and State.lastShinyName ~= fn then
                            State.lastShinyName = fn
                            notify("SHINY FOUND!", "★ " .. fn .. " is shiny!", 8)
                        end
                        if fLegend then
                            notify("LEGENDARY!", "★ " .. fn .. " is a legendary/event!", 10)
                        end
                    end
                end
            end
        elseif tick() - Live._battleStart >= 8 and not next(Live._recordedNames) then
            Live._recordedNames["unknown"] = true
            EncounterTracker.Record("unknown", false, false, false, false)
        end
    end
end)

local State_handlingBattle = false
local State_lastBattleEnd  = 0

task.spawn(function()
    local wasInBattle = false
    while true do
        RunService.Heartbeat:Wait()
        local inBattle = Live.inBattle
        if wasInBattle and not inBattle then
            State_lastBattleEnd = tick()
            -- Auto-heal hook: fires after any battle ends when enabled
            GlobalAutoHeal()
        end
        if inBattle and not wasInBattle then
            local botShouldHandle = State.autoFightActive or State.autoRunActive or State.autoCatchActive
            if botShouldHandle and not State_handlingBattle then
                State_handlingBattle = true
                task.spawn(function()
                    local ok, err = pcall(handleBattle)
                    if not ok then warn("[Bot] handleBattle error: " .. tostring(err)) end
                    State_handlingBattle = false
                    State_lastBattleEnd  = tick()
                end)
            end
        end
        wasInBattle = inBattle
    end
end)

-- Kick off the one-time menu -> Pokemon party open sequence on startup
QuickOpenPokemonPartyOnce()

task.spawn(function()
    if CFG.scanRemotesOnStart then
        task.wait(2)
        pcall(RemoteScanner.ScanAll)
        for _, r in ipairs(State.discoveredRemotes) do
            if string.find(r.path:lower(), "wild") then
                wildBattleRemote = r.instance
                break
            end
        end
    end
    while true do
        RunService.Heartbeat:Wait()
        if not State.autoFindActive then continue end
        local cooldownPassed = (tick() - State_lastBattleEnd) >= CFG.nextBattleCooldown
        if not Live.inBattle and not State_handlingBattle and cooldownPassed then
            if startWildBattle() then
                State_lastBattleEnd = tick()
            end
            task.wait(CFG.postBattleDelay)
        end
    end
end)

ScannerAPI = {
    ScanRemotes    = RemoteScanner.ScanAll,
    SearchPath     = RemoteScanner.SearchPath,
    StartSpy       = RemoteSpy.Start,
    StopSpy        = RemoteSpy.Stop,
    DumpBattle     = BattleDebugger.DumpToConsole,
    GetBattleData  = function() return Live.data end,
    GetMoves       = function() return Live.data.moves end,
    GetFoeName     = function() return Live.foeName end,
    IsShiny        = function() return Live.isShiny end,
    GetCapture     = function()
        return {remote = State.capturedBattleRemote, args = State.capturedBattleArgs}
    end,
    GetStats       = function()
        return {
            total   = State.totalEncounters,
            shiny   = State.shinyEncounters,
            desired = State.desiredEncounters,
            history = State.encounterHistory,
        }
    end,
    GetPartyHP     = function()
        local out = {}
        pcall(function()
            for i, p in ipairs(Main.Player.party or {}) do
                out[i] = {name=p.species, hp=p.hp, maxHP=p.maxHP, fainted=(p.hp or 0) == 0}
            end
        end)
        return out
    end,
}

-- ============================================================
--                  ANTHIAN LAB EXP FARM
-- ============================================================

local function ef_log(msg) print("[ExpFarm] " .. tostring(msg)) end

local function ef_pressQ(n, gap)
    gap = gap or 0.25
    for _ = 1, n do
        pcall(function()
            VIM:SendKeyEvent(true,  Enum.KeyCode.Q, false, game)
            task.wait(0.1)
            VIM:SendKeyEvent(false, Enum.KeyCode.Q, false, game)
        end)
        task.wait(gap)
    end
end


-- Fire a GuiButton directly via its signal connections — no screen position needed.
-- Tries MouseButton1Click first, then Activated, then falls back to VIM centre-click.
local function ef_clickGuiButton(btn)
    if not btn then return false end
    local fired = false
    -- Direct connection fire (most reliable, no position math)
    pcall(function()
        for _, conn in pairs(getconnections(btn.MouseButton1Click)) do
            conn:Fire(); fired = true
        end
    end)
    if not fired then
        pcall(function()
            for _, conn in pairs(getconnections(btn.Activated)) do
                conn:Fire(); fired = true
            end
        end)
    end
    -- Fallback: VIM centre-click (for buttons with no Lua connections, e.g. CoreGui)
    if not fired then
        pcall(function()
            local pos  = btn.AbsolutePosition
            local size = btn.AbsoluteSize
            if size.X <= 0 or size.Y <= 0 then return end
            local x = pos.X + size.X / 2
            local y = pos.Y + size.Y / 2 + 50
            VIM:SendMouseButtonEvent(x, y, 0, true,  game, 0)
            task.wait(0.05)
            VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
            fired = true
        end)
    end
    return fired
end

local function ef_walkTo(targetPos, timeout)
    timeout = timeout or 20
    local char = Player.Character
    if not char then return end
    local hrp = char:FindFirstChild("HumanoidRootPart")
    local hum = char:FindFirstChild("Humanoid")
    if not hrp or not hum then return end
    local path = PathfindingService:CreatePath({ AgentCanJump = true, AgentRadius = 2, AgentHeight = 5 })
    local ok = pcall(function() path:ComputeAsync(hrp.Position, targetPos) end)
    if ok and path.Status == Enum.PathStatus.Success then
        for _, wp in ipairs(path:GetWaypoints()) do
            if not ExpFarm.active then return end
            if wp.Action == Enum.PathWaypointAction.Jump then hum.Jump = true end
            hum:MoveTo(wp.Position)
            local t0 = tick()
            repeat RunService.Heartbeat:Wait()
            until (hrp.Position - wp.Position).Magnitude < 3.5 or tick() - t0 > 4
        end
    else
        hum:MoveTo(targetPos)
        local t0 = tick()
        repeat RunService.Heartbeat:Wait()
        until (hrp.Position - targetPos).Magnitude < 4 or tick() - t0 > timeout
    end
end

local function ef_walkClose(targetPos, threshold, timeout)
    threshold = threshold or 3
    timeout   = timeout   or 20
    local char = Player.Character
    if not char then return end
    local hrp = char:FindFirstChild("HumanoidRootPart")
    local hum = char:FindFirstChild("Humanoid")
    if not hrp or not hum then return end
    ef_walkTo(targetPos, timeout)
    if (hrp.Position - targetPos).Magnitude > threshold + 1 then
        hum:MoveTo(targetPos)
        local t0 = tick()
        repeat RunService.Heartbeat:Wait()
        until (hrp.Position - targetPos).Magnitude < threshold or tick() - t0 > 4
    end
end

local function ef_tryClickDetector(model)
    if not model then return false end
    local cd = model:FindFirstChildWhichIsA("ClickDetector", true)
    if cd then pcall(fireclickdetector, cd); return true end
    return false
end

local function ef_tryProximityPrompt(model)
    if not model then return false end
    local pp = model:FindFirstChildWhichIsA("ProximityPrompt", true)
    if pp then pcall(fireproximityprompt, pp); return true end
    return false
end

local function ef_clickModelOnScreen(model)
    if not model then return end
    pcall(function()
        local part = model:FindFirstChild("HumanoidRootPart")
                  or model.PrimaryPart
                  or model:FindFirstChildWhichIsA("BasePart")
        if not part then return end
        local cam = workspace.CurrentCamera
        local sp, onScreen = cam:WorldToScreenPoint(part.Position)
        if not onScreen then return end
        VIM:SendMouseMoveEvent(sp.X, sp.Y, game)
        task.wait(0.05)
        VIM:SendMouseButtonEvent(sp.X, sp.Y, 0, true,  game, 0)
        task.wait(0.05)
        VIM:SendMouseButtonEvent(sp.X, sp.Y, 0, false, game, 0)
    end)
end

-- NPC interaction: click the model on screen then advance dialog with Q.
-- No E key (causes unintended interactions/ejections), no centre-screen click.
-- No ClickDetectors or ProximityPrompts exist in this game (confirmed by workspace scan).
local function ef_interactNPC(model, qPresses)
    qPresses = qPresses or 3
    ef_clickModelOnScreen(model)
    task.wait(0.2)
    ef_pressQ(qPresses, 0.2)
end

local function ef_waitForAnthianPanel(timeout)
    timeout = timeout or 8
    local t0 = tick()
    local found = nil
    while tick() - t0 < timeout and not found do
        pcall(function()
            local iface = PlayerGui:FindFirstChild("Interface")
            if not iface then return end
            local tabs = iface:FindFirstChild("Tabs")
            if not tabs then return end
            for _, child in ipairs(tabs:GetChildren()) do
                if child:IsA("CanvasGroup") or child:IsA("Frame") then
                    for _, desc in ipairs(child:GetDescendants()) do
                        if desc:IsA("TextLabel") and desc.Text == "Anthian Lab" then
                            found = child; return
                        end
                    end
                end
            end
        end)
        if not found then task.wait(0.15) end
    end
    return found
end

local function ef_findImgBtnByTitle(root, title)
    local result = nil
    pcall(function()
        for _, desc in ipairs(root:GetDescendants()) do
            if desc:IsA("ImageButton") then
                for _, c1 in ipairs(desc:GetChildren()) do
                    if c1:IsA("TextLabel") and c1.Text == title then result = desc; return end
                    for _, c2 in ipairs(c1:GetChildren()) do
                        if c2:IsA("TextLabel") and c2.Text == title then result = desc; return end
                        for _, c3 in ipairs(c2:GetChildren()) do
                            if c3:IsA("TextLabel") and c3.Text == title then result = desc; return end
                        end
                    end
                end
            end
        end
    end)
    return result
end

-- Uses Live.inBattle (heartbeat-managed by main bot) — only active when inBattleMode=true
-- Prevents nurse YES/NO prompt cross-firing during battle
local function ef_getVisiblePromptBtns()
    if not ExpFarm.inBattleMode then return nil end
    local result = nil
    pcall(function()
        local fg = PlayerGui:FindFirstChild("FrontGui")
        if not fg then return end
        for _, prompt in ipairs(fg:GetChildren()) do
            if prompt.Name == "YesOrNoPrompt" and prompt.Visible then
                local btns = {}
                for _, b in ipairs(prompt:GetChildren()) do
                    if b:IsA("ImageButton") and b.AbsoluteSize.X > 0 then
                        table.insert(btns, b)
                    end
                end
                table.sort(btns, function(a, b) return a.AbsolutePosition.Y < b.AbsolutePosition.Y end)
                if #btns >= 2 then result = btns end
            end
        end
    end)
    return result
end

-- Nurse YES — blocked while inBattleMode=true so it never fires during battle
local function ef_clickNurseYes()
    if ExpFarm.inBattleMode then return false end
    local clicked = false
    pcall(function()
        local fg = PlayerGui:FindFirstChild("FrontGui")
        if not fg then return end
        for _, prompt in ipairs(fg:GetChildren()) do
            if prompt.Name == "YesOrNoPrompt" and prompt.Visible then
                local btns = {}
                for _, b in ipairs(prompt:GetChildren()) do
                    if b:IsA("ImageButton") and b.AbsoluteSize.X > 0 then
                        table.insert(btns, b)
                    end
                end
                table.sort(btns, function(a, b) return a.AbsolutePosition.Y < b.AbsolutePosition.Y end)
                if #btns > 0 then
                    ef_clickGuiButton(btns[1])
                    clicked = true
                end
                return
            end
        end
    end)
    return clicked
end

-- Uses Live.inBattle from the main bot heartbeat — far more reliable than GUI checks.
-- Requires 5 × 0.3s consecutive false readings (1.5s debounce) to guard against
-- false positives during pokemon-faint animations.
local function ef_confirmedOutOfBattle()
    for _ = 1, 5 do
        if Live.inBattle then return false end
        task.wait(0.3)
    end
    return not Live.inBattle
end

-- Wait for a BattleGui panel button to stop animating, then fire it via getconnections.
-- Reads AbsolutePosition.Y only to detect settling (3 consecutive stable frames).
-- Never sends a screen coordinate click.
local function ef_clickBattleButton(parentName, waitSecs)
    waitSecs = waitSecs or 5
    local deadline    = tick() + waitSecs
    local stableCount = 0
    local lastCY      = nil
    while tick() < deadline do
        if not Live.inBattle then return false end
        local found  = false
        local thisCY = nil
        pcall(function()
            local bg = PlayerGui:FindFirstChild("MainGui")
            bg = bg and bg:FindFirstChild("BattleGui")
            if not bg or not bg.Visible then return end
            local parent = bg:FindFirstChild(parentName)
            if not parent then return end
            local btn = parent:FindFirstChildWhichIsA("ImageButton")
                     or parent:FindFirstChild("Button")
            if not btn then return end
            local size = btn.AbsoluteSize
            if size.X <= 0 then return end
            local cy = btn.AbsolutePosition.Y + size.Y / 2
            thisCY = cy
            if lastCY ~= nil and math.abs(cy - lastCY) <= 1 then
                stableCount = stableCount + 1
            else
                stableCount = 0
            end
            if stableCount < 3 then return end
            -- Fire directly via Lua connections — no screen coordinate needed
            local fired = false
            pcall(function()
                for _, conn in pairs(getconnections(btn.MouseButton1Click)) do
                    conn:Fire(); fired = true
                end
            end)
            if not fired then
                pcall(function()
                    for _, conn in pairs(getconnections(btn.Activated)) do
                        conn:Fire(); fired = true
                    end
                end)
            end
            -- VIM fallback if no Lua connections
            if not fired then
                pcall(function()
                    local pos = btn.AbsolutePosition
                    local sz  = btn.AbsoluteSize
                    local x   = pos.X + sz.X / 2
                    local y   = pos.Y + sz.Y / 2 + 50
                    VIM:SendMouseButtonEvent(x, y, 0, true,  game, 0)
                    task.wait(0.04)
                    VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
                    fired = true
                end)
            end
            found = fired
        end)
        if thisCY == nil then stableCount = 0 end
        lastCY = thisCY
        if found then return true end
        task.wait(0.04)
    end
    return false
end

-- Find a lab NPC by partial case-insensitive name match.
-- Checks workspace.AnthianLab children first, then all descendants, then full workspace.
local function ef_findLabNPC(name)
    local result = nil
    local low = name:lower()
    pcall(function()
        local lab = workspace:FindFirstChild("AnthianLab")
        if lab then
            result = lab:FindFirstChild(name)
            if result then return end
            for _, v in ipairs(lab:GetChildren()) do
                if v:IsA("Model") and v.Name:lower():find(low, 1, true) then result = v; return end
            end
            for _, v in ipairs(lab:GetDescendants()) do
                if v:IsA("Model") and v.Name:lower():find(low, 1, true) then result = v; return end
            end
        end
        for _, v in ipairs(workspace:GetDescendants()) do
            if v:IsA("Model") and v.Name:lower():find(low, 1, true) then result = v; return end
        end
    end)
    return result
end

-- Get the world position of an NPC model (HumanoidRootPart → PrimaryPart → any BasePart).
local function ef_getNPCPos(model)
    local pos = nil
    pcall(function()
        local part = model:FindFirstChild("HumanoidRootPart")
                  or model.PrimaryPart
                  or model:FindFirstChildWhichIsA("BasePart")
        if part then pos = part.Position end
    end)
    return pos
end

-- Walk to (npcPos + offset) using pathfinding.
local function ef_walkNear(npcPos, offset, timeout)
    offset  = offset  or Vector3.new(0, 0, 4)
    timeout = timeout or 15
    if not npcPos then return end
    ef_walkTo(npcPos + offset, timeout)
end

ef_doSetup = function()
    ef_log("Finding LabLoader NPC...")
    local labModel = ef_findLabNPC("LabLoader")
    if not labModel then
        ef_log("ERROR: LabLoader NPC not found in workspace.")
        return false
    end

    local labPos = ef_getNPCPos(labModel)
    ef_log("Walking to LabLoader @ " .. tostring(labPos))
    ef_walkNear(labPos, Vector3.new(0, 0, 4), 20)

    ef_log("Interacting with LabLoader...")
    ef_interactNPC(labModel, 3)

    ef_log("Waiting for Anthian Lab panel...")
    local panel = ef_waitForAnthianPanel(6)
    if not panel then
        ef_log("Panel not found — nudging and retrying...")
        ef_walkNear(labPos, Vector3.new(0, 0, 3), 10)
        task.wait(0.2)
        ef_interactNPC(labModel, 3)
        panel = ef_waitForAnthianPanel(6)
    end
    if not panel then
        ef_log("ERROR: Could not open Anthian Lab panel.")
        return false
    end
    ef_log("Panel found: " .. panel.Name)
    task.wait(0.4)

    ef_log("Selecting EXP Bot...")
    local expSelectBtn = nil
    pcall(function()
        for _, desc in ipairs(panel:GetDescendants()) do
            local n = desc.Name:lower()
            if n:find("xp") and n:find("exp") then
                local footer = desc:FindFirstChild("Footer")
                local lb     = footer and footer:FindFirstChild("LoadButton")
                if lb then
                    for _, f in ipairs(lb:GetChildren()) do
                        if f:IsA("Frame") then
                            local main = f:FindFirstChild("Main")
                            if main and main:IsA("ImageButton") then
                                expSelectBtn = main; return
                            end
                        end
                    end
                end
            end
        end
    end)
    if not expSelectBtn then
        pcall(function()
            local vp = workspace.CurrentCamera.ViewportSize
            local candidates = {}
            for _, desc in ipairs(panel:GetDescendants()) do
                if desc:IsA("ImageButton") then
                    local sz = desc.AbsoluteSize
                    local ap = desc.AbsolutePosition
                    if sz.X > 0 and sz.Y > 0 and ap.X > vp.X * 0.55 and sz.X < 200 then
                        local hasSelect = false
                        for _, c1 in ipairs(desc:GetChildren()) do
                            if c1:IsA("TextLabel") and c1.Text == "Select" then hasSelect=true; break end
                            for _, c2 in ipairs(c1:GetChildren()) do
                                if c2:IsA("TextLabel") and c2.Text == "Select" then hasSelect=true; break end
                            end
                            if hasSelect then break end
                        end
                        if hasSelect then table.insert(candidates, desc) end
                    end
                end
            end
            table.sort(candidates, function(a, b) return a.AbsolutePosition.Y > b.AbsolutePosition.Y end)
            if #candidates > 0 then expSelectBtn = candidates[1] end
        end)
    end
    if not expSelectBtn then
        ef_log("ERROR: Could not find EXP Bot Select button.")
        return false
    end
    local vp2 = workspace.CurrentCamera.ViewportSize
    VIM:SendMouseButtonEvent(math.floor(vp2.X/2), math.floor(vp2.Y/2), 0, true,  game, 0)
    task.wait(0.08)
    VIM:SendMouseButtonEvent(math.floor(vp2.X/2), math.floor(vp2.Y/2), 0, false, game, 0)
    task.wait(0.2)
    ef_clickGuiButton(expSelectBtn)
    ef_log("EXP Bot selected.")
    task.wait(0.5)

    ef_log("Clicking Load...")
    local loadBtn = nil
    local loadDeadline = tick() + 5
    while tick() < loadDeadline and not loadBtn do
        pcall(function()
            for _, desc in ipairs(panel:GetDescendants()) do
                if desc:IsA("ImageButton") and desc.AbsoluteSize.X >= 400 then
                    for _, child in ipairs(desc:GetDescendants()) do
                        if child:IsA("TextLabel") and child.Text == "Load" then
                            loadBtn = desc; return
                        end
                    end
                end
            end
        end)
        if not loadBtn then task.wait(0.15) end
    end
    if not loadBtn then loadBtn = ef_findImgBtnByTitle(panel, "Load") end
    if not loadBtn then
        ef_log("ERROR: Could not find Load button.")
        return false
    end
    ef_clickGuiButton(loadBtn)
    ef_log("Loaded!")
    task.wait(0.8)
    ef_pressQ(4, 0.3)
    return true
end

-- Helper: is the YesOrNoPrompt in FrontGui currently visible?
local function ef_isPromptVisible()
    local vis = false
    pcall(function()
        local fg = PlayerGui:FindFirstChild("FrontGui")
        if not fg then return end
        for _, p in ipairs(fg:GetChildren()) do
            if p.Name == "YesOrNoPrompt" and p.Visible then vis = true; return end
            -- ChatBox slides on-screen when dialogue/Congratulations text is showing;
            -- detect it by checking it is visible AND its AbsolutePosition.Y is on-screen (>= 0)
            if p.Name == "ChatBox" and p.Visible then
                local ap = p.AbsolutePosition
                local sz = p.AbsoluteSize
                if ap.Y >= 0 and sz.X > 0 then vis = true; return end
            end
        end
    end)
    return vis
end

ef_doFightLoop = function()
    while ExpFarm.active do
        -- Find the battle trainer NPC by several possible names (case-insensitive partial match)
        local dummyModel = ef_findLabNPC("Mahoraga")
                        or ef_findLabNPC("Dummy")
                        or ef_findLabNPC("thingthing")
                        or ef_findLabNPC("Trainer")
        if not dummyModel then
            ef_log("Battle NPC not found — waiting 2s before retry...")
            task.wait(2)
            continue
        end

        local dummyPos = ef_getNPCPos(dummyModel)
        ef_log("Found: " .. dummyModel.Name .. " @ " .. tostring(dummyPos) .. " — walking...")
        ef_walkNear(dummyPos, Vector3.new(0, 0, -5), 15)

        ef_interactNPC(dummyModel, 0)
        task.wait(0.5)

        -- Dismiss pre-battle dialogue; stop as soon as battle begins
        for _ = 1, 6 do
            if Live.inBattle then break end
            ef_pressQ(1, 0.18)
        end

        ef_log("Waiting for battle...")
        local bw = tick()
        repeat task.wait(0.05) until Live.inBattle or tick() - bw > 15
        if not Live.inBattle then
            -- Step back to open floor in front of tube, then re-approach
            if dummyPos then
                ef_walkTo(dummyPos + Vector3.new(0, 0, -10), 8)
                task.wait(0.2)
                ef_walkNear(dummyPos, Vector3.new(0, 0, -5), 12)
            end
            task.wait(0.3)
            ef_interactNPC(dummyModel, 0)
            local bw2 = tick()
            repeat task.wait(0.05) until Live.inBattle or tick() - bw2 > 10
        end
        if not Live.inBattle then
            ef_log("Battle did not start — retrying...")
            task.wait(1)
            continue
        end

        ef_log("Battle started! Using Rest (slot " .. ExpFarm.restSlot .. ")...")
        ExpFarm.inBattleMode = true

        -- ── INNER BATTLE LOOP ──────────────────────────────────────────────
        -- Does NOT call ef_confirmedOutOfBattle() every turn (that adds 1.5s!).
        -- Uses Live.inBattle directly; debounce only when Fight button is missing.
        local fightFailCount = 0

        while ExpFarm.active and Live.inBattle do

            -- ── YES/NO prompt (learn-move confirm) — only fires when inBattleMode=true ──
            local promptBtns = ef_getVisiblePromptBtns()
            if promptBtns then
                -- Sorted by AbsolutePosition.Y: index 1 = YES (top), index 2 = NO (bottom)
                ef_clickGuiButton(promptBtns[2])   -- NO — don't learn / don't swap
                ef_log("Prompt: NO")
                fightFailCount = 0
                -- Wait up to 1.2s for the follow-up "Give up?" confirm prompt
                local confirmEnd = tick() + 1.2
                while tick() < confirmEnd do
                    task.wait(0.06)
                    if not Live.inBattle then break end
                    local p2 = ef_getVisiblePromptBtns()
                    if p2 then
                        task.wait(0.08)
                        ef_clickGuiButton(p2[1])   -- YES — confirm give-up
                        ef_log("Prompt: YES (confirm)")
                        break
                    end
                end
                task.wait(0.15)
                continue
            end

            -- ── Click Fight button ──────────────────────────────────────────
            if not ef_clickBattleButton("Fight", 3) then
                fightFailCount = fightFailCount + 1
                -- After 4 missed turns, confirm we really left the battle
                if fightFailCount >= 4 then
                    if ef_confirmedOutOfBattle() then break end
                    fightFailCount = 0
                end
                task.wait(0.12)
                continue
            end
            fightFailCount = 0

            -- ── Wait for move panel (Move<slot> button renders) ─────────────
            local mpEnd = tick() + 5
            repeat
                task.wait(0.04)
                if not Live.inBattle then break end
                -- Bail early if a prompt appeared
                if ef_getVisiblePromptBtns() then break end
                local ready = false
                pcall(function()
                    local bg = PlayerGui:FindFirstChild("MainGui")
                    bg = bg and bg:FindFirstChild("BattleGui")
                    local m  = bg and bg:FindFirstChild("Move" .. ExpFarm.restSlot)
                    local b  = m and m:FindFirstChildWhichIsA("ImageButton")
                    ready = b ~= nil and b.AbsoluteSize.X > 0
                end)
                if ready then break end
            until tick() >= mpEnd

            if not Live.inBattle then break end
            if ef_getVisiblePromptBtns() then continue end

            -- ── Click Rest (the chosen move slot) ──────────────────────────
            ef_clickBattleButton("Move" .. ExpFarm.restSlot, 3)
            -- Short yield so the game can register the move; heartbeat updates Live.inBattle
            task.wait(0.15)
        end
        -- ── END INNER BATTLE LOOP ──────────────────────────────────────────

        ExpFarm.inBattleMode = false
        ExpFarm.loopCount    = ExpFarm.loopCount + 1
        ef_log("Battle #" .. ExpFarm.loopCount .. " done. Auto-healing...")
        pcall(function()
            if ExpFarmStatusLbl then
                ExpFarmStatusLbl:Set("EXP Farm: Healing | Battles: " .. ExpFarm.loopCount)
            end
        end)

        -- Clear any lingering post-battle prompts/text (Q presses, no position needed)
        task.wait(0.4)
        local clearEnd = tick() + 3
        repeat
            if ef_isPromptVisible() then ef_pressQ(1, 0.25)
            else break end
        until tick() > clearEnd

        -- Use the same remote-based auto-heal as the rest of the bot
        TriggerHealNow()

        -- Dismiss any post-heal ChatBox that may appear
        task.wait(0.6)
        local pGone = tick() + 5
        repeat
            if not ef_isPromptVisible() then break end
            ef_pressQ(1, 0.2)
        until tick() > pGone

        -- Auto-save via the confirmed stable remote (game.ReplicatedStorage.yu.Remotes.trySave)
        pcall(function()
            local saveRemote = game:GetService("ReplicatedStorage"):FindFirstChild("yu")
            saveRemote = saveRemote and saveRemote:FindFirstChild("Remotes")
            saveRemote = saveRemote and saveRemote:FindFirstChild("trySave")
            if saveRemote then saveRemote:FireServer() end
        end)

        pcall(function()
            if ExpFarmStatusLbl then
                ExpFarmStatusLbl:Set("EXP Farm: Fighting | Battles: " .. ExpFarm.loopCount)
            end
        end)
        task.wait(0.15)
    end

    ExpFarm.inBattleMode = false
    ef_log("EXP Farm stopped.")
    pcall(function()
        if ExpFarmStatusLbl then
            ExpFarmStatusLbl:Set("EXP Farm: Stopped | Battles: " .. ExpFarm.loopCount)
        end
    end)
end

-- ============================================================
--                       PokemonBot.lua
-- ============================================================

local function fish_pressKey(keyCode)
    pcall(function()
        VIM:SendKeyEvent(true,  keyCode, false, game)
        task.wait(0.05)
        VIM:SendKeyEvent(false, keyCode, false, game)
    end)
end

local function fish_clickGui(guiObj, yBias)
    if not guiObj then return false end
    pcall(function()
        local pos = guiObj.AbsolutePosition
        local sz  = guiObj.AbsoluteSize
        local cx  = pos.X + sz.X / 2
        local cy  = pos.Y + sz.Y / 2 + 50
        VIM:SendMouseMoveEvent(cx, cy, game)
        task.wait(0.05)
        VIM:SendMouseButtonEvent(cx, cy, 0, true,  game, 0)
        task.wait(0.05)
        VIM:SendMouseButtonEvent(cx, cy, 0, false, game, 0)
    end)
    return true
end

--AutoFish (Snapshot interaction objects before water click so new ones are detectable)
local function fish_snapshot()
    local snap = {}
    pcall(function()
        for _, v in ipairs(workspace:GetDescendants()) do
            if v:IsA("ProximityPrompt") or v:IsA("ClickDetector") then
                snap[v] = true
            end
        end
    end)
    return snap
end

--AutoFish (Fire ProximityPrompt or ClickDetector to trigger interaction)
local function fish_fire(instance)
    pcall(function()
        if instance:IsA("ProximityPrompt") then
            fireproximityprompt(instance)
        elseif instance:IsA("ClickDetector") then
            fireclickdetector(instance)
        end
    end)
end

--AutoFish (Wait for exclamation block above player head and click it to trigger battle)
local function fish_waitAndFire(snapshot, timeout)
    timeout = timeout or 12
    local char   = Player.Character
    local hrp    = char and char:FindFirstChild("HumanoidRootPart")
    local cam    = workspace.CurrentCamera
    local fired  = false
    local conn   = nil

    local function doScreenClick(x, y)
        pcall(function()
            VIM:SendMouseMoveEvent(x, y, game)
            task.wait(0.02)
            VIM:SendMouseButtonEvent(x, y, 0, true,  game, 0)
            task.wait(0.02)
            VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
        end)
    end

    local function tryInstance(inst)
        if fired then return end
        pcall(function()
            if inst:IsA("ClickDetector") and not snapshot[inst] then
                fireclickdetector(inst)
                fired = true
            elseif inst:IsA("ProximityPrompt") and not snapshot[inst] then
                fireproximityprompt(inst)
                fired = true
            elseif inst:IsA("BasePart") and hrp then
                local dist = (inst.Position - hrp.Position).Magnitude
                if dist < 20 then
                    local sp, vis = cam:WorldToViewportPoint(inst.Position)
                    if vis then
                        doScreenClick(sp.X, sp.Y)
                        fired = true
                    end
                end
            end
        end)
    end

    conn = workspace.DescendantAdded:Connect(function(inst)
        tryInstance(inst)
        if fired and conn then conn:Disconnect(); conn = nil end
    end)

    local deadline = tick() + timeout
    while tick() < deadline and not fired do
        task.wait(0.1)
    end

    pcall(function() if conn then conn:Disconnect() end end)

    if not fired then
        local vp = cam.ViewportSize
        doScreenClick(vp.X / 2, vp.Y / 2)
    end
    return fired
end

--AutoFish (Wait for rod selection dialog - FrontGui.RoundedFrame must become visible)
local function fish_waitForRodFrame(timeout)
    timeout = timeout or 5
    local deadline = tick() + timeout
    while tick() < deadline do
        local frame = nil
        pcall(function()
            local fg = PlayerGui:FindFirstChild("FrontGui")
            if not fg then return end
            local rf = fg:FindFirstChild("RoundedFrame")
            if rf and rf.Visible then frame = rf end
        end)
        if frame then return frame end
        task.wait(0.1)
    end
    return nil
end

--AutoFish (Click selected rod - Old Rod=index 1, Good Rod=index 2 inside RoundedFrame)
local function fish_clickRod(frame)
    local index = (State.selectedRod == "Good Rod") and 2 or 1
    pcall(function()
        local btns = {}
        for _, v in ipairs(frame:GetDescendants()) do
            if v:IsA("ImageButton") then
                table.insert(btns, v)
            end
        end
        local btn = btns[index] or btns[1]
        if btn then fish_clickGui(btn, 50) end
    end)
end

--AutoFish (Click water surface via camera lock + grid scan of world points in front of player)
local function fish_clickWater()
    local char = Player.Character
    if not char then return false end
    local hrp = char:FindFirstChild("HumanoidRootPart")
    if not hrp then return false end

    local cam = workspace.CurrentCamera
    local oldType    = cam.CameraType
    local oldCFrame  = cam.CFrame
    local oldSubject = cam.CameraSubject

    local clicked = false
    pcall(function()
        cam.CameraType = Enum.CameraType.Scriptable
        cam.CFrame = CFrame.new(
            hrp.Position + Vector3.new(0, 5, -6),
            hrp.Position + hrp.CFrame.LookVector * 4
        )
        task.wait(0.1)

        for _, h in ipairs({0, -1, -2}) do
            for _, s in ipairs({-1, 0, 1}) do
                local worldPt =
                    hrp.Position
                    + hrp.CFrame.LookVector * 3
                    + hrp.CFrame.RightVector * s
                    + Vector3.new(0, h, 0)

                local sp, visible = cam:WorldToViewportPoint(worldPt)
                if visible then
                    VIM:SendMouseMoveEvent(sp.X, sp.Y, game)
                    task.wait(0.01)
                    VIM:SendMouseButtonEvent(sp.X, sp.Y, 0, true,  game, 0)
                    task.wait(0.01)
                    VIM:SendMouseButtonEvent(sp.X, sp.Y, 0, false, game, 0)
                    task.wait(0.01)
                end
            end
            if clicked then break end
        end
    end)

    pcall(function()
        cam.CameraType   = oldType
        cam.CFrame       = oldCFrame
        cam.CameraSubject = oldSubject
    end)

    return true
end

task.spawn(function()
    while true do
        task.wait(0.3)
        if not State.autoFishActive or Live.inBattle then continue end

        -- Snapshot existing interactive instances so we only react to new ones
        local snapshot = fish_snapshot()

        -- Step 1: VIM-click the closest surface point of the nearest Water Part
        if not fish_clickWater() then task.wait(0.5); continue end
        task.wait(0.4)

        -- Step 2: Press Q to dismiss the intro text, then wait for rod dialog
        fish_pressKey(Enum.KeyCode.Q)
        task.wait(0.6)

        -- Step 3: Wait for the rod dialog and click the selected rod
        local rodFrame = fish_waitForRodFrame(4)
        if not rodFrame then task.wait(0.5); continue end
        fish_clickRod(rodFrame)
        task.wait(0.5)

        -- Step 4: Wait for the "!" block to appear and fire it
        fish_waitAndFire(snapshot, 12)

        -- Wait for battle to begin, then wait for it to end before fishing again
        local t0 = tick()
        repeat task.wait(0.1) until Live.inBattle or (tick() - t0 > 4)
        if Live.inBattle then
            local endDeadline = tick() + 60
            repeat task.wait(0.2) until not Live.inBattle or tick() > endDeadline
        end
        task.wait(0.5)
    end
end)
