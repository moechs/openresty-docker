local qqwry  = require 'tools.qqwry'
local pretty = require 'resty.prettycjson'

local find, gsub, match = string.find, string.gsub, string.match
local concat = table.concat
local lower = string.lower

local _M = {}

----------------------------------------------------------------------
local function plain(s)
    return (gsub(s, '[%^%$%(%)%%%.%[%]%*%+%-%?]', '%%%0'))
end

local RULES = {
    { plain('-Orange'),  '' },
    { plain('Orange'),   '' },
    { plain('CZ88.NET'), '' },
    { plain('UNKNOWN'),  '' },
    { plain('纯真网络'),  '' },
    { '%d+年%d+月%d+日IP数据', 'IANA保留地址' },
    { plain('对方和您在同一内部网'), '局域网' },
}

local function clean(s)
    s = gsub(s or '', '%s+', '')
    for i = 1, #RULES do
        s = gsub(s, RULES[i][1], RULES[i][2])
    end
    return s
end

local function nonempty(v)
    if v and v ~= '' then return v end
end

----------------------------------------------------------------------
local function classify(s)
    local a, b, c, d = match(s, '^(%d%d?%d?)%.(%d%d?%d?)%.(%d%d?%d?)%.(%d%d?%d?)$')
    if a then
        if a + 0 <= 255 and b + 0 <= 255 and c + 0 <= 255 and d + 0 <= 255 then
            return 4, s
        end
        return nil
    end

    local mapped = match(s, '^::[fF][fF][fF][fF]:(%d+%.%d+%.%d+%.%d+)$')
    if mapped then return classify(mapped) end

    if #s > 39 or not find(s, '^[%x:]+$') then return nil end
    if find(s, '^:[^:]') or find(s, '[^:]:$') or find(s, ':::', 1, true) then return nil end
    local _, dbl = gsub(s, '::', '')
    if dbl > 1 then return nil end
    local n = 0
    for g in s:gmatch('[^:]+') do
        if #g > 4 then return nil end
        n = n + 1
    end
    if (dbl == 0 and n == 8) or (dbl == 1 and n <= 7) then return 6 end
end

----------------------------------------------------------------------
function _M.handle()
    local var = ngx.var

    local c = var.clientip
    local explicit = c and c ~= '' and lower(c) ~= 'ip'
    local ip = explicit and c or var.remote_addr
    if not explicit then
        var.clientip = ip
    end

    local kind, v4 = classify(ip)
    if not kind then
        ngx.status = 400
        ngx.header.content_type = 'text/plain'
        ngx.say('invalid ip')
        return
    end

    local area, isp = '', ''
    if kind == 4 then
        local a, b = qqwry.query(v4)
        if a then
            area, isp = clean(a), clean(b)
        else
            ngx.log(ngx.WARN, 'qqwry query failed: ', b)
        end
    end

    local country = nonempty(var.geoip2_country_name)
    local iso     = nonempty(var.geoip2_iso_code)
    local city    = nonempty(var.geoip2_city_name)
    local format  = nonempty(var.format)

    ngx.header.content_type = 'text/plain'

    if not format and explicit then
        local out = { '   IP:\t' .. ip }
        if country or iso or city then
            out[#out + 1] = ' MMDB:\t' .. (country or '') ..
                (iso and ('(' .. iso .. ')') or '') .. (city or '')
        end
        if area ~= '' or isp ~= '' then
            out[#out + 1] = 'QQWRY:\t' .. area .. isp
        end
        ngx.say(concat(out, '\n'))
        return
    end

    if area == '' then area = city or '' end
    if isp == '' then
        isp = (country or '') .. (iso and ('(' .. iso .. ')') or '')
    end

    if format == 'json' then
        ngx.header.content_type = 'application/json'
        ngx.say(pretty({ ip = ip, area = area, location = isp }, '\n', '  '))
    else
        ngx.say(ip .. '\t\t' .. area .. '\t\t' .. isp)
    end
end

return _M
