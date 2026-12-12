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
    ContainerClasses = { "Crate", "Cupboard", "Ice", "Box", "Chest", "Locker", "Fridge", "Cabinet", "Storage",
                         "Refrigerator", "Deep_Freeze" },  -- Kuehlschrank, Homestead-Kuehlschrank, Gefriertruhe
    ContainerExclude = { "Overflow", "Drop", "Trough", "ArmourStand", "Gravestone", "Rack" },
    BackpackNames = { "Backpack" },               -- Teil des Inventarnamens; nie Hotbar/Ausruestung
    -- true = beim Herstellen im Inventar fehlende Zutaten vorher aus Kisten im Umkreis in den Rucksack holen
    CharacterCrafting = true,
    Debug = false,
}

local OELFASS = nil  -- Oelfass-Kreislauf (oelfass.lua), wird am Ende geladen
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

-- alle dynamischen Werte eines Platzes frisch lesen: { [PropertyType] = Value }
local function readProps(inv, loc)
    local t = {}
    pcall(function()
        inv.Slots.Slots:ForEach(function(_, elem)
            local slot = elem:get()
            if slot.Index == loc then
                slot.ItemData.ItemDynamicData:ForEach(function(_, d)
                    local dd = d:get()
                    t[dd.PropertyType] = dd.Value
                end)
            end
        end)
    end)
    return t
end

