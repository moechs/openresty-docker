-- resty/sets/fileio.lua
--
-- Blocking file helpers that only depend on the Lua standard library.
-- No ngx.* API is used, so the module can be loaded inside an
-- ngx.run_worker_thread() thread and keep disk I/O off the nginx event loop.
--
-- All functions report failures through return values and never raise.

local io_open, os_rename, os_remove = io.open, os.rename, os.remove
local tostring = tostring

local _M = {}

-- Reads a whole file.
-- Returns: content | nil, err, missing
--   missing is true when the file does not exist.
--   max_bytes (optional) rejects files larger than the limit before reading.
function _M.read(path, max_bytes)
    local f, err = io_open(path, "rb")
    if not f then
        if err and err:find("No such file", 1, true) then
            return nil, err, true
        end
        return nil, "failed to open " .. path .. ": " .. tostring(err)
    end

    if max_bytes then
        local size = f:seek("end")
        if not size then
            f:close()
            return nil, "failed to determine the size of " .. path
        end
        if size > max_bytes then
            f:close()
            return nil, path .. " is too large (" .. size .. " bytes, limit " .. max_bytes .. ")"
        end
        f:seek("set")
    end

    local content, rerr = f:read("*a")
    f:close()
    if not content then
        return nil, "failed to read " .. path .. ": " .. tostring(rerr)
    end
    return content
end

local function write_file(path, content)
    local f, err = io_open(path, "wb")
    if not f then
        return false, "failed to open " .. path .. ": " .. tostring(err)
    end
    local ok, werr = f:write(content)
    if ok then ok, werr = f:flush() end
    local cok, cerr = f:close()
    if not ok then
        return false, "failed to write " .. path .. ": " .. tostring(werr)
    end
    if not cok then
        return false, "failed to close " .. path .. ": " .. tostring(cerr)
    end
    return true
end

-- Replaces a file atomically: the content is written to "<path>.tmp" and
-- renamed over the target, so readers never observe a partial file.
-- When rename is not possible (for example a single-file bind mount), the
-- fully written temporary copy is used to rewrite the target in place.
-- Returns: true, nil, mode | false, err
--   mode is "in_place" when the fallback was used.
function _M.write_atomic(path, content)
    local tmp = path .. ".tmp"

    local ok, err = write_file(tmp, content)
    if not ok then
        os_remove(tmp)
        return false, err
    end

    local rok, rerr = os_rename(tmp, path)
    if rok then
        return true
    end

    local wok, werr = write_file(path, content)
    os_remove(tmp)
    if not wok then
        return false, werr .. " (rename failed: " .. tostring(rerr) .. ")"
    end
    return true, nil, "in_place"
end

return _M
