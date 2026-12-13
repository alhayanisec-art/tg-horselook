local RES = GetCurrentResourceName()
local VERSION = GetResourceMetadata(RES, 'version', 0) or '2.0.5.2'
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
local PASS_MS = floor(setting(Cfg.ServerRecheckMinutes, 1, 1, 1440) * 60000)
local CHUNK = floor(setting(Adv.ServerChunk, 100, 50, 5000))
local BUCKETS = floor(setting(Adv.MaskBuckets, 32, 1, 256))
local PER_PLAYER = floor(setting(Adv.ServerRequestsPerMin, 10, 1, 120))
local PER_ID_MS = 10000
local FIRST_MS = 2000
local FOLLOW_MS = 15000
local MAX_PENDING = 200
local BATCH = 50
local DB_TIMEOUT_MS = 60000
local PREFIX = 'tghl:m:'
local TABLE = type(Cfg.SireTable) == 'string' and Cfg.SireTable:match('^[%w_]+$') and Cfg.SireTable or 'sirevlc_horses_v3'
local DEBUG = Cfg.Debug == true

local logged = {}
local masks = {}
local known = {}
local knownCount = 0
local published = {}
local tokens = {}
local pending = {}
local pendingCount = 0
local follow = {}
local lastCheck = {}
local busy = false
local busySince = 0
local nextPass = 0
local passes = 0
local lastPassMs = 0
local stats = { requests = 0, dropped = 0, checks = 0, writes = 0 }
local SQL_CHUNK, SQL_IDS
local MARK_BIT = 0
local lastDbError

local function log(msg)
    print('[tg-horselook] ' .. msg)
end

local function logOnce(key, msg)
    if logged[key] then return end
    logged[key] = true
    log(msg)
end

