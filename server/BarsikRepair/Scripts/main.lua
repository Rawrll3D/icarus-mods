-- BarsikRepair (UE4SS, nur Server): Beim Benutzen einer Reparaturbank (optional jeder Werkbank)
-- werden alle Gegenstaende, die der Spieler bei sich traegt, kostenlos auf volle Haltbarkeit gesetzt.
-- An der Reparaturbank wird danach zusaetzlich der Rucksack in Kisten im Umkreis einsortiert.
-- Haltbarkeit wird nur erhoeht, nie gesenkt.

local CONFIG = {
    -- Klassen, bei deren Benutzung repariert wird (Teil des Klassennamens genuegt)
    Benches = { "BP_Repair_Bench_C" },
    -- true = zusaetzlich jede Werkbank/Station, deren Klassenname "Bench" enthaelt
    AllBenches = true,
    -- Verzoegerung nach dem Interagieren, bis die Bank als "in Benutzung" eingetragen ist (ms)
    DelayMs = 400,
    -- true = erst die eingebaute Reparatur des Spiels versuchen (kostet laut Reparatur-Pak nichts)
    Vanilla = true,
    -- Einsortieren: beim Benutzen dieser Stationen wandert der Rucksack in Kisten im Umkreis,
    -- jeweils nur in Kisten, in denen derselbe Gegenstand schon liegt (Spielfunktion "TransferLike")
    DepositBenches = { "BP_Repair_Bench_C" },
    DepositRadius = 1500.0,                       -- cm (15 m)
    ContainerClasses = { "Crate", "Cupboard", "Ice", "Box", "Chest", "Locker", "Fridge", "Cabinet", "Storage" },
    ContainerExclude = { "Overflow", "Drop", "Trough", "ArmourStand", "Gravestone", "Rack" },
    BackpackNames = { "Backpack" },               -- Teil des Inventarnamens; nie Hotbar/Ausruestung
    Debug = false,
}

local MAXDUR = require("repair_data")
-- Veraenderung (z. B. Durability_3 = "Dauerhaft III") -> Bonus max. Haltbarkeit in % (aus D_Alterations)
local okAlt, ALTBONUS = pcall(require, "alteration_data")
if not okAlt or type(ALTBONUS) ~= "table" then ALTBONUS = {} end
local HP_STAT = "BaseMaximumHealth_+%"

-- Bonus auf die maximale Haltbarkeit eines Gegenstands in Prozent: Veraenderungen + eigene Werte
-- (ItemData.CustomProperties.Alterations / .Stats, ermittelt per Struktur-Abfrage 08.12.)
local function hpBonus(item)
    local pct = 0
    pcall(function()
        item.CustomProperties.Alterations:ForEach(function(_, e)
            local n = nil
            pcall(function() n = e:get().Value:ToString() end)
            if n and ALTBONUS[n] then pct = pct + ALTBONUS[n] end
        end)
    end)
    pcall(function()
        item.CustomProperties.Stats:ForEach(function(_, e)
            local s = e:get()
            local n = nil
            pcall(function() n = s.Stat.Value:ToString() end)
            if n == HP_STAT then pct = pct + (s.Value or 0) end
        end)
    end)
    return pct
end

local function log(s) print("[BarsikRepair] " .. tostring(s) .. "\n") end

local DURABILITY = nil
local function durabilityEnumValue()
    if DURABILITY ~= nil then return DURABILITY end
    local e = StaticFindObject("/Script/Icarus.EDynamicItemProperties")
    if e and e:IsValid() then
        e:ForEachName(function(name, value)
            local n = name:ToString()
            if n:match("::Durability$") or n == "Durability" then DURABILITY = value end
        end)
    end
    if DURABILITY == nil then log("FEHLER: Enum-Wert Durability nicht gefunden") else log("Durability = " .. DURABILITY) end
    return DURABILITY
end

local function className(obj)
    local ok, n = pcall(function() return obj:GetClass():GetFName():ToString() end)
    return ok and n or "?"
end

local function isRepairBench(actor)
    local cn = className(actor)
    for _, b in ipairs(CONFIG.Benches) do if cn:find(b, 1, true) then return true, cn end end
    if CONFIG.AllBenches and cn:find("Bench", 1, true) then return true, cn end
    return false, cn
end

-- Gegenstaende, die gerade als Objekt in der Welt existieren (z. B. Werkzeug in der Hand), haben eine
-- eigene Kopie der Daten und schreiben sie beim Benutzen zurueck ins Inventar. Diese muessen ueber
-- IcarusItem:OverwriteInventoryItemDynamicProperty mitgesetzt werden.
local function findLinkedItems()
    local linked = {}
    local all = FindAllOf("IcarusItem")
    if all then
        for _, it in ipairs(all) do
            if it:IsValid() then
                local ok, inv = pcall(function() return it.ItemInventory end)
                if ok and inv and inv:IsValid() then
                    linked[tostring(inv:GetAddress()) .. ":" .. tostring(it.ItemInventoryLocation)] = it
                end
            end
        end
    end
    return linked
