-- resty/sets/http.lua
--
-- HTTP helpers for the sets API: JSON responses, RFC 7807 problem details,
-- method dispatch, request body parsing and conditional request (ETag) support.

local cjson = require "cjson.safe"

local ngx = ngx
local pairs, ipairs, tostring, tonumber = pairs, ipairs, tostring, tonumber
local table_concat, table_sort = table.concat, table.sort

local _M = {}

-- Error kind -> HTTP status.
local STATUS = {
    bad_request            = 400,
    forbidden              = 403,
    not_found              = 404,
    method_not_allowed     = 405,
    conflict               = 409,
    precondition_failed    = 412,
    payload_too_large      = 413,
    unsupported_media_type = 415,
    invalid                = 422,
    internal               = 500,
    unavailable            = 503,
    insufficient_storage   = 507,
}

local PHRASE = {
    [400] = "Bad Request", [403] = "Forbidden", [404] = "Not Found",
    [405] = "Method Not Allowed", [409] = "Conflict", [412] = "Precondition Failed",
    [413] = "Payload Too Large", [415] = "Unsupported Media Type",
    [422] = "Unprocessable Entity", [500] = "Internal Server Error",
    [503] = "Service Unavailable", [507] = "Insufficient Storage",
}

---------------------------------------------------------------------------
-- Responses
---------------------------------------------------------------------------

-- Sends a response. body (optional) is encoded as JSON.
function _M.send(status, body, ctype, headers)
    ngx.status = status
    ngx.header["Cache-Control"] = "no-store"
    ngx.header["X-Content-Type-Options"] = "nosniff"
    if headers then
        for k, v in pairs(headers) do ngx.header[k] = v end
    end
    if body ~= nil then
        ngx.header["Content-Type"] = ctype or "application/json"
        local s = cjson.encode(body) or '{"title":"Internal Server Error","status":500}'
        ngx.print(s, "\n")
    end
end

function _M.json(status, body, headers)
    return _M.send(status, body, "application/json", headers)
end

-- Sends an application/problem+json error. err = { kind, message }.
function _M.problem(err, headers)
    local status = STATUS[err.kind] or 500
    if status == 503 then
        headers = headers or {}
        headers["Retry-After"] = "1"
    end
    return _M.send(status, {
        type   = "about:blank",
        title  = PHRASE[status],
        status = status,
        detail = err.message,
        code   = err.kind,
    }, "application/problem+json", headers)
end

-- 204 and 304 responses carry no body; the handler simply returns afterwards.
function _M.no_content(headers)
    ngx.status = 204
    ngx.header["Cache-Control"] = "no-store"
    if headers then
        for k, v in pairs(headers) do ngx.header[k] = v end
    end
end

function _M.not_modified(etag)
    ngx.status = 304
    ngx.header["ETag"] = etag
    ngx.header["Cache-Control"] = "no-store"
end

---------------------------------------------------------------------------
-- Method dispatch
---------------------------------------------------------------------------

-- handlers = { GET = fn, PUT = fn, ... }. HEAD is served by GET, OPTIONS is
-- answered automatically and other methods yield 405 with an Allow header.
function _M.dispatch(handlers)
    local method = ngx.req.get_method()
    local h = handlers[method]
    if not h and method == "HEAD" then h = handlers.GET end

    if not h then
        local allowed = {}
        for m in pairs(handlers) do allowed[#allowed + 1] = m end
        if handlers.GET then allowed[#allowed + 1] = "HEAD" end
        allowed[#allowed + 1] = "OPTIONS"
        table_sort(allowed)
        local allow = table_concat(allowed, ", ")
        if method == "OPTIONS" then
            return _M.no_content({ Allow = allow })
        end
        return _M.problem({
            kind = "method_not_allowed",
            message = method .. " is not allowed on this resource",
        }, { Allow = allow })
    end
    return h()
end

---------------------------------------------------------------------------
-- Request body
---------------------------------------------------------------------------
local function media_type()
    local ct = ngx.var.content_type
    if not ct then return nil end
    return (ct:match("^%s*([^;%s]+)") or ""):lower()
end

-- Reads and decodes a JSON body. accepted is the list of allowed media types.
-- Returns: value | nil, { kind, message }
function _M.read_json_body(accepted, max_bytes)
    local mt = media_type()
    local ok = false
    for _, a in ipairs(accepted) do
        if mt == a then ok = true; break end
    end
    if not ok then
        return nil, { kind = "unsupported_media_type",
                      message = "Content-Type must be one of: " .. table_concat(accepted, ", ") }
    end

    ngx.req.read_body()
    local body = ngx.req.get_body_data()
    if not body then
        -- A body buffered to a temporary file is larger than any accepted payload.
        if ngx.req.get_body_file() then
            return nil, { kind = "payload_too_large", message = "request body too large" }
        end
        return nil, { kind = "bad_request", message = "request body is required" }
    end
    if #body > max_bytes then
        return nil, { kind = "payload_too_large", message = "request body too large" }
    end

    local data, err = cjson.decode(body)
    if data == nil then
        return nil, { kind = "bad_request", message = "invalid JSON: " .. tostring(err) }
    end
    return data
end

---------------------------------------------------------------------------
-- Conditional requests
--   item ETag:        "<revision>"
--   collection ETag:  W/"<revision>"
---------------------------------------------------------------------------
function _M.etag(rev)      return '"' .. rev .. '"' end
function _M.weak_etag(rev) return 'W/"' .. rev .. '"' end

local function trim(s) return (s:match("^%s*(.-)%s*$")) end

-- Returns a numeric revision, "*" or nil, err.
local function parse_etag(h)
    h = trim(h)
    if h == "*" then return "*" end
    local n = h:match('^W/"(%d+)"$') or h:match('^"(%d+)"$')
    if not n then
        return nil, { kind = "bad_request",
                      message = "unsupported ETag in conditional header (expected a single numeric ETag or *)" }
    end
    return tonumber(n)
end

-- Parses the preconditions of a write request.
-- Returns { if_match_rev, if_match_any, if_none_match_any } | nil, err
function _M.preconditions()
    local pre = {}
    local im = ngx.var.http_if_match
    if im ~= nil then
        local v, err = parse_etag(im)
        if v == nil then return nil, err end
        if v == "*" then pre.if_match_any = true else pre.if_match_rev = v end
    end
    local inm = ngx.var.http_if_none_match
    if inm ~= nil then
        if trim(inm) ~= "*" then
            return nil, { kind = "bad_request",
                          message = "only 'If-None-Match: *' is supported on write requests" }
        end
        pre.if_none_match_any = true
    end
    return pre
end

-- Weak comparison of If-None-Match against the current ETag (used by GET).
function _M.is_not_modified(etag)
    local h = ngx.var.http_if_none_match
    if not h then return false end
    if trim(h) == "*" then return true end
    local want = etag:gsub("^W/", "")
    for tok in h:gmatch("[^,]+") do
        local t = trim(tok):gsub("^W/", "")
        if t == want then return true end
    end
    return false
end

return _M
