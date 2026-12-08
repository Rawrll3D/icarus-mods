-- Kistennamen, Client-Teil (wird von main.lua geladen)
--
-- Umbenennen: "F halten: Umbenennen" an einer Kiste (Daten-Mod ChurchOfBarsik_StorageNames_P.pak).
--   Der Server oeffnet die Kiste und schickt "BKN|FOCUS". Dann erscheint in der Titelleiste des
--   Kistenfensters (UMG_Chest_C > UMG_DeviceInventory_C > UMG_DarkTitlebar_C) ein Textfeld.
--   Enter speichert, Schliessen des Fensters verwirft. Ohne F halten gibt es kein Feld.
-- Transport Spieler -> Server: eingebauter Schild-Befehl Proxy_UpdateSignText mit leerem Ziel und
--   Text "#BKN_SET|x|y|z|Name" (das Schild-Eingabefenster selbst stuerzt mit Kiste als Ziel ab).
-- Transport Server -> Spieler: PlayerController:ClientMessage("BKN|x|y|z|Name").
-- Anzeige: Name im Hinweis beim Draufschauen (UMG_TooltipInworld) und als Fenstertitel.
--
-- Sicherheitsregeln (Abstuerze 08.12.):
--   * Keine Spielobjekte ueber einen Aufruf hinaus merken: Fenster werden bei jedem Oeffnen neu gebaut,
--     ein gemerktes altes Objekt anzufassen (auch nur IsValid) liest freigegebenen Speicher.
--     Gemerkt werden nur Adressen (als Schluessel), Positionen und Texte; Objekte werden frisch gesucht.
--   * Keine ganzen Stil-Strukturen kopieren.
--   * Abfangpunkte genau einmal anlegen, nie abmelden.

local CONFIG = {
    Tolerance = 8.0,
    HintText = "Name eingeben, Enter",
    FontSize = 16,
    FieldWidth = 260.0,
    ContainerClasses = { "Crate", "Cupboard", "Ice", "Box", "Chest", "Locker", "Fridge", "Cabinet", "Storage",
                         "Wardrobe", "Dresser", "Bookshelf", "NightStand", "Nightstand", "Vault", "Safe", "Silo",
                         "Refrigerator", "Freeze", "Kitchen", "Pottery" },
    ContainerExclude = { "Overflow", "Drop", "Trough", "ArmourStand", "Gravestone", "Rack" },
    Debug = false,
    InjectParam = false,  -- Text VOR dem Schreiben im Speicher tauschen: aus, Verdacht auf Abstuerze (08.12.); stattdessen danach setzen
}

local PREFIX = "BKN|"
local SYNC = "#BKN_SYNC"
local BOX_PREFIX = "BarsikNameBox_"
local CONTAINER_BASE = "/Game/BP/Objects/World/Items/Deployables/Containers/BP_DeployableContainerBase.BP_DeployableContainerBase_C"
local HOOKS_UI = {
    tooltipUpdate = "/Game/UI/Popups/UMG_TooltipInworld.UMG_TooltipInworld_C:UpdateTooltip",
    tooltipTick = "/Game/UI/Popups/UMG_TooltipInworld.UMG_TooltipInworld_C:TickWidget",
}
local VIS_VISIBLE, VIS_COLLAPSED, VIS_HIDDEN = 0, 1, 2   -- ESlateVisibility

local function log(s) print("[BarsikNamen] " .. tostring(s) .. "\n") end
local function dbg(s) if CONFIG.Debug then log(s) end end

local function matchAny(s, list)
    for _, p in ipairs(list) do if s:find(p, 1, true) then return true end end
    return false
end

local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r
end

local function className(obj)
    if not valid(obj) then return "nil" end
    local ok, n = pcall(function() return obj:GetClass():GetFName():ToString() end)
    return ok and n or "?"
end

local function addr(o)
    local ok, a = pcall(function() return o:GetAddress() end)
    return ok and a or nil
end

