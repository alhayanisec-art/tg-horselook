local Marker = TGHorseMarker
local Cfg = Config or {}
local Adv = type(Cfg.Advanced) == 'table' and Cfg.Advanced or {}

local function setting(v, default, low, high)
    v = tonumber(v)
    if v == nil or v ~= v then v = default end
    if low and v < low then v = low end
    if high and v > high then v = high end
    return v
end

local floor = math.floor
local RENDER_MS = setting(Cfg.MaxRenderWaitMs, 2000, 300, 10000)
local WATCH_MS = setting(Cfg.WatchMs, 1000, 200)
local WATCH_RANGE = setting(Cfg.WatchRange, 150.0, 1.0)
local SENTINEL_RANGE = setting(Cfg.SentinelRange, 40.0, 0.0)
local FRESH_RANGE = setting(Adv.FreshRange, 60.0, 0.0)
local MAX_REAPPLY = floor(setting(Cfg.MaxReapplyPer10s, 20, 1))
local BACKOFF_MS = setting(Cfg.BackoffMs, 15000, 1000)
local BACKOFF_MAX_MS = math.max(setting(Cfg.MaxBackoffMs, 300000, 1000), BACKOFF_MS)
local FIGHT_WINDOW_MS = 10000
local BACKOFF_RESET_MS = 300000
local FRESH_MS = setting(Adv.FreshMs, 3000, 0, 30000)
local FAST_MS = setting(Adv.NewHorseFastMs, 20000, 0)
local FAST_CHECK_MS = setting(Adv.FastCheckMs, 250, 50)
local RECHECK_MS = setting(Adv.RecheckMs, 5000, 250)
local SETTLE_MS = setting(Adv.SettleMs, 250, 0, 2000)
local SETTLE_MAX_MS = math.min(setting(Adv.SettleMaxMs, 1500, 0), RENDER_MS - 200)
local LATE_MS = setting(Adv.LateDressMs, 3000, 0, 20000)
local HOT_MS = setting(Adv.HotMs, 20000, 0)
local HOT_WATCH_MS = setting(Adv.HotWatchMs, 100, 32)
local POOL_FRAMES = floor(setting(Adv.PoolFrames, 2, 1, 10))
local SENT_FRAMES = floor(setting(Adv.SentinelFrames, 2, 1, 60))
local SENT_EVERY = math.max(1, SENT_FRAMES // POOL_FRAMES)
local MAX_FIRST = floor(setting(Adv.MaxFirstChecksPerFrame, 40, 1))
local MAX_CHECKS = floor(setting(Adv.MaxChecksPerFrame, 12, 1))
local MAX_SETTLE = floor(setting(Adv.MaxSettlePerFrame, 6, 1))
local MAX_APPLY = floor(setting(Adv.MaxApplyPerFrame, 2, 1))
local MAX_WATCH = floor(setting(Adv.MaxWatchPerFrame, 4, 1))
local MAX_SENT = floor(setting(Adv.MaxSentinelPerFrame, 12, 1))
local REQ_MS = setting(Adv.RecheckRequestMs, 10000, 2000)
local REQ_PER_MIN = floor(setting(Adv.RecheckRequestsPerMin, 6, 1))
local ASK_MS = math.max(setting(Adv.RecheckRepeatMs, 30000, 5000), REQ_MS)
local ASK_FOR_MS = setting(Adv.RecheckRepeatForMs, 600000, 0)
local BUCKETS = floor(setting(Adv.MaskBuckets, 32, 1, 256))
local MIN_HIDE_MS = 30
local SWEEP_MS = 500
local USE_MARKER = Cfg.UseMarker ~= false
local BAG_KEY = Cfg.UseStateBag == true and type(Cfg.StateBagKey) == 'string' and Cfg.StateBagKey ~= '' and Cfg.StateBagKey or nil
local DEBUG = Cfg.Debug == true
local M = { on = Cfg.MenuHorses == 'gum', wait = {}, saved = {}, trips = {}, block = {}, gone = {},
    hintAt = -1000000, hint = false, SHOW_MS = 500, HINT_MS = 250, GONE_MS = 400, LIFE_MS = 2500,
    TRIP_WINDOW_MS = 8000, TRIPS = 3, BLOCK_MS = 600000, SEED_MS = 500, NET_MS = 1000,
    LOST_MS = 400, RETRY_MS = 100, LOST_FREE = 4, HOLD_MS = 2000, HOLD_MAX_MS = 4000 }
local ASK_CALLED = Adv.RecheckOnCall ~= false
local MASK_PREFIX = 'tghl:m:'

local InvokeNative = Citizen.InvokeNative
local PVI = Citizen.PointerValueInt
local RINT = Citizen.ResultAsInteger
local RFLOAT = Citizen.ResultAsFloat

local N_COUNT = 0x90403E8107B60E81
local N_GUIDS = 0xA9C28516A6DC9D56
local N_TINT = 0xE7998FEC53A33BBE
local N_CATEGORY = 0x9B90842304C938A7
local N_REMOVE = 0xD710A5007C2AC539
local N_SET_TAG = 0xBC6DF00D7A4A6819
local N_SET_EXPR = 0x5653AB26C82938CF
local N_GET_EXPR = 0xFD1BA1EEF7985BB8
local N_UPDATE = 0xCC8CA3E88256E58F
local N_READY = 0xA0BC8FAED8CFEB3C
local N_ALPHA = 0x0DF7692B1D9E7BA7
local N_GET_ALPHA = 0x1BB501624FAF2BEA
local N_RESET_ALPHA = 0x744B9EF44779D9AB
local N_IS_HORSE = 0x772A1969F649E902

local GROUPS = {}
local GI = {}
local BIT = {}
local NG = 0
local FIXED = 0
local EYE = 0
local MARK_D = 0x1E1A542F
local MARK_BIT = 0
local groupOf = {}
local sireKeeps = {}
local sireKeepCount = 0
local sentOrder = {}

local looks = {}
local horses = {}
local horseCount = 0
local bagIds = {}
local bagCount = 0
local EMPTY = { tags = {}, n = 0, hash = 0, dset = {} }

local known = {}
local freshL = { pos = 1 }
local slowL = { pos = 1 }
local hidL = {}
local actL = { pos = 1, spos = 1 }
local byId = {}
local masks = {}
local bucketIds = {}
local dirtyIds = {}
local dirtyAny = false
local horseModel = {}
local mis2Hint = {}
local frameNo = 0
local poolFrame = -1
local nextSweep = 0
local nextSlow = 0
local logged = {}
local logLines = 0
local reqLast = {}
local reqWindow = {}
local reqTrail = {}
local askUntil = {}
local settleGap = 1
local frameMs = 16
local lastNow
local stats = { found = 0, applies = 0, redress = 0, sireParts = 0, restored = 0, backoffs = 0, timeouts = 0,
    fails = 0, plain = 0, requests = 0, maskUpdates = 0, lateDress = 0, menu = 0, menuChanges = 0, trips = 0,
    blocks = 0, undone = 0, holds = 0 }

local function log(msg)
    print('[tg-horselook] ' .. msg)
end

local function logOnce(key, msg)
    if logged[key] or logLines >= 40 then return end
    logged[key] = true
    logLines = logLines + 1
    log(msg)
end

local function u32(v)
    return v & 0xFFFFFFFF
end

local function s32(v)
    v = v & 0xFFFFFFFF
    if v >= 0x80000000 then return v - 0x100000000 end
    return v
end

local function toInt(v)
    if math.type(v) == 'integer' then return v end
    if math.type(v) == 'float' then return math.tointeger(v) end
    return nil
end

local function hex(v)
    return string.format('0x%08X', u32(v or 0))
end

local function tagHash(d, a, n, m, p, t0, t1, t2)
    local h = 0x6A09E667F3BCC909
    h = (h ~ d) * 0x100000001B3
    h = (h ~ a) * 0x100000001B3
    h = (h ~ n) * 0x100000001B3
    h = (h ~ m) * 0x100000001B3
    h = (h ~ p) * 0x100000001B3
    h = (h ~ ((t0 & 0xFFFF) | ((t1 & 0xFFFF) << 16) | ((t2 & 0xFFFF) << 32))) * 0x100000001B3
    h = h ~ (h >> 29)
    h = h * 0xBF58476D1CE4E5B9
    return h ~ (h >> 32)
end

local function readJson(path)
    local raw = LoadResourceFile(GetCurrentResourceName(), path)
    if not raw or raw == '' then return nil, 'missing or empty' end
    local ok, data = pcall(json.decode, raw)
    if not ok or type(data) ~= 'table' then return nil, 'not valid JSON' end
    return data
end

local function newGroup()
    return { tags = {}, n = 0, hash = 0, dset = {} }
end

local function addToGroup(g, t)
    g.n = g.n + 1
    g.tags[g.n] = t
    g.hash = g.hash + t.h
    g.dset[t[1]] = true
end

local function loadGroups()
    local data, err = readJson('data/groups.json')
    if not data then
        log('data/groups.json is ' .. err .. '. Nothing will be changed.')
        return false
    end
    if data.v ~= 2 or type(data.groups) ~= 'table' or type(data.drawables) ~= 'table' or type(data.bits) ~= 'table' then
        log('data/groups.json has the wrong format (version 2 expected). Nothing will be changed.')
        return false
    end
    for _, name in ipairs(data.groups) do
        local bit = toInt(data.bits[name])
        if type(name) ~= 'string' or not bit or bit <= 0 or GI[name] then
            log('data/groups.json: bad group ' .. tostring(name) .. '. Nothing will be changed.')
            return false
        end
        NG = NG + 1
        GROUPS[NG] = name
        GI[name] = NG
        BIT[NG] = bit
    end
    NG = NG + 1
    FIXED = NG
    GROUPS[FIXED] = 'FIXED'
    GI.FIXED = FIXED
    BIT[FIXED] = 0
    local clash = 0
    for name, list in pairs(data.drawables) do
        local gi = GI[name]
        if gi and type(list) == 'table' then
            for _, e in ipairs(list) do
                local d = type(e) == 'table' and toInt(e[1]) or toInt(e)
                if d then
                    d = u32(d)
                    local nm = type(e) == 'table' and e[2]
                    if gi == FIXED and type(nm) == 'string' and nm:find('_tas2_', 1, true) then
                        sireKeeps[d] = true
                    else
                        if groupOf[d] and groupOf[d] ~= gi then clash = clash + 1 end
                        groupOf[d] = gi
                    end
                end
            end
        end
    end
    if clash > 0 then log(clash .. ' drawables are in two groups in data/groups.json; the last one wins.') end
    local mk = type(data.marker) == 'table' and data.marker or {}
    MARK_D = u32(toInt(mk.drawable) or 0x1E1A542F)
    MARK_BIT = toInt(mk.bit) or 0
    for gi = 1, NG do
        if (BIT[gi] & MARK_BIT) ~= 0 then MARK_BIT = 0 end
    end
    EYE = GI[mk.group or 'EYELASHES'] or GI.EYELASHES or 0
    if type(data.sentinel) == 'table' then
        for _, name in ipairs(data.sentinel) do
            if GI[name] then sentOrder[#sentOrder + 1] = GI[name] end
        end
    end
    if #sentOrder == 0 then
        for gi = 1, NG do sentOrder[gi] = gi end
    end
    return true
end

local function buildTag(raw)
    if type(raw) ~= 'table' or #raw ~= 8 then return nil end
    local v = {}
    for i = 1, 8 do
        local x = toInt(raw[i])
        if not x then return nil end
        v[i] = x
    end
    for i = 6, 8 do
        if v[i] < 0 or v[i] > 255 then return nil end
    end
    local t = { u32(v[1]), u32(v[2]), u32(v[3]), u32(v[4]), u32(v[5]), v[6], v[7], v[8] }
    t.h = tagHash(t[1], t[2], t[3], t[4], t[5], t[6], t[7], t[8])
    return t
end

local function buildShape(raw)
    if type(raw) ~= 'table' then return nil end
    local out = {}
    for k, val in pairs(raw) do
        local id = toInt(tonumber(k))
        if not id or type(val) ~= 'number' or val ~= val then return nil end
        out[#out + 1] = { id, val + 0.0 }
    end
    table.sort(out, function(p, q) return p[1] < q[1] end)
    return out
end

local function loadLooks()
    local data, err = readJson('data/looks.json')
    if not data then
        log('data/looks.json is ' .. err .. '. Nothing will be changed.')
        return false
    end
    if data.v ~= 2 then
        log('data/looks.json has version ' .. tostring(data.v) .. ', this add-on reads version 2. Nothing will be changed.')
        return false
    end
    if type(data.tags) ~= 'table' or type(data.looks) ~= 'table' or type(data.horses) ~= 'table' then
        log('data/looks.json misses tags, looks or horses. Nothing will be changed.')
        return false
    end
    local tags = {}
    for i, raw in ipairs(data.tags) do
        tags[i - 1] = buildTag(raw) or false
        if i % 500 == 0 then Wait(0) end
    end
    local shapes = {}
    if type(data.shapes) == 'table' then
        for i, raw in ipairs(data.shapes) do shapes[i - 1] = buildShape(raw) or false end
    end
    local bad, moved = 0, 0
    local pool = {}
    for i, raw in ipairs(data.looks) do
        if i % 250 == 0 then Wait(0) end
        local look, why
        local m = type(raw) == 'table' and toInt(raw.m)
        if not m or type(raw.g) ~= 'table' then
            why = 'no model or parts'
        else
            look = { m = u32(m), g = {}, n = i - 1 }
            local refs = {}
            for gi = 1, NG do refs[gi] = {} end
            for name, list in pairs(raw.g) do
                if type(list) ~= 'table' then
                    why = 'bad part list ' .. tostring(name)
                    break
                end
                for _, r in ipairs(list) do
                    local ri = toInt(r) or -1
                    local t = tags[ri]
                    if not t then
                        why = 'bad part ' .. tostring(r)
                        break
                    end
                    if sireKeeps[t[1]] then
                        sireKeepCount = sireKeepCount + 1
                    else
                        local gi = groupOf[t[1]] or GI[name] or FIXED
                        if gi ~= GI[name] then moved = moved + 1 end
                        local rl = refs[gi]
                        rl[#rl + 1] = ri
                    end
                end
                if why then break end
            end
            if not why then
                for gi = 1, NG do
                    local rl = refs[gi]
                    if #rl == 0 then
                        look.g[gi] = EMPTY
                    else
                        table.sort(rl)
                        local key = gi .. ':' .. table.concat(rl, ',')
                        local g = pool[key]
                        if not g then
                            g = newGroup()
                            for _, ri in ipairs(rl) do addToGroup(g, tags[ri]) end
                            pool[key] = g
                        end
                        look.g[gi] = g
                    end
                end
            end
            if not why and raw.s ~= nil then
                local sh = shapes[toInt(raw.s) or -1]
                if not sh then why = 'bad shape ' .. tostring(raw.s) else look.shape = sh end
            end
            if not why and EYE > 0 then
                for _, t in ipairs(look.g[EYE].tags) do
                    if t[1] == MARK_D and Marker.decode(t[6], t[7], t[8], look.m) then why = 'its own eyelash colours read as a marker' end
                end
            end
        end
        if why then
            bad = bad + 1
            if bad <= 5 then log('look ' .. (i - 1) .. ' skipped: ' .. why) end
            looks[i - 1] = false
        else
            looks[i - 1] = look
        end
    end
    if bad > 0 then log(bad .. ' looks in data/looks.json were skipped.') end
    if moved > 0 and DEBUG then log(moved .. ' look parts follow data/groups.json into another group.') end
    if sireKeepCount > 0 and DEBUG then log(sireKeepCount .. ' tas2 look parts are left to Sire (a saddle needs the part Sire puts on).') end
    for k, v in pairs(data.horses) do
        local id = toInt(tonumber(k))
        local lk = looks[toInt(v) or -1]
        if id and Marker.validId(id) and lk then
            horses[id] = lk
            horseCount = horseCount + 1
        end
    end
    if horseCount == 0 then
        log('data/looks.json has no usable horses. Nothing will be changed.')
        return false
    end
    if BAG_KEY then
        local ids, ierr = readJson('data/ids.json')
        if not ids then
            log('data/ids.json is ' .. ierr .. '. State bag mode finds no horses.')
        else
            for k, v in pairs(ids) do
                local hid = toInt(v)
                if hid and horses[hid] then
                    bagIds[tostring(k)] = hid
                    bagCount = bagCount + 1
                end
            end
        end
    end
    if DEBUG then
        log(('loaded %d horses, %d looks, %d groups, %d state bag ids'):format(horseCount, #data.looks, NG, bagCount))
    end
    return true
end

local function isHorseModel(model)
    local v = horseModel[model]
    if v == nil then
        local r = InvokeNative(N_IS_HORSE, model)
        v = r == true or (math.type(r) == 'integer' and r ~= 0)
        horseModel[model] = v
    end
    return v
end

local function count(ped)
    return InvokeNative(N_COUNT, ped, RINT()) or 0
end

local function guid(ped, i)
    local d = InvokeNative(N_GUIDS, ped, i, PVI(), PVI(), PVI(), PVI())
    return u32(d or 0)
end

local function readTint(ped, t)
    local p, t0, t1, t2 = InvokeNative(N_TINT, ped, t.i, PVI(), PVI(), PVI(), PVI())
    t[5], t[6], t[7], t[8] = u32(p or 0), t0 or 0, t1 or 0, t2 or 0
    t.tinted = true
end

local function readAll(ped, allTints)
    local n = count(ped)
    local list = {}
    local cur = {}
    for gi = 1, NG do cur[gi] = newGroup() end
    for i = 0, n - 1 do
        local d, a, nm, mt = InvokeNative(N_GUIDS, ped, i, PVI(), PVI(), PVI(), PVI())
        local t = { u32(d or 0), u32(a or 0), u32(nm or 0), u32(mt or 0), 0, 0, 0, 0, i = i }
        local gi = groupOf[t[1]]
        t.g = gi
        if gi or allTints then readTint(ped, t) end
        if gi then
            t.h = tagHash(t[1], t[2], t[3], t[4], t[5], t[6], t[7], t[8])
            addToGroup(cur[gi], t)
        end
        list[i + 1] = t
    end
    return list, cur, n
end

local function findMis2(ped, e, n)
    local hint = mis2Hint[e.model]
    if hint and hint < n and guid(ped, hint) == MARK_D then return hint end
    for i = 0, n - 1 do
        if i ~= hint and guid(ped, i) == MARK_D then
            mis2Hint[e.model] = i
            return i
        end
    end
    return nil
end

local function readMarker(ped, e)
    local n = count(ped)
    M.n = n
    if n <= 0 then return nil end
    local i = findMis2(ped, e, n)
    if not i then return nil end
    local _, t0, t1, t2 = InvokeNative(N_TINT, ped, i, PVI(), PVI(), PVI(), PVI())
    e.t0, e.t1, e.t2 = t0, t1, t2
    return Marker.decode(t0, t1, t2, e.model)
end

local function bagHorseId(ped)
    local bag
    if NetworkGetEntityIsNetworked(ped) then
        bag = 'entity:' .. tostring(NetworkGetNetworkIdFromEntity(ped))
    else
        bag = 'localEntity:' .. tostring(ped)
    end
    local v = GetStateBagValue(bag, BAG_KEY)
    if v == nil then return nil end
    local k
    if math.type(v) == 'integer' then
        k = tostring(v)
    elseif math.type(v) == 'float' and math.tointeger(v) then
        k = tostring(math.tointeger(v))
    elseif type(v) == 'string' then
        k = v
    else
        return nil
    end
    return bagIds[k]
end

local function usable(id, e, src)
    local look = id and horses[id]
    if not look then
        if id and (DEBUG or src == 'statebag') then logOnce('nolook' .. id, 'horse ' .. id .. ' (' .. src .. ') is not in data/looks.json') end
        return nil
    end
    if look.m ~= e.model then
        if DEBUG or src == 'statebag' then
            logOnce('model' .. id .. ':' .. e.model, 'horse ' .. id .. ' has a look for model ' .. hex(look.m) .. ' but the horse is ' .. hex(e.model) .. ' (' .. src .. '), not changed')
        end
        return nil
    end
    return look
end

local function identify(e)
    if BAG_KEY then
        local id = bagHorseId(e.ped)
        local look = usable(id, e, 'statebag')
        if look then return id, look, 'statebag' end
    end
    if USE_MARKER then
        local id = readMarker(e.ped, e)
        local look = usable(id, e, 'marker')
        if look then return id, look, 'marker' end
    end
    return nil
end

local function maskOf(e)
    return e.id and masks[e.id] or 0
end

local function ownership(e)
    local own = {}
    local m = maskOf(e)
    for gi = 1, NG - 1 do
        own[gi] = (m & BIT[gi]) ~= 0 or e.sireOwn[gi] == true
    end
    own[FIXED] = false
    return own
end

local function targetOf(e, gi, own)
    if own[gi] then return e.sire[gi] or EMPTY end
    return e.look.g[gi]
end

local function same(a, b)
    return a.hash == b.hash and a.n == b.n
end

local function setTag(ped, t)
    InvokeNative(N_SET_TAG, ped, s32(t[1]), s32(t[2]), s32(t[3]), s32(t[4]), s32(t[5]), t[6], t[7], t[8])
end

local function setShape(ped, shape)
    if not shape then return end
    for k = 1, #shape do
        InvokeNative(N_SET_EXPR, ped, shape[k][1], shape[k][2])
    end
end

local function saveShape(e)
    local shape = e.look.shape
    if not shape then return end
    local saved = {}
    for k = 1, #shape do
        local v = InvokeNative(N_GET_EXPR, e.ped, shape[k][1], RFLOAT())
        if type(v) == 'number' then saved[#saved + 1] = { shape[k][1], v + 0.0 } end
    end
    e.sireShape = saved
end

local function pickSentinel(e, list, n, own)
    e.sentCount = n
    e.sentIdx = nil
    for _, gi in ipairs(sentOrder) do
        local want = targetOf(e, gi, own)
        local base = e.base[gi] or EMPTY
        if gi == FIXED or not own[gi] then
            if want.n > 0 and not same(want, base) then
                for _, t in ipairs(list) do
                    if t.g == gi then
                        e.sentIdx = t.i
                        e.sentD, e.sentA, e.sentN, e.sentM = t[1], t[2], t[3], t[4]
                        return
                    end
                end
            end
        end
    end
    local t = list[1]
    if t then
        e.sentIdx = t.i
        e.sentD, e.sentA, e.sentN, e.sentM = t[1], t[2], t[3], t[4]
    end
end

local function baseline(e, list, cur, n, own)
    local got, gotN = {}, {}
    for gi = 1, NG do
        got[gi] = cur[gi].hash
        gotN[gi] = cur[gi].n
    end
    e.got, e.gotN = got, gotN
    pickSentinel(e, list, n, own)
end

local function applyLook(e, list, cur, own, withShape)
    local ped = e.ped
    local setGroups, removeIdx = {}, {}
    local writes = 0
    for gi = 1, NG do
        local want = targetOf(e, gi, own)
        local have = cur[gi]
        if not same(have, want) then
            setGroups[gi] = want
            writes = writes + 1
            for _, t in ipairs(have.tags) do
                if not want.dset[t[1]] then removeIdx[t.i] = true end
            end
        end
    end
    if writes == 0 and not withShape then return 0 end
    if next(removeIdx) then
        local cats = {}
        for _, t in ipairs(list) do
            local c = InvokeNative(N_CATEGORY, ped, t.i, 6, RINT())
            t.c = (c and c ~= 0) and u32(c) or nil
        end
        local order = {}
        for _, t in ipairs(list) do
            if removeIdx[t.i] then
                if t.c and not cats[t.c] then
                    cats[t.c] = true
                    order[#order + 1] = t.c
                elseif not t.c then
                    logOnce('nocat' .. t[1], 'a part ' .. hex(t[1]) .. ' has no category and cannot be removed')
                end
            end
        end
        local keep = {}
        for _, t in ipairs(list) do
            if not removeIdx[t.i] and t.c and cats[t.c] and not (t.g and setGroups[t.g]) then
                if not t.tinted then readTint(ped, t) end
                keep[#keep + 1] = t
            end
        end
        for k = 1, #order do
            InvokeNative(N_REMOVE, ped, s32(order[k]), 0)
        end
        for gi = 1, NG do
            local want = setGroups[gi]
            if want then
                for _, t in ipairs(want.tags) do setTag(ped, t) end
            end
        end
        for k = 1, #keep do setTag(ped, keep[k]) end
        e.keep = keep
    else
        for gi = 1, NG do
            local want = setGroups[gi]
            if want then
                for _, t in ipairs(want.tags) do setTag(ped, t) end
            end
        end
        e.keep = nil
    end
    if withShape then setShape(ped, e.look.shape) end
    InvokeNative(N_UPDATE, ped, false, true, true, true, false)
    return writes
end

local function verify(e, own)
    local list, cur, n = readAll(e.ped, false)
    local keep = e.keep
    if keep and #keep > 0 then
        local have = {}
        for _, t in ipairs(list) do have[t[1]] = true end
        local missing = 0
        for _, t in ipairs(keep) do
            if not have[t[1]] then
                setTag(e.ped, t)
                missing = missing + 1
            end
        end
        if missing > 0 then
            InvokeNative(N_UPDATE, e.ped, false, true, true, true, false)
            if DEBUG then logOnce('keep' .. tostring(e.id), 'horse ' .. tostring(e.id) .. ': ' .. missing .. ' parts were put back after a shared category was cleared') end
            list, cur, n = readAll(e.ped, false)
        end
    end
    e.keep = nil
    baseline(e, list, cur, n, own)
    if e.menu then M.unseen(e, cur, own) end
end

local function dropHidden(e)
    if e.hidden then
        e.hidden = nil
        hidL[e] = nil
    end
end

local function show(e)
    local had = e.hidden
    dropHidden(e)
    if had and DoesEntityExist(e.ped) then
        local a = e.sireAlpha or 255
        if a >= 255 then
            InvokeNative(N_RESET_ALPHA, e.ped)
        else
            InvokeNative(N_ALPHA, e.ped, a, false)
        end
    end
end

local function hide(e, now)
    local a = InvokeNative(N_GET_ALPHA, e.ped, RINT())
    e.sireAlpha = math.type(a) == 'integer' and a >= 0 and a <= 255 and a or 255
    InvokeNative(N_ALPHA, e.ped, 0, false)
    e.hidden = true
    e.hideAt = now
    hidL[e] = true
end

local function forget(e, deleted)
    if e.state == 'gone' then return end
    e.state = 'gone'
    if e.hidden and not deleted then pcall(show, e) end
    dropHidden(e)
    if e.menu and e.mDressAt and e.id and not e.mTripped and (lastNow or 0) - e.mDressAt <= M.LIFE_MS then
        M.gone[e.id] = lastNow or 0
    end
    known[e.ped] = nil
    if e.id and byId[e.id] then
        byId[e.id][e] = nil
        if next(byId[e.id]) == nil then byId[e.id] = nil end
    end
end

local function alive(e)
    if e.state == 'gone' then return false end
    if e.seen == frameNo then return true end
    if poolFrame == frameNo then
        forget(e)
        return false
    end
    if DoesEntityExist(e.ped) then return true end
    forget(e, true)
    return false
end

local function fail(e, err, now)
    stats.fails = stats.fails + 1
    e.fails = (e.fails or 0) + 1
    logOnce('err' .. tostring(e.id) .. ':' .. e.fails, 'could not change horse ' .. tostring(e.id) .. ': ' .. tostring(err))
    show(e)
    if e.fails >= 3 then
        e.state = 'failed'
    elseif e.state ~= 'gone' then
        e.state = 'new'
        e.nextCheck = now + RECHECK_MS
        slowL[#slowL + 1] = e
    end
end

local function track(e)
    local set = byId[e.id]
    if not set then
        set = {}
        byId[e.id] = set
    end
    set[e] = true
end

local function requestId(id, now)
    local last = reqLast[id]
    if last and now - last < REQ_MS then
        reqTrail[id] = last + REQ_MS
        return
    end
    local w = reqWindow
    while w[1] and now - w[1] >= 60000 do table.remove(w, 1) end
    if #w >= REQ_PER_MIN then
        reqTrail[id] = w[1] + 60000
        return
    end
    w[#w + 1] = now
    reqLast[id] = now
    reqTrail[id] = nil
    stats.requests = stats.requests + 1
    TriggerServerEvent('tg-horselook:recheck', id)
end

local function unconfirmed(id)
    local set = byId[id]
    if not set then return true end
    local m = masks[id] or 0
    for e in pairs(set) do
        local own = e.sireOwn
        if not own then return true end
        for gi = 1, NG - 1 do
            if own[gi] and (m & BIT[gi]) == 0 then return true end
        end
    end
    return false
end

local function sendTrailing(now)
    local due
    for id, at in pairs(reqTrail) do
        if now >= at then
            due = due or {}
            due[#due + 1] = id
        end
    end
    if due then
        for k = 1, #due do
            reqTrail[due[k]] = nil
            requestId(due[k], now)
        end
    end
    local done
    for id, untilAt in pairs(askUntil) do
        if now >= untilAt or not unconfirmed(id) then
            done = done or {}
            done[#done + 1] = id
        elseif not reqTrail[id] and now - (reqLast[id] or -ASK_MS) >= ASK_MS then
            requestId(id, now)
        end
    end
    if done then
        for k = 1, #done do askUntil[done[k]] = nil end
    end
end

local function goPlain(e, list, cur)
    e.state = 'plain'
    stats.plain = stats.plain + 1
    local own = {}
    for gi = 1, NG do own[gi] = true end
    e.sire[FIXED] = e.base[FIXED] or EMPTY
    applyLook(e, list, cur, own, false)
    if e.sireShape then setShape(e.ped, e.sireShape) end
    InvokeNative(N_UPDATE, e.ped, false, true, true, true, false)
    logOnce('plain' .. tostring(e.id), ('horse %d: its eyelash colours were changed in Sire, so its old look cannot be found any more. It shows its Sire look now.'):format(e.id))
end

local function markerGone(e)
    return e.src == 'marker' and MARK_BIT > 0 and (maskOf(e) & MARK_BIT) ~= 0
end

local function firstApply(e, now)
    local list, cur, n = readAll(e.ped, true)
    if n <= 0 and now - (e.hideAt or e.waitFrom or now) < RENDER_MS then
        e.settled = true
        return
    end
    local id, look, src = identify(e)
    if not id then
        show(e)
        e.state = 'new'
        e.nextCheck = now + FAST_CHECK_MS
        slowL[#slowL + 1] = e
        return
    end
    if id ~= e.id then
        local old = e.id and byId[e.id]
        if old then
            old[e] = nil
            if next(old) == nil then byId[e.id] = nil end
        end
        e.id, e.look, e.src = id, look, src
        track(e)
    end
    if askUntil[id] then requestId(id, now) end
    e.base, e.base0, e.sire, e.sireOwn, e.early = {}, {}, {}, {}, nil
    for gi = 1, NG do
        e.base[gi] = cur[gi]
        e.base0[gi] = cur[gi]
        e.sire[gi] = cur[gi]
        local l = e.dressed and e.dressed[gi]
        if l then
            for k = #l, 1, -1 do
                if same(l[k], cur[gi]) then table.remove(l, k) end
            end
        end
    end
    if markerGone(e) then
        show(e)
        e.state = 'plain'
        stats.plain = stats.plain + 1
        return
    end
    local sv = M.saved[id]
    if e.menu then
        local ref = sv or e.mSnap
        local early = e.mSnap and e.mSnapOk
        local m = maskOf(e)
        local ask, diff = false, false
        e.mSnap, e.mSnapOk = nil, nil
        for gi = 1, NG - 1 do
            local s = ref and ref[gi]
            if s and not same(cur[gi], s) then
                diff = true
                e.sireOwn[gi] = true
                e.base[gi], e.base0[gi] = s, s
                e.mChanges = (e.mChanges or 0) + 1
                stats.menuChanges = stats.menuChanges + 1
                if (m & BIT[gi]) == 0 then ask = true end
            end
        end
        if ask then
            if ASK_FOR_MS > 0 then askUntil[id] = now + ASK_FOR_MS end
            requestId(id, now)
        end
        if not sv and early and not diff then e.mSeed = now + M.SEED_MS end
    elseif not sv and M.on and e.first > (M.since or now) then
        e.cSeed = now + LATE_MS
    end
    saveShape(e)
    local own = ownership(e)
    applyLook(e, list, cur, own, true)
    verify(e, own)
    e.state = 'active'
    e.appliedAt = now
    e.lateUntil = now + LATE_MS
    e.nextWatch = now + 250
    e.inRange, e.near = true, true
    e.applies = (e.applies or 0) + 1
    stats.applies = stats.applies + 1
    actL[#actL + 1] = e
    if e.menu then
        e.lateUntil = 0
        e.hotUntil = math.huge
        e.nextWatch = now + HOT_WATCH_MS
        e.mDressAt, e.mWriteAt = now, now
        e.mConf, e.mLost, e.mFights = nil, 0, 0
        stats.menu = stats.menu + 1
    end
end

local function addSeen(e, cur)
    local seen = e.dressed
    if not seen then
        seen = {}
        e.dressed = seen
    end
    for gi = 1, NG do
        local g = cur[gi]
        local l = seen[gi]
        if not l then
            l = {}
            seen[gi] = l
        end
        local dup = false
        for k = 1, #l do
            if same(l[k], g) then
                dup = true
                break
            end
        end
        if not dup and #l < 4 then l[#l + 1] = g end
    end
end

local function seenMatch(e, gi, g)
    local l = e.dressed and e.dressed[gi]
    if not l then return false end
    for k = 1, #l do
        if same(l[k], g) then return true end
    end
    return false
end

local function settleStep(e, now)
    if not e.settled then
        local _, cur, n = readAll(e.ped, false)
        if n > 0 then
            local sig = n
            for gi = 1, NG do sig = sig + cur[gi].hash end
            if e.lastSig == nil then
                e.lastSig = sig
                addSeen(e, cur)
            elseif sig ~= e.lastSig then
                e.lastSig = sig
                e.stableSince = now
                addSeen(e, cur)
            end
        end
        if now - e.stableSince >= SETTLE_MS or now - e.hideAt >= SETTLE_MAX_MS then e.settled = true end
    end
end

local function tooOften(e, now)
    local w = e.window
    if not w then
        w = {}
        e.window = w
    end
    while w[1] and now - w[1] >= FIGHT_WINDOW_MS do table.remove(w, 1) end
    w[#w + 1] = now
    if #w > MAX_REAPPLY then
        if e.pauseEnd and now - e.pauseEnd >= BACKOFF_RESET_MS then e.pauseLevel = 0 end
        local wait = BACKOFF_MS
        for _ = 1, e.pauseLevel or 0 do
            if wait >= BACKOFF_MAX_MS then break end
            wait = wait * 2
        end
        wait = math.min(wait, BACKOFF_MAX_MS)
        e.pauseLevel = (e.pauseLevel or 0) + 1
        e.state = 'backoff'
        e.waitUntil = now + wait
        e.pauseEnd = e.waitUntil
        e.window = nil
        e.backoffs = (e.backoffs or 0) + 1
        stats.backoffs = stats.backoffs + 1
        logOnce('backoff' .. tostring(e.id), ('horse %d was changed back %d times in 10 s; pausing for %d s'):format(
            e.id or 0, MAX_REAPPLY + 1, floor(wait / 1000)))
        return true
    end
    return false
end

local function needsWrite(e, cur, own)
    for gi = 1, NG do
        if not own[gi] and not same(cur[gi], targetOf(e, gi, own)) then return true end
    end
    return false
end

local function changedGroups(e, cur)
    local changed
    for gi = 1, NG do
        if cur[gi].hash ~= e.got[gi] or cur[gi].n ~= e.gotN[gi] then
            changed = changed or {}
            changed[gi] = true
        end
    end
    return changed
end

local function unsaved(e, gi, m)
    return (m & BIT[gi]) == 0 or (gi == EYE and e.src == 'marker' and MARK_BIT > 0 and (m & MARK_BIT) == 0)
end

local function handleChange(e, now, list, cur, n)
    local changed = changedGroups(e, cur)
    if e.mSeed or e.cSeed then M.seed(e, now, changed) end
    local own0 = ownership(e)
    local lost = e.menu and (changed or not e.mConf) and M.lost(e, now, cur, own0) or nil
    if not changed then
        pickSentinel(e, list, n, own0)
        return
    end
    local differs = false
    for gi = 1, NG do
        if not same(cur[gi], targetOf(e, gi, own0)) then
            differs = true
            break
        end
    end
    if not differs then
        baseline(e, list, cur, n, own0)
        return
    end
    if lost and not M.retry(e, now, changed, lost, cur, own0, list, n) then return end
    stats.redress = stats.redress + 1
    local late = now < (e.lateUntil or 0)
    if not late and not e.menu then e.hotUntil = now + HOT_MS end
    local newSire, partChange, refresh, ask = false, false, false, false
    local m = maskOf(e)
    local sv = e.menu and M.saved[e.id]
    for gi in pairs(changed) do
        local fresh = cur[gi]
        local mine = same(fresh, targetOf(e, gi, own0))
        if gi ~= FIXED and not mine then
            local early = e.early and e.early[gi]
            if early and same(fresh, early) then
                e.early[gi] = nil
                if unsaved(e, gi, m) then ask = true end
            end
            local first = seenMatch(e, gi, fresh)
            local p0 = e.prev0 and e.prev0[gi]
            local back0 = p0 and now < p0.untilAt and same(fresh, p0.g)
            if first and not same(fresh, e.base0[gi]) then
                e.prev0 = e.prev0 or {}
                e.prev0[gi] = { g = e.base0[gi], untilAt = now + 2000 }
            elseif back0 then
                e.prev0[gi] = nil
            end
            if late then
                if first or back0 then
                    e.base0[gi] = fresh
                elseif unsaved(e, gi, m) and not same(fresh, e.base[gi]) and not same(fresh, e.look.g[gi]) then
                    ask = true
                    e.early = e.early or {}
                    e.early[gi] = fresh
                end
                e.base[gi] = fresh
                e.sire[gi] = fresh
                stats.lateDress = stats.lateDress + 1
            elseif same(fresh, e.base[gi]) or same(fresh, e.base0[gi]) or first or back0
                or (sv and sv[gi] and same(fresh, sv[gi])) then
                if first or back0 then e.base0[gi] = fresh end
                if e.sireOwn[gi] then
                    partChange = true
                    if e.menu and unsaved(e, gi, m) then ask = true end
                end
                e.sireOwn[gi] = nil
                e.base[gi] = fresh
                e.sire[gi] = fresh
                refresh = true
            elseif e.look.g[gi].n > 0 and same(fresh, e.look.g[gi]) and not e.sireOwn[gi] then
                e.sire[gi] = e.sire[gi] or fresh
            else
                if not e.sireOwn[gi] then stats.sireParts = stats.sireParts + 1 end
                if e.menu then
                    e.mChanges = (e.mChanges or 0) + 1
                    stats.menuChanges = stats.menuChanges + 1
                end
                if (m & BIT[gi]) == 0 then newSire = true elseif unsaved(e, gi, m) then ask = true end
                partChange = true
                e.sireOwn[gi] = true
                e.sire[gi] = fresh
            end
        elseif not mine then
            refresh = true
        end
    end
    if e.id and newSire then
        if ASK_FOR_MS > 0 then askUntil[e.id] = now + ASK_FOR_MS end
        requestId(e.id, now)
    elseif e.id and ask then
        requestId(e.id, now)
    end
    if markerGone(e) then
        goPlain(e, list, cur)
        return
    end
    local own = ownership(e)
    if refresh and not partChange and not late and needsWrite(e, cur, own) and tooOften(e, now) then
        return
    end
    if applyLook(e, list, cur, own, true) > 0 and e.menu then e.mWriteAt, e.mConf = now, nil end
    verify(e, own)
end

local function maskStep(e, now, list, cur, n)
    e.maskDue = nil
    if changedGroups(e, cur) then
        handleChange(e, now, list, cur, n)
        return
    end
    if markerGone(e) then
        goPlain(e, list, cur)
        return
    end
    local own = ownership(e)
    local writes = applyLook(e, list, cur, own, false)
    if writes > 0 then
        stats.restored = stats.restored + 1
        if e.menu then e.mWriteAt, e.mConf = now, nil end
        verify(e, own)
    else
        baseline(e, list, cur, n, own)
    end
end

local function watchFull(e, now)
    if e.menu and not M.onScreen(e, now) then return end
    local list, cur, n = readAll(e.ped, false)
    if n <= 0 then return end
    if e.mUndo and M.undo(e, now, cur) then return end
    if e.maskDue then
        maskStep(e, now, list, cur, n)
    else
        handleChange(e, now, list, cur, n)
    end
end

local function sentinel(e, now)
    local n = count(e.ped)
    if n <= 0 then return false end
    if n ~= e.sentCount then
        watchFull(e, now)
        return true
    end
    local i = e.sentIdx
    if i then
        local d, a, nm, mt = InvokeNative(N_GUIDS, e.ped, i, PVI(), PVI(), PVI(), PVI())
        if u32(d or 0) ~= e.sentD or u32(a or 0) ~= e.sentA or u32(nm or 0) ~= e.sentN or u32(mt or 0) ~= e.sentM then
            watchFull(e, now)
            return true
        end
    end
    return false
end

local function askCalled(e, id, now)
    if not askUntil[id] and NetworkGetEntityOwner(e.ped) == PlayerId() then requestId(id, now) end
end

local function checkOne(e, now)
    e.checks = (e.checks or 0) + 1
    if not e.net then
        local n = NetworkGetEntityIsNetworked(e.ped)
        if not n or n == 0 then
            if M.on then return M.check(e, now) end
            return false
        end
        e.net = true
        e.menu = nil
    end
    local id, look, src = identify(e)
    if id then
        e.id, e.look, e.src = id, look, src
        track(e)
        stats.found = stats.found + 1
        if e.net and ASK_CALLED and not e.asked then
            e.asked = true
            pcall(askCalled, e, id, now)
        end
        hide(e, now)
        e.state = 'settle'
        e.settled = nil
        e.lastSig = nil
        e.sampled = nil
        e.stableSince = now
        return true
    end
    return false
end

local function guarded(fn, e, now)
    local ok, err = pcall(fn, e, now)
    if not ok then
        local fine = pcall(fail, e, err, now)
        if not fine then dropHidden(e) end
    end
    return ok
end

local function poolDiff(now)
    local pool = GetGamePool('CPed')
    local cam
    poolFrame = frameNo
    for i = 1, #pool do
        local ped = pool[i]
        local v = known[ped]
        if v == nil then
            local model = u32(GetEntityModel(ped) or 0)
            if model ~= 0 and isHorseModel(model) then
                local e = { ped = ped, model = model, first = now, seen = frameNo, state = 'new', nextCheck = now }
                known[ped] = e
                cam = cam or GetFinalRenderedCamCoord()
                if #(GetEntityCoords(ped) - cam) <= FRESH_RANGE then
                    freshL[#freshL + 1] = e
                else
                    slowL[#slowL + 1] = e
                end
            else
                known[ped] = frameNo
            end
        elseif math.type(v) == 'integer' then
            known[ped] = frameNo
        else
            v.seen = frameNo
        end
    end
    if not M.since then M.since = now end
end

local function stepFresh(now)
    local n = #freshL
    if n == 0 then return end
    local first = MAX_FIRST
    for k = n, 1, -1 do
        if first <= 0 then break end
        local e = freshL[k]
        if not e.checks and e.state == 'new' and alive(e) then
            first = first - 1
            e.chk = frameNo
            guarded(checkOne, e, now)
        end
    end
    local budget = MAX_CHECKS
    local pos = freshL.pos
    for _ = 1, n do
        if budget <= 0 then break end
        if pos > n then pos = 1 end
        local e = freshL[pos]
        pos = pos + 1
        if e.chk ~= frameNo and e.state == 'new' and now - e.first < FRESH_MS and alive(e) then
            budget = budget - 1
            e.chk = frameNo
            guarded(checkOne, e, now)
        end
    end
    freshL.pos = pos
end

local function stepSlow(now)
    local n = #slowL
    if n == 0 then return end
    local budget = MAX_CHECKS
    local pos = slowL.pos
    for _ = 1, n do
        if budget <= 0 then break end
        if pos > n then pos = 1 end
        local e = slowL[pos]
        pos = pos + 1
        if e.state == 'new' and now >= (e.nextCheck or 0) and alive(e) then
            budget = budget - 1
            if not guarded(checkOne, e, now) or e.state == 'new' then
                e.nextCheck = now + ((now - e.first < FAST_MS) and FAST_CHECK_MS or RECHECK_MS)
            end
        end
    end
    slowL.pos = pos
end

local function revealStep(e, now)
    if now - e.hideAt >= RENDER_MS then
        if e.state == 'settle' then
            firstApply(e, now)
        end
        stats.timeouts = stats.timeouts + 1
        show(e)
        return
    end
    if e.state == 'active' or e.state == 'backoff' then
        if now - (e.appliedAt or now) >= MIN_HIDE_MS then
            local r = InvokeNative(N_READY, e.ped)
            if r == true or (math.type(r) == 'integer' and r ~= 0) then show(e) end
        end
    elseif e.state ~= 'settle' then
        show(e)
    end
end

local function stepHidden(now)
    if next(hidL) == nil then
        settleGap = 1
        return
    end
    local budget = MAX_SETTLE
    local applies = MAX_APPLY
    local waiting = 0
    local queued, oldest = 0, now
    for e in pairs(hidL) do
        if e.state == 'settle' and e.settled then
            queued = queued + 1
            if e.hideAt < oldest then oldest = e.hideAt end
        end
    end
    if queued > applies then
        local left = math.max(1, (RENDER_MS - (now - oldest)) // frameMs)
        applies = math.max(applies, (queued + left - 1) // left)
    end
    for e in pairs(hidL) do
        if alive(e) then
            local a = InvokeNative(N_GET_ALPHA, e.ped, RINT())
            if math.type(a) == 'integer' and a ~= 0 then e.sireAlpha = a end
            InvokeNative(N_ALPHA, e.ped, 0, false)
            if e.state == 'settle' and not e.settled then
                waiting = waiting + 1
                if budget > 0 and frameNo - (e.sampled or -1000) >= settleGap then
                    budget = budget - 1
                    e.sampled = frameNo
                    guarded(settleStep, e, now)
                end
            end
            if e.state == 'settle' and e.settled and applies > 0 then
                applies = applies - 1
                e.settled = nil
                guarded(firstApply, e, now)
            end
            if e.hidden and e.state ~= 'gone' then guarded(revealStep, e, now) end
        else
            hidL[e] = nil
        end
    end
    settleGap = math.max(1, (waiting + MAX_SETTLE - 1) // MAX_SETTLE)
end

local function stepActive(now)
    local n = #actL
    if n == 0 or poolFrame ~= frameNo then return end
    if (frameNo // POOL_FRAMES) % SENT_EVERY == 0 then
        local budget = MAX_SENT
        local pos = actL.spos
        for _ = 1, n do
            if budget <= 0 then break end
            if pos > n then pos = 1 end
            local e = actL[pos]
            pos = pos + 1
            if e.state == 'active' and e.near and not e.mOff and alive(e) then
                budget = budget - 1
                local ok, hit = pcall(sentinel, e, now)
                if not ok then
                    pcall(fail, e, hit, now)
                elseif hit then
                    e.nextWatch = now + ((now < (e.hotUntil or 0)) and HOT_WATCH_MS or WATCH_MS)
                end
            end
        end
        actL.spos = pos
    end
    local budget = MAX_WATCH * POOL_FRAMES
    local pos = actL.pos
    for _ = 1, n do
        if budget <= 0 then break end
        if pos > n then pos = 1 end
        local e = actL[pos]
        pos = pos + 1
        if e.state == 'backoff' and now >= (e.waitUntil or 0) then
            e.state = 'active'
            e.nextWatch = now
            if e.maskLater then
                e.maskLater = nil
                if e.id then
                    dirtyIds[e.id] = true
                    dirtyAny = true
                end
            end
        end
        if e.state == 'active' and e.inRange and now >= (e.nextWatch or 0) and alive(e) then
            budget = budget - 1
            guarded(watchFull, e, now)
            e.nextWatch = now + ((now < (e.hotUntil or 0)) and HOT_WATCH_MS or WATCH_MS)
        end
    end
    actL.pos = pos
end

local function applyMaskTo(e, now)
    if e.state == 'backoff' then
        e.maskLater = true
        return
    end
    if e.state ~= 'active' then return end
    if e.menu and not M.onScreen(e, now) then
        if e.state == 'active' then
            e.maskDue = true
            e.nextWatch = now
        end
        return
    end
    local list, cur, n = readAll(e.ped, false)
    if n <= 0 then
        e.maskDue = true
        e.nextWatch = now
        return
    end
    if e.mUndo and M.undo(e, now, cur) then return end
    maskStep(e, now, list, cur, n)
end

local function stepMasks(now)
    if not dirtyAny then return end
    dirtyAny = false
    local budget = MAX_WATCH
    for id in pairs(dirtyIds) do
        if budget <= 0 then
            dirtyAny = true
            break
        end
        dirtyIds[id] = nil
        local set = byId[id]
        if set then
            for e in pairs(set) do
                if alive(e) then
                    budget = budget - 1
                    guarded(applyMaskTo, e, now)
                end
            end
        end
    end
end

local function compact(list, keepFn)
    local j = 0
    local n = #list
    for i = 1, n do
        local e = list[i]
        if keepFn(e) then
            j = j + 1
            list[j] = e
        end
    end
    for i = j + 1, n do list[i] = nil end
    if list.pos and list.pos > j then list.pos = 1 end
    if list.spos and list.spos > j then list.spos = 1 end
end

local function sweep(now)
    if poolFrame == frameNo then
        for ped, v in pairs(known) do
            if math.type(v) == 'integer' then
                if v < poolFrame then known[ped] = nil end
            elseif v.seen < poolFrame then
                forget(v)
            end
        end
    end
    local moved = {}
    compact(freshL, function(e)
        if e.state ~= 'new' then return false end
        if now - e.first >= FRESH_MS then
            moved[#moved + 1] = e
            return false
        end
        return true
    end)
    for _, e in ipairs(moved) do
        e.nextCheck = now
        slowL[#slowL + 1] = e
    end
    local inSlow = {}
    compact(slowL, function(e)
        if e.state ~= 'new' or inSlow[e] then return false end
        inSlow[e] = true
        return true
    end)
    local inAct = {}
    compact(actL, function(e)
        if (e.state ~= 'active' and e.state ~= 'backoff') or inAct[e] then return false end
        inAct[e] = true
        return true
    end)
    if #actL > 0 then
        local cam = GetFinalRenderedCamCoord()
        for i = 1, #actL do
            local e = actL[i]
            if alive(e) then
                local d = #(GetEntityCoords(e.ped) - cam)
                e.near = d <= SENTINEL_RANGE
                e.inRange = d <= WATCH_RANGE
            end
        end
    end
end

local function frame()
    frameNo = frameNo + 1
    local now = GetGameTimer()
    if lastNow and now > lastNow then frameMs = now - lastNow end
    lastNow = now
    if frameNo % POOL_FRAMES == 0 then poolDiff(now) end
    stepFresh(now)
    stepHidden(now)
    if next(M.wait) then M.step(now) end
    stepActive(now)
    stepMasks(now)
    if poolFrame == frameNo then
        if now >= nextSlow then
            nextSlow = now + FAST_CHECK_MS
            stepSlow(now)
            sendTrailing(now)
        end
        if now >= nextSweep then
            nextSweep = now + SWEEP_MS
            sweep(now)
        end
    end
end

local function readBucket(b, value)
    local old = bucketIds[b]
    local new = {}
    if type(value) == 'table' then
        local n = #value
        for k = 1, n - 1, 2 do
            local id, m = toInt(value[k]), toInt(value[k + 1])
            if id and m and m >= 0 and id % BUCKETS == b then new[id] = m end
        end
    end
    if old then
        for id in pairs(old) do
            if new[id] == nil and masks[id] then
                masks[id] = nil
                dirtyIds[id] = true
                dirtyAny = true
            end
        end
    end
    for id, m in pairs(new) do
        if masks[id] ~= m then
            masks[id] = m ~= 0 and m or nil
            dirtyIds[id] = true
            dirtyAny = true
        end
    end
    bucketIds[b] = new
    stats.maskUpdates = stats.maskUpdates + 1
end

local function readAllBuckets()
    for b = 0, BUCKETS - 1 do
        local ok, v = pcall(function() return GlobalState[MASK_PREFIX .. b] end)
        if ok and v ~= nil then pcall(readBucket, b, v) end
    end
end

AddStateBagChangeHandler(nil, 'global', function(bag, key, value)
    if type(key) ~= 'string' or key:sub(1, #MASK_PREFIX) ~= MASK_PREFIX then return end
    local b = tonumber(key:sub(#MASK_PREFIX + 1))
    if not b or b < 0 or b >= BUCKETS or b ~= floor(b) then return end
    local ok, err = pcall(readBucket, floor(b), value)
    if not ok then logOnce('mask', 'could not read a mask update: ' .. tostring(err)) end
end)

local function showAll()
    for e in pairs(hidL) do
        pcall(function()
            e.hidden = nil
            if DoesEntityExist(e.ped) then InvokeNative(N_RESET_ALPHA, e.ped) end
        end)
    end
    hidL = {}
end

local function showStuck()
    local t = GetGameTimer()
    for e in pairs(hidL) do
        if e.state ~= 'settle' or t - (e.hideAt or 0) >= RENDER_MS then pcall(show, e) end
    end
end

local function ownerText(e)
    local own = ownership(e)
    local m = maskOf(e)
    local parts = {}
    for gi = 1, NG - 1 do
        local who = own[gi] and 'Sire' or 'Gum'
        local why = ''
        if (m & BIT[gi]) ~= 0 then why = ' (saved in Sire)' elseif e.sireOwn[gi] then why = ' (changed now)' end
        parts[#parts + 1] = GROUPS[gi] .. ' ' .. who .. why
    end
    return table.concat(parts, ', ')
end

local function debugNearest()
    local cam = GetFinalRenderedCamCoord()
    local horsesSeen, act, best, bestDist = 0, 0, nil, nil
    for ped, e in pairs(known) do
        if type(e) == 'table' and e.state ~= 'gone' then
            horsesSeen = horsesSeen + 1
            if e.state == 'active' then act = act + 1 end
            if DoesEntityExist(ped) then
                local d = #(GetEntityCoords(ped) - cam)
                if d < 50.0 and (not bestDist or d < bestDist) then best, bestDist = e, d end
            end
        end
    end
    local hid = 0
    for _ in pairs(hidL) do hid = hid + 1 end
    log(('horses %d | with old look %d | hidden now %d | found %d, applied %d, Sire changes seen %d, put back %d, paused %d, plain %d, slow shows %d, errors %d'):format(
        horsesSeen, act, hid, stats.found, stats.applies, stats.sireParts, stats.restored, stats.backoffs, stats.plain, stats.timeouts, stats.fails))
    if not best then
        log('no horse within 50 m of the camera')
        return
    end
    local e = best
    local owner = 'local only'
    if NetworkGetEntityIsNetworked(e.ped) then
        owner = 'net ' .. NetworkGetNetworkIdFromEntity(e.ped) .. ((NetworkGetEntityOwner(e.ped) == PlayerId()) and ', mine' or ', other player')
    end
    log(('nearest horse %s (%s) model %s at %.1f m, state %s'):format(tostring(e.ped), owner, hex(e.model), bestDist, tostring(e.state)))
    if e.id then
        log(('horse id %d from %s, mask %d, applied %d times'):format(e.id, tostring(e.src), maskOf(e), e.applies or 0))
        if e.sireOwn then log('parts: ' .. ownerText(e)) end
    end
    local mid = readMarker(e.ped, e)
    if e.t0 then
        log(('eyelash colours now %s/%s/%s -> %s'):format(tostring(e.t0), tostring(e.t1), tostring(e.t2), mid and ('horse ' .. mid .. (horses[mid] and '' or ' (not in data)')) or 'no marker'))
    end
    local list = readAll(e.ped, false)
    local other, grouped = {}, 0
    for _, t in ipairs(list) do
        if t.g then
            grouped = grouped + 1
        elseif #other < 12 then
            other[#other + 1] = hex(t[1])
        end
    end
    log(('parts on the horse %d, in a group %d, other %d%s'):format(#list, grouped, #list - grouped, #other > 0 and (' (' .. table.concat(other, ' ') .. ')') or ''))
end

local debugCommand = debugNearest

RegisterNetEvent('tg-horselook:debug', function(a, b)
    if not DEBUG then return end
    local ok, err = pcall(debugCommand, a, b)
    if not ok then log('debug error: ' .. tostring(err)) end
end)

local function giveBack(e)
    if (e.state ~= 'active' and e.state ~= 'backoff') or not e.sire or not DoesEntityExist(e.ped) then return end
    local list, cur = readAll(e.ped, false)
    local own = ownership(e)
    local back = {}
    for gi = 1, NG do
        back[gi] = true
        if not same(cur[gi], targetOf(e, gi, own)) then
            e.sire[gi] = cur[gi]
        elseif gi == FIXED then
            e.sire[gi] = e.base[gi] or EMPTY
        end
    end
    if e.sireShape then setShape(e.ped, e.sireShape) end
    if applyLook(e, list, cur, back, false) == 0 then
        InvokeNative(N_UPDATE, e.ped, false, true, true, true, false)
    end
end

M.shown = function(e)
    local a = InvokeNative(N_GET_ALPHA, e.ped, RINT())
    local v = IsEntityVisible(e.ped)
    return a, v == true or (math.type(v) == 'integer' and v ~= 0)
end

M.hinted = function(now)
    if now - M.hintAt >= M.HINT_MS then
        M.hintAt = now
        local okN, f = pcall(IsNuiFocused)
        local okC, c = pcall(GetRenderingCam)
        M.nui = okN and (f == true or (math.type(f) == 'integer' and f ~= 0)) or false
        M.cam = okC and type(c) == 'number' and c or nil
        M.hint = M.nui or (M.cam ~= nil and M.cam ~= -1)
    end
    return M.hint
end

M.release = function(e, now, tripped)
    if e.state == 'active' or e.state == 'backoff' then pcall(giveBack, e) end
    local set = e.id and byId[e.id]
    if set then
        set[e] = nil
        if next(set) == nil then byId[e.id] = nil end
    end
    M.wait[e] = nil
    e.id, e.look, e.src, e.sire, e.sireOwn, e.base, e.base0 = nil, nil, nil, nil, nil, nil, nil
    e.hotUntil, e.lateUntil, e.maskDue, e.mOff, e.mSeed, e.mSnap = nil, nil, nil, nil, nil, nil
    e.mSnapOk, e.mUndo, e.mHideTrip = nil, nil, nil
    if e.mDressAt then e.mBack = now end
    if tripped then
        e.mTripped = true
    else
        e.menu, e.waited = nil, nil
    end
    local s = e.state
    if s == 'active' or s == 'backoff' or s == 'show' or s == 'new' then
        e.state = 'new'
        e.mNext = tripped and M.block[e.mId] or now
        e.nextCheck = now + RECHECK_MS
        slowL[#slowL + 1] = e
    end
end

M.trip = function(e, id, now, mark)
    e.mTrips = (e.mTrips or 0) + 1
    if mark then e.mTripped = true end
    stats.trips = stats.trips + 1
    local t = M.trips[id]
    if not t then
        t = {}
        M.trips[id] = t
    end
    while t[1] and now - t[1] >= M.TRIP_WINDOW_MS do table.remove(t, 1) end
    t[#t + 1] = now
    if #t < M.TRIPS then return false end
    return M.breaker(e, id, now, ('horse %d: Sire hid or replaced its dressed menu horse %d times in %d s'):format(
        id, M.TRIPS, M.TRIP_WINDOW_MS // 1000))
end

M.breaker = function(e, id, now, why)
    M.trips[id] = nil
    M.block[id] = now + M.BLOCK_MS
    stats.blocks = stats.blocks + 1
    log(why .. ('; inside Sire menus this horse keeps its Sire look for %d minutes'):format(M.BLOCK_MS // 60000))
    local list = {}
    for x in pairs(byId[id] or {}) do
        if x.menu then list[x] = true end
    end
    for x in pairs(M.wait) do
        if x.mId == id then list[x] = true end
    end
    if e.mId == id then list[e] = true end
    for x in pairs(list) do M.release(x, now, true) end
    return true
end

M.check = function(e, now)
    if now < (e.mNext or 0) and not (e.mN and count(e.ped) ~= e.mN) then return false end
    if e.first <= (M.since or now) then return false end
    if e.mA == nil then
        local a = InvokeNative(N_GET_ALPHA, e.ped, RINT())
        e.mA = math.type(a) == 'integer' and a or 255
    end
    if e.mA >= 255 and not M.hinted(now) then return false end
    M.n = nil
    local id = identify(e)
    e.mN = nil
    if not id then
        if M.n ~= 0 and (e.mA >= 255 or now - e.first >= M.SHOW_MS) then
            e.mNext = now + FAST_CHECK_MS
            if e.mA < 255 then e.mN = M.n end
        end
        return false
    end
    local b = M.block[id]
    if b and now < b then
        e.mNext = b
        return false
    end
    e.mId = id
    if not e.menu then
        e.menu = true
        stats.found = stats.found + 1
    end
    e.state = 'show'
    e.waitFrom = now
    e.waitEnd = now + (e.waited and 0 or M.SHOW_MS)
    e.waited = true
    M.wait[e] = true
    return true
end

M.dress = function(e, now)
    local id = e.mId
    local at = M.gone[id]
    if at then
        M.gone[id] = nil
        if math.abs(e.first - at) <= M.GONE_MS and M.trip(e, id, now, false) then return end
    end
    local b = M.block[id]
    if b and now < b then
        M.release(e, now, true)
        return
    end
    firstApply(e, now)
end

M.netted = function(e, now)
    e.net, e.menu, e.mSeed, e.mOff, e.mUndo = true, nil, nil, nil, nil
    e.hotUntil, e.lateUntil = 0, 0
    if ASK_CALLED and e.id and not e.asked then
        e.asked = true
        pcall(askCalled, e, e.id, now)
    end
end

M.seed = function(e, now, changed)
    if changed then
        e.mSeed, e.cSeed = nil, nil
    elseif now >= (e.mSeed or e.cSeed) then
        e.mSeed, e.cSeed = nil, nil
        if M.on and e.id and not M.saved[e.id] then
            local copy = {}
            for gi = 1, NG - 1 do
                local g = e.base[gi] or EMPTY
                copy[gi] = { hash = g.hash, n = g.n }
            end
            M.saved[e.id] = copy
        end
    end
end

M.onScreen = function(e, now)
    if now >= (e.mNetAt or 0) then
        e.mNetAt = now + M.NET_MS
        local n = NetworkGetEntityIsNetworked(e.ped)
        if n and n ~= 0 then
            M.netted(e, now)
            return true
        end
    end
    local a, v = M.shown(e)
    if a == 255 and v then
        if e.mOff then
            e.mOff = nil
            e.mUndo = not e.mHideTrip
        end
        return true
    end
    if not e.mOff then
        e.mOff = true
        e.mHideTrip = now - (e.mWriteAt or now) <= M.LIFE_MS
        if e.mHideTrip then M.trip(e, e.id, now, true) end
    end
    return false
end

M.undo = function(e, now, cur)
    e.mUndo = nil
    local own = ownership(e)
    local wrote = false
    for gi = 1, NG do
        local base = e.base[gi] or EMPTY
        if not own[gi] and not same(targetOf(e, gi, own), base) then
            if not same(cur[gi], base) then return false end
            wrote = true
        end
    end
    return wrote and M.trip(e, e.id, now, true)
end

M.lostSet = function(e, cur, own)
    local lost
    local base, base0 = e.base, e.base0
    for gi = 1, NG do
        if not own[gi] then
            local g = cur[gi]
            local b = base[gi] or EMPTY
            if (same(g, b) or same(g, base0[gi] or b)) and not same(g, e.look.g[gi]) then
                lost = lost or {}
                lost[gi] = true
            end
        end
    end
    return lost
end

M.unseen = function(e, cur, own)
    local got = e.got
    for gi = 1, NG do
        if not same(cur[gi], targetOf(e, gi, own)) then got[gi] = nil end
    end
end

M.lost = function(e, now, cur, own)
    local lost = M.lostSet(e, cur, own)
    if not lost and now - (e.mWriteAt or 0) >= M.LOST_MS then
        e.mConf, e.mLost, e.mFights, e.mHolds = true, 0, 0, nil
    end
    return lost
end

M.retry = function(e, now, changed, lost, cur, own, list, n)
    for gi in pairs(changed) do
        if not lost[gi] and not same(cur[gi], targetOf(e, gi, own)) then
            e.mLost = 0
            return true
        end
    end
    if e.mConf then
        e.mConf, e.mLost = nil, 0
        return true
    end
    if now - (e.mWriteAt or 0) < M.RETRY_MS then
        pickSentinel(e, list, n, own)
        return false
    end
    e.mLost = (e.mLost or 0) + 1
    stats.undone = stats.undone + 1
    if e.mLost <= M.LOST_FREE then return true end
    e.mFights = (e.mFights or 0) + 1
    e.mLost = M.LOST_FREE - 1
    stats.holds = stats.holds + 1
    local t = e.mHolds or {}
    e.mHolds = t
    while t[1] and now - t[1] >= M.TRIP_WINDOW_MS do table.remove(t, 1) end
    t[#t + 1] = now
    if #t >= M.TRIPS then
        M.breaker(e, e.id, now, ('horse %d: Sire put its own look back over the Gum look of a menu horse '
            .. 'again after %d waits'):format(e.id or 0, M.TRIPS - 1))
        return false
    end
    local hold = M.HOLD_MS
    for _ = 2, e.mFights do hold = math.min(hold * 2, M.HOLD_MAX_MS) end
    logOnce('undone' .. tostring(e.id), ('horse %d: Sire put its own look back over the Gum look of a menu horse '
        .. '%d times in a row; the add-on waits %d ms, then tries once more'):format(e.id or 0, M.LOST_FREE + 1, hold))
    e.state = 'backoff'
    e.waitUntil = now + hold
    return false
end

M.step = function(now)
    local budget = MAX_SETTLE
    local dress = MAX_APPLY
    for e in pairs(M.wait) do
        if e.state ~= 'show' or not alive(e) then
            M.wait[e] = nil
        elseif budget > 0 then
            budget = budget - 1
            local a, v = M.shown(e)
            if a == 255 and v then
                if dress > 0 then
                    dress = dress - 1
                    guarded(M.dress, e, now)
                    if e.state ~= 'show' then M.wait[e] = nil end
                end
            else
                if a == 0 then e.mZeroF = frameNo end
                if v and math.type(a) == 'integer' and a > 0 and not e.mSnap then
                    local ok, _, cur, n = pcall(readAll, e.ped, false)
                    if ok and n > 0 then
                        e.mSnap = cur
                        e.mSnapOk = e.mZeroF ~= nil and frameNo - e.mZeroF <= 2
                    end
                end
                if now >= e.waitEnd then
                    M.wait[e] = nil
                    e.state = 'new'
                    e.mNext = now + ((now - e.first < FAST_MS) and FAST_CHECK_MS or RECHECK_MS)
                    e.nextCheck = e.mNext
                    slowL[#slowL + 1] = e
                end
            end
        end
    end
end

M.off = function(now)
    for _, e in pairs(known) do
        if type(e) == 'table' and e.menu and e.state ~= 'gone' then pcall(M.release, e, now, false) end
    end
end

local function menuLab()
    local MODES = {
        sire = 'menu mode sire: horses inside Sire menus are left alone. They show the Sire look.',
        gum = 'menu mode gum: a horse inside a Sire menu is never hidden. It gets the Gum look in the frame Sire '
            .. 'shows it; a part Sire changes there shows the Sire version.',
    }
    local SAMPLE_AT = { 300, 1000, 2000 }
    local TICK_MS = 250
    local KEEP = 8
    local ring = {}
    local born = {}
    local calledLocal, calledMax = 0, 0

    local function modeName()
        return M.on and 'gum' or 'sire'
    end

    local function yes(v)
        return v == true or (math.type(v) == 'integer' and v ~= 0)
    end

    local function sample(ped, age)
        local s = { t = age }
        local ok, a = pcall(InvokeNative, N_GET_ALPHA, ped, RINT())
        if ok and math.type(a) == 'integer' then s.a = a end
        local okv, v = pcall(IsEntityVisible, ped)
        if okv then s.v = yes(v) end
        local okr, r = pcall(InvokeNative, N_READY, ped)
        if okr then s.r = yes(r) end
        local okn, n = pcall(NetworkGetEntityIsNetworked, ped)
        if okn then s.n = yes(n) end
        return s
    end

    local function first(e, now)
        local n = NetworkGetEntityIsNetworked(e.ped)
        if n and n ~= 0 then
            e.lab = false
            return
        end
        local dist = #(GetEntityCoords(e.ped) - GetFinalRenderedCamCoord())
        if dist > FRESH_RANGE then
            e.lab = 'far'
            return
        end
        local r = { e = e, ped = e.ped, model = e.model, first = now, mode = modeName(), s = {}, due = 1, tick = now }
        r.s[1] = sample(e.ped, 0)
        r.last = r.s[1]
        e.lab = r
        ring[#ring + 1] = r
        if #ring > KEEP then table.remove(ring, 1) end
        born[#born + 1] = now
        if #born > 64 then table.remove(born, 1) end
    end

    local function update(r, e, now)
        local age = now - r.first
        local due = SAMPLE_AT[r.due]
        local slot
        if due and age >= due then
            slot = r.due + 1
        elseif now - r.tick < TICK_MS then
            return
        end
        if poolFrame ~= frameNo and not DoesEntityExist(r.ped) then
            r.goneAt = now
            return
        end
        local s = sample(r.ped, age)
        if slot then
            r.due = slot
            r.s[slot] = s
        end
        r.tick = now
        r.last = s
        if e.net and not r.netAt then r.netAt = age end
        if e.net and e.appliedAt and not r.counted then
            r.counted = true
            calledLocal = calledLocal + 1
            local d = e.appliedAt - r.first
            if d > calledMax then calledMax = d end
        end
    end

    local function step()
        local now = lastNow
        if not now then return end
        for k = 1, #ring do
            local r = ring[k]
            if not r.goneAt then
                local e = r.e
                if e.state == 'gone' or (poolFrame == frameNo and e.seen ~= frameNo) then
                    r.goneAt = now
                else
                    update(r, e, now)
                end
            end
        end
    end

    local function setMode(m)
        local now = GetGameTimer()
        if m ~= 'gum' and M.on then M.off(now) end
        if m == 'gum' and not M.on then
            M.since = lastNow or M.since
            for _, x in pairs(known) do
                if type(x) == 'table' then x.mA = nil end
            end
        end
        M.on = m == 'gum'
    end

    local function yn(v)
        if v == nil then return '?' end
        return v and 'yes' or 'no'
    end

    local function st(s)
        if not s then return 'none' end
        return ('%s/%s/%s'):format(tostring(s.a or '?'), yn(s.v), yn(s.r))
    end

    local function wrote(r)
        local e = r.e
        local out = {}
        if e.hideAt then
            out[#out + 1] = ('hid at %d ms'):format(e.hideAt - r.first)
            if e.appliedAt then out[#out + 1] = ('dressed at %d ms'):format(e.appliedAt - r.first) end
        elseif e.mDressAt then
            out[#out + 1] = ('dressed at %d ms, never hidden'):format(e.mDressAt - r.first)
            out[#out + 1] = ('Sire changes %d'):format(e.mChanges or 0)
        elseif e.menu and e.waited then
            out[#out + 1] = 'waited for Sire to show it, not dressed'
        end
        if e.mTrips then out[#out + 1] = ('trips %d'):format(e.mTrips) end
        if e.mBack then out[#out + 1] = ('Sire look given back at %d ms'):format(e.mBack - r.first) end
        local b = e.mId and M.block[e.mId]
        if b and (lastNow or 0) < b then out[#out + 1] = 'breaker: Sire look for this horse' end
        if r.netAt then out[#out + 1] = ('networked at %d ms'):format(r.netAt) end
        if #out == 0 then return 'no write' end
        return table.concat(out, ', ')
    end

    local function report()
        local now = GetGameTimer()
        local recent = 0
        for k = 1, #born do
            if now - born[k] <= 10000 then recent = recent + 1 end
        end
        log(('menu mode %s | new local horses in the last 10 s: %d'):format(modeName(), recent))
        log(('Sire re-dress seen %d | called horses first seen local %d, dressed after %d ms at most'):format(stats.redress, calledLocal, calledMax))
        local okN, f = pcall(IsNuiFocused)
        local okC, c = pcall(GetRenderingCam)
        log(('menu horses dressed %d, Sire changes kept %d, trips %d, breaker %d | menu hint now: NUI %s, camera %s')
            :format(stats.menu, stats.menuChanges, stats.trips, stats.blocks, okN and yn(yes(f)) or '?',
            okC and tostring(c) or '?'))
        if #ring == 0 then
            log('no local horse seen near the camera yet')
            return
        end
        for k = 1, #ring do
            local r = ring[k]
            local here = not r.goneAt and DoesEntityExist(r.ped)
            local age = (r.goneAt or now) - r.first
            local s = here and sample(r.ped, age) or r.last
            log(('local horse %s model %s, mode %s, %s %d ms, add-on: %s'):format(tostring(r.ped), hex(r.model), r.mode,
                here and 'here for' or 'gone after', age, wrote(r)))
            log(('  alpha/visible/ready: first %s, 300 ms %s, 1 s %s, 2 s %s, %s %s'):format(st(r.s[1]), st(r.s[2]), st(r.s[3]), st(r.s[4]),
                here and 'now' or 'last', st(s)))
        end
    end

    local DUMP_RANGE = 15.0
    local DUMP_HORSES = 12
    local dumpLines = 0

    local function dumpLog(s)
        if #s > 184 then s = s:sub(1, 181) .. '...' end
        dumpLines = dumpLines + 1
        log(s)
    end

    local function gtext(hash, n)
        if hash == nil or n == nil then return '-' end
        if n == 0 then return 'none' end
        return ('%s/%d'):format(hex(hash), n)
    end

    local function gref(o, g)
        if not o then return '-' end
        if same(o, g) then return '=' end
        return gtext(o.hash, o.n)
    end

    local function horseNoCache(model)
        local v = horseModel[model]
        if v ~= nil then return v end
        return yes(InvokeNative(N_IS_HORSE, model))
    end

    local function lookNote(id, model)
        local lk = horses[id]
        if not lk then return ' (not in data)' end
        if lk.m ~= model then return ' (look model ' .. hex(lk.m) .. ')' end
        return ''
    end

    local function markerOf(ped, model)
        local n = count(ped)
        for i = 0, n - 1 do
            if guid(ped, i) == MARK_D then
                local _, t0, t1, t2 = InvokeNative(N_TINT, ped, i, PVI(), PVI(), PVI(), PVI())
                local id = Marker.decode(t0, t1, t2, model)
                if id then return tostring(id) .. lookNote(id, model), n end
                return ('none (eyelash %s/%s/%s)'):format(tostring(t0), tostring(t1), tostring(t2)), n
            end
        end
        return 'none (no marker part)', n
    end

    local function dumpHorses(now)
        local cam = GetFinalRenderedCamCoord()
        local pool = GetGamePool('CPed')
        local list, others = {}, 0
        for i = 1, #pool do
            local ped = pool[i]
            local d = #(GetEntityCoords(ped) - cam)
            if d <= DUMP_RANGE then
                local model = u32(GetEntityModel(ped) or 0)
                if model ~= 0 and horseNoCache(model) then
                    list[#list + 1] = { p = ped, model = model, d = d }
                else
                    others = others + 1
                end
            end
        end
        table.sort(list, function(x, y)
            if x.d ~= y.d then return x.d < y.d end
            return x.p < y.p
        end)
        local okN, f = pcall(IsNuiFocused)
        local okC, c = pcall(GetRenderingCam)
        dumpLog(('dump at %d ms | mode %s | NUI %s, camera %s | pool peds %d, within %d m of the camera: horses %d, other peds %d | re-dress %d, put back %d, applied %d'):format(
            now, modeName(), okN and yn(yes(f)) or '?', okC and tostring(c) or '?', #pool, floor(DUMP_RANGE), #list, others,
            stats.redress, stats.restored, stats.applies))
        for k = 1, math.min(#list, DUMP_HORSES) do
            local x = list[k]
            local ped = x.p
            local v = known[ped]
            local e = type(v) == 'table' and v or nil
            local a = InvokeNative(N_GET_ALPHA, ped, RINT())
            local who = 'local'
            x.net = yes(NetworkGetEntityIsNetworked(ped))
            if x.net then
                who = ('net %s %s'):format(tostring(NetworkGetNetworkIdFromEntity(ped)),
                    NetworkGetEntityOwner(ped) == PlayerId() and 'mine' or 'other')
            end
            local mk, n = markerOf(ped, x.model)
            local st2
            if e then
                st2 = 'add-on: state ' .. tostring(e.state) .. (e.id and (', id ' .. e.id) or '') .. ', menu ' .. (e.menu and 'yes' or 'no')
            elseif v ~= nil then
                st2 = 'add-on: seen as not a horse'
            else
                st2 = 'not known to the add-on'
            end
            dumpLog(('dump horse %d/%d ped %s %s, model %s, %.1f m, alpha %s, visible %s, parts %d | %s | marker %s'):format(
                k, #list, tostring(ped), who, hex(x.model), x.d, tostring(a), yn(yes(IsEntityVisible(ped))), n, st2, mk))
        end
        if #list > DUMP_HORSES then dumpLog(('dump: %d more horses within %d m not listed'):format(#list - DUMP_HORSES, floor(DUMP_RANGE))) end
        return list
    end

    local function since(now, t)
        if not t then return '-' end
        return tostring(now - t)
    end

    local function dumpDetail(x, k, now)
        local ped = x.p
        local v = known[ped]
        local e = type(v) == 'table' and v or nil
        local plist, cur, n = readAll(ped, true)
        local mk, extra = nil, 0
        for _, t in ipairs(plist) do
            if t[1] == MARK_D then
                if mk then extra = extra + 1 else mk = t end
            end
        end
        local mid = mk and Marker.decode(mk[6], mk[7], mk[8], x.model) or nil
        local id = (e and e.id) or mid
        local look, from = e and e.look, 'add-on'
        if not look and mid and horses[mid] and horses[mid].m == x.model then look, from = horses[mid], 'marker' end
        local m = id and masks[id] or 0
        dumpLog(('dump horse %d detail ped %s: marker %s%s, add-on id %s (%s), Gum look %s, mask %d, state %s, menu %s, off-screen %s, hidden %s, ready %s'):format(
            k, tostring(ped), mid and (tostring(mid) .. lookNote(mid, x.model)) or 'none', extra > 0 and (' (+' .. extra .. ' more marker parts)') or '',
            tostring(e and e.id or '-'), tostring(e and e.src or '-'), look and ('#' .. tostring(look.n) .. ' from ' .. from) or 'none',
            m, e and tostring(e.state) or 'not known', (e and e.menu) and 'yes' or 'no', (e and e.mOff) and 'yes' or 'no',
            (e and e.hidden) and 'yes' or 'no', yn(yes(InvokeNative(N_READY, ped)))))
        if e then
            local b = id and M.block[id]
            dumpLog(('dump detail: dressed %s ms ago, last menu write %s ms ago, applies %d, Sire changes %d, trips %d, breaker %s, Sire look given back %s, undone %d, holds %d'):format(
                since(now, e.mDressAt or e.appliedAt), since(now, e.mWriteAt), e.applies or 0, e.mChanges or 0, e.mTrips or 0,
                (b and now < b) and 'on' or 'off', e.mBack and 'yes' or 'no', e.mLost or 0, e.mFights or 0))
            local inList = false
            for j = 1, #actL do
                if actL[j] == e then
                    inList = true
                    break
                end
            end
            dumpLog(('dump detail watch: in list %s, in range %s, near %s, hot %s, next full read in %s ms, sentinel part %s, part count then %s, now %d'):format(
                yn(inList), yn(e.inRange == true), yn(e.near == true), yn(now < (e.hotUntil or 0)),
                e.nextWatch and tostring(e.nextWatch - now) or '-', tostring(e.sentIdx), tostring(e.sentCount), n))
        end
        local own = e and e.look and e.sireOwn and e.base and e.sire and ownership(e) or nil
        local sv = id and M.saved[id]
        local bad = {}
        for gi = 1, NG do
            local g = cur[gi]
            local gum = look and look.g[gi]
            local base = e and e.base and e.base[gi]
            local s = sv and sv[gi]
            local hit = {}
            if gum and same(g, gum) then hit[#hit + 1] = 'Gum target' end
            if base and same(g, base) then hit[#hit + 1] = 'Sire base' end
            if s and same(g, s) then hit[#hit + 1] = 'saved Sire' end
            local want = ''
            if own then
                local why = ''
                if own[gi] then why = (m & BIT[gi]) ~= 0 and ' (saved in Sire)' or ' (changed now)' end
                want = (' | wants %s%s: %s'):format(own[gi] and 'Sire' or 'Gum', why, same(g, targetOf(e, gi, own)) and 'met' or 'NOT met')
            end
            local seen = ''
            if e and e.got then
                if e.got[gi] == g.hash and e.gotN[gi] == g.n then
                    seen = ' | seen = now'
                else
                    seen = ' | seen ' .. gtext(e.got[gi], e.gotN[gi])
                    bad[#bad + 1] = GROUPS[gi]
                end
            end
            dumpLog(('dump %s now %s: %s | Gum %s, base %s, saved %s%s%s'):format(GROUPS[gi], gtext(g.hash, g.n),
                #hit > 0 and table.concat(hit, ' + ') or 'other', gref(gum, g), gref(base, g), gref(s, g), want, seen))
            if gum and not same(g, gum) and not (own and own[gi]) then
                local on = {}
                for _, t in ipairs(g.tags) do on[t.h] = true end
                local miss = {}
                for _, t in ipairs(gum.tags) do
                    if not on[t.h] then miss[#miss + 1] = ('%s %d/%d/%d'):format(hex(t[1]), t[6], t[7], t[8]) end
                end
                if #miss > 0 then dumpLog(('dump %s Gum parts not on the ped: %s'):format(GROUPS[gi], table.concat(miss, ', '))) end
            end
        end
        if e and e.got then
            dumpLog(('dump detail: the add-on last read equals the live read: %s'):format(
                #bad == 0 and ('yes, %d of %d groups'):format(NG, NG) or ('no, differs in ' .. table.concat(bad, ', '))))
        else
            dumpLog('dump detail: the add-on has no last read of this ped')
        end
        for _, t in ipairs(plist) do
            local c = InvokeNative(N_CATEGORY, ped, t.i, 6, RINT())
            local name = 'other'
            if t.g then
                name = GROUPS[t.g]
                if look then
                    for _, q in ipairs(look.g[t.g].tags) do
                        if q.h == t.h then
                            name = name .. ', in Gum look'
                            break
                        end
                    end
                end
                local bt = e and e.base and e.base[t.g] and e.base[t.g].tags
                if bt then
                    for _, q in ipairs(bt) do
                        if q.h == t.h then
                            name = name .. ', in Sire base'
                            break
                        end
                    end
                end
            elseif sireKeeps[t[1]] then
                name = 'tas2, left to Sire'
            end
            if t[1] == MARK_D then name = name .. ', marker ' .. tostring(Marker.decode(t[6], t[7], t[8], x.model) or 'none') end
            dumpLog(('dump part %d: d %s a %s n %s m %s p %s t %s/%s/%s cat %s %s'):format(t.i, hex(t[1]), hex(t[2]), hex(t[3]),
                hex(t[4]), hex(t[5]), tostring(t[6]), tostring(t[7]), tostring(t[8]), hex(math.type(c) == 'integer' and c or 0), name))
        end
    end

    local function dump(arg)
        dumpLines = 0
        local now = GetGameTimer()
        local list = dumpHorses(now)
        local pick = type(arg) == 'string' and arg:match('^%d+$') and tonumber(arg) or nil
        if #list == 0 then
            dumpLog(('dump: no horse within %d m of the camera'):format(floor(DUMP_RANGE)))
        elseif pick then
            if pick >= 1 and pick <= math.min(#list, DUMP_HORSES) then
                dumpDetail(list[pick], pick, now)
            else
                dumpLog(('dump: no horse %s in the list'):format(tostring(pick)))
            end
        else
            dumpDetail(list[1], 1, now)
            if list[1].net then
                for k = 2, math.min(#list, DUMP_HORSES) do
                    if list[k].net == false then
                        dumpDetail(list[k], k, now)
                        break
                    end
                end
            end
        end
        log(('dump end: %d lines before this one'):format(dumpLines))
    end

    local baseCheck = checkOne
    checkOne = function(e, now)
        local r = e.lab
        if r == nil or r == 'far' then
            if not pcall(first, e, now) then e.lab = false end
        end
        return baseCheck(e, now)
    end

    local baseFrame = frame
    frame = function()
        baseFrame()
        local ok, err = pcall(step)
        if not ok then logOnce('lab', 'menu test error: ' .. tostring(err)) end
    end

    debugCommand = function(a, b)
        if type(a) == 'string' and a:lower() == 'menu' then
            local m = type(b) == 'string' and b:lower() or ''
            if MODES[m] then
                setMode(m)
                log(MODES[m])
            else
                log('menu modes: sire, gum. Now: ' .. modeName() .. '. Type: horselook menu gum')
            end
            return
        end
        if type(a) == 'string' and a:lower() == 'dump' then
            dump(b)
            return
        end
        debugNearest()
        report()
    end
end

if DEBUG then menuLab() end

AddEventHandler('onResourceStop', function(name)
    if name ~= GetCurrentResourceName() then return end
    showAll()
    for _, e in pairs(known) do
        if type(e) == 'table' then pcall(giveBack, e) end
    end
end)

CreateThread(function()
    local ok, loaded = pcall(loadGroups)
    if ok and loaded then ok, loaded = pcall(loadLooks) end
    if not ok then
        log('could not read the data files: ' .. tostring(loaded))
        return
    end
    if not loaded then return end
    if not USE_MARKER and not BAG_KEY then
        log('Config.UseMarker is false and no state bag key is set. Nothing will be changed.')
        return
    end
    if Cfg.MenuHorses ~= nil and Cfg.MenuHorses ~= 'sire' and Cfg.MenuHorses ~= 'gum' then
        log("Config.MenuHorses must be 'sire' (Sire menu horses keep the Sire look) or 'gum' "
            .. "(they get the Gum look when Sire shows them, never hidden). Using 'sire'.")
    end
    pcall(readAllBuckets)
    local errs, loops, calm, slow = 0, 0, 0, false
    while true do
        local fine, err = pcall(frame)
        loops = loops + 1
        if loops >= 600 then loops, errs = 0, 0 end
        if fine then
            calm = calm + 1
            if slow and calm >= 10 then slow = false end
        else
            errs = errs + 1
            calm = 0
            logOnce('frame', 'error: ' .. tostring(err))
            pcall(showStuck)
            if errs >= 100 and not slow then
                slow = true
                showAll()
                logOnce('stopped', 'too many errors; the add-on now checks only once per second')
            end
        end
        Wait(slow and 1000 or 0)
    end
end)