end

-- aktuelle Haltbarkeit eines Platzes frisch lesen (nil = unbekannt)
local function readDur(inv, loc, durEnum)
    local v = nil
    pcall(function()
        inv.Slots.Slots:ForEach(function(_, elem)
            local slot = elem:get()
            if slot.Index == loc then
                slot.ItemData.ItemDynamicData:ForEach(function(_, d)
                    local dd = d:get()
                    if dd.PropertyType == durEnum then v = dd.Value end
                end)
            end
        end)
    end)
    return v
end

-- repariert alle Plaetze eines Inventars, gibt Anzahl reparierter Gegenstaende zurueck
local function repairInventory(inv, durEnum, linked, character, imc)
    if not inv or not inv:IsValid() then return 0 end
    local count = 0
    local slots = inv.Slots.Slots
    local todo = {}
    slots:ForEach(function(_, elem)
        local slot = elem:get()
        local item = slot.ItemData
        local row = item.ItemStaticData.RowName:ToString()
        -- Grundwert aus den Spieldaten; Handwerks-Boni (z. B. +15 % Haltbarkeit) kennt nur das Spiel.
        -- Deshalb jeden Gegenstand mit Haltbarkeit nehmen und das Spiel per CanRepairItem entscheiden lassen.
        local max = MAXDUR[row]
        local bonus = 0
        if max then
            bonus = hpBonus(item)
            if bonus ~= 0 then max = math.floor(max * (100 + bonus) / 100 + 0.5) end
        end
        local cur = nil
        item.ItemDynamicData:ForEach(function(_, d)
            local dd = d:get()
            if dd.PropertyType == durEnum then cur = dd.Value end
        end)
        if cur ~= nil then
            table.insert(todo, { loc = slot.Index, max = max, cur = cur, row = row, bonus = bonus })
        end
    end)
    local invKey = tostring(inv:GetAddress())
    for _, t in ipairs(todo) do
        -- 0) Reparatur des Spiels selbst (wie das Reparaturbank-Fenster; Ziel = Spieler)
        local vanillaOk = false
        if CONFIG.Vanilla and imc and imc:IsValid() then
            local okV, can, res = pcall(function()
                local c = imc:CanRepairItem(inv, t.loc, character)
                local r = false
                if c then r = imc:RepairItem(inv, t.loc, character) end
                return c, r
            end)
            if CONFIG.Debug then log(string.format("  Vanilla %s (Platz %d): %s CanRepair=%s Repair=%s", t.row, t.loc, okV and "ok" or "FEHLER", tostring(can), tostring(res))) end
            vanillaOk = okV and res == true
        end
        if vanillaOk then
            -- Spiel-Reparatur kennt evtl. Boni wie "Dauerhaft III" nicht -> danach pruefen, ob das echte Maximum erreicht ist
            local now = readDur(inv, t.loc, durEnum)
            if now then t.cur = now end
            if not (t.max and t.bonus ~= 0 and t.cur < t.max) then
                count = count + 1
                goto weiter
            end
            if CONFIG.Debug then log(string.format("  %s: Spiel reparierte nur bis %d, Maximum mit Bonus %d %%: %d", t.row, t.cur, t.bonus, t.max)) end
        end
        -- Notloesung nur, wenn der Grundwert bekannt ist und noch nicht erreicht
        if not t.max or t.cur >= t.max then goto weiter end
        do
        local item = linked[invKey .. ":" .. tostring(t.loc)]
        local viaItem = false
        if item and item:IsValid() then
            -- 1) Haltbarkeits-Komponente am Objekt (zaehlt beim Benutzen herunter und schreibt zurueck)
            local okC, errC = pcall(function()
                item.TraitComponents:ForEach(function(_, c)
                    local comp = c:get()
                    if comp and comp:IsValid() and className(comp):find("Durable", 1, true) then
                        if CONFIG.Debug then log("    DurableComponent vorher " .. tostring(comp.Durability)) end
                        comp:SetDurability(t.max)
                        if CONFIG.Debug then log("    DurableComponent nachher " .. tostring(comp.Durability)) end
                    end
                end)
            end)
            if not okC then log("  FEHLER DurableComponent " .. t.row .. ": " .. tostring(errC)) end
            -- 2) Datenkopie am Objekt + Inventar
            local okI, errI = pcall(function() item:OverwriteInventoryItemDynamicProperty(durEnum, t.max) end)
            viaItem = okI
            if not okI then log("  FEHLER Item-Objekt " .. t.row .. ": " .. tostring(errI)) end

        end
        local ok, res = pcall(function() return inv:SetItemDynamicProperty(t.loc, durEnum, t.max) end)
        if ok then
            count = count + 1
            if CONFIG.Debug then log(string.format("  %s (Platz %d): %d -> %d (%s%s)", t.row, t.loc, t.cur, t.max, tostring(res), viaItem and ", Objekt in Hand mitgesetzt" or "")) end
        else
            log("  FEHLER bei " .. t.row .. ": " .. tostring(res))
        end
        end
        ::weiter::
    end
    return count
