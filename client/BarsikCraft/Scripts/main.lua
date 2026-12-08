-- BarsikCraft (UE4SS, Client): Craft from Storage
-- Haengt Kisten im Umkreis an die Inventarliste an, die die Rezeptanzeige einer Station benutzt
-- (UMG_RecipeElementBase_C:GetPlayerInventories). Das Spiel zaehlt dann das Material in den Kisten mit
-- und schickt die Liste beim Herstellen an den Server, der das Material daraus nimmt.
-- Sicherheitsregel: Der Abfangpunkt wird genau einmal angelegt und nie wieder abgemeldet.

local CONFIG = {
    Radius = 1500.0,           -- cm (15 m)
    RescanMs = 2000,           -- Kistenliste hoechstens alle 2 s neu aufbauen
    MaxContainers = 48,
    ContainerClasses = { "Crate", "Cupboard", "Ice", "Box", "Chest", "Locker", "Fridge", "Cabinet", "Storage" },
    ContainerExclude = { "Overflow", "Drop", "Trough", "ArmourStand", "Gravestone", "Rack" },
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
    table.sort(found, function(x, y) return x.d2 < y.d2 end)
    for _, f in ipairs(found) do
        if #list >= CONFIG.MaxContainers then break end
        local comp = nil
        pcall(function() comp = f.a:GetComponentByClass(INVCOMP_CLASS) end)
        if comp and comp:IsValid() then
            pcall(function()
                comp.Inventories:ForEach(function(_, v)
                    local inv = v:get()
                    if inv and inv:IsValid() then table.insert(list, inv) end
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
        if CONFIG.Debug then log("Kisten-Inventare im Umkreis: " .. #cache.list .. (ok and "" or (" FEHLER " .. tostring(res)))) end
    end
    return cache.list
end

-- Haengt die Kisten an ein TArray<Inventory> an (ohne Doppelte). Gibt Anzahl angehaengter zurueck.
local function appendChests(arr)
    local have = {}
    local n = #arr
    for i = 1, n do
        local e = arr[i]
        if e and e:IsValid() then have[e:GetAddress()] = true end
    end
    local added = 0
    for _, inv in ipairs(nearbyInventories()) do
        if inv:IsValid() and not have[inv:GetAddress()] then
            arr[#arr + 1] = inv
            have[inv:GetAddress()] = true
            added = added + 1
        end
    end
    return n, added, #arr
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
    { f = "/Game/UI/Components/UMG_RecipeList.UMG_RecipeList_C:CanCraftItem", idx = 2 },
    { f = "/Game/UI/Components/UMG_RecipeElementBase.UMG_RecipeElementBase_C:GetPlayerInventories", idx = 1, post = true },
}

local calls = {}
local function makeCallback(h)
    return function(Context, ...)
        local args = { ... }
        local ok, err = pcall(function()
            local p = args[h.idx]
            if not p then return end
            local n, added, total = appendChests(p:get())
            calls[h.f] = (calls[h.f] or 0) + 1
            if CONFIG.Debug and (calls[h.f] <= 3 or (h.f:find("OnServer_", 1, true))) then
                log(string.format("%s: %d eigene + %d Kisten -> %d (Aufruf %d)", h.f:match(":(%w+)$") or h.f, n, added, total, calls[h.f]))
            end
        end)
        if not ok then log("FEHLER " .. h.f .. ": " .. tostring(err)) end
    end
end

-- Abfangpunkte je einmal anlegen, sobald die Funktion existiert (UI-Klassen laden spaeter). Nie abmelden.
local pending = #HOOKS
LoopAsync(2000, function()
    if pending <= 0 then return true end
    ExecuteInGameThread(function()
        for _, h in ipairs(HOOKS) do
            if not h.done then
                local fn = StaticFindObject(h.f)
                if fn and fn:IsValid() then
                    h.done = true
                    pending = pending - 1
                    local cb = makeCallback(h)
                    local ok, err = pcall(function()
                        if h.post then RegisterHook(h.f, function() end, cb) else RegisterHook(h.f, cb) end
                    end)
                    log((ok and "Abfangpunkt angelegt: " or "FEHLER beim Anlegen: ") .. h.f .. (ok and "" or (" " .. tostring(err))))
                end
            end
        end
    end)
    return pending <= 0
end)

log("geladen")

-- Kistennamen (eigene Datei, Fehler dort duerfen den Rest nicht stoeren)
local okN, errN = pcall(require, "kistennamen")
if not okN then log("FEHLER Kistennamen: " .. tostring(errN)) end