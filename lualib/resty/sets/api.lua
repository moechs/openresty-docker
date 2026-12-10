-- resty/sets/api.lua
--
-- REST API (v1) on top of resty.sets.
--
--   GET    /healthz                  liveness probe: 200 "ok" / 503 "unavailable" (text/plain)
--   GET    /api/v1/health            { status, revision }
--   PUT    /api/v1/health            { "status": "up" | "down" }
--   GET    /api/v1/config[?prefix=]  list items (ETag, 304)
--   PATCH  /api/v1/config            JSON Merge Patch (RFC 7396); atomic; null deletes a key
--   GET    /api/v1/config/{key}      read one item
--   PUT    /api/v1/config/{key}      create or update, body {"value": ...}; 201 / 200
--   DELETE /api/v1/config/{key}      delete; 204
--   GET    /api/v1/persistence       { revision, persisted_revision, pending }
--   POST   /api/v1/flush             persist pending changes now
--   POST   /api/v1/reload            reload the state file into memory
--
-- Concurrency control: ETag with If-Match / If-None-Match: *.
-- Errors use application/problem+json (RFC 7807).

local cjson = require "cjson.safe"
local sets  = require "resty.sets"
local http  = require "resty.sets.http"

local ngx = ngx
local type, pairs, ipairs = type, pairs, ipairs
local table_sort = table.sort

local MAX_BODY   = 8192
local MAX_BATCH  = 100
local HEALTH_KEY = "sys.health"
local ITEM_PATH  = "/api/v1/config/"

local _M = {}

local function S() return sets.default() end

local RESERVED_ERR = { kind = "forbidden", message = "keys with prefix 'sys.' are reserved" }

local function item_view(it)
    return { key = it.key, value = it.value, revision = it.revision }
end

-- Writes an audit line for every effective change. Values are not logged.
local function audit(res)
    if not res.changed then return end
    local keys = {}
    for i, r in ipairs(res.results) do keys[i] = r.key end
    ngx.log(ngx.NOTICE, "sets: changed keys=", table.concat(keys, ","),
            " revision=", res.revision, " client=", tostring(ngx.var.remote_addr))
end

local function path_key()
    local key = ngx.var.config_key
    local ok, err = sets.check_key(key)
    if not ok then return nil, err end
    if sets.is_reserved(key) then return nil, RESERVED_ERR end
    return key
end

---------------------------------------------------------------------------
-- Health
---------------------------------------------------------------------------
local function healthz_get()
    local it = S():get(HEALTH_KEY)
    local up = it ~= nil and it.value == "up"
    ngx.status = up and 200 or 503
    ngx.header["Content-Type"] = "text/plain; charset=utf-8"
    ngx.header["Cache-Control"] = "no-store"
    ngx.print(up and "ok\n" or "unavailable\n")
end

local function health_get()
    local it = S():get(HEALTH_KEY)
    local etag = it and http.etag(it.revision) or nil
    if etag and http.is_not_modified(etag) then return http.not_modified(etag) end
    return http.json(200, {
        status   = (it and it.value) or "down",
        revision = it and it.revision or 0,
    }, etag and { ETag = etag } or nil)
end

local function health_put()
    local body, err = http.read_json_body({ "application/json" }, MAX_BODY)
    if body == nil then return http.problem(err) end
    if type(body) ~= "table" or (body.status ~= "up" and body.status ~= "down") then
        return http.problem({ kind = "invalid", message = 'body must be {"status": "up" | "down"}' })
    end
    local pre, perr = http.preconditions()
    if not pre then return http.problem(perr) end

    local res, aerr = S():apply({ {
        key = HEALTH_KEY, value = body.status,
        if_match = pre.if_match_rev, must_exist = pre.if_match_any,
        must_not_exist = pre.if_none_match_any,
    } })
    if not res then return http.problem(aerr) end
    audit(res)
    local r = res.results[1]
    return http.json(200, { status = r.value, revision = r.revision },
                     { ETag = http.etag(r.revision) })
end

