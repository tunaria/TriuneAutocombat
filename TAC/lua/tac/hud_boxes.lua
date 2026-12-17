---@diagnostic disable: undefined-global, undefined-field
-- ============================================================================
-- TAC/lua/tac/hud_boxes.lua — Box Status
-- ============================================================================
-- One row per boxed character: name (click another box to foreground,
-- right-click for run/pause, nav, come to me, invite, DZAdd, TAdd), zone, level, XP, AA XP,
-- unspent AA, HP, mana, the compact-window status line, mode/submode, and
-- combat style. This character is read locally. Everyone else comes from
-- the Box Network heartbeat, plus a hud_boxes:vitals message this plugin
-- broadcasts. That message carries the status sentence, combat style, exp,
-- AA exp, unspent AA, level, HP, and mana, so triune.lua and boxnet.lua stay
-- unchanged. The send runs from the overlay frame, which still draws while a
-- cast or memorize has the main loop inside mq.delay.
-- ============================================================================

local plugin = {
    id                 = 'hud_boxes',
    name               = 'Box Status',
    version            = '1.1.4',
    author             = 'Triune',
    uses               = { boxnet = 'other boxes\' vitals, status line, and run/pause' },
    description        = 'A roster of your boxes: zone, level, exp, AA exp, HP, mana, what each one is doing, mode, style, and run/pause. Click another box\'s name to foreground that client.',
    defaultEnabled     = true,
    tickInterval       = 0.25,
    runOutOfCombatOnly = false,
    hasThread          = false,
    window             = {
        label = 'Boxes',
        tooltip = 'Status of every boxed character.',
        flag = 'show_box_status',
        key = 'box_status',
        lockFlag = 'bs_lock',
        desc = 'Box roster: zone, level, exp, HP, and what each character is doing',
        headerButton = true,
        order = 26,
    },
}

local core = nil
-- The character this window belongs to. Distinct from green (in zone) and red (elsewhere).
local SELF_NAME = { 1.0, 0.92, 0.25, 1 }
local REFRESH_INTERVAL = 0.25
local VITALS_KIND = 'hud_boxes:vitals'
local VITALS_INTERVAL = 1
local VITALS_FRESH_SEC = 3
-- Box Network drops a peer after about 5s without a message. Memorize and
-- cast call mq.delay on the main loop, so the heartbeat stops for the whole
-- spell. The vitals send below does not: the overlay frame still runs.
-- Keep the last row while that character is still in this zone, still in
-- the group, or still in the raid. Once none of those are true, keep the
-- row briefly for a zone load, then drop it.
local ABSENT_HOLD_SEC = 90
local lastRefreshAt = 0
local lastVitalsAt = 0
local rows = {}
local boxnetReady = false
local vitalsByName = {}
local heldPeers = {}
local unsubscribeVitals = nil
local ensureVitalsSubscription
local publishVitals
local statusText

function plugin.onInit(coreApi)
    core = coreApi
    lastRefreshAt = 0
    lastVitalsAt = 0
    rows = {}
    vitalsByName = {}
    heldPeers = {}
    unsubscribeVitals = nil
    local ctrl = core and core.ctrl
    if ctrl then
        if ctrl.show_box_status == nil then ctrl.show_box_status = false end
        if ctrl.bs_lock == nil then ctrl.bs_lock = false end
        if ctrl.bs_alpha == nil then ctrl.bs_alpha = 0.92 end
        if ctrl.bs_zone_only == nil then ctrl.bs_zone_only = false end
        if ctrl.bs_group_only == nil then ctrl.bs_group_only = false end
    end
    ensureVitalsSubscription()
end

function plugin.onDestroy()
    if unsubscribeVitals then
        pcall(unsubscribeVitals)
        unsubscribeVitals = nil
    end
    rows = {}
    vitalsByName = {}
    heldPeers = {}
    lastRefreshAt = 0
    lastVitalsAt = 0
end

local function drawCheck(ImGui, id, key, label, tip)
    local ctrl = core.ctrl
    if not ctrl or not ImGui then return end
    local on = ctrl[key] == true
    local newOn = ImGui.Checkbox(label .. '##' .. id, on)
    if newOn ~= on then
        ctrl[key] = newOn
        if core.saveLoadout then core.saveLoadout(true) end
    end
    if ImGui.IsItemHovered() and core.setTooltip then
        core.setTooltip(tip)
    end
end

local function drawFilters(ImGui, id)
    drawCheck(ImGui, id .. 'Zone', 'bs_zone_only', 'Only this zone',
        'Checked: list only characters in your zone. Unchecked: list every box. Green is in this zone, red is not.')
    ImGui.SameLine()
    drawCheck(ImGui, id .. 'Group', 'bs_group_only', 'Only my group',
        'Checked: list only characters in your group. You stay on the list. Works together with Only this zone.')
end

