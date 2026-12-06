local iconv = require 'resty.iconv'

local byte, find, sub, floor = string.byte, string.find, string.sub, math.floor
local concat = table.concat

local _M = {
    _VERSION = '0.3',
    db_path  = '/usr/local/data/qqwry.dat',
    ttl      = 3600,
}

local INDEX_SIZE = 7

local db
local first, total
local conv
local opened_at

----------------------------------------------------------------------
local function read_at(pos, n)
    assert(db:seek('set', pos))
    local s = db:read(n)
    if not s or #s < n then error('qqwry: short read at ' .. pos) end
    return s
end

local function u8(pos)
    return byte(read_at(pos, 1))
end

local function u24(pos)
    local a, b, c = byte(read_at(pos, 3), 1, 3)
    return a + b * 256 + c * 65536
end

local function u32(pos)
    local a, b, c, d = byte(read_at(pos, 4), 1, 4)
    return a + b * 256 + c * 65536 + d * 16777216
end

local function close_db()
    if db then db:close(); db = nil end
end

local function open_db()
    if db and ngx.now() - opened_at < (_M.ttl or 3600) then return true end
    close_db()
    local fh, err = io.open(_M.db_path, 'rb')
    if not fh then return nil, err end
    db = fh
    opened_at = ngx.now()
    local ok, perr = pcall(function()
        first = u32(0)
        total = (u32(4) - first) / INDEX_SIZE + 1
        assert(total >= 1 and total == floor(total), 'bad header')
    end)
    if not ok then close_db(); return nil, perr end
    return true
end

----------------------------------------------------------------------
local function ip2long(s)
    if type(s) ~= 'string' then return nil end
    local a, b, c, d = s:match('^(%d%d?%d?)%.(%d%d?%d?)%.(%d%d?%d?)%.(%d%d?%d?)$')
    if not a then return nil end
    a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
    if a > 255 or b > 255 or c > 255 or d > 255 then return nil end
    return a * 16777216 + b * 65536 + c * 256 + d
end

local function read_cstr(pos)
    local parts, n = {}, 0
    while true do
        assert(db:seek('set', pos))
        local chunk = db:read(64)
        if not chunk then error('qqwry: unexpected EOF') end
        local z = find(chunk, '\0', 1, true)
        if z then
            n = n + 1; parts[n] = sub(chunk, 1, z - 1)
            return concat(parts), pos + z
        end
        n = n + 1; parts[n] = chunk
        pos = pos + #chunk
        if n > 16 then error('qqwry: string too long') end
    end
end

local function read_area(pos)
    for _ = 1, 4 do
        local m = u8(pos)
        if m ~= 1 and m ~= 2 then break end
        pos = u24(pos + 1)
        if pos == 0 then return '' end
    end
    return (read_cstr(pos))
end

----------------------------------------------------------------------
local function find_record(ip)
    local lo, hi, rec = 0, total - 1, nil
    while lo <= hi do
        local mid = floor((lo + hi) / 2)
        local a, b, c, d, e, g, h = byte(read_at(first + mid * INDEX_SIZE, INDEX_SIZE), 1, 7)
        local start = a + b * 256 + c * 65536 + d * 16777216
        if ip < start then
            hi = mid - 1
        else
            rec = e + g * 256 + h * 65536
            lo = mid + 1
        end
    end
    if rec and ip <= u32(rec) then return rec end
end

local function read_record(rec)
    local p = rec + 4
    local mode = u8(p)
    local country, area_pos

    if mode == 1 then
        local p2 = u24(p + 1)
        if u8(p2) == 2 then
            country = read_cstr(u24(p2 + 1))
            area_pos = p2 + 4
        else
            country, area_pos = read_cstr(p2)
        end
    elseif mode == 2 then
        country = read_cstr(u24(p + 1))
        area_pos = p + 4
    else
        country, area_pos = read_cstr(p)
    end

    return country, read_area(area_pos)
end

local function lookup(n)
    local rec = find_record(n)
    if not rec then return nil end
    return read_record(rec)
end

local function to_utf8(s)
    if s == '' then return '' end
    if not conv then
        local c, err = iconv:new('UTF-8', 'GB18030')
        if not c then return nil, err end
        conv = c
    end
    return conv:convert(s)
end

----------------------------------------------------------------------
function _M.query(ip)
    local n = ip2long(ip)
    if not n then return nil, 'invalid ipv4' end

    local ok, err = open_db()
    if not ok then return nil, err end

    local pok, area, isp = pcall(lookup, n)
    if not pok then
        close_db()
        return nil, area
    end
    if not area then return '', '' end

    local a, e1 = to_utf8(area)
    local i, e2 = to_utf8(isp)
    if not a or not i then return nil, e1 or e2 end
    return a, i
end

return _M
