TGHorseMarker = {}

local SALT = 0x54474C4B
local PRIME = 0x01000193

local function check(a, b, model)
    local m = model & 0xFFFFFFFF
    local h = 0x811C9DC5 ~ SALT
    h = ((h ~ a) * PRIME) & 0xFFFFFFFF
    h = ((h ~ b) * PRIME) & 0xFFFFFFFF
    h = ((h ~ (m & 0xFF)) * PRIME) & 0xFFFFFFFF
    h = ((h ~ ((m >> 8) & 0xFF)) * PRIME) & 0xFFFFFFFF
    h = ((h ~ ((m >> 16) & 0xFF)) * PRIME) & 0xFFFFFFFF
    h = ((h ~ ((m >> 24) & 0xFF)) * PRIME) & 0xFFFFFFFF
    return (h ~ (h >> 8) ~ (h >> 16) ~ (h >> 24)) & 0xFF
end

local function tint(v)
    if math.type(v) ~= 'integer' or v < 0 or v > 255 then return nil end
    return v
end

function TGHorseMarker.validId(id)
    return math.type(id) == 'integer' and id > 0 and id <= 0xFFFF and (id >> 8) ~= (id & 0xFF)
end

function TGHorseMarker.check(a, b, model)
    return check(a, b, model)
end

function TGHorseMarker.encode(id, model)
    if not TGHorseMarker.validId(id) or math.type(model) ~= 'integer' then return nil end
    local a, b = id >> 8, id & 0xFF
    return a, b, check(a, b, model)
end

function TGHorseMarker.decode(t0, t1, t2, model)
    local a, b, c = tint(t0), tint(t1), tint(t2)
    if not a or not b or not c or a == b or math.type(model) ~= 'integer' then return nil end
    if check(a, b, model) ~= c then return nil end
    return (a << 8) | b
end
