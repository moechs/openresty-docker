-- resty/sets.lua
--
-- A small key/value configuration store for OpenResty.
--
-- Data model
--   * Items live in a lua_shared_dict shared by all workers. A value is a
--     string, a finite number or a boolean.
--   * Every item has a revision: the global revision at the time of its last
--     modification, kept in the flags of the shared dict entry. The global
--     revision is stored under the internal key "sys.revision". Revisions back
--     ETag / If-Match style optimistic concurrency control.
--   * Keys with the prefix "sys." are reserved for the service itself.
--
-- Writes
--   * Every mutation goes through apply(): a batch of operations is validated,
--     checked against its preconditions and applied while holding a
--     cross-worker lock. The batch is all-or-nothing; memory is rolled back if
--     the shared dict runs out of space.
--
-- Persistence (write-behind)
--   * apply() only changes shared memory and marks the store dirty
--     (revision ~= "sys.persisted"), then schedules a debounced flush timer, so
--     requests never wait for the disk and bursts of writes are coalesced.
--   * flush() serialises a consistent snapshot to a JSON state file and
--     replaces the file atomically. Disk I/O runs in an nginx worker thread when
--     ngx.run_worker_thread is available, otherwise in the worker itself.
--   * One flush runs at a time across all workers (lock in the locks dict).
--     Failed flushes are retried with exponential backoff, and a worker flushes
--     pending changes synchronously when it exits.
--
-- Errors
--   * Failures are returned as { kind = "...", message = "..." } tables; the
--     HTTP layer maps the kind to a status code. Internal details (paths, OS
--     errors) are written to the error log and not returned to clients.

local cjson      = require "cjson.safe"
local resty_lock = require "resty.lock"
local fileio     = require "resty.sets.fileio"

local ngx = ngx
local log = ngx.log
local ERR, WARN, INFO = ngx.ERR, ngx.WARN, ngx.INFO
local os_rename = os.rename
local type, pairs, ipairs, tostring = type, pairs, ipairs, tostring
local setmetatable, pcall, error = setmetatable, pcall, error
local table_sort, table_concat = table.sort, table.concat
local math_max, math_min, huge = math.max, math.min, math.huge
local fmt = string.format

local SCHEMA          = 1
local REV_KEY         = "sys.revision"
local PERSISTED_KEY   = "sys.persisted"
local RESERVED_PREFIX = "sys."
local WRITE_LOCK      = "state"
local FLUSH_LOCK      = "flush"
local FLUSH_LOCK_TTL  = 60
local MAX_KEY_LEN     = 64
local MAX_VALUE_LEN   = 4096
local MAX_REV         = 4294967295   -- revisions are stored as uint32 flags
local MAX_STATE_BYTES = 4 * 1024 * 1024
local MAX_BACKOFF     = 30

local INTERNAL_KEYS = { [REV_KEY] = true, [PERSISTED_KEY] = true }

local _M = { version = "1.0.0" }
local mt = { __index = _M }

local default_instance

local function E(kind, message)
    return { kind = kind, message = message }
end

---------------------------------------------------------------------------
-- Validation
---------------------------------------------------------------------------

-- Strict UTF-8 check: rejects malformed sequences, overlong encodings,
-- surrogates and code points above U+10FFFF.
local function valid_utf8(s)
    if not s:find("[\128-\255]") then return true end
    local i, n = 1, #s
    while i <= n do
        local c = s:byte(i)
        local len
        if c < 0x80 then len = 1
        elseif c >= 0xC2 and c <= 0xDF then len = 2
        elseif c >= 0xE0 and c <= 0xEF then len = 3
        elseif c >= 0xF0 and c <= 0xF4 then len = 4
        else return false end
        if i + len - 1 > n then return false end
        for j = i + 1, i + len - 1 do
            local b = s:byte(j)
            if b < 0x80 or b > 0xBF then return false end
        end
        local c2 = s:byte(i + 1)
        if (c == 0xE0 and c2 < 0xA0) or (c == 0xED and c2 > 0x9F)
           or (c == 0xF0 and c2 < 0x90) or (c == 0xF4 and c2 > 0x8F) then
            return false
        end
        i = i + len
    end
    return true