function plugin.onDrawSettings()
    if not core then return end
    if core.drawWindowScaleControl then
        core.drawWindowScaleControl('box_status', 'Scale', core.px(130))
    end
    local ImGui = core.ImGui
    if ImGui then
        drawFilters(ImGui, 'settings')
        ImGui.TextWrapped('Your own name is yellow. Green names are in this zone. Red names are somewhere else. The Zone column is the zone each character is in. A shaded row is paused. Click another box\'s name to foreground that client. The box you are already on is left alone. Right-click a name to run or pause, and for nav, come to me, group or raid invite, DZAdd, and TAdd. Unspent is AA points still in the bank. Other boxes show exp, AA exp, unspent AA, combat style, and the status sentence while they are running Boxes. A cast or memorize keeps sending those. A box that goes quiet stays on the list and the status dims. The row stays while that character is still in this zone, your group, or your raid. After they are gone, the row stays about 90 seconds, then drops.')
    end
end

local function safeName(name)
    return type(name) == 'string' and name:match('^%a[%w_]*$') ~= nil
end

local function modeLabel(mode, sub)
    mode = type(mode) == 'string' and mode or ''
    sub = type(sub) == 'string' and sub or ''
    if mode == '' then return '-' end
    if mode == 'Manual' or sub == '' then return mode end
    return mode .. '/' .. sub
end

local function peerStatus(hb)
    if type(hb.activity) == 'string' and hb.activity ~= '' then return hb.activity end
    if hb.running == false then return 'Paused' end
    if type(hb.casting) == 'string' and hb.casting ~= '' and hb.casting ~= 'NULL' then
        return 'Casting ' .. hb.casting
    end
    if hb.combat == true then return 'In combat' end
    if hb.pull == 'TO_MOB' then return 'Pulling' end
    if hb.pull == 'TO_CAMP' then return 'Bringing the pull to camp' end
    if hb.mode == 'Puller' then return 'Looking for a pull' end
    if hb.mode == 'Assist' then return 'Waiting on the Main Assist' end
    return 'Idle'
end

local function num(v)
    local n = tonumber(v)
    if not n then return nil end
    return n
end

local function clampPct(v)
    local n = tonumber(v)
    if not n or n ~= n or n < 0 or n > 100 then return nil end
    return n
end

local function clampPoints(v)
    local n = tonumber(v)
    if not n or n ~= n or n < 0 or n > 10000000 then return nil end
    return math.floor(n + 0.5)
end

local function cleanStyle(v)
    if type(v) ~= 'string' or v == '' or #v > 24 then return nil end
    return v
end

local function cleanActivity(v)
    if type(v) ~= 'string' or v == '' then return nil end
    if #v > 160 then return v:sub(1, 160) end
    return v
end

local function modeUsesCamp(ctrl)
    if not ctrl then return false end
    if ctrl.mode == 'Manual' then return true end
    return (ctrl.mode == 'Puller' or ctrl.mode == 'Assist') and ctrl.submode == 'Camp'
end

local function spawnName(id)
    if (tonumber(id) or 0) <= 0 or not core or not core.mq then return nil end
    local nm = nil
    pcall(function()
        local s = core.mq.TLO.Spawn(id)
        if s and s() then nm = s.CleanName() end
    end)
    if type(nm) ~= 'string' or nm == '' or nm == 'NULL' then return nil end
    return nm
end

-- Same decision order as UI.miniActivity in triune.lua, text only. That
-- function is not on the plugin API. A later change to the compact line
-- will not show here until this copy is updated.
local function localActivity()
    local ctrl = core and core.ctrl
    local rt = core and core.runtime
    local mq = core and core.mq
    if not ctrl then return '' end
    if ctrl.running ~= true then return 'Paused' end
    if rt and rt.medBreakActive then return 'Med break - resting' end
    if rt and rt.pullHpRest then
        return string.format('Resting - HP below %d%%', tonumber(ctrl.pull_min_hp_pct) or 0)
    end
    if ctrl.mode == 'Puller' and rt then
        if rt.pullState == 'TO_MOB' then
            return 'Pulling ' .. (spawnName(rt.pullTargetId) or 'a mob')
        elseif rt.pullState == 'TO_CAMP' then
            return 'Bringing ' .. (spawnName(rt.pullTargetId) or 'the pull') .. ' to camp'
        end
    end
    local tId, tName = 0, nil
    local attacking = false
    if mq then
        pcall(function()
            local t = mq.TLO.Target
            if t and t() and (t.ID() or 0) > 0 then
                tId = t.ID() or 0
                tName = t.CleanName()
            end
        end)
        pcall(function() attacking = (mq.TLO.Me.Combat() == true) end)
    end
    local hostile = false
    if tId > 0 and rt and type(rt.isHostileTarget) == 'function' then
        local ok, yes = pcall(rt.isHostileTarget, tId)
        hostile = ok and yes == true
    end
    if tId > 0 and (attacking or (rt and rt.pullState == 'FIGHTING')) and hostile then
        return 'Fighting ' .. tostring(tName or 'target')
    end
    if rt and type(rt.hasActualNPCXtarget) == 'function' then
        local ok, yes = pcall(rt.hasActualNPCXtarget)
        if ok and yes == true then return 'In combat' end
    end
    local casting = nil
    if mq then
        pcall(function() casting = mq.TLO.Me.Casting.Name() end)
    end
    if type(casting) == 'string' and casting ~= '' and casting ~= 'NULL' then
        return 'Casting ' .. casting
    end
    local navActive = false
    if mq then
        pcall(function() navActive = (mq.TLO.Navigation.Active() == true) end)
    end
    if navActive then
        if ctrl.mode == 'Puller' and ctrl.submode == 'Hunt' then return 'Roaming for a target' end
        if ctrl.mode == 'Assist' and ctrl.submode == 'Chase' then return 'Following the Main Assist' end
        if ctrl.camp_loc and modeUsesCamp(ctrl) then return 'Returning to camp' end
        return 'Moving'
    end
    if ctrl.mode == 'Assist' then return 'Waiting on the Main Assist' end
    if ctrl.mode == 'Puller' then return 'Looking for a pull' end
    return 'Idle - waiting for a target'
