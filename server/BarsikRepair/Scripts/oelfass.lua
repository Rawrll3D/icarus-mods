-- Oelfass (UE4SS, nur Server): Oel aus Faessern im Umkreis fuer den Polymerisator, wie Craft from Storage.
-- 1. Rezeptwahl am Polymerisator (main.lua ruft onQueue im Vor-Abfangpunkt von OnServer_AddProcessingRecipe):
--    reicht das Oel in der Station nicht, wird das passende Fass aus einer Raffinerie (Rohoel/Biosprit) oder Kiste
--    im Umkreis in die Station verschoben. Damit die Rezeptanzeige das Oel im Umkreis ueberhaupt mitzaehlt, haengt
--    die Client-Mod BarsikCraft die Raffinerien wie Kisten an die Pruefung an.
-- 2. Notloesung (PullOnOpen, nur falls die Anzeige das Oel im Umkreis nicht lesen kann): beim Benutzen (F) der Station
--    ein Fass mit mehr als 250 holen, wenn in der Station keins ist.
-- 3. Faesser unter 250 (reicht fuer kein Rezept) gehen beim Oeffnen der Station, bei der Rezeptwahl und bei jeder
--    anderen Interaktion eines Spielers in der Naehe (Kiste, Tuer, Werkbank ...) zurueck in
--    eine Raffinerie im Umkreis; hat keine Platz, bleiben sie in der Station.
-- KEIN LoopAsync/ExecuteWithDelay-Takt hier: ein 5-s-Takt (eigener Thread im selben Lua-Zustand) hat am 11.12. 20:12
-- den Server_OnInteract-Abfangpunkt zerstoert ("Ref was not function", Reparieren/Einsortieren tot bis Neustart).
-- Verschoben wird nur mit IcarusController:OnServer_ShiftItem (einfache Parameter, bewaehrt bei Craft from Storage).
-- Keine Spielobjekte ueber einen Aufruf hinaus merken (entladene Objekte = Absturz).

local CONFIG = {
    Enabled = true,
    PullOnOpen = false,          -- Notloesung 2 (siehe oben)
    Radius = 1500.0,             -- cm (15 m) um die Station
    AnyInteractSeconds = 3,      -- leere Faesser bei beliebiger Interaktion hoechstens alle 3 s pruefen
    Consumers = { "BP_Polymerizer_C" },
    Producers = { "BP_Crude_Oil_Refiner_C", "BP_Natural_Oil_Refiner_C" },
    BarrelRow = "oil_barrel",    -- D_ItemsStatic-Zeile, klein geschrieben
    BarrelMax = 150000,
    -- Oel je Herstellung (D_ProcessorRecipes, ResourceInputs Refined_Oil, Build 27305548)
    Need = { oil_epoxy = 300, oil_plastics = 500, oil_synthetics = 450, oil_compounds = 250 },
    ContainerClasses = { "Crate", "Cupboard", "Box", "Chest", "Locker", "Cabinet", "Storage" },
    ContainerExclude = { "Overflow", "Drop", "Trough", "ArmourStand", "Gravestone", "Rack", "Fridge",
                         "Refrigerator", "Deep_Freeze", "Ice" },
    Debug = false,
}
-- Ein Fass gilt als leer, wenn es fuer kein Rezept mehr reicht (kleinster Bedarf), nicht erst bei 0
local MIN_NEED = math.huge
for _, v in pairs(CONFIG.Need) do MIN_NEED = math.min(MIN_NEED, v) end

local function log(s) print("[BarsikOel] " .. tostring(s) .. "\n") end
local function dbg(s) if CONFIG.Debug then log(s) end end

local function className(obj)
    local ok, n = pcall(function() return obj:GetClass():GetFName():ToString() end)
    return ok and n or "?"
end
local function matchAny(s, list)
    for _, p in ipairs(list) do if s:find(p, 1, true) then return true end end
    return false
end

local UNITS = nil
local function unitsEnum()
    if UNITS ~= nil then return UNITS end
    local e = StaticFindObject("/Script/Icarus.EDynamicItemProperties")
    if e and e:IsValid() then
        e:ForEachName(function(name, value)
            local n = name:ToString()
            if n:match("::Fillable_StoredUnits$") or n == "Fillable_StoredUnits" then UNITS = value end
        end)
    end
    if UNITS == nil then log("FEHLER: Enum-Wert Fillable_StoredUnits nicht gefunden"); UNITS = false end
    return UNITS