end

local function repairPlayer(character, bench)
    local durEnum = durabilityEnumValue()
    if durEnum == nil then return end
    local imc = nil
    pcall(function() imc = character:GetItemManipulationComponent() end)
    if CONFIG.Debug then log("ItemManipulationComponent: " .. tostring(imc and imc:IsValid())) end
    local total = 0
    local seen = {}
    local linked = findLinkedItems()
    local function doInv(inv)
        if inv and inv:IsValid() then
            local key = inv:GetAddress()
            if not seen[key] then seen[key] = true; total = total + repairInventory(inv, durEnum, linked, character, imc) end
        end
    end
    local ic = character.InventoryComponent
    if ic and ic:IsValid() then
        ic.Inventories:ForEach(function(_, v) doInv(v:get()) end)
    end
    doInv(character.EquipmentInventory)
    log("Spieler " .. character:GetFName():ToString() .. ": " .. total .. " Gegenstaende repariert")
end

-- ===================== Einsortieren =====================
local function matchAny(s, list)
    for _, p in ipairs(list) do if s:find(p, 1, true) then return true end end
    return false
end

-- Inventartyp aus der Spieldaten-Zeile (z. B. "Backpack"), Objektnamen sind nur "Inventory_<Nr>"
local function invName(inv)
    local n = ""
    pcall(function() n = inv.InventoryInfoRowHandle.RowName:ToString() end)
    if n == "" or n == "None" then pcall(function() n = inv:GetFName():ToString() end) end
    return n
end

local function countItems(inv)
    local n = 0
    pcall(function()
        inv.Slots.Slots:ForEach(function(_, e)
            local row = e:get().ItemData.ItemStaticData.RowName:ToString()
            if row ~= "None" and row ~= "" then n = n + 1 end
        end)
    end)
    return n
end

local INVCOMP_CLASS = nil
local function containerInventories(actor)
    local list = {}
    if not INVCOMP_CLASS then INVCOMP_CLASS = StaticFindObject("/Script/Icarus.InventoryComponent") end
    local comp = nil
    pcall(function() comp = actor:GetComponentByClass(INVCOMP_CLASS) end)
    if comp and comp:IsValid() then
        pcall(function() comp.Inventories:ForEach(function(_, v) local i = v:get(); if i and i:IsValid() then table.insert(list, i) end end) end)
    end
    return list
end