end

local function check_key(key)
    if type(key) ~= "string" or #key == 0 or #key > MAX_KEY_LEN
       or not key:find("^[A-Za-z0-9][A-Za-z0-9._%-]*$") or INTERNAL_KEYS[key] then
        return nil, E("bad_request",
            "invalid key: must match [A-Za-z0-9][A-Za-z0-9._-]{0,63}")
    end
    return true
end

local function check_value(v)
    local t = type(v)
    if t == "string" then
        if #v > MAX_VALUE_LEN then
            return nil, E("invalid", "value too long (max " .. MAX_VALUE_LEN .. " bytes)")
        end
        if not valid_utf8(v) then
            return nil, E("invalid", "string value must be valid UTF-8")
        end
        return true
    elseif t == "boolean" then
        return true
    elseif t == "number" then
        if v ~= v or v == huge or v == -huge then
            return nil, E("invalid", "number must be finite")
        end
        -- The number must survive a JSON round trip unchanged.
        local s = cjson.encode(v)
        if not s or cjson.decode(s) ~= v then
            return nil, E("invalid", "number cannot be represented exactly (max 14 significant digits)")
        end
        return true
    end
    return nil, E("invalid", "value must be a string, number or boolean")
end

local function is_uint(n)
    return type(n) == "number" and n >= 0 and n <= MAX_REV and n % 1 == 0
end

