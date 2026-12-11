-- BarsikCraft (UE4SS, Client): Craft from Storage
-- Haengt Kisten im Umkreis an die Inventarliste an, die die Rezeptanzeige einer Station benutzt
-- (UMG_RecipeElementBase_C:GetPlayerInventories). Das Spiel zaehlt dann das Material in den Kisten mit
-- und schickt die Liste beim Herstellen an den Server, der das Material daraus nimmt.
-- Sicherheitsregel: Der Abfangpunkt wird genau einmal angelegt und nie wieder abgemeldet.

local CONFIG = {
    Radius = 1500.0,           -- cm (15 m)
    RescanMs = 2000,           -- Kistenliste hoechstens alle 2 s neu aufbauen
    MaxContainers = 48,
    ContainerClasses = { "Crate", "Cupboard", "Ice", "Box", "Chest", "Locker", "Fridge", "Cabinet", "Storage",
                         "Refrigerator", "Deep_Freeze" },  -- Kuehlschrank, Homestead-Kuehlschrank, Gefriertruhe
    ContainerExclude = { "Overflow", "Drop", "Trough", "ArmourStand", "Gravestone", "Rack" },
    ExtraClasses = { "BP_Crude_Oil_Refiner_C", "BP_Natural_Oil_Refiner_C" },  -- Raffinerien (Oelfaesser)
    Debug = false,
}

local HOOK_FUNC = "/Game/UI/Components/UMG_RecipeElementBase.UMG_RecipeElementBase_C:GetPlayerInventories"

local function log(s) print("[BarsikCraft] " .. tostring(s) .. "\n") end

local function matchAny(s, list)
    for _, p in ipairs(list) do if s:find(p, 1, true) then return true end end
    return false
end

local function className(obj)
    local ok, n = pcall(function() return obj:GetClass():GetFName():ToString() end)
    return ok and n or "?"
end

local INVCOMP_CLASS = nil

local function localPawn()
    local pawn = nil
    pcall(function()
        local pcs = FindAllOf("PlayerController") or {}
        for _, pc in ipairs(pcs) do
            if pc:IsValid() and pc:IsLocalController() then
                local p = pc.Pawn
                if p and p:IsValid() then pawn = p; return end
            end
        end
    end)
    return pawn
end

-- Zwischenspeicher der Kisten-Inventare (Liste von UObjects)
local cache = { list = {}, t = -1 }

local function nowMs() return os.clock() * 1000 end

local function rebuild()
    local list = {}
    local pawn = localPawn()
    if not pawn then return list end
    if not INVCOMP_CLASS then INVCOMP_CLASS = StaticFindObject("/Script/Icarus.InventoryComponent") end
    local p = pawn:K2_GetActorLocation()
    local r2 = CONFIG.Radius * CONFIG.Radius
    local found = {}
    for _, a in ipairs(FindAllOf("BP_DeployableContainerBase_C") or {}) do
        if a:IsValid() then
            local cn = className(a)
            if matchAny(cn, CONFIG.ContainerClasses) and not matchAny(cn, CONFIG.ContainerExclude) then
                local q = a:K2_GetActorLocation()
                local dx, dy, dz = q.X - p.X, q.Y - p.Y, q.Z - p.Z
                local d2 = dx * dx + dy * dy + dz * dz
                if d2 <= r2 then table.insert(found, { a = a, d2 = d2 }) end
            end
        end
    end
    -- Raffinerien (Oelfaesser): damit die Rezeptanzeige z. B. am Polymerisator das Oel im Umkreis mitzaehlt;
    -- das Fass selbst verschiebt der Server bei der Rezeptwahl (BarsikRepair/oelfass.lua)
    for _, cls in ipairs(CONFIG.ExtraClasses) do
        for _, a in ipairs(FindAllOf(cls) or {}) do
            if a:IsValid() then
                local q = a:K2_GetActorLocation()
                local dx, dy, dz = q.X - p.X, q.Y - p.Y, q.Z - p.Z
                local d2 = dx * dx + dy * dy + dz * dz
                if d2 <= r2 then table.insert(found, { a = a, d2 = d2 }) end
            end
        end
    end
    table.sort(found, function(x, y) return x.d2 < y.d2 end)
    for _, f in ipairs(found) do
        if #list >= CONFIG.MaxContainers then break end
        local comp = nil
        pcall(function() comp = f.a:GetComponentByClass(INVCOMP_CLASS) end)
        if comp and comp:IsValid() then
            pcall(function()
                comp.Inventories:ForEach(function(_, v)
                    local inv = v:get()
                    if inv and inv:IsValid() then
                        -- Pfad merken: damit wird vor jeder Nutzung geprueft, ob das Objekt noch existiert
                        local path = nil
                        pcall(function() path = inv:GetFullName():match("^%S+%s+(.+)$") end)
                        if path then table.insert(list, { obj = inv, path = path, addr = inv:GetAddress() }) end
                    end
                end)
            end)
        end
    end
    return list