end

statusText = function()
    local rt = core and core.runtime
    if rt and type(rt.activityLine) == 'function' then
        local ok, text = pcall(rt.activityLine)
        text = ok and cleanActivity(text) or nil
        if text then return text end
    end
    return localActivity()
end

local function selfRow()
    local mq = core.mq
    local ctrl = core.ctrl
    local name, level, exp, aa, aas, hp, mp = '', 0, 0, 0, nil, 0, 0
    local zone, zoneName = '', ''
    pcall(function()
        name = mq.TLO.Me.CleanName() or ''
        level = tonumber(mq.TLO.Me.Level()) or 0
        exp = tonumber(mq.TLO.Me.PctExp()) or 0
        aa = tonumber(mq.TLO.Me.PctAAExp()) or 0
        aas = tonumber(mq.TLO.Me.AAPoints())
        hp = tonumber(mq.TLO.Me.PctHPs()) or 0
        mp = tonumber(mq.TLO.Me.PctMana()) or 0
        zone = mq.TLO.Zone.ShortName() or ''
        zoneName = mq.TLO.Zone.Name() or ''
    end)
    if zone == 'NULL' then zone = '' end
    if zoneName == '' or zoneName == 'NULL' then zoneName = zone end
    local status = statusText()
    if status == '' then status = (ctrl.running == true) and 'Idle' or 'Paused' end
    return {
        name = name ~= '' and name or 'Me',
        self = true,
        here = true,
        grouped = true,
        zone = zone,
        zoneName = zoneName,
        level = level,
        exp = exp,
        aa = aa,
        aas = aas,
        hp = hp,
        mp = mp,
        status = status,
        mode = modeLabel(ctrl.mode, ctrl.submode),
        style = ctrl.combat_style or 'Melee',
        running = ctrl.running == true,
        stale = false,
    }
end

-- Heartbeats carry the short name (and sometimes the zone id). The long
-- name comes from the client's zone list and does not change, so a hit is
-- kept. A miss is not cached, so the next refresh can try again.
local zoneLongCache = {}

local function cleanZone(text)
    if type(text) ~= 'string' or text == '' or text == 'NULL' or text == 'nil' then return '' end
    return text
end

local function zoneLongName(shortName, zoneId)
    shortName = cleanZone(shortName)
    zoneId = tonumber(zoneId)
    if zoneId and zoneId <= 0 then zoneId = nil end
    if shortName == '' and not zoneId then return '' end
    local key = zoneId and ('id:' .. tostring(zoneId)) or shortName:lower()
    local hit = zoneLongCache[key]
    if hit then return hit end
    local longName = ''
    local mq = core and core.mq
    if mq then
        pcall(function()
            local z = zoneId and mq.TLO.Zone(zoneId) or mq.TLO.Zone(shortName)
            if z then
                local n = z.Name()
                if type(n) == 'string' then longName = n end
            end
        end)
    end
    longName = cleanZone(longName)
    if longName ~= '' then
        zoneLongCache[key] = longName
        return longName
    end
    return shortName
end

-- Same clock the Box Network stamps on heartbeatAt (mq.gettime, in seconds).
local function nowSec()
    local mq = core and core.mq
    if mq and mq.gettime then
        local ok, ms = pcall(mq.gettime)
        if ok and type(ms) == 'number' then return ms / 1000 end
    end
    return os.clock()
end

local function onVitals(data, sender)
    if type(data) ~= 'table' then return end
    local name = sender and sender.character
    if type(name) ~= 'string' or name == '' then
        name = type(data.name) == 'string' and data.name or ''
    end
    if name == '' then return end
    vitalsByName[name:lower()] = {
        activity = cleanActivity(data.activity),
        style = cleanStyle(data.style),
        exp = clampPct(data.exp),
        aa = clampPct(data.aaexp),
        aas = clampPoints(data.aapoints),
        hp = clampPct(data.hp),
        mp = clampPct(data.mana),
        level = clampPoints(data.level),
        at = nowSec(),
    }
end

ensureVitalsSubscription = function()
    if unsubscribeVitals then return true end
    local bn = core and core.boxnet
    if not bn or type(bn.subscribe) ~= 'function' then return false end
    unsubscribeVitals = bn.subscribe(VITALS_KIND, onVitals)
    return true
end