end

local INVCOMP = nil
local function inventoriesOf(actor)
    local list = {}
    if not INVCOMP then INVCOMP = StaticFindObject("/Script/Icarus.InventoryComponent") end
    local comp = nil
    pcall(function() comp = actor:GetComponentByClass(INVCOMP) end)
    if comp and comp:IsValid() then
        pcall(function() comp.Inventories:ForEach(function(_, v) local i = v:get(); if i and i:IsValid() then list[#list + 1] = i end end) end)
    end
    return list
end

-- Inhalt eines Inventars: Faesser { loc, units } und freie Plaetze
local function scan(inv)
    local barrels, free = {}, {}
    local ue = unitsEnum()
    inv.Slots.Slots:ForEach(function(_, e)
        local slot = e:get()
        local row = slot.ItemData.ItemStaticData.RowName:ToString():lower()
        if row == "none" or row == "" then
            free[#free + 1] = slot.Index
        elseif row == CONFIG.BarrelRow then
            local u = 0
            if ue then
                slot.ItemData.ItemDynamicData:ForEach(function(_, d)
                    local dd = d:get()
                    if dd.PropertyType == ue then u = dd.Value end
                end)
            end
            barrels[#barrels + 1] = { loc = slot.Index, units = u }
        end
    end)
    return barrels, free
end

local function dist2(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return dx * dx + dy * dy + dz * dz
end

local function anyController()
    for _, pc in ipairs(FindAllOf("IcarusPlayerController") or {}) do if pc:IsValid() then return pc end end
    return nil
end

local function isConsumer(actor) return matchAny(className(actor), CONFIG.Consumers) end

-- ein Fass verschieben, Erfolg = Platz im Ziel ist danach mit einem Fass belegt
local function move(pc, src, sloc, dst, dloc, what)
    local ok, err = pcall(function() pc:OnServer_ShiftItem(src, sloc, dst, dloc, 1) end)
    local landed = false
    pcall(function()
        dst.Slots.Slots:ForEach(function(_, e)
            local s = e:get()
            if s.Index == dloc and s.ItemData.ItemStaticData.RowName:ToString():lower() == CONFIG.BarrelRow then landed = true end
        end)
    end)
    dbg(string.format("  %s: Platz %d -> Platz %d %s%s", what, sloc, dloc, landed and "ok" or "NICHT angekommen", ok and "" or (" FEHLER " .. tostring(err))))
    return landed
end

-- Raffinerien (und auf Wunsch Kisten) im Umkreis der Station, Raffinerien zuerst
local function nearInventories(cons, withChests)
    local loc = cons:K2_GetActorLocation()
    local r2 = CONFIG.Radius * CONFIG.Radius
    local near = {}
    for _, cls in ipairs(CONFIG.Producers) do
        for _, p in ipairs(FindAllOf(cls) or {}) do
            if p:IsValid() and dist2(p:K2_GetActorLocation(), loc) <= r2 then
                for _, inv in ipairs(inventoriesOf(p)) do near[#near + 1] = { inv = inv, prod = true, name = className(p) } end
            end
        end
    end
    if withChests then
        for _, c in ipairs(FindAllOf("BP_DeployableContainerBase_C") or {}) do
            if c:IsValid() then
                local cn = className(c)
                if matchAny(cn, CONFIG.ContainerClasses) and not matchAny(cn, CONFIG.ContainerExclude)
                    and dist2(c:K2_GetActorLocation(), loc) <= r2 then
                    for _, inv in ipairs(inventoriesOf(c)) do near[#near + 1] = { inv = inv, prod = false, name = cn } end
                end
            end
        end
    end
    return near
end

-- Oel in der Station: Summe aller Faesser mit mindestens MIN_NEED
local function stationOil(cons)
    local total, invs = 0, inventoriesOf(cons)
    for _, cinv in ipairs(invs) do
        for _, b in ipairs((scan(cinv))) do if b.units >= MIN_NEED then total = total + b.units end end
    end
    return total, invs
end

-- ein Fass mit mindestens `minUnits` (das vollste) aus dem Umkreis in die Station holen
local function pullOne(pc, cons, minUnits, why)
    local near = nearInventories(cons, true)
    local best, bestInv, bestName = nil, nil, nil
    for _, n in ipairs(near) do
        for _, b in ipairs((scan(n.inv))) do
            if b.units >= minUnits and (not best or b.units > best.units) then best, bestInv, bestName = b, n.inv, n.name end
        end
    end
    if not best then dbg(string.format("  %s: kein Fass mit mindestens %d im Umkreis", why, minUnits)); return false end
    for _, cinv in ipairs(inventoriesOf(cons)) do
        local _, free = scan(cinv)
        if #free > 0 then
            return move(pc, bestInv, best.loc, cinv, free[1], string.format("%s: Fass (%d) %s ->", why, best.units, bestName))
        end
    end
    dbg("  " .. why .. ": kein freier Platz in der Station")
    return false
end

-- Faesser unter MIN_NEED zurueck in eine Raffinerie mit freiem Platz (sonst bleiben sie in der Station)
local function returnEmpties(pc, cons)
    local near = nil
    for _, cinv in ipairs(inventoriesOf(cons)) do
        for _, b in ipairs((scan(cinv))) do
            if b.units < MIN_NEED then
                near = near or nearInventories(cons, false)
                for _, n in ipairs(near) do
                    local _, nfree = scan(n.inv)
                    if #nfree > 0 then
                        move(pc, cinv, b.loc, n.inv, nfree[1], string.format("leeres Fass (%d) -> %s", b.units, n.name))
                        break
                    end
                end
            end
        end
    end
end

-- Aufruf aus main.lua im Vor-Abfangpunkt eines Herstellauftrags (Spiel-Thread)
local function onQueue(station, recipeRow, count, pc)
    if not CONFIG.Enabled or not isConsumer(station) then return end
    local per = CONFIG.Need[(recipeRow or ""):lower()]
    if not per then return end
    count = math.max(1, math.floor(tonumber(count) or 1))
    if not pc or not pc:IsValid() then pc = anyController() end
    if not pc then return end
    returnEmpties(pc, station)
    local have = stationOil(station)
    local want = math.min(per * count, CONFIG.BarrelMax)
    dbg(string.format("Rezept %s x%d an %s: braucht %d Oel, Station hat %d", recipeRow, count, className(station), want, have))
    if have >= want then return end
    -- erst ein Fass, das den ganzen Auftrag schafft, sonst eins fuer mindestens eine Herstellung
    if not pullOne(pc, station, want - have, "Rezept") and have < per then pullOne(pc, station, per, "Rezept") end
end

-- Aufruf aus main.lua beim Benutzen (F) einer Station
local function onOpen(station, pc)
    if not CONFIG.Enabled or not isConsumer(station) then return end
    if not pc or not pc:IsValid() then pc = anyController() end
    if not pc then return end
    returnEmpties(pc, station)
    if CONFIG.PullOnOpen and stationOil(station) == 0 then pullOne(pc, station, MIN_NEED + 1, "Oeffnen") end
end

-- Aufruf aus main.lua bei JEDER Interaktion eines Spielers (Spiel-Thread): leere Faesser in Polymerisatoren im
-- Umkreis des Spielers zurueckbringen. Gedrosselt, weil FindAllOf alle Objekte durchsucht.
local lastAny = -1e9
local function onAnyInteract(character, pc)
    if not CONFIG.Enabled then return end
    local now = os.clock()
    if now - lastAny < CONFIG.AnyInteractSeconds then return end
    lastAny = now
    if not pc or not pc:IsValid() then pc = anyController() end
    if not pc then return end
    local loc = character:K2_GetActorLocation()
    local r = CONFIG.Radius * 2
    for _, cls in ipairs(CONFIG.Consumers) do
        for _, a in ipairs(FindAllOf(cls) or {}) do
            if a:IsValid() and dist2(a:K2_GetActorLocation(), loc) <= r * r then returnEmpties(pc, a) end
        end
    end
end

return { CONFIG = CONFIG, onQueue = onQueue, onOpen = onOpen, onAnyInteract = onAnyInteract }