end

local function nearbyInventories()
    local t = nowMs()
    if cache.t < 0 or t - cache.t > CONFIG.RescanMs then
        local ok, res = pcall(rebuild)
        cache.list = ok and res or {}
        cache.t = t
        cache.v = t
        if not cache.checked and #cache.list > 0 then
            cache.checked = true
            local e = cache.list[1]
            local o = nil
            pcall(function() o = StaticFindObject(e.path) end)
            log("Pruefung Kisten-Suche: " .. ((o and o:IsValid() and o:GetAddress() == e.addr) and "OK" or "FEHLGESCHLAGEN") .. " (" .. #cache.list .. " Inventare, z.B. " .. e.path .. ")")
        end        if CONFIG.Debug then log("Kisten-Inventare im Umkreis: " .. #cache.list .. (ok and "" or (" FEHLER " .. tostring(res)))) end
    elseif t - (cache.v or -1e9) >= 16 then
        -- Zwischengespeicherte Inventare koennen inzwischen geloescht sein (Kiste abgebaut, ausser Reichweite
        -- entladen). Ein geloeschtes Objekt in der Liste liest das Spiel als Zeiger in freien Speicher -> Absturz
        -- (Bruder 08.12., 0x100000008). Deshalb hoechstens einmal pro Bild per Namenssuche neu bestaetigen.
        cache.v = t
        local keep = {}
        for _, e in ipairs(cache.list) do
            local o = nil
            pcall(function() o = StaticFindObject(e.path) end)
            if o and o:IsValid() and o:GetAddress() == e.addr then
                e.obj = o
                keep[#keep + 1] = e
            end
        end
        if #keep ~= #cache.list and CONFIG.Debug then log("Kisten-Inventare verschwunden: " .. (#cache.list - #keep)) end
        cache.list = keep
    end
    return cache.list
end

-- Haengt die Kisten an ein TArray<Inventory> an (ohne Doppelte). Gibt Anzahl, Anzahl angehaengter, Gesamtzahl
-- und die urspruenglichen Eintraege zurueck (zum Wiederherstellen nach dem Aufruf).
-- Elemente der Spiel-Liste NICHT mit IsValid anfassen (nur Adresse): ein geloeschtes Objekt darin = Absturz.
local function appendChests(arr)
    local have = {}
    local orig = {}
    local n = #arr
    for i = 1, n do
        local e = arr[i]
        orig[i] = e
        local a = nil
        pcall(function() a = e:GetAddress() end)
        if a then have[a] = true end
    end
    local added = 0
    for _, e in ipairs(nearbyInventories()) do
        if not have[e.addr] then
            arr[#arr + 1] = e.obj
            have[e.addr] = true
            added = added + 1
        end
    end
    return n, added, #arr, orig
end

-- Stellen, an denen das Spiel die Inventarliste fuer Rezepte uebergibt.
-- idx = Position des Array-Parameters (1 = erster Parameter nach Context), post = nach dem Aufruf aendern (Ausgabeparameter)
local HOOKS = {
    { f = "/Script/Icarus.ProcessingComponent:CanQueueItem", idx = 2 },
    { f = "/Script/Icarus.ProcessingComponent:GetMaxCraftableStack", idx = 2 },
    { f = "/Script/Icarus.ProcessingComponent:CanSatisfyRecipeInput", idx = 3 },
    { f = "/Script/Icarus.ProcessingComponent:CanSatisfyRecipeQueryInput", idx = 3 },
    { f = "/Script/Icarus.ProcessingComponent:GetResourceRecipeValidity", idx = 3 },
    { f = "/Script/Icarus.ProcessingComponent:HasSufficientResource", idx = 4 },
    { f = "/Script/Icarus.ProcessingComponent:OnServer_AddProcessingRecipe", idx = 3 },
    -- KEINE Blueprint-Funktionen: dort ruft UE4SS den Nach-Abfangpunkt nie auf (Test 08.12. 19:09) -> Kisten blieben
    -- dauerhaft in der Fensterliste. CanCraftItem ruft intern ohnehin die Funktionen oben auf.

}

-- Position (1 = erster Parameter nach Context) der ersten Parameter-Liste von Objekten (TArray<Inventory*>).
-- Nur fuer eingebaute Funktionen (/Script/...): dort enthaelt die Beschreibung genau die Parameter + ReturnValue.
-- (Blueprint-Funktionen haben dahinter noch lokale Variablen; dort bleibt die eingetragene Position.)
-- Liefert idx (nil = keine), Signatur-Text, ob die Beschreibung lesbar war.
local function propInfo(prop)
    local name, cn, inner = "?", "?", ""
    pcall(function() name = prop:GetFName():ToString() end)
    pcall(function() cn = prop:GetClass():GetFName():ToString() end)
    if cn == "ArrayProperty" then
        pcall(function() inner = prop:GetInner():GetClass():GetFName():ToString() end)
        pcall(function() inner = inner .. "<" .. prop:GetInner():GetPropertyClass():GetFName():ToString() .. ">" end)
    end
    return name, cn, inner
end

local function paramIndex(fn, path)
    local idx, found, firstArr, sig = 0, nil, nil, {}
    local ok, err = pcall(function()
        fn:ForEachProperty(function(prop)
            local name, cn, inner = propInfo(prop)
            if name == "ReturnValue" then return end
            idx = idx + 1
            sig[#sig + 1] = idx .. "=" .. name .. ":" .. cn .. (inner ~= "" and ("/" .. inner) or "")
            if cn == "ArrayProperty" and not firstArr then firstArr = idx end
            if not found and cn == "ArrayProperty" and inner:find("ObjectProperty", 1, true)
                and (not inner:find("<", 1, true) or inner:find("Inventor", 1, true)) then
                found = idx
            end
        end)
    end)
    if not ok then return nil, tostring(err), false end
    if idx == 0 then return nil, "keine Parameter gefunden", false end
    if path:sub(1, 8) ~= "/Script/" then return nil, table.concat(sig, ", "), false end   -- Blueprint: nur anzeigen
    -- Innentyp nicht lesbar -> erste Liste nehmen; gar keine Liste -> nil (Abfangpunkt wird uebersprungen)
    return found or firstArr, table.concat(sig, ", "), true
end
local calls = {}
local stack = {}   -- offene Aufrufe (siehe unten)
local diag = { rest = {}, miss = {} }
-- Diagnose (nur mit Debug): Aufrufe / mit Kisten / zurueckgesetzt / Gegenstueck fehlt, alle 30 s ins Log.
local addCalls = {}
local lastStat = ""
-- LoopAsync laeuft in einem eigenen Thread im selben Lua-Zustand wie die Abfangpunkte -> nur mit Debug starten
if CONFIG.Debug then LoopAsync(30000, function()
    local parts = {}
    for _, h in ipairs(HOOKS) do
        local c = calls[h.f] or 0
        if c > 0 then parts[#parts + 1] = (h.f:match(":(%w+)$") or h.f) .. " " .. c .. "/" .. (addCalls[h.f] or 0) .. " zurueck " .. (diag.rest[h.f] or 0) .. " fehlt " .. (diag.miss[h.f] or 0) end
    end
    if #stack > 0 then parts[#parts + 1] = "Stapel " .. #stack .. " oben " .. (stack[#stack].f:match(":(%w+)$") or "?") end
    local s = table.concat(parts, ", ")
    if s ~= lastStat then lastStat = s; log("STAT Aufrufe/mit Kisten: " .. s) end
    return false
end) end

-- Das Spiel uebergibt die Liste oft als Referenz auf eine DAUERHAFTE Liste (Statistik 08.12.: CanSatisfyRecipeInput
-- 3935 Aufrufe, nur 152 ohne Kisten). Blieben die Kisten darin, zeigten sie nach Abbau/Entladen der Kiste in
-- freien Speicher -> Absturz beim Bruder (Fenster-Tick -> Abfangpunkt, 08.12. 18:53). Deshalb: vor dem Aufruf
-- anhaengen, nach dem Aufruf die Liste exakt auf den alten Stand zuruecksetzen. Stapel, weil Aufrufe verschachtelt sind.

local function restoreCallback(h)
    return function(Context, ...)
        local rec = stack[#stack]
        if not rec or rec.f ~= h.f then
            diag.miss[h.f] = (diag.miss[h.f] or 0) + 1
            return
        end
        stack[#stack] = nil
        if rec.added <= 0 then return end
        diag.rest[h.f] = (diag.rest[h.f] or 0) + 1
        -- Parameter aus dem Vor-Abfangpunkt nehmen: im Nach-Abfangpunkt liefert UE4SS die Parameter verschoben
        -- (Zahl/Struktur statt Liste, Test 08.12. 19:02). Der Speicher des Aufrufs lebt bis zum Ende des Aufrufs.
        local ok, err = pcall(function()
            local p = rec.p
            if not p then return end
            local arr = p:get()
            if type(arr) ~= "userdata" then log("WARNUNG keine Liste beim Zuruecksetzen: " .. h.f); return end
            if #arr ~= rec.total then log("WARNUNG Liste veraendert, nicht zurueckgesetzt: " .. h.f .. " " .. #arr .. "/" .. rec.total); return end
            arr:Empty()
            for i = 1, rec.n do arr[i] = rec.orig[i] end
        end)
        if not ok then log("FEHLER Zuruecksetzen " .. h.f .. ": " .. tostring(err)) end
    end
end

local function makeCallback(h)
    return function(Context, ...)
        local args = { ... }
        local rec = { f = h.f, added = 0 }
        stack[#stack + 1] = rec
        if #stack > 64 then table.remove(stack, 1) end   -- Schutz, falls ein Nach-Abfangpunkt einmal ausbleibt
        local ok, err = pcall(function()
            local p = args[h.idx]
            if not p then return end
            local n, added, total, orig = appendChests(p:get())
            rec.n, rec.added, rec.total, rec.orig, rec.p = n, added, total, orig, p
            calls[h.f] = (calls[h.f] or 0) + 1
            if added > 0 then addCalls[h.f] = (addCalls[h.f] or 0) + 1 end
            if CONFIG.Debug and (calls[h.f] <= 3 or (h.f:find("OnServer_", 1, true))) then
                log(string.format("%s: %d eigene + %d Kisten -> %d (Aufruf %d)", h.f:match(":(%w+)$") or h.f, n, added, total, calls[h.f]))
            end
        end)
        if not ok then log("FEHLER " .. h.f .. ": " .. tostring(err)) end
    end
end

-- Abfangpunkte je einmal anlegen, sobald die Funktion existiert. Nie abmelden.
-- Ohne LoopAsync (eigener Thread, gleicher Lua-Zustand -> Abstuerze): beim Laden und bei jedem InitGameState
-- (Hauptmenue, Weltbeitritt; Spiel-Thread) versuchen.
local pending = #HOOKS
local function tryRegister()
    if pending <= 0 then return end
        for _, h in ipairs(HOOKS) do
            if not h.done then
                local fn = StaticFindObject(h.f)
                if fn and fn:IsValid() then
                    h.done = true
                    pending = pending - 1
                    -- Position der Inventarliste aus der Funktionsbeschreibung bestimmen statt fest annehmen:
                    -- eine falsche Position liest Zahlen als Liste -> Absturz (Bruder 08.12., 0x100000008)
                    local idx, sig, okR = paramIndex(fn, h.f)
                    if okR then
                        if not idx then
                            log("UEBERSPRUNGEN (keine Inventarliste): " .. h.f .. " (" .. sig .. ")")
                            goto weiter
                        end
                        if idx ~= h.idx then log("Position korrigiert " .. h.idx .. " -> " .. idx .. ": " .. h.f .. " (" .. sig .. ")") end
                        h.idx = idx
                    else
                        log("Position " .. h.idx .. " wie eingetragen: " .. h.f .. " (" .. tostring(sig):sub(1, 300) .. ")")
                    end
                    local cb = makeCallback(h)
                    local ok, err = pcall(function()
                        RegisterHook(h.f, cb, restoreCallback(h))
                    end)
                    log((ok and "Abfangpunkt angelegt: " or "FEHLER beim Anlegen: ") .. h.f .. " (Liste an Position " .. h.idx .. ")" .. (ok and "" or (" " .. tostring(err))))
                end
                ::weiter::
            end
        end
end
pcall(tryRegister)
RegisterInitGameStatePostHook(function()
    local ok, err = pcall(tryRegister)
    if not ok then log("FEHLER beim Anlegen: " .. tostring(err)) end
end)

log("geladen")

-- Kistennamen (eigene Datei, Fehler dort duerfen den Rest nicht stoeren)
local okN, errN = pcall(require, "kistennamen")
if not okN then log("FEHLER Kistennamen: " .. tostring(errN)) end