-- Gegenstand, der als Objekt in der Welt existiert (z. B. Kettensaege in der Hand): seine eigene Datenkopie
-- an das Inventar angleichen, sonst schreibt er beim naechsten Benutzen die alten Werte zurueck (12.12.).
local function syncLinked(item, durEnum, dur, props)
    if not (item and item:IsValid()) then return end
    if dur then
        pcall(function()
            item.TraitComponents:ForEach(function(_, c)
                local comp = c:get()
                if comp and comp:IsValid() and className(comp):find("Durable", 1, true) then comp:SetDurability(dur) end
            end)
        end)
        pcall(function() item:OverwriteInventoryItemDynamicProperty(durEnum, dur) end)
    end
    for pt, v in pairs(props or {}) do
        pcall(function() item:OverwriteInventoryItemDynamicProperty(pt, v) end)
    end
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
            -- uebrige Werte (z. B. Oel im Tank der Kettensaege) merken: die Reparatur des Spiels fuellt den Tank
            -- auf, das soll sie nicht (12.12.)
            local other = {}
            item.ItemDynamicData:ForEach(function(_, d)
                local dd = d:get()
                if dd.PropertyType ~= durEnum then other[dd.PropertyType] = dd.Value end
            end)
            table.insert(todo, { loc = slot.Index, max = max, cur = cur, row = row, bonus = bonus, other = other })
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
            -- Werte ausser der Haltbarkeit, die die Spiel-Reparatur veraendert hat, zuruecksetzen
            local after = readProps(inv, t.loc)
            local restored = {}
            for pt, old in pairs(t.other) do
                if after[pt] ~= nil and after[pt] ~= old then
                    local okR = pcall(function() inv:SetItemDynamicProperty(t.loc, pt, old) end)
                    restored[pt] = old
                    log(string.format("  %s: Wert %s von der Reparatur %s -> %s veraendert, zurueckgesetzt (%s)",
                        t.row, tostring(pt), tostring(old), tostring(after[pt]), okR and "ok" or "FEHLER"))
                end
            end
            local now = readDur(inv, t.loc, durEnum)
            if now then t.cur = now end
            -- Objekt in der Hand angleichen (Haltbarkeit neu, uebrige Werte wie vorher)
            local li = linked[invKey .. ":" .. tostring(t.loc)]
            if li then
                syncLinked(li, durEnum, now, restored)
                if CONFIG.Debug then log("    Objekt in Hand angeglichen: " .. t.row) end
            end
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
            if OELFASS and OELFASS.onAnyInteract then
                -- leere Oelfaesser in Polymerisatoren nahe dem Spieler zurueckbringen (bei JEDER Interaktion,
                -- statt eines eigenen Takts: der hat am 11.12. diesen Abfangpunkt zerstoert)
                local okA, errA = pcall(function() OELFASS.onAnyInteract(character, character:GetController()) end)
                if not okA then log("FEHLER Oelfass: " .. tostring(errA)) end
            end
            local dep = character.CurrentlyInteractingWithDeployable
            if not dep or not dep:IsValid() then
                return
            end
            if OELFASS and OELFASS.onOpen then
                local okO, errO = pcall(function() OELFASS.onOpen(dep, character:GetController()) end)
                if not okO then log("FEHLER Oelfass: " .. tostring(errO)) end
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
-- loc2 (optional): zweiter Mittelpunkt, z. B. Spieler an einer Station (die Anzeige im Client misst vom Spieler aus)
local function chestInventoriesNear(loc, loc2)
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
                if loc2 then
                    local ex, ey, ez = q.X - loc2.X, q.Y - loc2.Y, q.Z - loc2.Z
                    d2 = math.min(d2, ex * ex + ey * ey + ez * ez)
                end
                if d2 <= r2 then table.insert(found, { a = a, d2 = d2 }) end
            end
        end
    end
    table.sort(found, function(x, y) return x.d2 < y.d2 end)
    local dbg = {}
    for _, fnd in ipairs(found) do
        local invs = containerInventories(fnd.a)
        for _, inv in ipairs(invs) do table.insert(list, inv) end
        if CONFIG.Debug then dbg[#dbg + 1] = string.format("%s %.1fm(%d)", className(fnd.a):gsub("^BP_", ""):gsub("_C$", ""), math.sqrt(fnd.d2) / 100, #invs) end
    end
    if CONFIG.Debug then log(string.format("  Kisten im Umkreis von (%.0f %.0f %.0f): %s", loc.X, loc.Y, loc.Z, table.concat(dbg, ", "))) end
    return list
end

-- ===================== Herstellen im Inventar: Zutaten aus Kisten holen =====================
-- Kisten an die Inventarliste des Spielers zu haengen liess den Server abstuerzen (08.12. 22:32 live, 22:41 Test;
-- nur am Spieler, an Stationen nicht). Stattdessen legt der Server vor dem Auftrag die fehlenden Zutaten aus den
-- Kisten im Umkreis in den Rucksack; danach laeuft alles wie im Spiel. Zutaten aus recipe_data.lua (Grundmengen
-- ohne Talent-Rabatt -> eher etwas zu viel, der Rest bleibt im Rucksack).
local okR, RECIPES = pcall(require, "recipe_data")
if not okR then log("FEHLER recipe_data: " .. tostring(RECIPES)); RECIPES = {} end
-- Zeilennamen vergleicht das Spiel ohne Gross-/Kleinschreibung (Knochen liegen z. B. als "bone" in der Kiste,
-- das Rezept verlangt "Bone", 09.12.) -> alles klein vergleichen
do
    local low = {}
    for name, inputs in pairs(RECIPES) do
        local l = {}
        for i, inp in ipairs(inputs) do l[i] = { inp[1]:lower(), inp[2] } end
        low[name:lower()] = l
    end
    RECIPES = low
end
local STACKENUM = nil
local function stackEnumValue()
    if STACKENUM ~= nil then return STACKENUM end
    local e = StaticFindObject("/Script/Icarus.EDynamicItemProperties")
    if e and e:IsValid() then
        e:ForEachName(function(name, value)
            local n = name:ToString()
            if n:match("::ItemableStack$") or n == "ItemableStack" then STACKENUM = value end
        end)
    end
    if STACKENUM == nil then log("FEHLER: Enum-Wert ItemableStack nicht gefunden"); STACKENUM = false end
    return STACKENUM
end

-- Liste der belegten Plaetze { loc, row, n }
local function slotList(inv)
    local list = {}
    local se = stackEnumValue()
    inv.Slots.Slots:ForEach(function(_, e)
        local slot = e:get()
        local row = slot.ItemData.ItemStaticData.RowName:ToString():lower()
        if row ~= "none" and row ~= "" then
            local n = 1
            if se then
                slot.ItemData.ItemDynamicData:ForEach(function(_, d)
                    local dd = d:get()
                    if dd.PropertyType == se then n = dd.Value end
                end)
            end
            list[#list + 1] = { loc = slot.Index, row = row, n = n }
        end
    end)
    return list
end

-- Nur Debug: Inhalt aller Behaelter bis 30 m ausgeben (Klasse, Entfernung, Inhalt; markiert gesuchte Zeilen)
local function dumpChests(loc, rows)
    for _, a in ipairs(FindAllOf("BP_DeployableContainerBase_C") or {}) do
        if a:IsValid() then
            local q = a:K2_GetActorLocation()
            local dx, dy, dz = q.X - loc.X, q.Y - loc.Y, q.Z - loc.Z
            local d = math.sqrt(dx * dx + dy * dy + dz * dz) / 100
            if d <= 30 then
                local cn = className(a)
                local inUse = matchAny(cn, CONFIG.ContainerClasses) and not matchAny(cn, CONFIG.ContainerExclude)
                local parts = {}
                for _, inv in ipairs(containerInventories(a)) do
                    local okS, sl = pcall(slotList, inv)
                    if not okS then parts[#parts + 1] = "FEHLER " .. tostring(sl)
                    else
                        local sum = {}
                        for _, s in ipairs(sl) do sum[s.row] = (sum[s.row] or 0) + s.n end
                        for r, n in pairs(sum) do parts[#parts + 1] = (rows[r] and "**" or "") .. r .. " " .. n end
                    end
                end
                log(string.format("    [%s %.1fm %s @%.0f %.0f %.0f] %s", cn, d, inUse and "genutzt" or "NICHT genutzt", q.X, q.Y, q.Z, table.concat(parts, ", ")))
            end
        end
    end
end

-- erster leerer Platz (nil = voll)
local function freeSlot(inv)
    local free = nil
    pcall(function()
        inv.Slots.Slots:ForEach(function(_, e)
            if free then return end
            local slot = e:get()
            local row = slot.ItemData.ItemStaticData.RowName:ToString()
            if row == "None" or row == "" then free = slot.Index end
        end)
    end)
    return free
end

local function countRow(inv, row)
    local n = 0
    pcall(function() for _, s in ipairs(slotList(inv)) do if s.row == row then n = n + s.n end end end)
    return n
end

local function pullForCharacterRecipe(character, recipeRow, count, playerInvs)
    local inputs = RECIPES[recipeRow:lower()]
    if not inputs then
        if CONFIG.Debug then log("Inventar-Herstellen " .. recipeRow .. ": keine Zutatenliste") end
        return
    end
    local pc = nil
    pcall(function() pc = character:GetController() end)
    if not pc or not pc:IsValid() then pcall(function() pc = character.Controller end) end
    if not pc or not pc:IsValid() then log("Inventar-Herstellen: kein Controller"); return end
    count = math.max(1, math.floor(tonumber(count) or 1))
    -- vorhandene Menge in den Spieler-Inventaren, Ziel = Rucksack
    local have, target = {}, nil
    for _, inv in ipairs(playerInvs) do
        for _, s in ipairs(slotList(inv)) do have[s.row] = (have[s.row] or 0) + s.n end
        if not target and matchAny(invName(inv), CONFIG.BackpackNames) then target = inv end
    end
    if CONFIG.Debug then
        local nm = {}
        for _, inv in ipairs(playerInvs) do nm[#nm + 1] = invName(inv) end
        log("Inventar-Herstellen " .. recipeRow .. " x" .. count .. ", Spieler-Inventare: " .. table.concat(nm, ", "))
    end
    if not target then target = playerInvs[1] end
    if not target then log("Inventar-Herstellen: kein Rucksack"); return end
    local need = {}
    local any = false
    for _, inp in ipairs(inputs) do
        local short = inp[2] * count - (have[inp[1]] or 0)
        if short > 0 then need[inp[1]] = (need[inp[1]] or 0) + short; any = true end
    end
    if CONFIG.Debug then
        local parts = {}
        for _, inp in ipairs(inputs) do parts[#parts + 1] = string.format("%s %d (hat %d)", inp[1], inp[2] * count, have[inp[1]] or 0) end
        log("  Bedarf: " .. table.concat(parts, ", "))
    end
    if not any then return end
    local moved = {}
    for _, chest in ipairs(chestInventoriesNear(character:K2_GetActorLocation())) do
        if not any then break end
        if chest:IsValid() then
            for _, s in ipairs(slotList(chest)) do
                local want = need[s.row]
                if want and want > 0 then
                    local take = math.min(want, s.n)
                    -- Spielfunktion "Ziehen mit Menge" (wie mit der Maus): nur einfache Parameter.
                    -- RemoveItem/ForceAddItems (Gegenstandsdaten als Struktur/Liste) liessen UE4SS abstuerzen (Test 22:56).
                    local dest = freeSlot(target)
                    if not dest then
                        log("Inventar-Herstellen: Rucksack voll")
                        any = false
                        break
                    end
                    local before = countRow(target, s.row)
                    local okM, err = pcall(function() pc:OnServer_ShiftItem(chest, s.loc, target, dest, take) end)
                    local got = countRow(target, s.row) - before
                    if CONFIG.Debug then log(string.format("  %s: Kiste Platz %d -> Rucksack Platz %d, %d angefordert, %d angekommen%s", s.row, s.loc, dest, take, got, okM and "" or (" FEHLER " .. tostring(err)))) end
                    if got > 0 then
                        need[s.row] = want - got
                        moved[s.row] = (moved[s.row] or 0) + got
                    end
                end
            end
            any = false
            for _, v in pairs(need) do if v > 0 then any = true end end
        end
    end
    if CONFIG.Debug then
        local parts = {}
        for r, v in pairs(moved) do parts[#parts + 1] = r .. " " .. v end
        local miss = {}
        for r, v in pairs(need) do if v > 0 then miss[#miss + 1] = r .. " " .. v end end
        log(string.format("Inventar-Herstellen %s x%d: geholt %s%s", recipeRow, count, (#parts > 0 and table.concat(parts, ", ") or "nichts"), (#miss > 0 and (", fehlt " .. table.concat(miss, ", ")) or "")))
        if #miss > 0 then
            local rows = {}
            for _, inp in ipairs(inputs) do rows[inp[1]] = true end
            dumpChests(character:K2_GetActorLocation(), rows)
        end
    end
end

RegisterHook("/Script/Icarus.ProcessingComponent:OnServer_AddProcessingRecipe", function(Context, Recipe, Count, AdditionalInventories, Player)
    local ok, err = pcall(function()
        local comp = Context:get()
        if not comp or not comp:IsValid() then return end
        local owner = comp:GetOwner()
        if not owner or not owner:IsValid() then return end
        -- Nur Stationen: Herstellen im Inventar (Komponente am Spieler) mit Kisten liess den Server abstuerzen
        -- (08.12. 22:32, Bandage im Inventar). Dort bleibt alles wie im Spiel.
        local isChar = className(owner):find("Character", 1, true) ~= nil
        if isChar then
            -- Nie Kisten an die Liste haengen (Absturz), sondern Zutaten vorher in den Rucksack holen
            if not CONFIG.CharacterCrafting then return end
            local invs = {}
            local a2 = AdditionalInventories:get()
            for i = 1, #a2 do local e = a2[i]; if e and e:IsValid() then invs[#invs + 1] = e end end
            if #invs == 0 then
                pcall(function() owner.InventoryComponent.Inventories:ForEach(function(_, v) local x = v:get(); if x and x:IsValid() then invs[#invs + 1] = x end end) end)
            end
            local rn = Recipe:get().RowName:ToString()
            pullForCharacterRecipe(owner, rn, Count:get(), invs)
            return
        end
        -- Polymerisator: Oelfaesser aus Raffinerien/Kisten im Umkreis holen, bevor das Spiel den Bedarf prueft
        if OELFASS and OELFASS.onQueue then
            local okO2, errO2 = pcall(function()
                local pc = nil
                pcall(function() local pl = Player:get(); if pl and pl:IsValid() then pc = pl:GetController() end end)
                OELFASS.onQueue(owner, Recipe:get().RowName:ToString(), Count:get(), pc)
            end)
            if not okO2 then log("FEHLER Oelfass: " .. tostring(errO2)) end
        end
        local arr = AdditionalInventories:get()
        if CONFIG.Debug then
            local parts = {}
            for i = 1, #arr do
                local e = arr[i]
                local s = "?"
                pcall(function() s = e:GetFullName():match("([^%.:]+)$") or "?" end)
                parts[#parts + 1] = s
            end
            local rn = "?"
            pcall(function() rn = Recipe:get().RowName:ToString() end)
            log(string.format("Herstellauftrag VOR: %s Komponente %s Rezept %s Anzahl %s, vom Client %d: %s", className(owner), className(comp), rn, tostring(Count:get()), #arr, table.concat(parts, ", ")))
        end
        local have = {}
        local n = #arr
        for i = 1, n do local e = arr[i]; if e and e:IsValid() then have[e:GetAddress()] = true end end
        local added = 0
        local ploc = nil
        pcall(function() local pl = Player:get(); if pl and pl:IsValid() then ploc = pl:K2_GetActorLocation() end end)
        for _, inv in ipairs(chestInventoriesNear(owner:K2_GetActorLocation(), ploc)) do
            if inv:IsValid() and not have[inv:GetAddress()] then
                arr[#arr + 1] = inv
                have[inv:GetAddress()] = true
                added = added + 1
            end
        end
        if CONFIG.Debug then
            log(string.format("Herstellauftrag an %s: %d Inventare + %d Kisten -> %d", className(owner), n, added, #arr))
            local rn = "?"
            pcall(function() rn = Recipe:get().RowName:ToString() end)
            local rows = {}
            for _, inp in ipairs(RECIPES[rn:lower()] or {}) do rows[inp[1]] = true end
            dumpChests(owner:K2_GetActorLocation(), rows)
        end
    end)
    if not ok then log("FEHLER Herstellauftrag: " .. tostring(err)) end
end, function()
    -- Nach-Abfangpunkt nur als Messpunkt (Parameter hier nicht benutzen)
    if CONFIG.Debug then log("Herstellauftrag NACH: Spielfunktion fertig") end
end)

log("geladen (" .. (CONFIG.AllBenches and "Reparaturbank + alle Werkbaenke" or "nur Reparaturbank") .. ")")

-- Kistennamen (eigene Datei, Fehler dort duerfen den Rest nicht stoeren)
local okN, errN = pcall(require, "kistennamen")
if not okN then log("FEHLER Kistennamen: " .. tostring(errN)) end

-- Oelfass-Kreislauf Raffinerie <-> Polymerisator (eigene Datei)
local okO, OEL = pcall(require, "oelfass")
if not okO then log("FEHLER Oelfass: " .. tostring(OEL))
else
    if type(OEL) == "table" and OEL.CONFIG then OEL.CONFIG.Debug = CONFIG.Debug; OELFASS = OEL end
    log("Oelfass-Kreislauf geladen")
end
