local byte, find, sub, floor = string.byte, string.find, string.sub, math.floor

local _M = {
    _VERSION = '0.2',
    db_path  = '/usr/local/data/phone.dat',
    ttl      = 3600,          -- 句柄最长复用时间（秒），到期后下次查询时重开
}

local INDEX_SIZE = 9          -- 4 字节号段 + 4 字节数据偏移 + 1 字节运营商

local CARRIERS = {
    [0] = '未知',
    [1] = '中国移动',
    [2] = '中国联通',
    [3] = '中国电信',
    [4] = '中国电信虚拟运营商',
    [5] = '中国联通虚拟运营商',
    [6] = '中国移动虚拟运营商',
    [7] = '中国广电',
    [8] = '中国广电虚拟运营商',
}

local db, opened_at
local first, total

local function u32(s, i)
    local a, b, c, d = byte(s, i, i + 3)
    return a + b * 256 + c * 65536 + d * 16777216
end

local function read_at(pos, n)
    assert(db:seek('set', pos))
    local s = db:read(n)
    if not s or #s == 0 then error('phone.dat: read failed at ' .. pos) end
    return s
end

local function close_db()
    if db then db:close(); db = nil end
end

local function open_db()
    if db and ngx.now() - opened_at < _M.ttl then return true end
    close_db()

    local fh, err = io.open(_M.db_path, 'rb')
    if not fh then return nil, err end
    db = fh
    opened_at = ngx.now()

    local ok, perr = pcall(function()
        local size = assert(db:seek('end'))
        local head = read_at(0, 8)
        first = u32(head, 5)                       -- 头 4 字节是版本号，之后 4 字节是索引区偏移
        assert(first >= 8 and first < size, 'bad header')
        total = floor((size - first) / INDEX_SIZE)
        assert(total > 0, 'empty index')
    end)
    if not ok then close_db(); return nil, perr end
    return true
end

-- 数据区格式：省|市|邮编|区号\0
local function read_data(off)
    local chunk = read_at(off, 128)
    local z = find(chunk, '\0', 1, true)
    if not z then error('phone.dat: unterminated record') end

    local fields, n = {}, 0
    for f in (sub(chunk, 1, z - 1) .. '|'):gmatch('(.-)|') do
        n = n + 1
        fields[n] = f
    end
    if n ~= 4 then error('phone.dat: bad record') end
    return fields
end

local function lookup(prefix)
    local lo, hi = 0, total - 1
    while lo <= hi do
        local mid = floor((lo + hi) / 2)
        local rec = read_at(first + mid * INDEX_SIZE, INDEX_SIZE)
        if #rec < INDEX_SIZE then error('phone.dat: short index') end

        local cur = u32(rec, 1)
        if cur > prefix then
            hi = mid - 1
        elseif cur < prefix then
            lo = mid + 1
        else
            local f = read_data(u32(rec, 5))
            return {
                province = f[1],
                city     = f[2],
                zip      = f[3],
                area     = f[4],
                carrier  = CARRIERS[byte(rec, 9)] or '',
            }
        end
    end
end

-- 找到返回 table；没有该号段返回 nil；出错返回 nil, err
function _M.find(phone)
    if type(phone) ~= 'string' or #phone < 7 or find(phone, '%D') then
        return nil
    end

    local ok, err = open_db()
    if not ok then return nil, err end

    local pok, res = pcall(lookup, tonumber(sub(phone, 1, 7)))
    if not pok then
        close_db()                -- 下次查询重新打开
        return nil, res
    end
    return res
end

return _M