local baseClass = nil
local function isContainer(obj)
    if not valid(obj) then return false end
    local cn = className(obj)
    if matchAny(cn, CONFIG.ContainerExclude) then return false end
    if not valid(baseClass) then baseClass = StaticFindObject(CONTAINER_BASE) end
    if valid(baseClass) then
        local ok, r = pcall(function() return obj:IsA(baseClass) end)
        if ok and r then return true end
    end
    return matchAny(cn, CONFIG.ContainerClasses)
end

local function locOf(actor)
    local ok, l = pcall(function() return actor:K2_GetActorLocation() end)
    if not ok or not l then return nil end
    return { x = l.X, y = l.Y, z = l.Z }
end

---------------------------------------------------------------- Namensliste
local entries = {}   -- { x, y, z, name }
local namesVersion = 0   -- erhoeht bei jeder Aenderung der Namensliste
local hudResetHook = nil  -- wird unten belegt (Spielerwechsel = gemerkte HUD-Objekte verwerfen)

local function findIndex(x, y, z)
    local t = CONFIG.Tolerance
    for i, e in ipairs(entries) do
        if math.abs(e.x - x) <= t and math.abs(e.y - y) <= t and math.abs(e.z - z) <= t then return i end
    end
    return nil
end

local function nameAt(p)
    if not p then return nil end
    local i = findIndex(p.x, p.y, p.z)
    return i and entries[i].name or nil
end

-- Texte (FText) nur einmal je Zeichenkette erzeugen und dauerhaft behalten: Ob UE4SS die Lebensdauer beim
-- Uebergeben an das Spiel richtig zaehlt, ist unsicher; ein freigegebener Text, den das Spiel noch benutzt,
-- fuehrt zu zufaelligen Abstuerzen (Bruder 08.12., "reading 0x100000008"). Behaltene Texte werden nie freigegeben.
local textKeep = {}
local function keepText(s)
    local t = textKeep[s]
    if not t then t = FText(s); textKeep[s] = t end
    return t
end
---------------------------------------------------------------- Netz
local function localPC()
    -- FindFirstOf statt FindAllOf: bricht beim ersten Treffer ab (Client hat nur einen eigenen Controller)
    local pc = FindFirstOf("PlayerController")
    local ok, isLocal = pcall(function() return pc:IsValid() and pc:IsLocalController() end)
    if ok and isLocal then return pc end
    for _, c in ipairs(FindAllOf("PlayerController") or {}) do
        local ok2, l2 = pcall(function() return c:IsValid() and c:IsLocalController() end)
        if ok2 and l2 then return c end
    end
    return nil
end

local function sendText(text)
    local pc = localPC()
    if not pc then return false end
    local okP, proxy = pcall(function() return pc:GetNetworkProxyComponent() end)   -- im Hauptmenue gibt es die Funktion nicht
    if not okP or not valid(proxy) then return false end
    local color = { R = 1.0, G = 1.0, B = 1.0, A = 1.0 }
    local icon = { RowName = FName("None"), DataTableName = FName("None") }
    local ok, err = pcall(function() proxy:Proxy_UpdateSignText(keepText(text), color, nil, icon) end)
    if not ok then log("Senden fehlgeschlagen: " .. tostring(err)) end
    return ok
end

---------------------------------------------------------------- Hinweis beim Draufschauen
local function setTextBlock(tb, s)
    if not valid(tb) then return end
    pcall(function()
        if tb:GetText():ToString() ~= s then tb:SetText(keepText(s)) end
    end)
end

-- Adresse Hinweisfenster -> Position der gezeigten Kiste. Nur Zahlen, keine Objekte.
local tipPos = {}
local tipSeen = {}

local function applyTooltip(w)
    local p = tipPos[addr(w) or ""]
    if not p then return end
    local n = nameAt(p)
    if n then setTextBlock(w.Name, n) end
end

