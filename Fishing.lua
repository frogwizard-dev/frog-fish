local _, ns = ...

-- FrogFish: one key to fish. With a fishing pole on, out of combat, your Interact key casts Fishing; with the line
-- out it's Interact again, and the bobber is what it interacts with (the game's soft target), so pressing it when
-- the bobber bites clicks it. Each press is one action of yours: the addon only decides, out of combat, which it is.
--
-- How: an override binding (the kind the game's vehicle and pet bars use) on the Interact keys to a secure button
-- of ours that casts Fishing, set only while it should cast and cleared the moment combat starts. While the pole's
-- on: interact soft targeting for any input, the bobber's icon even as a low-priority object, loot straight to your
-- bags. While the line's out: the bobber picked out all round as far as a cast lands, game sounds up and music and
-- ambience down so the splash stands out. All through the host's game settings layers, given back when the pole
-- comes off.
--
-- Taint: the binding owner and button are ours, changed only out of combat; never SoftTargetIconInteract (Blizzard
-- caches it, so a write taints every reader) nor autoLootDefault (Blizzard's gamepad bar listens to it).
--
-- Shared with Kit's fish part (_tools/build_kit.py builds it from this file). The host (FrogFish's Load.lua, Kit's
-- Fish\Part.lua) gives ns.Print, ns.db (ns.defaults' shape) and ns.WantCVars(key, priority, values) (values nil:
-- wants nothing now; the highest priority wins each), and calls ns.Start at login, ns.Stop to switch it off,
-- ns.Changed after a setting changes and ns.Status for its status command.

local issecret = FrogLib.issecret

ns.defaults = {
    enabled = true,
    autoLoot = true,   -- catches straight into your bags while the pole's on
    loud = true,       -- game sounds up, music and ambience down while the line's out
    recast = true,     -- a bobber the game won't pick out: the key casts again (off: it clicks what's under the mouse)
    warnFar = true,    -- say on screen when the bobber lands out of the key's reach
    warnSound = false, -- ... with a sound
    lure = true,       -- say when the pole has no lure on
    range = 60,        -- yards the bobber can be picked out from while the line's out
}

local FISHING = 7620 -- Fishing, rank 1 (the ranks share its name)
local FISHING_RANKS = { [7620] = true, [7731] = true, [7732] = true, [18248] = true }
local BOBBER = 35591 -- the bobber's object ID
local POLE = (Enum.ItemWeaponSubclass and Enum.ItemWeaponSubclass.Fishingpole) or 20
local WEAPON = (Enum.ItemClass and Enum.ItemClass.Weapon) or 2
local SETTLE = 1.5     -- seconds for the bobber to land and be picked out (or not)
local LURE_EVERY = 300 -- seconds between "no lure" reminders

local owner = CreateFrame("Frame") -- owns the override bindings
local events = CreateFrame("Frame")
local button, armed, poleOn, channeling, castAt, softGUID, lureWarnedAt, warnedNoKey

local function FishingName() return C_Spell.GetSpellName(FISHING) end

local function HasPole()
    local id = GetInventoryItemID("player", INVSLOT_MAINHAND or 16)
    if not id then return false end
    local _, _, _, _, _, classID, subclassID = C_Item.GetItemInfoInstant(id)
    return classID == WEAPON and subclassID == POLE
end

local function KnowsFishing()
    if IsPlayerSpell and IsPlayerSpell(FISHING) then return true end
    local name = FishingName()
    return name ~= nil and C_Spell.GetSpellInfo(name) ~= nil
end

-- The bobber, from its GUID's object ID only (the other fields may be scrambled). Hidden counts as the bobber.
local function IsBobber(guid)
    if issecret(guid) then return true end
    if type(guid) ~= "string" then return false end
    local kind, _, _, _, _, id = strsplit("-", guid)
    return kind == "GameObject" and tonumber(id) == BOBBER
