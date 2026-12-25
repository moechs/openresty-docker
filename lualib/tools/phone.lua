local byte, find, sub, floor = string.byte, string.find, string.sub, math.floor

local _M = {
    _VERSION = '0.3',
    db_path  = '/usr/local/data/phone.dat',
    mode     = 'file',
}

local MAGIC = 'JPHN'
local VERSION = 3
local HEADER_SIZE = 36
local INDEX_SIZE = 12         -- phone7(4) + city_id(4) + carrier_id(2) + base_carrier_id(2)

local BASE_CARRIERS = {
    [1] = '中国移动',
    [2] = '中国联通',
    [3] = '中国电信',
    [4] = '中国广电',
}

local CARRIERS = {
    [1]  = '移动',
    [2]  = '联通',
    [3]  = '电信',
    [4]  = '广电',
    [5]  = '铁通',
    [6]  = '天音移动',
    [7]  = '小米移动',
    [8]  = '星美通讯',
    [9]  = '星美通信',
    [10] = '长江时代',
    [11] = '海航通信',
    [12] = '国美极信',
    [13] = '民生通讯',
    [14] = '朗玛移动',
    [15] = '迪信通',
    [16] = '京东通信',
    [17] = '分享在线',
    [18] = '话机通信',
    [19] = '话机世界',
    [20] = '用友通信',
    [21] = '三五互联',
    [22] = '联想懂的',
    [23] = '连连科技',
    [24] = '丰信通信',
    [25] = '乐语通信',
    [26] = '爱施德',
    [27] = '虚拟运营商',
    [28] = '中兴视通',
    [29] = '中邮世纪',
    [30] = '世纪互联',
    [31] = '银盛通信',
    [32] = '中邮普泰',
    [33] = '华翔联信',
    [34] = '苏宁互联',
    [35] = '鹏博士移动',
    [36] = '国美通信',
    [37] = '优友互联',
    [38] = '博元讯息',
    [39] = '阿里通信',
    [40] = '中期移动',
    [41] = '远特信时空',
    [42] = '广东恒大',
    [43] = '红豆集团',
    [44] = '星美生活',
    [45] = '网信移动',
    [46] = '分享通信',
    [47] = '无限互联',
    [48] = '日日顺通信',
    [49] = '北纬通信',
    [50] = '远特通信',
    [51] = '长城移动',
    [52] = '中麦通信',
    [53] = '巴士在线',
    [54] = '普泰移动',
    [55] = '蜗牛移动',
    [56] = '全民优打',
    [57] = '豆电信',
    [58] = '优酷移动',
    [59] = '华云互联',
    [60] = '中国移动卫星电话',
    [61] = '电信增值业务',
    [62] = '易索得移动',
    [63] = '银盛移动',
    [64] = '迪信通通信',
}

local VIRTUAL_PREFIX_TO_BASE = {
    ['165'] = 1, ['1703'] = 1, ['1705'] = 1, ['1706'] = 1,
    ['167'] = 2, ['1704'] = 2, ['1707'] = 2, ['1708'] = 2, ['1709'] = 2,
    ['1710'] = 2, ['1711'] = 2, ['1712'] = 2, ['1713'] = 2, ['1714'] = 2,
    ['1715'] = 2, ['1716'] = 2, ['1717'] = 2, ['1718'] = 2, ['1719'] = 2,
    ['162'] = 3, ['1700'] = 3, ['1701'] = 3, ['1702'] = 3,
}

local data, record_count, index_start, cities

local function unload()
    data, record_count, index_start, cities = nil, nil, nil, nil
end

local function u16(s, i)
    local a, b = byte(s, i, i + 1)
    return a + b * 256
end

local function u32(s, i)
    local a, b, c, d = byte(s, i, i + 3)
    return a + b * 256 + c * 65536 + d * 16777216
end

local function parse_header(buf, size)
    size = size or #buf
    if size < HEADER_SIZE or sub(buf, 1, 4) ~= MAGIC then error('phone.dat: bad magic', 0) end
    local version = u16(buf, 5)
    if version ~= VERSION then error('phone.dat: unsupported version ' .. version, 0) end

    local count = u32(buf, 9)
    local index_off = u32(buf, 13)
    local index_len = u32(buf, 17)
    local dict_off = u32(buf, 21)
    local dict_len = u32(buf, 25)
    local city_count = u32(buf, 29)

    if count == 0 then error('phone.dat: empty index', 0) end
    if index_len ~= count * INDEX_SIZE then error('phone.dat: index length mismatch', 0) end
    if index_off < HEADER_SIZE or index_off + index_len > size then
        error('phone.dat: index out of bounds', 0)
    end
    if dict_off < HEADER_SIZE or dict_off + dict_len > size then
        error('phone.dat: dict out of bounds', 0)
    end
    if index_off + index_len > dict_off then error('phone.dat: index/dict overlap', 0) end
    if city_count == 0 then error('phone.dat: empty city dictionary', 0) end

    return count, index_off, dict_off, dict_len, city_count
end