local function depositNearby(character)
    local pc = nil
    pcall(function() pc = character:GetController() end)
    if not pc or not pc:IsValid() then pcall(function() pc = character.Controller end) end
    if not pc or not pc:IsValid() then log("Einsortieren: kein Controller"); return end

    local backpacks = {}
    local ic = character.InventoryComponent
    if ic and ic:IsValid() then
        ic.Inventories:ForEach(function(_, v)
            local inv = v:get()
            if inv and inv:IsValid() then
                local n = invName(inv)
                if CONFIG.Debug then log("  Spieler-Inventar: " .. n) end
                if matchAny(n, CONFIG.BackpackNames) then table.insert(backpacks, inv) end
            end
        end)
    end
    if #backpacks == 0 then log("Einsortieren: kein Rucksack gefunden"); return end

    local p = character:K2_GetActorLocation()
    local r2 = CONFIG.DepositRadius * CONFIG.DepositRadius
    local targets = {}
    local all = FindAllOf("BP_DeployableContainerBase_C") or {}
    for _, a in ipairs(all) do
        if a:IsValid() then
            local cn = className(a)
            if matchAny(cn, CONFIG.ContainerClasses) and not matchAny(cn, CONFIG.ContainerExclude) then
                local q = a:K2_GetActorLocation()
                local dx, dy, dz = q.X - p.X, q.Y - p.Y, q.Z - p.Z
                local d2 = dx * dx + dy * dy + dz * dz
                if d2 <= r2 then
                    for _, inv in ipairs(containerInventories(a)) do
                        table.insert(targets, { inv = inv, d2 = d2, cn = cn })
                    end
                end
            end
        end
    end
    table.sort(targets, function(x, y) return x.d2 < y.d2 end)

    local before, after = 0, 0
    for _, bp in ipairs(backpacks) do before = before + countItems(bp) end
    for _, t in ipairs(targets) do
        for _, bp in ipairs(backpacks) do
            local ok, err = pcall(function() pc:OnServer_TransferLike(bp, t.inv) end)
            if not ok then log("  FEHLER TransferLike -> " .. t.cn .. ": " .. tostring(err)) end
        end
    end
    for _, bp in ipairs(backpacks) do after = after + countItems(bp) end
    log(string.format("Einsortieren: %d Kisten im Umkreis, Rucksack-Plaetze belegt %d -> %d", #targets, before, after))
end

RegisterHook("/Script/Icarus.IcarusPlayerCharacter:Server_OnInteract", function(Context)
    local character = Context:get()
    ExecuteWithDelay(CONFIG.DelayMs, function()
        ExecuteInGameThread(function()
            if not character or not character:IsValid() then return end
            local dep = character.CurrentlyInteractingWithDeployable
            if not dep or not dep:IsValid() then
                return
            end
            local ok, cn = isRepairBench(dep)
            if CONFIG.Debug then log("Interaktion mit " .. cn .. (ok and " -> reparieren" or "")) end
            if ok then
                local s, err = pcall(repairPlayer, character, dep)
                if not s then log("FEHLER: " .. tostring(err)) end
            end
            if matchAny(cn, CONFIG.DepositBenches) then
                local s2, err2 = pcall(depositNearby, character)
                if not s2 then log("FEHLER Einsortieren: " .. tostring(err2)) end
            end
        end)
    end)
end)

-- ===================== Craft from Storage (Server-Teil) =====================
-- Beim Herstellauftrag einer Station haengt der Server selbst die Kisten im Umkreis der Station an die
-- Inventarliste an, aus der das Spiel das Material nimmt. Die Client-Mod BarsikCraft sorgt nur dafuer,
-- dass die Rezeptanzeige das Material in den Kisten mitzaehlt. Abfangpunkt einmalig, nie abgemeldet.
local function chestInventoriesNear(loc)
    local list = {}
    local r2 = CONFIG.DepositRadius * CONFIG.DepositRadius
    local found = {}
    for _, a in ipairs(FindAllOf("BP_DeployableContainerBase_C") or {}) do
        if a:IsValid() then
            local cn = className(a)
            if matchAny(cn, CONFIG.ContainerClasses) and not matchAny(cn, CONFIG.ContainerExclude) then
                local q = a:K2_GetActorLocation()
                local dx, dy, dz = q.X - loc.X, q.Y - loc.Y, q.Z - loc.Z
                local d2 = dx * dx + dy * dy + dz * dz
                if d2 <= r2 then table.insert(found, { a = a, d2 = d2 }) end
            end
        end
    end
    table.sort(found, function(x, y) return x.d2 < y.d2 end)
    for _, fnd in ipairs(found) do
        for _, inv in ipairs(containerInventories(fnd.a)) do table.insert(list, inv) end
    end
    return list
end

RegisterHook("/Script/Icarus.ProcessingComponent:OnServer_AddProcessingRecipe", function(Context, Recipe, Count, AdditionalInventories, Player)
    local ok, err = pcall(function()
        local comp = Context:get()
        if not comp or not comp:IsValid() then return end
        local owner = comp:GetOwner()
        if not owner or not owner:IsValid() then return end
        local arr = AdditionalInventories:get()
        local have = {}
        local n = #arr
        for i = 1, n do local e = arr[i]; if e and e:IsValid() then have[e:GetAddress()] = true end end
        local added = 0
        for _, inv in ipairs(chestInventoriesNear(owner:K2_GetActorLocation())) do
            if inv:IsValid() and not have[inv:GetAddress()] then
                arr[#arr + 1] = inv
                have[inv:GetAddress()] = true
                added = added + 1
            end
        end
        if CONFIG.Debug then log(string.format("Herstellauftrag an %s: %d Inventare + %d Kisten -> %d", className(owner), n, added, #arr)) end
    end)
    if not ok then log("FEHLER Herstellauftrag: " .. tostring(err)) end
end)

log("geladen (" .. (CONFIG.AllBenches and "Reparaturbank + alle Werkbaenke" or "nur Reparaturbank") .. ")")

-- Kistennamen (eigene Datei, Fehler dort duerfen den Rest nicht stoeren)
local okN, errN = pcall(require, "kistennamen")
if not okN then log("FEHLER Kistennamen: " .. tostring(errN)) end