local function myVitals()
    local mq = core and core.mq
    local ctrl = core and core.ctrl
    local exp, aa, aas, hp, mp, level = nil, nil, nil, nil, nil, nil
    if mq then
        pcall(function()
            exp = tonumber(mq.TLO.Me.PctExp())
            aa = tonumber(mq.TLO.Me.PctAAExp())
            aas = tonumber(mq.TLO.Me.AAPoints())
            hp = tonumber(mq.TLO.Me.PctHPs())
            mp = tonumber(mq.TLO.Me.PctMana())
            level = tonumber(mq.TLO.Me.Level())
        end)
    end
    local payload = {
        name = '',
        activity = cleanActivity(statusText()) or '',
        style = cleanStyle((ctrl and ctrl.combat_style) or 'Melee') or 'Melee',
    }
    pcall(function()
        if mq then payload.name = tostring(mq.TLO.Me.CleanName() or '') end
    end)
    if payload.name == 'NULL' then payload.name = '' end
    exp = clampPct(exp)
    aa = clampPct(aa)
    aas = clampPoints(aas)
    hp = clampPct(hp)
    mp = clampPct(mp)
    level = clampPoints(level)
    if exp then payload.exp = exp end
    if aa then payload.aaexp = aa end
    if aas then payload.aapoints = aas end
    if hp then payload.hp = hp end
    if mp then payload.mana = mp end
    if level then payload.level = level end
    return payload
end

-- Overlay frames call this, including while the main loop is inside mq.delay.
-- A number stays on the row only when this message is still fresh.
local function applyVitals(row, extra)
    if not extra then return false end
    if extra.activity then row.status = extra.activity end
    if extra.style then row.style = extra.style end
    if extra.exp then row.exp = extra.exp end
    if extra.aa then row.aa = extra.aa end
    if extra.aas then row.aas = extra.aas end
    if extra.hp then row.hp = extra.hp end
    if extra.mp then row.mp = extra.mp end
    if extra.level then row.level = extra.level end
    return true
end

publishVitals = function(now)
    local bn = core and core.boxnet
    if not bn or type(bn.broadcast) ~= 'function' then return end
    if bn.available and bn.available() ~= true then return end
    if (now - lastVitalsAt) < VITALS_INTERVAL then return end
    lastVitalsAt = now
    bn.broadcast(VITALS_KIND, myVitals())
end

local function freshVitals(name, now)
    local extra = vitalsByName[name:lower()]
    if not extra or not extra.at or (now - extra.at) > VITALS_FRESH_SEC then return nil end
    return extra
end

-- Distance from this character. Nil for yourself, and for anyone who is not
-- in the zone (their spawn is not here to measure).
local function distanceTo(name)
    local dist = nil
    pcall(function()
        local sp = core.mq.TLO.Spawn('pc =' .. name)
        if sp and sp() and (sp.ID() or 0) > 0 then
            dist = tonumber(sp.Distance())
        end
    end)
    return dist
end

local function inMyGroup(name)
    local bn = core.boxnet
    if bn and type(bn.isGroupMember) == 'function' then
        local ok, yes = pcall(bn.isGroupMember, name)
        if ok then return yes == true end
    end
    local yes = false
    pcall(function()
        local m = core.mq.TLO.Group.Member(name)
        yes = m ~= nil and m() ~= nil and (m.ID() or 0) > 0
    end)
    return yes
end

-- Name match for a group or raid member. A dead character stays on the window.
local function memberIs(m, name)
    if not m or not m() then return false end
    local n = m.Name()
    if type(n) ~= 'string' or n == '' or n == 'NULL' then return false end
    return n:lower() == name:lower()
end

-- True when the group or raid window still lists this character, including a
-- member who is in another zone (their spawn id is 0 there). Nil when the
-- window could not be read. False only after a real miss.
local function listedWithUs(bucket, name, limit)
    if not bucket then return nil end
    local found, read = false, false
    local function consider(m)
        local ok, yes = pcall(memberIs, m, name)
        if not ok then return end
        read = true
        if yes then found = true end
    end
    local okName, named = pcall(function() return bucket.Member(name) end)
    if okName then consider(named) end
    if found then return true end
    local okCount, n = pcall(function() return tonumber(bucket.Members()) or 0 end)
    if okCount then
        if n < 0 then n = 0 end
        if n > limit then n = limit end
        for i = 1, n do
            local okSlot, slot = pcall(function() return bucket.Member(i) end)
            if okSlot then consider(slot) end
            if found then return true end
        end
    end
    if read or okCount then return false end
    return nil
end

local function stillWithUs(name)
    if not safeName(name) or not core or not core.mq then return nil end
    local grouped = listedWithUs(core.mq.TLO.Group, name, 5)
    if grouped == true then return true end
    local raided = listedWithUs(core.mq.TLO.Raid, name, 72)
    if raided == true then return true end
    if grouped == nil and raided == nil then return nil end
    return false
end

