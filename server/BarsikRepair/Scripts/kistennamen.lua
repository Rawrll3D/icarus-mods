-- Kistennamen, Server-Teil (wird von main.lua geladen)
-- Transportweg Spieler -> Server: der eingebaute Schild-Befehl
--   BP_NetworkProxyComponent:Proxy_UpdateSignText(Text, Color, SignDeployable, IconRowHandle).
--   Ist SignDeployable eine Kiste, merkt sich der Server den Text als Kistennamen.
--   Text "#BKN_SYNC" = Spieler fragt nach allen Namen (z. B. nach dem Beitreten).
-- Transportweg Server -> Spieler: PlayerController:ClientMessage("BKN|x|y|z|Name"),
--   der Client-Teil (BarsikCraft/kistennamen.lua) liest das mit.
-- Gespeichert wird je Kiste ueber ihre Position (auf ganze cm gerundet) in kistennamen.txt
-- im Mod-Ordner. Wird eine Kiste abgebaut und neu gestellt, ist der Name weg.
-- Abfangpunkte werden genau einmal angelegt und nie abgemeldet.

local CONFIG = {
    MaxLen = 32,
    Tolerance = 8.0,     -- cm: gleiche Kiste, wenn so nah
    ContainerClasses = { "Crate", "Cupboard", "Ice", "Box", "Chest", "Locker", "Fridge", "Cabinet", "Storage",
                         "Wardrobe", "Dresser", "Bookshelf", "NightStand", "Nightstand", "Vault", "Safe", "Silo",
                         "Refrigerator", "Freeze", "Kitchen", "Pottery" },
    ContainerExclude = { "Overflow", "Drop", "Trough", "ArmourStand", "Gravestone", "Rack" },
    Debug = false,
}

local PREFIX = "BKN"
local SYNC = "#BKN_SYNC"
local FUNCS = {
    "/Game/BP/Player/BP_NetworkProxyComponent.BP_NetworkProxyComponent_C:Proxy_UpdateSignText",
    "/Game/BP/Player/BP_NetworkProxyComponentSurvival.BP_NetworkProxyComponentSurvival_C:Proxy_UpdateSignText",
}

local function log(s) print("[BarsikNamen] " .. tostring(s) .. "\n") end
local function dbg(s) if CONFIG.Debug then log(s) end end

local function matchAny(s, list)
    for _, p in ipairs(list) do if s:find(p, 1, true) then return true end end
    return false
end

local function className(obj)
    local ok, n = pcall(function() return obj:GetClass():GetFName():ToString() end)
    return ok and n or "?"
end

local CONTAINER_BASE = "/Game/BP/Objects/World/Items/Deployables/Containers/BP_DeployableContainerBase.BP_DeployableContainerBase_C"
local baseClass = nil
local function isContainer(obj)
    local cn = className(obj)
    if matchAny(cn, CONFIG.ContainerExclude) then return false end
    if not baseClass or not baseClass:IsValid() then baseClass = StaticFindObject(CONTAINER_BASE) end
    if baseClass and baseClass:IsValid() then
        local ok, r = pcall(function() return obj:IsA(baseClass) end)
        if ok and r then return true end
    end
    return matchAny(cn, CONFIG.ContainerClasses)
end

-- Datei neben dem Scripts-Ordner
local SCRIPT_DIR = (debug.getinfo(1, "S").source or ""):match("^@(.*[\\/])") or ""
local FILE = SCRIPT_DIR .. "..\\kistennamen.txt"

local entries = {}   -- Liste von { x, y, z, name }

local function round(v) return math.floor(v + 0.5) end

local function findIndex(x, y, z)
    local t = CONFIG.Tolerance
    for i, e in ipairs(entries) do
        if math.abs(e.x - x) <= t and math.abs(e.y - y) <= t and math.abs(e.z - z) <= t then return i end
    end
    return nil
end