function _M.is_reserved(key)
    return type(key) == "string" and key:sub(1, #RESERVED_PREFIX) == RESERVED_PREFIX
end

_M.check_key, _M.check_value = check_key, check_value

---------------------------------------------------------------------------
-- State file format
--   { "schema": 1, "revision": N,
--     "items": { "<key>": { "value": <scalar>, "revision": N }, ... } }
---------------------------------------------------------------------------

-- snap: { revision = N, items = { { key, value, revision }, ... } } sorted by key.
local function encode_state(snap)
    local parts = {}
    for _, it in ipairs(snap.items) do
        local ek, ev = cjson.encode(it.key), cjson.encode(it.value)
        if not ek or not ev then
            return nil, "cannot encode key " .. it.key
        end
        parts[#parts + 1] = fmt('    %s: {"value": %s, "revision": %d}', ek, ev, it.revision or 0)
    end
    local items = (#parts == 0) and "{}" or ("{\n" .. table_concat(parts, ",\n") .. "\n  }")
    local doc = fmt('{\n  "schema": %d,\n  "revision": %d,\n  "items": %s\n}\n',
                    SCHEMA, snap.revision, items)
    if #doc > MAX_STATE_BYTES then
        return nil, "state exceeds " .. MAX_STATE_BYTES .. " bytes"
    end
    return doc
end

-- An empty file is treated as an empty state.
-- Returns: { revision, items } | nil, err
local function decode_state(content)
    if content:find("^%s*$") then
        return { revision = 0, items = {} }
    end
    local doc, err = cjson.decode(content)
    if type(doc) ~= "table" or doc[1] ~= nil then
        return nil, "state file is not a JSON object: " .. tostring(err)
    end
    if doc.schema ~= SCHEMA then
        return nil, "unsupported state file schema: " .. tostring(doc.schema)
    end
    local rev = doc.revision or 0
    if not is_uint(rev) then
        return nil, "invalid revision in state file"
    end
    if type(doc.items) ~= "table" then
        return nil, "invalid items in state file"
    end
    return { revision = rev, items = doc.items }
end

---------------------------------------------------------------------------
-- Construction
---------------------------------------------------------------------------

-- opts.dict        name of the data lua_shared_dict           (default "sets")
-- opts.lock_dict   name of the lock lua_shared_dict           (default "sets_locks")
-- opts.file        state file path                            (default "/etc/nginx/sets/config.json")
-- opts.defaults    { key = value } created when missing
-- opts.flush_delay debounce delay of the flush timer, seconds (default 0.5)
-- opts.io_pool     thread pool used for disk I/O              (default "default", false disables)
function _M.new(opts)
    opts = opts or {}
    local dict_name = opts.dict or "sets"
    local dict = ngx.shared[dict_name]
    if not dict then
        return nil, "lua_shared_dict " .. dict_name .. " is not defined"
    end
    local lock_name = opts.lock_dict or "sets_locks"
    local locks = ngx.shared[lock_name]
    if not locks then
        return nil, "lua_shared_dict " .. lock_name .. " is not defined"
    end

    local io_pool = opts.io_pool
    if io_pool == nil then io_pool = "default" end

    return setmetatable({
        dict        = dict,
        locks       = locks,
        lock_dict   = lock_name,
        file        = opts.file or "/etc/nginx/sets/config.json",
        defaults    = opts.defaults or {},
        flush_delay = opts.flush_delay or 0.5,
        io_pool     = io_pool,
        fail_count  = 0,
        _timer_pending = false,
        _flushing      = false,
    }, mt)
end

-- Creates the default instance and loads the state file. Call it from
-- init_by_lua_block. Shared memory that survived a reload and still holds
-- unpersisted changes is kept as is; the changes are flushed by init_worker().
function _M.init(opts)
    opts = opts or {}
    local obj, err = _M.new(opts)
    if not obj then error(err) end
    default_instance = obj

    if obj:_dirty() then
        log(WARN, "sets: shared memory holds unpersisted changes, keeping them and skipping the state file")
    else
        local res, lerr = obj:load()
        if not res then
            log(ERR, "sets: initial load failed: ", lerr.message)
            if lerr.corrupt then
                -- Keep the unreadable file so the next flush does not overwrite it.
                if os_rename(obj.file, obj.file .. ".corrupt") then
                    log(WARN, "sets: moved the corrupt state file to ", obj.file, ".corrupt")
                else
                    log(WARN, "sets: could not move the corrupt state file aside; ",
                        "it will be overwritten by the next flush")
                end
            end
        end
    end

    for k, v in pairs(obj.defaults) do
        local added, derr = obj:setdefault(k, v)
        if not added and derr then
            log(ERR, "sets: invalid default for key ", tostring(k), ": ", derr.message)
        end
    end
    return obj
end

-- Call it from init_worker_by_lua_block: flushes changes that are still
-- unpersisted at startup (new default keys, or leftovers of a previous worker generation).
function _M.init_worker()
    local obj = default_instance
    if obj and ngx.worker.id() == 0 and obj:_dirty() then
        obj:_schedule_flush(0)
    end
end

function _M.default()
    if not default_instance then
        error("sets is not initialized: call require('resty.sets').init() in init_by_lua_block")
    end
    return default_instance
end

---------------------------------------------------------------------------
-- Internals
---------------------------------------------------------------------------

-- Serialises mutations across workers. Not used during init_by_lua, which is
-- single-process and cannot yield.
function _M:_locked(fn)
    if ngx.get_phase() == "init" then
        return fn()
    end
    local lock, err = resty_lock:new(self.lock_dict, { exptime = 10, timeout = 5 })
    if not lock then
        return nil, E("unavailable", "failed to create lock: " .. tostring(err))
    end
    local elapsed, lerr = lock:lock(WRITE_LOCK)
    if not elapsed then
        return nil, E("unavailable", "failed to acquire lock: " .. tostring(lerr))
    end
    local ok, a, b = pcall(fn)
    lock:unlock()
    if not ok then
        log(ERR, "sets: unexpected error: ", tostring(a))
        return nil, E("internal", "internal error")
    end
    return a, b
end

-- Runs a fileio function in a worker thread when allowed and available,
-- otherwise in the current worker.
function _M:_io(allow_thread, fn, ...)
    if allow_thread and self.io_pool and ngx.run_worker_thread then
        local ok, a, b, c = ngx.run_worker_thread(self.io_pool, "resty.sets.fileio", fn, ...)
        if ok then return a, b, c end
        if not self._thread_warned then
            self._thread_warned = true
            log(WARN, "sets: worker thread I/O is unavailable (", tostring(a),
                "), falling back to in-process I/O")
        end
    end
    return fileio[fn](...)
end

local function restore(dict, p)
    if p.old == nil then
        dict:delete(p.key)
        return
    end
    local ok, err = dict:safe_set(p.key, p.old, 0, p.old_rev)
    if not ok then
        log(ERR, "sets: rollback of key ", p.key, " failed: ", tostring(err))
    end
end

function _M:revision()
    return self.dict:get(REV_KEY) or 0
end

function _M:persisted_revision()
    return self.dict:get(PERSISTED_KEY) or 0
end

function _M:_dirty()
    return self:revision() ~= self:persisted_revision()
end

---------------------------------------------------------------------------
-- Reads
---------------------------------------------------------------------------

-- Returns { key, value, revision } | nil
function _M:get(key)
    local v, rev = self.dict:get(key)
    if v == nil then return nil end
    return { key = key, value = v, revision = rev }
end

-- Returns { revision, items = { { key, value, revision }, ... } } sorted by key.
-- Reserved "sys." keys are skipped unless include_reserved is set. The
-- snapshot is re-read if a write happens while it is being collected.
function _M:list(prefix, include_reserved)
    local dict = self.dict
    local snap
    for _ = 1, 3 do
        local rev = dict:get(REV_KEY) or 0
        local items = {}
        local keys = dict:get_keys(0)
        table_sort(keys)
        for _, k in ipairs(keys) do
            if not INTERNAL_KEYS[k]
               and (not prefix or k:sub(1, #prefix) == prefix)
               and (include_reserved or not _M.is_reserved(k)) then
                local v, r = dict:get(k)
                if v ~= nil then items[#items + 1] = { key = k, value = v, revision = r } end
            end
        end
        snap = { revision = rev, items = items }
        if (dict:get(REV_KEY) or 0) == rev then break end
    end
    return snap
end

---------------------------------------------------------------------------
-- Writes
--   op = { key, value | delete = true,
--          if_match       = <revision>,  -- key must exist with this revision
--          must_exist     = bool,        -- key must exist
--          must_not_exist = bool,        -- key must not exist
--          missing_ok     = bool }       -- deleting a missing key is not an error
--   opts.expected_revision  optimistic lock on the global revision
--   Returns { results, revision, changed } | nil, { kind, message }
---------------------------------------------------------------------------
function _M:apply(ops, opts)
    opts = opts or {}
    local seen = {}
    for _, op in ipairs(ops) do
        local ok, err = check_key(op.key)
        if not ok then return nil, err end
        if seen[op.key] then
            return nil, E("bad_request", "duplicate key in batch: " .. op.key)
        end
        seen[op.key] = true
        if not op.delete then
            ok, err = check_value(op.value)
            if not ok then return nil, err end
        end
    end
    return self:_locked(function() return self:_apply_locked(ops, opts) end)
end

function _M:_apply_locked(ops, opts)
    local dict = self.dict
    local cur_rev = dict:get(REV_KEY) or 0

    if opts.expected_revision and opts.expected_revision ~= cur_rev then
        return nil, E("precondition_failed",
            "collection revision mismatch (current: " .. cur_rev .. ")")
    end
    local new_rev = cur_rev + 1
    if new_rev > MAX_REV then
        return nil, E("internal", "revision overflow")
    end

    -- Phase 1: check preconditions and build the change plan without touching data.
    local plan, results = {}, {}
    for _, op in ipairs(ops) do
        local old, old_rev = dict:get(op.key)
        local exists = old ~= nil

        if op.if_match ~= nil and not (exists and old_rev == op.if_match) then
            return nil, E("precondition_failed", "If-Match precondition failed for key: " .. op.key)
        end
        if op.must_exist and not exists then
            return nil, E("precondition_failed", "key does not exist: " .. op.key)
        end
        if op.must_not_exist and exists then
            return nil, E("precondition_failed", "key already exists: " .. op.key)
        end

        if op.delete then
            if exists then
                plan[#plan + 1] = { key = op.key, old = old, old_rev = old_rev, delete = true }
                results[#results + 1] = { key = op.key, deleted = true }
            elseif op.missing_ok then
                results[#results + 1] = { key = op.key, deleted = false }
            else
                return nil, E("not_found", "key not found: " .. op.key)
            end
        elseif exists and old == op.value then
            results[#results + 1] = { key = op.key, value = old, revision = old_rev }
        else
            plan[#plan + 1] = { key = op.key, value = op.value, old = old, old_rev = old_rev }
            results[#results + 1] = {
                key = op.key, value = op.value, revision = new_rev, created = not exists,
            }
        end
    end

    if #plan == 0 then
        return { results = results, revision = cur_rev, changed = false }
    end

    -- Phase 2: apply to shared memory, rolling back everything on failure.
    local applied = 0
    local function rollback()
        for i = applied, 1, -1 do restore(dict, plan[i]) end
        if cur_rev == 0 then dict:delete(REV_KEY) else dict:safe_set(REV_KEY, cur_rev) end
    end

    local ok, serr = dict:safe_set(REV_KEY, new_rev)
    if not ok then
        return nil, E("insufficient_storage", "shared dict full: " .. tostring(serr))
    end
    for i, p in ipairs(plan) do
        if p.delete then
            dict:delete(p.key)
        else
            local sok, err = dict:safe_set(p.key, p.value, 0, new_rev)
            if not sok then
                rollback()
                return nil, E("insufficient_storage", "shared dict full: " .. tostring(err))
            end
        end
        applied = i
    end

    self:_schedule_flush(self.flush_delay)
    return { results = results, revision = new_rev, changed = true }
end

-- Sets a key only if it is missing. Memory only: it does not schedule a flush.
function _M:setdefault(key, value)
    local ok, err = check_key(key)
    if not ok then return false, err end
    ok, err = check_value(value)
    if not ok then return false, err end

    local dict = self.dict
    if dict:get(key) ~= nil then return false end
    local rev = (dict:get(REV_KEY) or 0) + 1
    if not dict:safe_set(REV_KEY, rev) then
        return false, E("insufficient_storage", "shared dict full")
    end
    local sok, serr = dict:safe_set(key, value, 0, rev)
    if not sok then return false, E("insufficient_storage", tostring(serr)) end
    return true
end

---------------------------------------------------------------------------
-- Persistence
---------------------------------------------------------------------------
local function backoff(failures)
    return math_min(MAX_BACKOFF, 2 ^ (failures - 1))
end

local function flush_timer(premature, self)
    self._timer_pending = false
    local ok, err = pcall(self.flush, self, premature)
    if not ok then
        log(ERR, "sets: flush timer failed: ", tostring(err))
    end
end

-- At most one flush timer is pending per worker.
function _M:_schedule_flush(delay)
    if self._timer_pending or ngx.get_phase() == "init" then return end
    local ok, err = ngx.timer.at(delay, flush_timer, self)
    if ok then
        self._timer_pending = true
    else
        log(ERR, "sets: failed to create the flush timer: ", tostring(err))
    end
end

-- Serialises a consistent snapshot and replaces the state file.
-- Returns true | false, err
function _M:_write_snapshot(final)
    local snap = self:list(nil, true)
    local content, err = encode_state(snap)
    if not content then
        log(ERR, "sets: ", err)
        return false, err
    end

    local ok, werr, mode = self:_io(not final, "write_atomic", self.file, content)
    if not ok then
        log(ERR, "sets: failed to write the state file: ", tostring(werr))
        return false, werr
    end
    if mode == "in_place" and not self._in_place_warned then
        self._in_place_warned = true
        log(WARN, "sets: ", self.file, " cannot be replaced by rename, it is rewritten in place")
    end

    local sok, serr = self.dict:safe_set(PERSISTED_KEY, snap.revision)
    if not sok then
        log(ERR, "sets: failed to record the persisted revision: ", tostring(serr))
        return false, serr
    end
    return true
end

-- Writes pending changes to the state file.
-- final = true is used while the worker exits: I/O is synchronous and no retry is scheduled.
-- If changes arrive during the write or the write fails, another flush is scheduled.
-- Returns true | nil, { kind, message }
function _M:flush(final)
    if self._flushing then
        return nil, E("unavailable", "a flush is already running")
    end
    if not self:_dirty() then
        return true
    end

    local got, lerr = self.locks:add(FLUSH_LOCK, true, FLUSH_LOCK_TTL)
    if not got then
        if lerr ~= "exists" then
            log(ERR, "sets: failed to take the flush lock: ", tostring(lerr))
        end
        -- Another worker is flushing; keep checking until the store is clean.
        if not final then self:_schedule_flush(self.flush_delay) end
        return nil, E("unavailable", "another flush is in progress")
    end

    self._flushing = true
    local ok, res = pcall(self._write_snapshot, self, final)
    self._flushing = false
    self.locks:delete(FLUSH_LOCK)

    if not ok then
        log(ERR, "sets: flush crashed: ", tostring(res))
    end
    local success = ok and res == true
    self.fail_count = success and 0 or (self.fail_count + 1)

    if not final and (not success or self:_dirty()) then
        self:_schedule_flush(success and self.flush_delay or backoff(self.fail_count))
    end
    if success then return true end
    return nil, E("internal", "failed to persist state (see error log)")
end

-- Replaces the shared memory content with the state file.
-- Refused while there are unpersisted changes so that they are never discarded.
-- A damaged file leaves memory untouched; entries that are individually
-- invalid are skipped and the in-memory value of those keys is kept.
-- Returns { loaded, removed, skipped, revision } | nil, { kind, message }
function _M:load()
    return self:_locked(function()
        if self:_dirty() then
            return nil, E("conflict", "unpersisted changes are pending, retry after they are flushed")
        end

        local content, rerr, missing = self:_io(ngx.get_phase() ~= "init", "read", self.file, MAX_STATE_BYTES)
        if not content then
            if missing then
                log(INFO, "sets: ", self.file, " not found, starting empty")
                return { loaded = 0, removed = 0, skipped = 0, revision = self:revision() }
            end
            log(ERR, "sets: ", rerr)
            return nil, E("internal", "failed to read the state file (see error log)")
        end

        local doc, derr = decode_state(content)
        if not doc then
            log(ERR, "sets: ", derr)
            local e = E("internal", "the state file is invalid (see error log)")
            e.corrupt = true
            return nil, e
        end

        local dict = self.dict
        local cur_rev = dict:get(REV_KEY) or 0
        local runtime = cur_rev > 0

        local valid, invalid, nvalid, skipped = {}, {}, 0, 0
        for k, it in pairs(doc.items) do
            if check_key(k) and type(it) == "table" and check_value(it.value)
               and is_uint(it.revision) and it.revision >= 1 then
                valid[k] = it
                nvalid = nvalid + 1
            else
                skipped = skipped + 1
                invalid[k] = true
                log(WARN, "sets: skipping invalid state file entry: ", tostring(k))
            end
        end

        local plan, removals = {}, {}
        for k, it in pairs(valid) do
            local mv = dict:get(k)
            if mv == nil or mv ~= it.value then
                plan[#plan + 1] = { key = k, value = it.value, revision = it.revision }
            end
        end
        for _, k in ipairs(dict:get_keys(0)) do
            if not INTERNAL_KEYS[k] and valid[k] == nil and not invalid[k] and self.defaults[k] == nil then
                removals[#removals + 1] = k
            end
        end

        -- At startup the file revisions are kept. At runtime every changed key
        -- gets a new global revision so that clients see the change.
        local changed = (#plan > 0) or (#removals > 0)
        local final_rev = math_max(doc.revision, cur_rev)
        if runtime and not changed then
            final_rev = cur_rev
        elseif runtime then
            final_rev = final_rev + 1
            for _, p in ipairs(plan) do p.revision = final_rev end
        else
            for _, p in ipairs(plan) do final_rev = math_max(final_rev, p.revision) end
        end

        local failed = 0
        for _, p in ipairs(plan) do
            local ok, serr = dict:safe_set(p.key, p.value, 0, p.revision)
            if not ok then
                failed = failed + 1
                log(ERR, "sets: failed to load key ", p.key, ": ", tostring(serr))
            end
        end
        for _, k in ipairs(removals) do dict:delete(k) end
        if final_rev > 0 then dict:safe_set(REV_KEY, final_rev) end
        -- Memory now mirrors the file, so there is nothing to flush.
        dict:safe_set(PERSISTED_KEY, final_rev)

        if failed > 0 then
            return nil, E("insufficient_storage",
                failed .. " key(s) could not be loaded (shared dict full?)")
        end
        return { loaded = nvalid, removed = #removals, skipped = skipped, revision = final_rev }
    end)
end

return _M