end
ns.IsBobber = IsBobber -- (Kit's Sparkles lights the bobber too)

-- Something in front of you to interact with already. With the line out only the bobber counts (an NPC or a
-- mailbox at a dock picked out instead would get the key).
local function SoftTarget(lineOut)
    if lineOut then return IsBobber(softGUID) end
    if issecret(softGUID) then return true end
    if type(softGUID) == "string" and softGUID ~= "" then return true end
    local ok, exists = pcall(UnitExists, "softinteract")
    if not ok then return false end
    if issecret(exists) then return true end
    return exists and true or false
end

local function InteractKeys()
    local keys = {}
    for _, key in ipairs({ GetBindingKey("INTERACTTARGET") }) do
        if key and key ~= "" then keys[#keys + 1] = key end
    end
    return keys
end

------------------------------------------------------------------------------
-- CVars
------------------------------------------------------------------------------

local function PoleCVars(on)
    if not on then return ns.WantCVars("fish", nil) end
    ns.WantCVars("fish", 20, {
        SoftTargetInteract = 3,           -- Interact works on soft targets with any input
        SoftTargetIconGameObject = 1,     -- the bobber gets its icon...
        SoftTargetLowPriorityIcons = 1,   -- ...even counted as a low-priority object
        -- Only what's in front of you and in reach counts, over Sparkles' all-round search: otherwise a mailbox, a
        -- campfire or an herb behind you is picked out and the key never casts (the line's own layer widens it).
        SoftTargetInteractArc = 0,
        SoftTargetInteractOnlyInRange = 1,
    })
end

local function LineCVars(on)
    if not on then return ns.WantCVars("fishline", nil) end
    local db = ns.db
    local values = {
        SoftTargetInteractRange = db.range,
        SoftTargetInteractArc = 2,         -- all round: casts land off to a side
        SoftTargetInteractRangeIsHard = 1, -- the reach as a hard limit, not each object's own distance
        SoftTargetInteractOnlyInRange = 0,
        nameplateGameObjectMaxDistance = db.range, -- the bobber's plate (and its sparkle) as far as it can land
    }
    if db.loud then
        values.Sound_EnableAllSound, values.Sound_EnableSFX, values.Sound_SFXVolume = 1, 1, 1
        values.Sound_MusicVolume, values.Sound_AmbienceVolume = 0, 0
    end
    ns.WantCVars("fishline", 30, values)
end

------------------------------------------------------------------------------
-- The keys
------------------------------------------------------------------------------

-- mode: "cast" (the keys click our Fishing button), "mouseover" (they interact with what's under the mouse) or
-- nil (they're Interact again). Out of combat only. force: bound again even if unchanged (the keys changed).
local function Arm(mode, force)
    if InCombatLockdown() or (mode == armed and not force) then return end
    ClearOverrideBindings(owner)
    armed = nil
    if not mode then return end
    local keys = InteractKeys()
    if #keys == 0 then
        if not warnedNoKey then
            warnedNoKey = true
            ns.Print("bind Interact with Target (Options > Keybindings > Targeting) to fish with it.")
        end
        return
    end
    if mode == "cast" and not button then
        button = CreateFrame("Button", "FrogFishButton", UIParent, "SecureActionButtonTemplate")
        button:RegisterForClicks("AnyUp", "AnyDown")
        button:SetAttribute("type", "spell")
        button:Hide()
    end
    -- By name (your best rank) once the game has it, else by ID; set each time, out of combat.
    if button then button:SetAttribute("spell", FishingName() or FISHING) end
    for _, key in ipairs(keys) do
        if mode == "cast" then
            SetOverrideBindingClick(owner, true, key, "FrogFishButton", "LeftButton")
        else
            SetOverrideBinding(owner, true, key, "INTERACTMOUSEOVER")
        end
    end
    armed = mode
end

local function CheckLure()
    if not ns.db.lure or GetWeaponEnchantInfo() then return end
    if lureWarnedAt and GetTime() - lureWarnedAt < LURE_EVERY then return end
    lureWarnedAt = GetTime()
    ns.Print("no lure on your pole.")
end

-- What the keys should do now, and the CVars for it.
local function Update(force)
    if InCombatLockdown() then return end
    local pole = ns.db.enabled and HasPole() and KnowsFishing() or false
    if pole ~= poleOn then
        poleOn = pole
        PoleCVars(pole)
        if pole then CheckLure() end
        for _, event in ipairs({ "PLAYER_SOFT_INTERACT_CHANGED", "LOOT_CLOSED", "LOOT_READY" }) do
            if pole then events:RegisterEvent(event) else events:UnregisterEvent(event) end
        end
        if not pole then softGUID = nil end
    end
    -- No cast while the bobber lands; after that, one the game won't pick out means cast again (or the mouse).
    local want
    if pole and not SoftTarget(channeling) then
        if not channeling then
            want = "cast"
        elseif GetTime() - (castAt or 0) >= SETTLE then
            want = ns.db.recast and "cast" or "mouseover"
        end
    end
    Arm(want, force)
end

local function WarnFar()
    local db = ns.db
    if not (db.warnFar and channeling and poleOn) or SoftTarget(true) then return end
    -- On screen rather than in chat: this can come in combat.
    UIErrorsFrame:AddMessage(db.recast and "Bobber out of reach: press Interact to cast again"
        or "Bobber out of reach: point at it with the mouse and press Interact", 1, 0.82, 0.3, 1)
    if db.warnSound then PlaySound(SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959, "Master") end
end

local function IsFishing(spellID)
    if issecret(spellID) or not spellID then return false end
    return FISHING_RANKS[spellID] or C_Spell.GetSpellName(spellID) == FishingName()
end

local function UpdateSoon() C_Timer.After(0.3, Update) end -- soft targets settle a moment after a change

events:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_REGEN_DISABLED" then
        -- The last moment the keys can be handed back before combat locks them.
        ClearOverrideBindings(owner)
        armed = nil
        return
    elseif event == "PLAYER_SOFT_INTERACT_CHANGED" then
        softGUID = select(2, ...)
    elseif event == "LOOT_READY" then
        -- Catches straight into your bags, taken here rather than by setting autoLootDefault: Blizzard's gamepad
        -- bar listens to that CVar and would carry our taint into its interact.
        local autoLooted = ...
        -- (heard only while the pole is on; a mob you skin or kill with it on is left for you)
        local catch = not IsFishingLoot or IsFishingLoot()
        if ns.db.autoLoot and not autoLooted and catch then
            for slot = GetNumLootItems(), 1, -1 do LootSlot(slot) end
        end
        return
    elseif event == "UPDATE_BINDINGS" then
        return Update(true)
    elseif event == "UNIT_SPELLCAST_CHANNEL_START" or event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        if not IsFishing(select(3, ...)) then return end
        channeling = event == "UNIT_SPELLCAST_CHANNEL_START"
        LineCVars(channeling)
        if channeling then
            castAt = GetTime()
            CheckLure()
            C_Timer.After(SETTLE + 0.05, function()
                Update()
                WarnFar()
            end)
        end
    end
    Update()
    UpdateSoon()
end)

-- At login, once the host's settings are in place (ns.db).
function ns.Start()
    for _, event in ipairs({ "PLAYER_EQUIPMENT_CHANGED", "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED",
        "PLAYER_ENTERING_WORLD", "UPDATE_BINDINGS", "SPELLS_CHANGED" }) do
        pcall(events.RegisterEvent, events, event)
    end
    events:RegisterUnitEvent("UNIT_SPELLCAST_CHANNEL_START", "player")
    events:RegisterUnitEvent("UNIT_SPELLCAST_CHANNEL_STOP", "player")
    Update()
end

-- Switched off (Kit's part): the keys Interact again, the game settings given back, nothing listened to.
function ns.Stop()
    events:UnregisterAllEvents()
    Arm(nil)
    poleOn, channeling, softGUID = nil, nil, nil
    PoleCVars(false)
    LineCVars(false)
end

-- A setting changed: the game settings asked for follow (the reach, the louder splash), and the keys.
function ns.Changed()
    if poleOn then PoleCVars(true) end
    if channeling then LineCVars(true) end
    Update(true)
end

local DOES = {
    cast = "the key casts (with the line out: the bobber isn't picked out, so it casts again)",
    mouseover = "line out, bobber not picked out: the key clicks what's under the mouse",
}

local function CVarNow(name)
    local ok, value = pcall(C_CVar.GetCVar, name)
    return tostring(ok and value)
end

-- /fish status: what the key does right now, and why, and what the game took for its soft targeting (it may hold
-- the reach below what was asked).
function ns.Status()
    local keys = InteractKeys()
    ns.Print(string.format("%s; pole %s; fishing %s; Interact on %s; %s; something to interact with: %s.",
        ns.db.enabled and "on" or "off", HasPole() and "on" or "off", KnowsFishing() and "known" or "not known",
        #keys > 0 and table.concat(keys, ", ") or "no key",
        DOES[armed] or (channeling and "line out: the key clicks the bobber" or "the key interacts"),
        SoftTarget() and "yes" or "no"))
    ns.Print(string.format("reach asked %d, the game has %s; arc %s; reach as a hard limit: %s.", ns.db.range,
        CVarNow("SoftTargetInteractRange"), CVarNow("SoftTargetInteractArc"), CVarNow("SoftTargetInteractRangeIsHard")))
end
