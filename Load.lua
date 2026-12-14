local ADDON, ns = ...

-- FrogFish's own loading, settings and slash command (Config.lua is its settings page). Fishing.lua is shared with
-- Kit's fish part, which has its own Part.lua in this one's place (Fishing.lua lists what a host gives).

ns.Print = FrogLib.Util.Printer("FrogFish", "4fb0d8")

-- The game settings it changes are FrogLib's CVar's to keep and put back: "FrogFish:fish" (layer 20) while the pole's
-- on, "FrogFish:fishline" (30) while the line's out.
function ns.WantCVars(key, priority, values)
    FrogLib.CVar.Want("FrogFish:" .. key, priority, values)
end

local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
loader:RegisterEvent("PLAYER_LOGIN")
loader:SetScript("OnEvent", function(self, event, name)
    if event == "ADDON_LOADED" then
        if name ~= ADDON then return end
        local fresh = FrogFishDB == nil -- a new install: no What's new
        FrogFishDB = FrogFishDB or {}
        local db = FrogFishDB
        -- 0.2: the reach goes to the most the game takes, for anyone still on the old default.
        if not db.v2 then
            if db.range == 30 then db.range = nil end
            db.v2 = true
        end
        FrogLib.Util.CopyDefaults(ns.defaults, db)
        -- Game settings as they were before FrogLib's CVar changed them, so they come back even after a crash:
        -- { [cvar] = yours }.
        db.cvars = db.cvars or {}
        ns.db = db
        -- 0.1's own record of what it changed ({ [group] = { [cvar] = original } }): put back.
        if type(db.saved) == "table" then
            for _, group in pairs(db.saved) do
                for cvar, value in pairs(group) do pcall(SetCVar, cvar, value) end
            end
            db.saved = nil
        end
        -- Anything left changed by the last session (a crash, a logout with the line out) goes back first.
        FrogLib.CVar.Register("FrogFish", db.cvars)
        FrogLib.News.Add(ADDON, ns.news, db, fresh, "/fish")
    else
        self:UnregisterAllEvents()
        ns.Start()
    end
end)

SLASH_FROGFISH1 = "/fish"
SLASH_FROGFISH2 = "/frogfish"
SlashCmdList.FROGFISH = function(text)
    local command = strtrim(text or ""):lower()
    if command == "on" or command == "off" then
        ns.db.enabled = command == "on"
        ns.Changed()
        ns.Print(ns.db.enabled and "one-key fishing on." or "one-key fishing off.")
    elseif command == "status" then
        ns.Status()
    else
        ns.ToggleConfig()
    end
end

function FrogFish_OnCompartmentClick() ns.ToggleConfig() end