---------------------------------------------------------------------------
-- Collection: /api/v1/config
---------------------------------------------------------------------------
local function collection_get()
    local prefix = ngx.req.get_uri_args(10).prefix
    if prefix ~= nil and (type(prefix) ~= "string" or #prefix > 64
                          or not prefix:find("^[A-Za-z0-9._%-]*$")) then
        return http.problem({ kind = "bad_request", message = "invalid 'prefix' parameter" })
    end
    if prefix == "" then prefix = nil end

    local snap = S():list(prefix, false)
    local etag = http.weak_etag(snap.revision)
    if http.is_not_modified(etag) then return http.not_modified(etag) end

    return http.json(200, {
        revision = snap.revision,
        items    = (#snap.items > 0) and snap.items or cjson.empty_array,
    }, { ETag = etag })
end

local function by_key(a, b) return a.key < b.key end

local function collection_patch()
    local body, err = http.read_json_body(
        { "application/merge-patch+json", "application/json" }, MAX_BODY)
    if body == nil then return http.problem(err) end
    if type(body) ~= "table" or body[1] ~= nil then
        return http.problem({ kind = "invalid",
            message = "body must be a JSON object mapping keys to values (null deletes a key)" })
    end
    local pre, perr = http.preconditions()
    if not pre then return http.problem(perr) end

    local ops = {}
    for k, v in pairs(body) do
        if sets.is_reserved(k) then return http.problem(RESERVED_ERR) end
        if v == cjson.null then
            ops[#ops + 1] = { key = k, delete = true, missing_ok = true }
        else
            ops[#ops + 1] = { key = k, value = v }
        end
    end
    if #ops > MAX_BATCH then
        return http.problem({ kind = "invalid",
            message = "too many keys in one request (max " .. MAX_BATCH .. ")" })
    end
    table_sort(ops, by_key)

    local res, aerr = S():apply(ops, { expected_revision = pre.if_match_rev })
    if not res then return http.problem(aerr) end
    audit(res)

    local items = {}
    for i, r in ipairs(res.results) do
        if r.deleted ~= nil then
            items[i] = { key = r.key, deleted = r.deleted }
        else
            items[i] = item_view(r)
        end
    end
    return http.json(200, {
        revision = res.revision,
        changed  = res.changed,
        items    = (#items > 0) and items or cjson.empty_array,
    }, { ETag = http.weak_etag(res.revision) })
end

---------------------------------------------------------------------------
-- Item: /api/v1/config/{key}
---------------------------------------------------------------------------
local function item_get()
    local key, err = path_key()
    if not key then return http.problem(err) end

    local it = S():get(key)
    if not it then
        return http.problem({ kind = "not_found", message = "key not found: " .. key })
    end
    local etag = http.etag(it.revision)
    if http.is_not_modified(etag) then return http.not_modified(etag) end
    return http.json(200, item_view(it), { ETag = etag })
end

local function item_put()
    local key, err = path_key()
    if not key then return http.problem(err) end

    local body, berr = http.read_json_body({ "application/json" }, MAX_BODY)
    if body == nil then return http.problem(berr) end
    if type(body) ~= "table" or body.value == nil or body.value == cjson.null then
        return http.problem({ kind = "invalid",
            message = 'body must be a JSON object with a non-null "value" field' })
    end
    local pre, perr = http.preconditions()
    if not pre then return http.problem(perr) end

    local res, aerr = S():apply({ {
        key = key, value = body.value,
        if_match = pre.if_match_rev, must_exist = pre.if_match_any,
        must_not_exist = pre.if_none_match_any,
    } })
    if not res then return http.problem(aerr) end
    audit(res)

    local r = res.results[1]
    local headers = { ETag = http.etag(r.revision) }
    if r.created then headers.Location = ITEM_PATH .. key end
    return http.json(r.created and 201 or 200, item_view(r), headers)
end

local function item_delete()
    local key, err = path_key()
    if not key then return http.problem(err) end
    local pre, perr = http.preconditions()
    if not pre then return http.problem(perr) end

    local res, aerr = S():apply({ {
        key = key, delete = true,
        if_match = pre.if_match_rev, must_exist = pre.if_match_any,
    } })
    if not res then return http.problem(aerr) end
    audit(res)
    return http.no_content()
end

---------------------------------------------------------------------------
-- Maintenance
---------------------------------------------------------------------------
local function persistence_get()
    local revision, persisted = S():revision(), S():persisted_revision()
    return http.json(200, {
        revision           = revision,
        persisted_revision = persisted,
        pending            = revision ~= persisted,
    })
end

local function flush_post()
    local ok, err = S():flush()
    if not ok then return http.problem(err) end
    return http.json(200, {
        revision           = S():revision(),
        persisted_revision = S():persisted_revision(),
    })
end

local function reload_post()
    local res, err = S():load()
    if not res then return http.problem(err) end
    return http.json(200, res)
end

-- Handler tables are built once per worker.
local H_HEALTHZ    = { GET = healthz_get }
local H_HEALTH     = { GET = health_get, PUT = health_put }
local H_COLLECTION = { GET = collection_get, PATCH = collection_patch }
local H_ITEM       = { GET = item_get, PUT = item_put, DELETE = item_delete }
local H_PERSISTENCE = { GET = persistence_get }
local H_FLUSH      = { POST = flush_post }
local H_RELOAD     = { POST = reload_post }

function _M.healthz()           return http.dispatch(H_HEALTHZ)    end
function _M.health()            return http.dispatch(H_HEALTH)     end
function _M.config_collection() return http.dispatch(H_COLLECTION) end
function _M.config_item()       return http.dispatch(H_ITEM)       end
function _M.persistence()       return http.dispatch(H_PERSISTENCE) end
function _M.flush()             return http.dispatch(H_FLUSH)      end
function _M.reload()            return http.dispatch(H_RELOAD)     end

function _M.not_found()
    return http.problem({ kind = "not_found", message = "no such endpoint" })
end

return _M