local function parse_dict(buf, count)
    local len = #buf
    local cursor = 1
    local dict = {}

    for i = 1, count do
        if cursor + 2 > len then error('phone.dat: truncated dictionary', 0) end
        local plen = u16(buf, cursor)
        cursor = cursor + 2
        if cursor + plen - 1 > len then error('phone.dat: truncated province string', 0) end
        local province = sub(buf, cursor, cursor + plen - 1)
        cursor = cursor + plen

        if cursor + 2 > len then error('phone.dat: truncated dictionary', 0) end
        local clen = u16(buf, cursor)
        cursor = cursor + 2
        if cursor + clen - 1 > len then error('phone.dat: truncated city string', 0) end
        local city = sub(buf, cursor, cursor + clen - 1)
        cursor = cursor + clen

        dict[i] = { province = province, city = city }
    end

    if cursor - 1 ~= len then error('phone.dat: dictionary trailing bytes', 0) end
    return dict
end

-- 完全内存模式：每个 worker 只加载一次，nginx reload 后新 worker 自动重新加载
local function load()
    if data then return true end
    unload()

    local fh, err = io.open(_M.db_path, 'rb')
    if not fh then return nil, err end
    local buf, rerr = fh:read('*a')
    fh:close()
    if not buf then return nil, rerr end

    local ok, perr = pcall(function()
        local count, index_off, dict_off, dict_len, city_count = parse_header(buf)
        local dict = parse_dict(sub(buf, dict_off + 1, dict_off + dict_len), city_count)
        data, record_count, index_start, cities = buf, count, index_off + 1, dict
    end)
    if not ok then unload(); return nil, perr end
    return true
end

local function is_virtual(id)
    return (id >= 5 and id <= 59) or (id >= 62 and id <= 64)
end

local function resolve(phone7, carrier_id, base_carrier_id)
    if carrier_id >= 1 and carrier_id <= 4 then
        return BASE_CARRIERS[carrier_id], ''
    end
    local name = CARRIERS[carrier_id]
    if not name then error('phone.dat: unknown carrier id: ' .. carrier_id, 0) end

    if not is_virtual(carrier_id) then
        local operator = BASE_CARRIERS[base_carrier_id]
        if not operator then error('phone.dat: unmapped base carrier for ' .. phone7, 0) end
        return operator, ''
    end

    local base_id = base_carrier_id
    if base_id == 0 then
        base_id = VIRTUAL_PREFIX_TO_BASE[sub(phone7, 1, 4)]
            or VIRTUAL_PREFIX_TO_BASE[sub(phone7, 1, 3)]
    end
    local operator = BASE_CARRIERS[base_id]
    if not operator then error('phone.dat: unmapped base carrier for ' .. phone7, 0) end
    return operator, name
end

local function make_result(phone7, city_id, carrier_id, base_carrier_id, dict)
    local entry = dict[city_id + 1]
    if not entry then error('phone.dat: city dictionary id out of range: ' .. city_id, 0) end
    local operator, virtual_operator = resolve(phone7, carrier_id, base_carrier_id)
    return {
        province         = entry.province,
        city             = entry.city,
        operator         = operator,
        virtual_operator = virtual_operator,
    }
end

local function lookup_mem(phone7)
    local prefix = tonumber(phone7)
    local lo, hi = 0, record_count - 1

    while lo <= hi do
        local mid = floor((lo + hi) / 2)
        local pos = index_start + mid * INDEX_SIZE
        local a, b, c, d, e, f, g, h, i, j, k, l = byte(data, pos, pos + 11)
        local cur = a + b * 256 + c * 65536 + d * 16777216

        if cur > prefix then
            hi = mid - 1
        elseif cur < prefix then
            lo = mid + 1
        else
            return make_result(phone7,
                e + f * 256 + g * 65536 + h * 16777216,
                i + j * 256,
                k + l * 256,
                cities)
        end
    end
end

local function read_at(fh, pos, n)
    if not fh:seek('set', pos) then error('phone.dat: seek failed at ' .. pos, 0) end
    local s = fh:read(n)
    if not s or #s ~= n then error('phone.dat: short read at ' .. pos, 0) end
    return s
end

local function lookup_file(phone7)
    local fh, err = io.open(_M.db_path, 'rb')
    if not fh then return nil, err end

    local ok, res = pcall(function()
        local size = fh:seek('end')
        if not size then error('phone.dat: seek failed', 0) end
        local count, index_off, dict_off, dict_len, city_count = parse_header(read_at(fh, 0, HEADER_SIZE), size)
        local prefix = tonumber(phone7)
        local lo, hi = 0, count - 1

        while lo <= hi do
            local mid = floor((lo + hi) / 2)
            local rec = read_at(fh, index_off + mid * INDEX_SIZE, INDEX_SIZE)
            local cur = u32(rec, 1)

            if cur > prefix then
                hi = mid - 1
            elseif cur < prefix then
                lo = mid + 1
            else
                local dict = parse_dict(read_at(fh, dict_off, dict_len), city_count)
                return make_result(phone7, u32(rec, 5), u16(rec, 9), u16(rec, 11), dict)
            end
        end
    end)
    fh:close()

    if not ok then return nil, res end
    return res
end

function _M.init()
    _M.mode = 'memory'
    local ok, err = load()
    if not ok and ngx and ngx.log then
        ngx.log(ngx.ERR, 'phone.dat load failed: ', err)
    end
end

function _M.find(phone)
    if type(phone) ~= 'string' or #phone < 7 or find(phone, '%D') then
        return nil
    end

    local prefix = sub(phone, 1, 7)
    if _M.mode ~= 'memory' then
        return lookup_file(prefix)
    end

    local ok, err = load()
    if not ok then return nil, err end

    local pok, res = pcall(lookup_mem, prefix)
    if not pok then
        unload()
        return nil, res
    end
    return res
end

return _M