local function loadGroups()
    local raw = LoadResourceFile(RES, 'data/groups.json')
    if not raw or raw == '' then return nil, 'data/groups.json is missing' end
    local ok, data = pcall(json.decode, raw)
    if not ok or type(data) ~= 'table' or data.v ~= 2 or type(data.groups) ~= 'table' or type(data.keys) ~= 'table' or type(data.bits) ~= 'table' then
        return nil, 'data/groups.json is broken'
    end
    local out = {}
    local mark
    local mk = data.marker
    if type(mk) == 'table' and mk.bit ~= nil then
        local bit = tonumber(mk.bit)
        if not bit or bit <= 0 or bit ~= floor(bit) or type(mk.keys) ~= 'table' or #mk.keys == 0 then
            return nil, 'data/groups.json has a bad marker bit'
        end
        local list = {}
        for _, k in ipairs(mk.keys) do
            if type(k) ~= 'string' or not k:match('^[A-Z][A-Z0-9_]*$') then
                return nil, 'data/groups.json has a bad key ' .. tostring(k)
            end
            list[#list + 1] = k
        end
        mark = { bit = floor(bit), keys = list }
    end
    for _, name in ipairs(data.groups) do
        local bit = tonumber(data.bits[name])
        local keys = data.keys[name]
        if type(name) ~= 'string' or not bit or bit <= 0 or bit ~= floor(bit) or type(keys) ~= 'table' or #keys == 0 then
            return nil, 'data/groups.json has a bad group ' .. tostring(name)
        end
        local list = {}
        for _, k in ipairs(keys) do
            if type(k) ~= 'string' or not k:match('^[A-Z][A-Z0-9_]*$') then
                return nil, 'data/groups.json has a bad key ' .. tostring(k)
            end
            list[#list + 1] = k
        end
        out[#out + 1] = { name = name, bit = floor(bit), keys = list }
        if mark and (mark.bit & floor(bit)) ~= 0 then
            return nil, 'data/groups.json has a bad marker bit'
        end
    end
    return out, mark
end

local NUM = "'^-{0,1}[0-9]+([.][0-9]+){0,1}$'"

local function keyEq(k)
    local b = "JSON_VALUE(t.base, '$." .. k .. "')"
    local c = "JSON_VALUE(h.ELEMENTS, '$." .. k .. "')"
    return '(' .. b .. ' <=> ' .. c .. ' OR ' .. b .. ' IS NULL OR (' .. b .. ' REGEXP ' .. NUM .. ' AND ' .. c .. ' REGEXP ' .. NUM .. ' AND ' .. b .. ' + 0 = ' .. c .. ' + 0))'
end

local function buildSql(groups, mark)
    local parts = {}
    for _, g in ipairs(groups) do
        local eqs = {}
        for _, k in ipairs(g.keys) do eqs[#eqs + 1] = keyEq(k) end
        parts[#parts + 1] = 'IF(' .. table.concat(eqs, ' AND ') .. ', 0, ' .. g.bit .. ')'
    end
    if mark then
        local eqs = {}
        for _, k in ipairs(mark.keys) do eqs[#eqs + 1] = keyEq(k) end
        parts[#parts + 1] = 'IF(' .. table.concat(eqs, ' AND ') .. ', 0, ' .. mark.bit .. ')'
    end
    local maskExpr = '(' .. table.concat(parts, ' | ') .. ')'
    local head = 'SELECT t.look_id AS id, t.mask AS saved, t.crc AS crc, IF(h.ID IS NULL OR h.ELEMENTS IS NULL, 0, 1) AS found, CRC32(h.ELEMENTS) AS now_crc, '
        .. 'IF(h.ID IS NULL OR h.ELEMENTS IS NULL OR t.crc <=> CRC32(h.ELEMENTS), NULL, IF(JSON_VALID(h.ELEMENTS), ' .. maskExpr .. ', NULL)) AS m '
        .. 'FROM tg_horselook t LEFT JOIN `' .. TABLE .. '` h ON h.ID = t.sire_id '
    return head .. 'WHERE t.look_id > ? ORDER BY t.look_id LIMIT ?', head .. 'WHERE t.look_id IN (%s)'
end

local function dbQuery(sql, params, cb)
    local done = false
    local function finish(rows, why)
        if done then return end
        done = true
        if rows == nil and type(why) == 'string' then
            lastDbError = (why:match('([^\n]*)$') or ''):sub(1, 200)
            logOnce('dberr', 'database error: ' .. lastDbError)
        end
        local ok, err = pcall(cb, rows)
        if not ok then logOnce('cb' .. tostring(err), 'error: ' .. tostring(err)) end
    end
    local ok, err = pcall(function()
        if type(MySQL) == 'table' and MySQL.query then
            MySQL.query(sql, params, finish)
        elseif GetResourceState('oxmysql') == 'started' then
            exports.oxmysql:query(sql, params, finish)
        else
            error('oxmysql is not running')
        end
    end)
    if not ok then
        logOnce('db', 'cannot reach the database (' .. tostring(err) .. '). Part changes made in Sire are only seen by players nearby.')
        finish(nil)
        return
    end
    SetTimeout(DB_TIMEOUT_MS, function()
        if not done then
            logOnce('dbslow', 'the database did not answer for ' .. floor(DB_TIMEOUT_MS / 1000) .. ' s; will try again later.')
            finish(nil)
        end
    end)
end

local function dbUpdate(sql, params, cb)
    local done = false
    local function finish(r, why)
        if done then return end
        done = true
        if r == nil and type(why) == 'string' then
            logOnce('dbwrite', 'database error while saving: ' .. (why:match('([^\n]*)$') or ''):sub(1, 200))
        end
        if cb then pcall(cb, r) end
    end
    local ok = pcall(function()
        if type(MySQL) == 'table' and MySQL.update then
            MySQL.update(sql, params, finish)
        elseif type(MySQL) == 'table' and MySQL.query then
            MySQL.query(sql, params, finish)
        else
            exports.oxmysql:update(sql, params, finish)
        end
    end)
    if not ok then
        finish(nil)
        return
    end
    SetTimeout(DB_TIMEOUT_MS, function() finish(nil) end)
end

local function publish()
    local lists = {}
    for b = 0, BUCKETS - 1 do lists[b] = {} end
    local ids = {}
    for id in pairs(masks) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local l = lists[id % BUCKETS]
        l[#l + 1] = id
        l[#l + 1] = masks[id]
    end
    local changed = 0
    for b = 0, BUCKETS - 1 do
        local sig = table.concat(lists[b], ',')
        if published[b] ~= sig then
            published[b] = sig
            GlobalState[PREFIX .. b] = lists[b]
            changed = changed + 1
        end
    end
    return changed
end

local WRITE_BATCH = 100

local function writeMasks(list, i)
    i = i or 1
    if i > #list then return end
    local last = math.min(#list, i + WRITE_BATCH - 1)
    local maskCase, crcCase, ids, params = {}, {}, {}, {}
    for k = i, last do
        maskCase[#maskCase + 1] = 'WHEN ? THEN ?'
        params[#params + 1] = list[k][1]
        params[#params + 1] = list[k][2]
    end
    for k = i, last do
        crcCase[#crcCase + 1] = 'WHEN ? THEN ?'
        params[#params + 1] = list[k][1]
        params[#params + 1] = list[k][3]
    end
    for k = i, last do
        ids[#ids + 1] = '?'
        params[#params + 1] = list[k][1]
    end
    stats.writes = stats.writes + 1
    local keep = MARK_BIT > 0 and ('(mask & ~' .. MARK_BIT .. ')') or 'mask'
    local sql = 'UPDATE tg_horselook SET mask = ' .. keep .. ' | (CASE look_id ' .. table.concat(maskCase, ' ') .. ' ELSE 0 END), crc = CASE look_id '
        .. table.concat(crcCase, ' ') .. ' ELSE crc END WHERE look_id IN (' .. table.concat(ids, ',') .. ')'
    dbUpdate(sql, params, function()
        writeMasks(list, last + 1)
    end)
end

local function takeRow(r, out, writes)
    local id = tonumber(r.id)
    if not id or id ~= floor(id) then return end
    id = floor(id)
    if not known[id] then
        known[id] = true
        knownCount = knownCount + 1
    end
    if tonumber(r.found) ~= 1 then
        out[id] = false
        return
    end
    local saved = floor(tonumber(r.saved) or 0)
    local mask = saved
    local m = tonumber(r.m)
    local crc, nowCrc = tonumber(r.crc), tonumber(r.now_crc)
    if m then
        m = floor(m)
        mask = ((saved | m) & ~MARK_BIT) | (m & MARK_BIT)
        if mask ~= saved or crc ~= nowCrc then writes[#writes + 1] = { id, mask, nowCrc } end
    elseif crc ~= nowCrc and DEBUG then
        logOnce('json' .. id, 'moved horse ' .. id .. ': its Sire data is not valid JSON, skipped')
    end
    out[id] = mask ~= 0 and mask or false
end

local function finishPass(fresh, writes, t0)
    for id, m in pairs(fresh) do
        masks[id] = m or nil
    end
    for id in pairs(masks) do
        if fresh[id] == nil then masks[id] = nil end
    end
    passes = passes + 1
    lastPassMs = GetGameTimer() - t0
    local flagged = 0
    for _ in pairs(masks) do flagged = flagged + 1 end
    publish()
    if #writes > 0 then writeMasks(writes) end
    if passes == 1 then
        log(('version %s started: %d moved horses, %d with parts changed in Sire'):format(VERSION, knownCount, flagged))
    end
    busy = false
    nextPass = GetGameTimer() + PASS_MS
end

local function startPass()
    busy = true
    busySince = GetGameTimer()
    local t0 = busySince
    local fresh, writes = {}, {}
    local last = 0
    local function step()
        dbQuery(SQL_CHUNK, { last, CHUNK }, function(rows)
            if type(rows) ~= 'table' then
                if passes == 0 then
                    if not lastDbError then
                        logOnce('table', 'could not read the moved horses yet (no answer from the database); will try again. Until then part changes made in Sire are only seen by players nearby.')
                    elseif lastDbError:find('tg_horselook', 1, true) then
                        logOnce('table', 'could not read table tg_horselook. Run sql/install.sql, then restart this resource. Until then part changes made in Sire are only seen by players nearby.')
                    else
                        logOnce('table', 'could not read the moved horses (see the database error line). Until then part changes made in Sire are only seen by players nearby.')
                    end
                end
                busy = false
                nextPass = GetGameTimer() + PASS_MS
                return
            end
            for _, r in ipairs(rows) do
                takeRow(r, fresh, writes)
                local id = tonumber(r.id)
                if id and id > last then last = floor(id) end
            end
            if #rows < CHUNK then
                finishPass(fresh, writes, t0)
            else
                SetTimeout(0, step)
            end
        end)
    end
    step()
end

local function runRequests(now)
    local ids = {}
    for id, due in pairs(pending) do
        if now >= due and #ids < BATCH then ids[#ids + 1] = id end
    end
    for id, due in pairs(follow) do
        if now >= due and #ids < BATCH and not pending[id] then ids[#ids + 1] = id end
    end
    if #ids == 0 then return end
    busy = true
    busySince = now
    local marks = {}
    for i, id in ipairs(ids) do
        marks[i] = '?'
        if pending[id] then
            pending[id] = nil
            pendingCount = pendingCount - 1
            follow[id] = now + FOLLOW_MS
        else
            follow[id] = nil
        end
        lastCheck[id] = now
    end
    stats.checks = stats.checks + #ids
    dbQuery(SQL_IDS:format(table.concat(marks, ',')), ids, function(rows)
        busy = false
        if type(rows) ~= 'table' then return end
        local fresh, writes = {}, {}
        for _, r in ipairs(rows) do takeRow(r, fresh, writes) end
        for id, m in pairs(fresh) do masks[id] = m or nil end
        publish()
        if #writes > 0 then writeMasks(writes) end
    end)
end

RegisterNetEvent('tg-horselook:recheck', function(id)
    local src = source
    stats.requests = stats.requests + 1
    if math.type(id) ~= 'integer' then
        if type(id) == 'number' and id == floor(id) then id = floor(id) else
            stats.dropped = stats.dropped + 1
            return
        end
    end
    if id < 1 or id > 65535 then
        stats.dropped = stats.dropped + 1
        return
    end
    local now = GetGameTimer()
    local tk = tokens[src]
    if not tk or now >= tk.reset then
        tk = { n = 0, reset = now + 60000 }
        tokens[src] = tk
    end
    if tk.n >= PER_PLAYER or pending[id] or pendingCount >= MAX_PENDING then
        stats.dropped = stats.dropped + 1
        return
    end
    tk.n = tk.n + 1
    local due = math.max(now + FIRST_MS, (lastCheck[id] or -PER_ID_MS) + PER_ID_MS)
    pending[id] = due
    pendingCount = pendingCount + 1
end)

AddEventHandler('playerDropped', function()
    tokens[source] = nil
end)

local function status()
    local flagged = 0
    for _ in pairs(masks) do flagged = flagged + 1 end
    return ('moved horses %d, with Sire parts %d, passes %d (last %d ms), requests %d (dropped %d), checks %d, writes %d'):format(
        knownCount, flagged, passes, lastPassMs, stats.requests, stats.dropped, stats.checks, stats.writes)
end

if DEBUG then
    local name = type(Cfg.DebugCommand) == 'string' and Cfg.DebugCommand ~= '' and Cfg.DebugCommand or 'horselook'
    RegisterCommand(name, function(source, args)
        if source <= 0 then
            log(status())
            return
        end
        if not IsPlayerAceAllowed(source, 'command.' .. name) then return end
        local a = type(args) == 'table' and args[1] or nil
        local b = type(args) == 'table' and args[2] or nil
        TriggerClientEvent('tg-horselook:debug', source, type(a) == 'string' and a:sub(1, 16) or nil, type(b) == 'string' and b:sub(1, 16) or nil)
    end, true)
end

local groups, info = loadGroups()
local mark = groups and info or nil
MARK_BIT = mark and mark.bit or 0
if not groups then
    log('version ' .. VERSION .. ': ' .. info .. '. Part changes made in Sire are only seen by players nearby.')
else
    SQL_CHUNK, SQL_IDS = buildSql(groups, mark)
    CreateThread(function()
        local ready = type(MySQL) == 'table' and MySQL.ready
        if ready then
            local waiting = true
            if not pcall(ready, function() waiting = false end) then waiting = false end
            local t = 0
            while waiting and t < 120 do
                Wait(500)
                t = t + 1
            end
        end
        while true do
            local ok, e2 = pcall(function()
                local now = GetGameTimer()
                if busy then
                    if now - busySince > DB_TIMEOUT_MS * 2 then busy = false end
                elseif now >= nextPass then
                    startPass()
                elseif pendingCount > 0 or next(follow) then
                    runRequests(now)
                end
            end)
            if not ok then logOnce('loop' .. tostring(e2), 'error: ' .. tostring(e2)) end
            Wait(1000)
        end
    end)
end