local function load()
    local f = io.open(FILE, "r")
    if not f then log("noch keine Namensdatei (" .. FILE .. ")"); return end
    for line in f:lines() do
        local x, y, z, n = line:match("^(-?%d+)|(-?%d+)|(-?%d+)|(.+)$")
        if x then entries[#entries + 1] = { x = tonumber(x), y = tonumber(y), z = tonumber(z), name = n } end
    end
    f:close()
    log(#entries .. " Kistennamen geladen (" .. FILE .. ")")
end

local function save()
    local f, err = io.open(FILE, "w")
    if not f then log("Speichern fehlgeschlagen: " .. tostring(err)); return end
    for _, e in ipairs(entries) do f:write(string.format("%d|%d|%d|%s\n", e.x, e.y, e.z, e.name)) end
    f:close()
end

-- Name saeubern: eine Zeile, kein "|", hoechstens MaxLen Zeichen (UTF-8-sicher)
local function sanitize(s)
    s = (s or ""):gsub("[\r\n]+", " "):gsub("|", "/"):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s%s+", " ")
    local ok, len = pcall(utf8.len, s)
    if ok and len and len > CONFIG.MaxLen then
        s = s:sub(1, utf8.offset(s, CONFIG.MaxLen + 1) - 1)
    elseif not ok or not len then
        s = s:sub(1, CONFIG.MaxLen)
    end
    return s
end

local function msgFor(e)
    return string.format("%s|%d|%d|%d|%s", PREFIX, e.x, e.y, e.z, e.name or "")
end

local function controllerOf(comp)
    local owner = comp:GetOwner()
    if not owner or not owner:IsValid() then return nil end
    if className(owner):find("Controller", 1, true) then return owner end
    local ok, pc = pcall(function() return owner:GetController() end)
    if ok and pc and pc:IsValid() then return pc end
    return nil
end

local function send(pc, text)
    pcall(function() pc:ClientMessage(text, FName("BarsikNamen"), 0.0) end)
end

local function broadcast(text)
    local n = 0
    for _, pc in ipairs(FindAllOf("PlayerController") or {}) do
        if pc:IsValid() then send(pc, text); n = n + 1 end
    end
    dbg("an " .. n .. " Controller gesendet: " .. text)
end

local lastSig, lastT = nil, 0

local CONTAINER_SHORT = "BP_DeployableContainerBase_C"

-- Kiste nahe einer Position suchen (Schutz gegen falsche Angaben des Clients)
local function containerNear(x, y, z, maxDist)
    local best, bd = nil, maxDist * maxDist
    for _, a in ipairs(FindAllOf(CONTAINER_SHORT) or {}) do
        if a:IsValid() and isContainer(a) then
            local ok, l = pcall(function() return a:K2_GetActorLocation() end)
            if ok then
                local d = (l.X - x) ^ 2 + (l.Y - y) ^ 2 + (l.Z - z) ^ 2
                if d <= bd then best, bd = a, d end
            end
        end
    end
    return best
end

local function setName(dep, txt)
    local loc = dep:K2_GetActorLocation()
    local x, y, z = round(loc.X), round(loc.Y), round(loc.Z)
    local name = sanitize(txt)

    -- doppelte Meldung innerhalb kurzer Zeit ignorieren
    local sig = string.format("%d|%d|%d|%s", x, y, z, name)
    local now = os.clock()
    if sig == lastSig and now - lastT < 1.0 then return end
    lastSig, lastT = sig, now

    local i = findIndex(x, y, z)
    local e
    if name == "" then
        if i then table.remove(entries, i) end
        e = { x = x, y = y, z = z, name = "" }
        log("Name entfernt bei " .. x .. "," .. y .. "," .. z .. " (" .. className(dep) .. ")")
    else
        if i then entries[i].name = name; e = entries[i]
        else e = { x = x, y = y, z = z, name = name }; entries[#entries + 1] = e end
        log("Kiste benannt: '" .. name .. "' bei " .. x .. "," .. y .. "," .. z .. " (" .. className(dep) .. ")")
    end
    save()
    broadcast(msgFor(e))
end

local function onUpdate(Context, Text, Color, SignDeployable, IconRowHandle)
    local okT, txt = pcall(function() return Text:get():ToString() end)
    if not okT then return end
    local comp = Context:get()
    if not comp or not comp:IsValid() then return end

    if txt == SYNC then
        local pc = controllerOf(comp)
        if pc then
            for _, e in ipairs(entries) do send(pc, msgFor(e)) end
            send(pc, PREFIX .. "|END")
            dbg("Sync: " .. #entries .. " Namen an " .. pc:GetFullName())
        end
        return
    end

    -- "#BKN_SET|x|y|z|Name" (Ziel ist leer, damit das Spiel nichts am Schild-Code macht)
    local x, y, z, n = txt:match("^#BKN_SET|(-?[%d%.]+)|(-?[%d%.]+)|(-?[%d%.]+)|(.*)$")
    if x then
        local dep = containerNear(tonumber(x), tonumber(y), tonumber(z), 50.0)
        if dep then setName(dep, n) else log("Umbenennen: keine Kiste bei " .. x .. "," .. y .. "," .. z) end
        return
    end

    local dep = SignDeployable:get()
    if dep and dep:IsValid() and isContainer(dep) then setName(dep, txt) end   -- echtes Schild: Spiel macht normal weiter
end

-- "F halten: Umbenennen" an einer Kiste: Das Verhalten ist das des Schilds und tut bei Kisten nichts.
-- Danach oeffnen wir die Kiste wie mit "F druecken" und sagen dem Spieler, er soll ins Namensfeld springen.
local HOLD_FUNC = "/Game/BP/Behaviours/Interactable/BP_Interactable_UpdateSign.BP_Interactable_UpdateSign_C:Interact"
local function onHold(Context, Instigator, HitResult)
    local ok, err = pcall(function()
        local beh = Context:get()
        local dep = beh.Deployable
        if not dep or not dep:IsValid() or not isContainer(dep) then return end
        local inst = Instigator:get()
        if not inst or not inst:IsValid() then return end
        dbg("Halten Umbenennen: " .. className(dep) .. " durch " .. className(inst))
        local pc = nil
        if className(inst):find("Controller", 1, true) then pc = inst else pcall(function() pc = inst:GetController() end) end
        local character = inst
        if pc and pc:IsValid() and pc == inst then pcall(function() character = pc.Pawn end) end
        if pc and pc:IsValid() then send(pc, PREFIX .. "|FOCUS") end
        dep:Deployable_Interact(character)
    end)
    if not ok then log("FEHLER Halten: " .. tostring(err)) end
end
table.insert(FUNCS, HOLD_FUNC)
local HANDLERS = { [HOLD_FUNC] = onHold }
load()

-- BP-Funktionen sind erst nach vollstaendigem Laden einhakbar (vorher Func = 0) -> wiederholen
local registered, tries = {}, {}
LoopAsync(3000, function()
    local all = true
    for _, f in ipairs(FUNCS) do
        if not registered[f] then
            local fn = StaticFindObject(f)
            if fn and fn:IsValid() then
                local ok, err = pcall(function() RegisterHook(f, HANDLERS[f] or onUpdate) end)
                tries[f] = (tries[f] or 0) + 1
                if ok then
                    registered[f] = true
                    log("Abfangpunkt aktiv: " .. f)
                else
                    all = false
                    if tries[f] == 1 or tries[f] % 20 == 0 then log("Abfangpunkt noch nicht moeglich (" .. tries[f] .. "): " .. f) end
                end
            else
                all = false
            end
        end
    end
    return all   -- true beendet die Schleife
end)

log("Kistennamen geladen")