-- 'pc' or 'corpse' when that body is in this zone, 'none' when it is not,
-- 'unread' when the spawn query failed. A failed read must not look like a logout.
local function bodyHere(name)
    if not safeName(name) or not core or not core.mq then return 'unread' end
    local where, hp, dist = 'none', nil, nil
    local ok = pcall(function()
        local function take(query, kind)
            local sp = core.mq.TLO.Spawn(query)
            if not sp or not sp() or (sp.ID() or 0) <= 0 then return false end
            local n = sp.CleanName()
            if type(n) ~= 'string' then return false end
            local got, want = n:lower(), name:lower()
            if got ~= want and got ~= want .. "'s corpse" then return false end
            where = kind
            hp = tonumber(sp.PctHPs())
            dist = tonumber(sp.Distance())
            return true
        end
        if take('pc =' .. name, 'pc') then return end
        take('pccorpse =' .. name, 'corpse')
    end)
    if not ok then return 'unread' end
    return where, hp, dist
end

-- Box Network has dropped this character. Refresh what we can see locally and
-- say whether the row should stay without a timeout.
local function applyQuietRow(row)
    local name = row.name
    local withUs = stillWithUs(name)
    local where, hp, dist = bodyHere(name)
    if withUs == true then
        row.grouped = true
    elseif withUs == false then
        row.grouped = false
    end
    if where == 'pc' then
        row.here = true
        row.dist = dist
        if hp then row.hp = hp end
        return true
    end
    if where == 'corpse' then
        row.here = true
        row.dist = dist
        row.hp = 0
        return true
    end
    if where == 'unread' then return true end
    if withUs == true then
        row.here = false
        row.dist = nil
        return true
    end
    row.here = false
    row.dist = nil
    return false
end

