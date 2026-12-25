local pretty = require 'resty.prettycjson'
local phone  = require 'tools.phone'

local _M = {}

local last_err_log_at = 0

local function log_error(...)
    local now = ngx.now and ngx.now() or os.time()
    if now - last_err_log_at >= 1 then
        last_err_log_at = now
        ngx.log(ngx.ERR, ...)
    end
end

local function respond(status, payload, text)
    if ngx.var.format == 'json' then
        local body, err = pretty(payload, '\n', '  ')
        if not body then
            log_error('phone response encode failed: ', err)
            status, body = 500, '{"error":"internal error"}'
        end
        ngx.status = status
        ngx.header.content_type = 'application/json; charset=utf-8'
        ngx.say(body)
    else
        ngx.status = status
        ngx.header.content_type = 'text/plain'
        ngx.say(text)
    end
end

function _M.handle()
    local num = ngx.var.phone_num
    local rec, err = phone.find(num)

    if err then
        log_error('phone lookup failed: ', err)
        return respond(500, { error = 'internal error' }, '500')
    end
    if not rec then
        return respond(404, { error = 'not found' }, '404')
    end

    local carrier = rec.operator
    if rec.virtual_operator ~= '' then
        carrier = rec.virtual_operator .. '(' .. rec.operator .. ')'
    end

    return respond(200, {
        PhoneNum = num,
        Province = rec.province,
        City     = rec.city,
        CardType = carrier,
    }, num .. '\t' .. rec.province .. '|' .. rec.city .. '|' .. carrier)
end

return _M