---------------------------------------------------------------- Kistenfenster
local edit = nil          -- { title = Adresse der Titelleiste, pos = {x,y,z}, orig = "..." } waehrend des Umbenennens
local focusUntil = 0      -- bis wann ein FOCUS vom Server auf das naechste Kistenfenster wartet
local pendingTitle = nil   -- { path, addr, till } Kistentitel zum Nachsetzen
local scanUntil = 0       -- Kistenfenster nur kurz nach einem Anlass suchen (FindAllOf ist teuer, kostet FPS)
local cachedPC = nil      -- eigener Controller, alle 3 s neu bestimmt (keine Suche pro Abfrage)
local boxCounter = 0
local diagSeen = {}

local function outerOf(o)
    local ok, r = pcall(function() return o:GetOuter() end)
    return (ok and valid(r)) and r or nil
end

-- Kiste zu einer Titelleiste: UMG_DeviceInventory_C.LinkedActor
local function actorOfTitle(title)
    local tree = outerOf(title)
    local dev = tree and outerOf(tree)
    if not dev or not className(dev):find("DeviceInventory", 1, true) then return nil, nil end
    local a = nil
    pcall(function() a = dev.LinkedActor end)
    if isContainer(a) then return a, dev end
    return nil, dev
end

-- unser Textfeld im Panel der Titelleiste finden (frisch, ohne gemerkte Objekte)
local function findOurBox(parent)
    local found = nil
    pcall(function()
        local n = parent:GetChildrenCount()
        for i = 0, n - 1 do
            local c = parent:GetChildAt(i)
            if valid(c) and c:GetFName():ToString():sub(1, #BOX_PREFIX) == BOX_PREFIX then found = c; return end
        end
    end)
    return found
end

local function getBox(title, create)
    local parent = nil
    pcall(function() parent = title:GetParent() end)
    if not valid(parent) then return nil end
    local tb = findOurBox(parent)
    if tb or not create then return tb end
    local cls = StaticFindObject("/Script/UMG.EditableTextBox")
    local tree = outerOf(title)
    if not valid(cls) or not tree then return nil end
    boxCounter = boxCounter + 1
    tb = StaticConstructObject(cls, tree, FName(BOX_PREFIX .. boxCounter))
    if not valid(tb) then dbg("Textfeld nicht erzeugt"); return nil end
    pcall(function() tb:SetHintText(keepText(CONFIG.HintText)) end)
    pcall(function() tb:SetVisibility(VIS_COLLAPSED) end)
    pcall(function() tb.MinimumDesiredWidth = CONFIG.FieldWidth end)
    local okF, errF = pcall(function() tb.WidgetStyle.Font.Size = CONFIG.FontSize end)   -- nur ein Feld setzen
    if not okF then dbg("Schriftgroesse nicht gesetzt: " .. tostring(errF)) end
    local okAdd, err = pcall(function()
        local slot = parent:AddChild(tb)
        if valid(slot) then
            pcall(function() slot:SetHorizontalAlignment(1) end)   -- HAlign_Left
            pcall(function() slot:SetVerticalAlignment(2) end)     -- VAlign_Center
            pcall(function() slot:SetPadding({ Left = 8.0, Top = 0.0, Right = 0.0, Bottom = 0.0 }) end)
        end
    end)
    dbg("Textfeld angelegt in " .. className(parent) .. ": " .. tostring(okAdd) .. (okAdd and "" or (" " .. tostring(err))))
    return okAdd and tb or nil
end

local function setEditing(title, on)
    local tb = getBox(title, on)
    if tb then pcall(function() tb:SetVisibility(on and VIS_VISIBLE or VIS_COLLAPSED) end) end
    pcall(function() title.TitleText:SetVisibility(on and VIS_HIDDEN or VIS_VISIBLE) end)
    return tb
end

-- sichtbare Kisten-Titelleisten (jedes Mal frisch gesucht)
local function visibleChestTitles()
    local list = {}
    for _, t in ipairs(FindAllOf("UMG_DarkTitlebar_C") or {}) do
        local ok, vis = pcall(function() return t:IsVisible() end)
        if ok and vis then
            local a, dev = actorOfTitle(t)
            if dev then list[#list + 1] = { title = t, actor = a } end
        end
    end
    return list
end

local function scanWindows()
    local editStillOpen = false
    for _, e in ipairs(visibleChestTitles()) do
        local t, a = e.title, e.actor
        local ta = addr(t)
        if a then
            local p = locOf(a)
            if not diagSeen[ta] then diagSeen[ta] = true; dbg("Kistenfenster: " .. className(a)) end
            local n = nameAt(p)
            if n and not (edit and edit.title == ta) then
                setTextBlock(t.TitleText, n)
                if os.clock() > focusUntil then scanUntil = 0 end   -- Titel gesetzt: nicht weiter suchen
            end
            if os.clock() < focusUntil and p then
                focusUntil = 0
                local tb = setEditing(t, true)
                if tb then
                    -- guard: noch gehaltenes F tippt per Tastenwiederholung "ffff" ins Feld -> wegfiltern
                    edit = { title = ta, pos = p, orig = n or "", guard = true, since = os.clock(), lastF = os.clock() }
                    pcall(function() tb:SetText(keepText(edit.orig)) end)
                    pcall(function() tb:SetKeyboardFocus() end)
                    dbg("Umbenennen gestartet")
                end
            end
        end
        if edit and edit.title == ta then editStillOpen = true end
    end
    if edit and not editStillOpen then
        dbg("Fenster geschlossen, Umbenennen abgebrochen")
        edit = nil   -- Fenster ist weg; nichts davon anfassen
    end
end

-- Enter: Namen senden und Feld ausblenden
local function commitEdit()
    if not edit then return end
    for _, e in ipairs(visibleChestTitles()) do
        local t = e.title
        if addr(t) == edit.title then
            local tb = getBox(t, false)
            local s = nil
            if tb then pcall(function() s = tb:GetText():ToString() end) end
            setEditing(t, false)
            -- Tastaturfokus zurueck ans Kistenfenster, sonst geht ESC (Fenster schliessen) nicht mehr
            local tree1 = outerOf(t); local dev = tree1 and outerOf(tree1)
            local tree2 = dev and outerOf(dev); local chest = tree2 and outerOf(tree2)
            for _, w in ipairs({ chest, dev }) do
                if w then
                    local okF = pcall(function() w.bIsFocusable = true; w:SetKeyboardFocus() end)
                    if okF then dbg("Fokus zurueck an " .. className(w)); break end
                end
            end
            if s then
                s = s:gsub("^%s+", ""):gsub("%s+$", "")
                if s ~= edit.orig then
                    local msg = string.format("#BKN_SET|%.1f|%.1f|%.1f|%s", edit.pos.x, edit.pos.y, edit.pos.z, s)
                    if sendText(msg) then dbg("Name gesendet: '" .. s .. "'") end
                end
            end
            break
        end
    end
    edit = nil
end

---------------------------------------------------------------- Kiste zum Hinweis finden
local tipDiag = nil

-- Kiste, auf die die Kamera zeigt (Ersatzweg, falls InputItem keine Kiste liefert):
-- naechste Kiste, deren Achse (Fuss bis 1,5 m hoch) hoechstens 60 cm neben dem Blickstrahl liegt, max. 6 m.
local function containerInView()
    local pc = cachedPC
    if not valid(pc) then return nil end
    local cam, rot = nil, nil
    pcall(function()
        local cm = pc.PlayerCameraManager
        cam = cm:GetCameraLocation(); rot = cm:GetCameraRotation()
    end)
    if not cam or not rot then return nil end
    local cp, cy = math.rad(rot.Pitch), math.rad(rot.Yaw)
    local fx, fy, fz = math.cos(cp) * math.cos(cy), math.cos(cp) * math.sin(cy), math.sin(cp)
    -- nur benannte Kisten aus der Namensliste pruefen (kein FindAllOf: das durchsucht alle Objekte und laggt)
    local best, bestD = nil, 200.0
    for _, e in ipairs(entries) do
        for _, dz in ipairs({ 20, 75, 130 }) do
            local vx, vy, vz = e.x - cam.X, e.y - cam.Y, e.z + dz - cam.Z
            local along = vx * fx + vy * fy + vz * fz
            if along > 0 and along < 600 then
                local px, py, pz = vx - along * fx, vy - along * fy, vz - along * fz
                local d = math.sqrt(px * px + py * py + pz * pz)
                if d < bestD then best, bestD = e, d end
            end
        end
    end
    return best, bestD   -- best = Eintrag { x, y, z, name }
end

local function tipActor(item)
    if isContainer(item) then return item, "direkt" end
    if valid(item) then
        local o = nil
        pcall(function() o = item:GetOwner() end)
        if isContainer(o) then return o, "GetOwner" end
        o = item
        for i = 1, 3 do
            o = outerOf(o)
            if not o then break end
            if isContainer(o) then return o, "Outer" .. i end
        end
        for _, f in ipairs({ "Actor", "OwningActor", "TargetActor", "Deployable", "LinkedActor", "Item" }) do
            local v = nil
            pcall(function() v = item[f] end)
            if isContainer(v) then return v, f end
        end
    end
    -- ist InputItem selbst ein anderes Objekt in der Welt (Werkbank usw.), keinen Ersatzweg nehmen
    local isActor = false
    pcall(function() isActor = item:IsA(StaticFindObject("/Script/Engine.Actor")) end)
    if isActor then return nil, "anderes Objekt" end
    local a = containerInView()
    if a then return a, "Blick" end
    return nil, "keine Kiste"
end

local function refreshAll()
    for _, w in ipairs(FindAllOf("UMG_TooltipInworld_C") or {}) do applyTooltip(w) end
    scanWindows()
end

---------------------------------------------------------------- Server-Nachrichten
RegisterHook("/Script/Engine.PlayerController:ClientMessage", function(Context, S, Type, Life)
    local ok, s = pcall(function() return S:get():ToString() end)
    if not ok or s:sub(1, #PREFIX) ~= PREFIX then return end
    if s == PREFIX .. "END" then dbg(#entries .. " Kistennamen vom Server"); return end
    if s == PREFIX .. "FOCUS" then
        dbg("FOCUS vom Server")
        focusUntil = os.clock() + 3.0
        scanUntil = os.clock() + 3.0
        return
    end
    local x, y, z, n = s:match("^BKN|(-?%d+)|(-?%d+)|(-?%d+)|(.*)$")
    if not x then return end
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    local i = findIndex(x, y, z)
    if n == "" then
        if i then table.remove(entries, i) end
    elseif i then
        entries[i].name = n
    else
        entries[#entries + 1] = { x = x, y = y, z = z, name = n }
    end
    namesVersion = namesVersion + 1
    dbg("Name empfangen: '" .. n .. "' bei " .. x .. "," .. y .. "," .. z)
    scanUntil = os.clock() + 1.0
end)

-- KEINE LoopAsync/ExecuteWithDelay mehr: die laufen in UE4SS 3.0.1 in einem eigenen Thread, aber im selben
-- Lua-Zustand wie die Abfangpunkte im Spiel-Thread -> Lua wird von zwei Threads gleichzeitig benutzt -> Abstuerze an
-- wechselnden Adressen in UE4SS und "Ref was not function" (08.12., schlimmer mit der 15-ms-Schleife).
-- Stattdessen: tick() wird aus dem SetText-Abfangpunkt aufgerufen (Spiel-Thread, laeuft staendig, weil das Spiel
-- dauernd Texte setzt). Was Fenster anlegt/sucht, laeuft per ExecuteInGameThread (Engine-Tick, ebenfalls Spiel-Thread).

-- Kistentitel, dessen Kiste beim Setzen noch fehlte (siehe nameForChestTitle): gezielt per Pfad nachsetzen
local function lateTitle()
    local p = pendingTitle
    if not p then return end
    if os.clock() > p.till then pendingTitle = nil; return end
    local o = nil
    pcall(function() o = StaticFindObject(p.path) end)
    if not o or not valid(o) or addr(o) ~= p.addr then pendingTitle = nil; return end   -- Fenster schon weg
    local tree = outerOf(o); local bar = tree and outerOf(tree)
    local a = bar and actorOfTitle(bar)
    if not a then return end   -- Kiste noch nicht eingetragen: naechste Runde
    pendingTitle = nil
    local n = nameAt(locOf(a))
    if n and not edit then setTextBlock(o, n) end
end

-- F-Wiederholung nach dem Halten wegfiltern: solange neue F hinzukommen, Text zuruecksetzen;
-- Schutz endet 0,6 s nach dem letzten F (Taste losgelassen), danach normale Eingabe.
local function escPattern(s) return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")) end
local function guardTick()
    if not edit or not edit.guard then return end
    local now = os.clock()
    if now - edit.lastF > 0.6 and now - edit.since > 0.6 then edit.guard = false; dbg("Eingabe frei"); return end
    for _, e in ipairs(visibleChestTitles()) do
        if addr(e.title) == edit.title then
            local tb = getBox(e.title, false)
            if not tb then return end
            local s = nil
            pcall(function() s = tb:GetText():ToString() end)
            if s and s ~= edit.orig and (s:match("^[fF]+$") or s:match("^" .. escPattern(edit.orig) .. "[fF]+$")) then
                pcall(function() tb:SetText(keepText(edit.orig)) end)
                edit.lastF = now
            end
            return
        end
    end
end

-- Nach Beitreten/Respawn alle Namen anfordern
local lastPawn = nil
local syncAt = nil
local function checkPawn()
    local pc = localPC()
    cachedPC = pc
    local pawn = nil
    pcall(function() pawn = pc.Pawn end)
    if not valid(pawn) then return end
    local key = addr(pawn)
    if key ~= lastPawn then
        lastPawn = key
        entries = {}
        namesVersion = namesVersion + 1
        if hudResetHook then hudResetHook() end
        syncAt = os.clock() + 3.0
    end
end

local ticking = false
local T = { pawn = -1e9, late = 0, scan = 0, guard = 0, beat = os.clock() }
local busy = { pawn = false, scan = false, guard = false }   -- Zeitstempel; nach 1 s gilt ein Auftrag als verloren
local function queue(kind, fn)
    local now = os.clock()
    if busy[kind] and now - busy[kind] < 1.0 then return end
    busy[kind] = now
    ExecuteInGameThread(function()
        local ok, err = pcall(fn)
        if not ok then log("FEHLER " .. kind .. ": " .. tostring(err)) end
        busy[kind] = false
    end)
end
local function tick()
    if ticking then return end
    ticking = true
    local now = os.clock()
    if CONFIG.Debug and now - T.beat > 60 then T.beat = now; log("lebt: " .. #entries .. " Namen") end
    if pendingTitle and now - T.late >= 0.015 then T.late = now; pcall(lateTitle) end
    if now - T.pawn >= 3.0 then T.pawn = now; queue("pawn", checkPawn) end
    if syncAt and now >= syncAt then
        syncAt = nil
        queue("sync", function() if sendText(SYNC) then dbg("Namen angefordert") end end)
    end
    if edit or now <= scanUntil then
        -- waehrend eines Anlasses alle 100 ms; waehrend des Umbenennens reichen 400 ms (FindAllOf kostet)
        local iv = (now <= scanUntil) and 0.1 or 0.4
        if now - T.scan >= iv then T.scan = now; queue("scan", scanWindows) end
    end
    if edit and edit.guard and now - T.guard >= 0.2 then T.guard = now; queue("guard", guardTick) end
    ticking = false
end
RegisterKeyBind(Key.RETURN, function()
    ExecuteInGameThread(function()
        local ok, err = pcall(commitEdit)
        if not ok then log("FEHLER Enter: " .. tostring(err)) end
    end)
end)

---------------------------------------------------------------- Hinweis beim Draufschauen
-- Das Spiel schreibt den Hinweistitel per TextBlock:SetText (Blueprint) staendig neu (Log 08.12. 16:22).
-- Dort greifen wir ein: VOR dem Schreiben wird der Text gegen unseren Namen getauscht, das Spiel schreibt also
-- selbst den richtigen Namen (kein Flackern, keine Suche, keine Dauerschleife).
-- Erkennung ohne FindAllOf: Titel = TextBlock "Name" in UMG_TooltipInworld_C. Jeder TextBlock wird nur einmal
-- geprueft (Adresse merken); die angeschaute Sache steht in UMG_TooltipInworld_C.ProjectionActor.CurrentItem.
-- Ohne Namensliste kehrt der Abfangpunkt sofort zurueck.
local look = nil          -- { key, name } der zuletzt im Hinweis gezeigten benannten Kiste (fuer die F-Taste)
local titleTB, otherTB, chestTB = {}, {}, {}   -- Adresse -> true (Hinweistitel / anderer TextBlock / Kistenfenster-Titel)
local cacheClear = os.clock()
local itemCache = { addr = nil, ver = -1, name = nil, key = nil }
local inSet, injectMode = false, nil   -- injectMode: "param" (Text vor dem Schreiben getauscht) oder "nach"

hudResetHook = function()
    titleTB, otherTB, chestTB = {}, {}, {}
    itemCache.addr, look = nil, nil
end
pcall(function() RegisterLoadMapPreHook(function() hudResetHook() end) end)

-- TextBlock einordnen (einmal je Adresse): "tip" = Hinweistitel, "chest" = Titel eines Kistenfensters, sonst nil
local function classify(tb, a)
    if titleTB[a] then return "tip" end
    if chestTB[a] then return "chest" end
    if otherTB[a] then return nil end
    local kind = nil
    pcall(function()
        local fn = tb:GetFName():ToString()
        if fn ~= "Name" and fn ~= "TitleText" then return end
        local tree = outerOf(tb); local w = tree and outerOf(tree)
        if not w then return end
        local cn = className(w)
        if fn == "Name" and cn == "UMG_TooltipInworld_C" then kind = "tip"
        elseif fn == "TitleText" and cn == "UMG_DarkTitlebar_C" then
            local t2 = outerOf(w); local dev = t2 and outerOf(t2)
            if dev and className(dev):find("DeviceInventory", 1, true) then kind = "chest" end
        end
    end)
    if kind == "tip" then titleTB[a] = true elseif kind == "chest" then chestTB[a] = true else otherTB[a] = true end
    return kind
end

-- Name der Kiste, die der Hinweis zeigt (nil = keine benannte Kiste)
local function nameForTitle(tb)
    local tree = outerOf(tb); local w = tree and outerOf(tree)
    if not w then return nil end
    local item = nil
    pcall(function() item = w.ProjectionActor.CurrentItem end)
    local ia = item and addr(item) or nil
    if ia ~= itemCache.addr or itemCache.ver ~= namesVersion then
        itemCache.addr, itemCache.ver, itemCache.name, itemCache.key = ia, namesVersion, nil, nil
        if ia and isContainer(item) then
            local p = locOf(item)
            local i = p and findIndex(p.x, p.y, p.z)   -- exakt, nie die Nachbarkiste
            if i then
                local e = entries[i]
                itemCache.name, itemCache.key = e.name, string.format("%.0f|%.0f|%.0f", e.x, e.y, e.z)
            end
        end
        look = itemCache.name and { key = itemCache.key, name = itemCache.name } or nil
    end
    return itemCache.name
end

-- Name der Kiste zu einem Kistenfenster-Titel (TitleText > Titelleiste > DeviceInventory.LinkedActor)
local function nameForChestTitle(tb, early)
    local tree = outerOf(tb); local bar = tree and outerOf(tree)
    if not bar then return nil end
    local a = actorOfTitle(bar)
    -- Kein ExecuteInGameThread je Aufruf aus diesem sehr haeufigen Abfangpunkt: nur scanUntil/pendingTitle setzen,
    -- tick() erledigt den Rest gedrosselt.
    if (os.clock() < focusUntil or edit) then scanUntil = math.max(scanUntil, os.clock() + 1.0) end
    if not a then
        if early then return nil end   -- vor dem Schreiben: Nach-Abfangpunkt fragt gleich noch einmal
        -- Fenster wird gerade gebaut, Kiste (LinkedActor) noch nicht eingetragen: Titel kurz danach nachsetzen.
        -- Ohne FindAllOf (Ruckler!): Pfad des Textfelds merken, die Fenster-Schleife findet es per StaticFindObject.
        local path = nil
        pcall(function() path = tb:GetFullName():match("^%S+%s+(.+)$") end)
        if path then pendingTitle = { path = path, addr = addr(tb), till = os.clock() + 1.5 } end
        return nil
    end
    return nameAt(locOf(a))
end

local function titleTarget(Context)
    if inSet or #entries == 0 then return nil end
    local tb = Context:get()
    local a = addr(tb)
    if not a then return nil end
    local kind = classify(tb, a)
    if kind == "tip" then return tb, nameForTitle(tb), kind end
    if kind == "chest" then return tb, nameForChestTitle(tb, true), kind end
    return nil
end

-- Ziel wird im Vor-Abfangpunkt bestimmt und fuer den Nach-Abfangpunkt gemerkt: dort liefert UE4SS den Kontext
-- teils falsch ("Global for __index doesn't exist", 08.12. 19:44) -> SetText auf falschem Objekt = Absturz 0xc.
-- Stapel, weil unser eigenes SetText im Nach-Abfangpunkt wieder beide Abfangpunkte durchlaeuft.
local setStack = {}
RegisterHook("/Script/UMG.TextBlock:SetText",
    function(Context, InText)   -- vorher: Text austauschen
        local now = os.clock()
        if now - cacheClear > 5 then cacheClear = now; otherTB = {} end   -- Adressen werden wiederverwendet (neues Kistenfenster auf alter Adresse wurde sonst bis zu 60 s uebersehen)
        pcall(tick)
        local tb, n, kind = nil, nil, nil
        pcall(function() tb, n, kind = titleTarget(Context) end)
        if #setStack > 32 then setStack = {} end   -- Schutz, falls ein Nach-Abfangpunkt ausbleibt
        setStack[#setStack + 1] = { tb = tb, n = n, kind = kind }
        if not n or injectMode == "nach" or not CONFIG.InjectParam then return end
        local ok = pcall(function() InText:set(keepText(n)) end)
        if not ok then injectMode = "nach"; dbg("Text tauschen vor dem Schreiben geht nicht, setze danach") end
    end,
    function()                  -- nachher: pruefen, notfalls selbst setzen (Kontext NICHT benutzen, s. o.)
        local rec = setStack[#setStack]
        setStack[#setStack] = nil
        if not rec or not rec.tb or inSet then return end
        local tb, n = rec.tb, rec.n
        -- Kistenfenster: nach dem Schreiben ist die Kiste meist schon eingetragen -> jetzt erneut fragen
        -- (gemerktes Textfeld aus dem Vor-Abfangpunkt, nicht den Kontext des Nach-Abfangpunkts)
        if not n and rec.kind == "chest" then pcall(function() n = nameForChestTitle(tb, false) end) end
        if not n then return end
        local cur = nil
        pcall(function() cur = tb:GetText():ToString() end)
        if cur == n then
            if injectMode == nil then injectMode = "param"; dbg("Kistenname wird vor dem Schreiben eingesetzt") end
            return
        end
        if injectMode ~= "nach" then injectMode = "nach"; dbg("Tausch vor dem Schreiben wirkt nicht, setze danach") end
        inSet = true
        pcall(function() tb:SetText(keepText(n)) end)
        inSet = false
    end)
-- (Keine F-Taste mehr: das Suchen aller Fenster per FindAllOf verursachte bei jedem Oeffnen einen Ruckler.
--  Den Titel setzt der SetText-Abfangpunkt, notfalls lateTitle per Pfad; Umbenennen laeuft ueber FOCUS vom Server.)

log("Kistennamen geladen (F halten = Umbenennen, Enter = speichern)")