local phone  = require 'tools.phone'
local pretty = require 'resty.prettycjson'

local concat = table.concat

local _M = {}

local function fail(status, msg)
    ngx.status = status
    ngx.header.content_type = 'text/plain'
    ngx.say(msg)
end

function _M.handle()
    local num = ngx.var.phone_num
    local rec, err = phone.find(num)

    if err then
        ngx.log(ngx.ERR, 'phone lookup failed: ', err)
        return fail(500, '500')
    end
    if not rec then
        return fail(404, '404')
    end

    if ngx.var.format == 'json' then
        ngx.header.content_type = 'application/json'
        ngx.say(pretty({
            PhoneNum = num,
            Province = rec.province,
            City     = rec.city,
            AreaZone = rec.area,
            ZipCode  = rec.zip,
            CardType = rec.carrier,
        }, '\n', '  '))
    else
        ngx.header.content_type = 'text/plain'
        ngx.say(num, '\t', concat({
            rec.province, rec.city, rec.zip, rec.area, rec.carrier,
        }, '|'))
    end
end

return _M