local function refresh(force)
    if not core or not core.mq or not core.ctrl then return end
    local now = nowSec()
    if not force and (now - lastRefreshAt) < REFRESH_INTERVAL then return end
    lastRefreshAt = now

    local out = { selfRow() }
    local me = out[1].name:lower()
    local myZone = ''
    pcall(function() myZone = tostring(core.mq.TLO.Zone.ShortName() or '') end)
    if myZone == 'NULL' then myZone = '' end
    local myZoneKey = myZone:lower()
    boxnetReady = false
    local bn = core.boxnet
    if bn and type(bn.peers) == 'function' then
        local ok, peers = pcall(bn.peers)
        if ok and type(peers) == 'table' then
            boxnetReady = bn.available == nil or bn.available() == true
            local t = nowSec()
            for key, extra in pairs(vitalsByName) do
                if not extra.at or (t - extra.at) > 30 then vitalsByName[key] = nil end
            end
            for _, p in ipairs(peers) do
                local hb = p.hb or {}
                local pname = tostring(p.name or '')
                local key = pname:lower()
                if pname ~= '' and key ~= me then
                    local age = p.heartbeatAt and (t - p.heartbeatAt) or 99
                    local zone = type(hb.zone) == 'string' and hb.zone or ''
                    if zone == 'NULL' then zone = '' end
                    local here = zone ~= '' and myZoneKey ~= '' and zone:lower() == myZoneKey
                    local extra = freshVitals(pname, t)
                    local zoneId = tonumber(hb.zoneId)
                    local row = {
                        name = pname,
                        self = false,
                        here = here,
                        dist = here and distanceTo(pname) or nil,
                        zone = zone,
                        zoneId = zoneId,
                        zoneName = zoneLongName(zone, zoneId),
                        grouped = inMyGroup(pname),
                        level = num(hb.level) or 0,
                        exp = num(hb.exp),
                        aa = num(hb.aaexp),
                        aas = num(hb.aapoints),
                        hp = num(hb.hp) or 0,
                        mp = num(hb.mana) or 0,
                        status = cleanActivity(hb.activity) or peerStatus(hb),
                        mode = modeLabel(hb.mode, hb.submode),
                        style = cleanStyle(hb.style) or '-',
                        running = hb.running == true,
                        stale = extra == nil and age > 3,
                    }
                    if applyVitals(row, extra) then row.stale = false end
                    out[#out + 1] = row
                    heldPeers[key] = { row = row, at = t }
                end
            end
        end
    end
    local seen = {}
    for i = 2, #out do seen[out[i].name:lower()] = true end
    for key, held in pairs(heldPeers) do
        if key == me or type(held) ~= 'table' or type(held.row) ~= 'table' then
            heldPeers[key] = nil
        elseif not seen[key] then
            local row = held.row
            local keep = applyQuietRow(row)
            local heard = applyVitals(row, freshVitals(row.name, now))
            row.stale = not heard
            if keep or heard then
                held.missingAt = nil
                held.at = now
                out[#out + 1] = row
            else
                if not held.missingAt then held.missingAt = now end
                if (now - held.missingAt) <= ABSENT_HOLD_SEC then
                    out[#out + 1] = row
                else
                    heldPeers[key] = nil
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
    rows = out
end

function plugin.onTick()
    local now = nowSec()
    ensureVitalsSubscription()
    publishVitals(now)
    refresh(false)
end

-- nil when the TLO cannot be read. True means this client is the one in front.
local function thisClientForeground()
    local fg = nil
    local mq = core and core.mq
    if not mq then return nil end
    pcall(function()
        local v = mq.TLO.MacroQuest.Foreground()
        if v == true or v == false then fg = v end
    end)
    return fg
end

local function foreground(name, isSelf)
    local mq = core.mq
    -- Clicking the box you are already on must not steal focus again.
    if isSelf and thisClientForeground() ~= false then return end
    if isSelf then
        core.defer('box status foreground', function() mq.cmd('/foreground') end)
        return
    end
    if not safeName(name) then return end
    local bn = core.boxnet
    if bn and type(bn.command) == 'function' then
        local ok = bn.command(name, '/foreground')
        if ok then return end
    end
    core.defer('box status foreground', function() mq.cmdf('/bct %s //foreground', name) end)
end

local function myCleanName()
    local name = ''
    pcall(function() name = tostring(core.mq.TLO.Me.CleanName() or '') end)
    if name == '' or name == 'NULL' then return nil end
    return name
end

-- Commands from the name menu. Nav and the invites run on this client.
-- Come to me is sent to that box (/ac cometo), same as the Group window.
local function localCmd(label, line)
    core.defer(label, function()
        if core.mq then core.mq.cmd(line) end
    end)
end

local function navTo(name)
    if not safeName(name) then return end
    core.defer('box status nav', function()
        local mq = core.mq
        if not mq then return end
        local found = false
        pcall(function()
            local sp = mq.TLO.Spawn('pc =' .. name)
            found = sp and sp() and (sp.ID() or 0) > 0
        end)
        if found then
            mq.cmdf('/nav spawn pc =%s', name)
            return
        end
        pcall(function()
            local sp = mq.TLO.Spawn('pccorpse ="' .. name .. '\'s Corpse"')
            found = sp and sp() and (sp.ID() or 0) > 0
        end)
        if found then
            mq.cmdf('/nav spawn pccorpse ="%s\'s Corpse"', name)
            return
        end
        print('\ay[Triune]\ax Cannot nav to ' .. name .. ': not in this zone.')
    end)
end

local function comeToMe(name)
    if not safeName(name) then return end
    local me = myCleanName()
    if not me then
        print('\ay[Triune]\ax Come to me skipped: your name is unknown.')
        return
    end
    local bn = core.boxnet
    if bn and type(bn.command) == 'function' then
        local ok, sent = pcall(bn.command, name, 'cometo ' .. me)
        if ok and sent then return end
    end
    local id = 0
    pcall(function() id = tonumber(core.mq.TLO.Me.ID()) or 0 end)
    if id > 0 then
        core.defer('box status come', function()
            core.mq.cmdf('/bct %s //nav id %d', name, id)
        end)
        return
    end
    print('\ay[Triune]\ax Could not tell ' .. name .. ' to come here.')
end

local function setRunning(name, isSelf, enable)
    if isSelf then
        core.defer('box status run', function()
            local rt = core.runtime
            if rt and type(rt.setRunning) == 'function' then rt.setRunning(enable) end
        end)
        return
    end
    if not safeName(name) then return end
    local bn = core.boxnet
    if bn and type(bn.command) == 'function' then
        bn.command(name, enable and 'run' or 'pause')
    end
end

local function nameMenu(ImGui, row)
    if not ImGui.BeginPopupContextItem('##bsNameMenu' .. row.name) then return end
    if not row.self then
        if ImGui.MenuItem('Nav To##bsNav' .. row.name) then navTo(row.name) end
        if ImGui.IsItemHovered() then
            core.setTooltip('Navigate this character to ' .. row.name .. ' (/nav).')
        end
        if ImGui.MenuItem('Come To Me##bsCome' .. row.name) then comeToMe(row.name) end
        if ImGui.IsItemHovered() then
            core.setTooltip('Tell ' .. row.name .. ' to navigate to you.')
        end
        ImGui.Separator()
        if ImGui.MenuItem('Group Invite##bsGinv' .. row.name) then
            localCmd('box status invite', '/invite ' .. row.name)
        end
        if ImGui.IsItemHovered() then core.setTooltip('/invite ' .. row.name) end
        if ImGui.MenuItem('Raid Invite##bsRinv' .. row.name) then
            localCmd('box status raidinvite', '/raidinvite ' .. row.name)
        end
        if ImGui.IsItemHovered() then core.setTooltip('/raidinvite ' .. row.name) end
        if ImGui.MenuItem('DZAdd##bsDz' .. row.name) then
            localCmd('box status dzadd', '/dzadd ' .. row.name)
        end
        if ImGui.IsItemHovered() then core.setTooltip('/dzadd ' .. row.name) end
        if ImGui.MenuItem('TAdd##bsTadd' .. row.name) then
            localCmd('box status taskadd', '/taskadd ' .. row.name)
        end
        if ImGui.IsItemHovered() then core.setTooltip('/taskadd ' .. row.name) end
        ImGui.Separator()
    end
    local runLabel = (row.running and 'Pause' or 'Run') .. '##bsRun' .. row.name
    if ImGui.MenuItem(runLabel) then
        setRunning(row.name, row.self, not row.running)
    end
    if ImGui.IsItemHovered() then
        core.setTooltip(row.running and 'Pause Triune on this character.' or 'Run Triune on this character.')
    end
    ImGui.EndPopup()
end

local function paintPct(ImGui, n, whole, color)
    if n == nil then
        local m = core.colors.MUTED
        ImGui.TextColored(m[1], m[2], m[3], m[4], '-')
        return
    end
    local text = whole and string.format('%d%%', math.floor(n + 0.5)) or string.format('%.1f%%', n)
    if color then
        ImGui.TextColored(color[1], color[2], color[3], color[4], text)
    else
        ImGui.Text(text)
    end
end

-- Same bands on exp, AA exp, HP, and mana: red under 35, yellow under 70, green at 70 and up.
local function pctColor(pct)
    local c = core.colors
    if pct < 35 then return c.ERR end
    if pct < 70 then return c.WARN end
    return c.GOOD
end

function plugin.onDrawUI()
    -- The main loop is yielded for the whole cast or memorize. This overlay
    -- callback still runs, and it does not yield, so the roster send does too.
    pcall(publishVitals, nowSec())
    if not core or not core.ImGui or not core.ctrl then return end
    local ImGui = core.ImGui
    local ctrl = core.ctrl
    if not ctrl.show_box_status then return end

    core.pushTheme()
    if ctrl.bs_alpha and core.windowBgAlpha then
        ImGui.SetNextWindowBgAlpha(core.windowBgAlpha('box_status', ctrl.bs_alpha))
    end
    ImGui.SetNextWindowSize(core.px(920), core.px(260), ImGuiCond.FirstUseEver)

    local winFlags = 0
    if ctrl.bs_lock then
        winFlags = bit.bor(ImGuiWindowFlags.NoMove, ImGuiWindowFlags.NoResize)
    end

    core.preBeginWindow('box_status')
    ImGui.PushStyleVar(ImGuiStyleVar.WindowPadding, core.px(6), core.px(6))
    ImGui.PushStyleVar(ImGuiStyleVar.ItemSpacing, core.px(4), core.px(3))
    ImGui.PushStyleVar(ImGuiStyleVar.FramePadding, core.px(4), core.px(2))

    local show
    ctrl.show_box_status, show = ImGui.Begin('Box Status v' .. (core.VERSION or '') .. '###triuneBoxStatus', ctrl.show_box_status, core.windowFlags and core.windowFlags('box_status', winFlags) or winFlags)
    if not ctrl.show_box_status then
        if core.preEndWindow then core.preEndWindow('box_status', true) end
        ImGui.End()
        ImGui.PopStyleVar(3)
        core.popTheme()
        return
    end

    if show then
        if core.postBeginWindow then core.postBeginWindow('box_status') end
        if ImGui.BeginPopupContextWindow('##boxStatusMenu') then
            if core.applyWindowScale then core.applyWindowScale('box_status') end
            if core.drawWindowMenuItems then
                core.drawWindowMenuItems('box_status', { header = false, lock = false, scale = false, layout = false, close = false })
                ImGui.Separator()
            end
            local locked = ImGui.Checkbox('Lock window##bsLock', ctrl.bs_lock == true)
            if locked ~= (ctrl.bs_lock == true) then
                ctrl.bs_lock = locked
                core.saveLoadout(true)
            end
            drawFilters(ImGui, 'menu')
            if core.drawWindowScaleControl then
                core.drawWindowScaleControl('box_status', 'Scale', core.px(130))
            end
            ImGui.EndPopup()
        end

        refresh(false)
        drawFilters(ImGui, 'bar')
        if not boxnetReady and #rows < 2 then
            local m = core.colors.MUTED
            ImGui.TextColored(m[1], m[2], m[3], m[4], 'Box Network is not connected, so only this character is listed.')
        end

        local _, availY = ImGui.GetContentRegionAvail()
        if type(availY) ~= 'number' or availY < core.px(40) then availY = core.px(180) end
        local flags = ImGuiTableFlags.Borders + ImGuiTableFlags.RowBg + ImGuiTableFlags.SizingFixedFit
            + ImGuiTableFlags.Resizable + ImGuiTableFlags.ScrollY
        if ImGui.BeginTable('BoxStatus', 12, flags, ImVec2(0, availY)) then
            ImGui.TableSetupColumn('Name', ImGuiTableColumnFlags.WidthFixed, core.px(110))
            ImGui.TableSetupColumn('Zone', ImGuiTableColumnFlags.WidthFixed, core.px(140))
            ImGui.TableSetupColumn('Dist', ImGuiTableColumnFlags.WidthFixed, core.px(48))
            ImGui.TableSetupColumn('Lvl', ImGuiTableColumnFlags.WidthFixed, core.px(36))
            ImGui.TableSetupColumn('Exp', ImGuiTableColumnFlags.WidthFixed, core.px(52))
            ImGui.TableSetupColumn('AA XP', ImGuiTableColumnFlags.WidthFixed, core.px(52))
            ImGui.TableSetupColumn('Unspent', ImGuiTableColumnFlags.WidthFixed, core.px(62))
            ImGui.TableSetupColumn('HP', ImGuiTableColumnFlags.WidthFixed, core.px(44))
            ImGui.TableSetupColumn('MP', ImGuiTableColumnFlags.WidthFixed, core.px(44))
            ImGui.TableSetupColumn('Status', ImGuiTableColumnFlags.WidthStretch)
            ImGui.TableSetupColumn('Mode', ImGuiTableColumnFlags.WidthFixed, core.px(110))
            ImGui.TableSetupColumn('Style', ImGuiTableColumnFlags.WidthFixed, core.px(64))
            ImGui.TableHeadersRow()

            local muted = core.colors.MUTED
            local zoneOnly = ctrl.bs_zone_only == true
            local groupOnly = ctrl.bs_group_only == true
            for _, row in ipairs(rows) do
                if (not zoneOnly or row.here) and (not groupOnly or row.grouped) then
                ImGui.TableNextRow()
                if not row.running then
                    -- RowBg0 replaces the alternating stripe, so every paused row reads the same.
                    ImGui.TableSetBgColor(ImGuiTableBgTarget.RowBg0, 0.62, 0.18, 0.16, 0.55)
                end
                ImGui.TableSetColumnIndex(0)
                local nameCol = row.self and SELF_NAME or (row.here and core.colors.GOOD or core.colors.ERR)
                ImGui.PushStyleColor(ImGuiCol.Text, nameCol[1], nameCol[2], nameCol[3], nameCol[4])
                local clicked = ImGui.SmallButton(row.name .. '##bsName' .. row.name)
                ImGui.PopStyleColor()
                if clicked then
                    foreground(row.name, row.self)
                end
                if ImGui.IsItemHovered() then
                    local zoneName = type(row.zoneName) == 'string' and row.zoneName ~= '' and row.zoneName
                        or (type(row.zone) == 'string' and row.zone or '')
                    local where = row.here and 'In this zone.' or (zoneName ~= '' and ('In ' .. zoneName .. ', not this zone.') or 'Not in this zone.')
                    local lead
                    if row.self then
                        lead = thisClientForeground() == false and 'Foreground this client. ' or 'This character. '
                    else
                        lead = ('Foreground %s. '):format(row.name)
                    end
                    local extra = row.self and ' Right-click to run or pause.' or ' Right-click for nav, come to me, invites, and run or pause.'
                    local state = row.running and ' Running.' or ' Paused.'
                    local quiet = row.stale and ' No fresh heartbeat. The row stays while they are still in this zone, your group, or your raid.' or ''
                    core.setTooltip(lead .. where .. state .. extra .. quiet)
                end
                nameMenu(ImGui, row)

                ImGui.TableSetColumnIndex(1)
                local shownZone = type(row.zoneName) == 'string' and row.zoneName or ''
                if shownZone == '' then shownZone = type(row.zone) == 'string' and row.zone or '' end
                if shownZone == '' then
                    ImGui.TextColored(muted[1], muted[2], muted[3], muted[4], '-')
                else
                    ImGui.Text(shownZone)
                end
                if ImGui.IsItemHovered() then
                    local shortName = type(row.zone) == 'string' and row.zone or ''
                    local tip = shownZone
                    if shortName ~= '' and shortName:lower() ~= shownZone:lower() then
                        tip = shownZone .. ' (' .. shortName .. ')'
                    end
                    if row.here then
                        tip = tip .. '. In this zone.'
                    elseif shortName ~= '' then
                        tip = tip .. '. Not in this zone.'
                    end
                    core.setTooltip(tip)
                end

                ImGui.TableSetColumnIndex(2)
                if row.dist == nil then
                    ImGui.TextColored(muted[1], muted[2], muted[3], muted[4], '-')
                else
                    ImGui.Text(string.format('%d', math.floor(row.dist + 0.5)))
                end
                if ImGui.IsItemHovered() then
                    core.setTooltip(row.dist == nil and 'No distance. They are you, or they are not in this zone.' or 'Distance from you, in this zone.')
                end

                ImGui.TableSetColumnIndex(3)
                ImGui.Text(tostring(row.level or 0))

                ImGui.TableSetColumnIndex(4)
                paintPct(ImGui, row.exp, false, row.exp ~= nil and pctColor(row.exp) or nil)

                ImGui.TableSetColumnIndex(5)
                paintPct(ImGui, row.aa, false, row.aa ~= nil and pctColor(row.aa) or nil)

                ImGui.TableSetColumnIndex(6)
                if row.aas == nil then
                    ImGui.TextColored(muted[1], muted[2], muted[3], muted[4], '-')
                else
                    ImGui.Text(tostring(math.floor(row.aas + 0.5)))
                end
                if ImGui.IsItemHovered() then
                    core.setTooltip('Unspent AA points.')
                end

                ImGui.TableSetColumnIndex(7)
                paintPct(ImGui, row.hp, true, pctColor(row.hp or 0))

                ImGui.TableSetColumnIndex(8)
                paintPct(ImGui, row.mp, true, pctColor(row.mp or 0))

                ImGui.TableSetColumnIndex(9)
                if row.stale then
                    ImGui.TextColored(muted[1], muted[2], muted[3], muted[4], row.status or '-')
                else
                    ImGui.Text(row.status or '-')
                end

                ImGui.TableSetColumnIndex(10)
                ImGui.Text(row.mode or '-')

                ImGui.TableSetColumnIndex(11)
                ImGui.Text(row.style or '-')
                end
            end
            ImGui.EndTable()
        end
    end

    if core.preEndWindow then core.preEndWindow('box_status', false) end
    ImGui.End()
    ImGui.PopStyleVar(3)
    core.popTheme()
end

return plugin
