local _M = { _VERSION = "0.2" }

local ipmatcher = require "resty.ipmatcher"
local mlcache   = require "resty.mlcache"
local dns       = require "resty.dns.resolver"
local balancer  = require "ngx.balancer"

local re_find = ngx.re.find
local lower, byte, sub = string.lower, string.byte, string.sub
local concat = table.concat

-- Config: /etc/nginx/lua/ssrf_config.lua (defaults below)
local CONFIG_PATH = "/etc/nginx/lua/ssrf_config.lua"
local default_cfg = {
  nameservers   = { "1.1.1.1", "8.8.8.8" },
  allowed_ports = { [80]=true, [443]=true, [8080]=true, [8443]=true },
  -- Default blocked CIDRs; config block_list replaces this list
  block_list    = {
    "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
    "169.254.0.0/16",
    "172.16.0.0/12", "192.0.0.0/24", "192.0.2.0/24", "192.168.0.0/16",
    "192.88.99.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24",
    "224.0.0.0/4", "240.0.0.0/4",
    "::1/128", "fc00::/7", "fe80::/10", "::ffff:0:0/96",
  },
  extra_block   = {},
}
local cfg

local BLOCK

local HOST_RE = [[^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$]]
local LOCAL_SUFFIX_RE =
  [[\.(?:localhost|local|localdomain|internal|lan|intranet|corp|home|arpa|svc|invalid|test)$]]

local cache

local function load_config()
  local ok, user_cfg = pcall(dofile, CONFIG_PATH)
  if not ok then
    ngx.log(ngx.WARN, "ssrf_config load failed: ", tostring(user_cfg), ", using defaults")
    return default_cfg
  end
  if type(user_cfg) ~= "table" then
    ngx.log(ngx.WARN, "ssrf_config is not a table, using defaults")
    return default_cfg
  end
  return setmetatable(user_cfg, { __index = default_cfg })
end

function _M.init()
  math.randomseed(ngx.time() + ngx.worker.pid())

  cfg = load_config()
  local block_list = type(cfg.block_list) == "table" and cfg.block_list or default_cfg.block_list
  local list = {}
  for _, c in ipairs(block_list) do list[#list + 1] = c end
  if cfg.extra_block then
    for _, c in ipairs(cfg.extra_block) do list[#list + 1] = c end
  end
  local block, berr = ipmatcher.new(list)
  if not block then error("ipmatcher init failed: " .. tostring(berr)) end
  BLOCK = block

  local c, err = mlcache.new("dns", "dns_cache", {
    lru_size = 2000,
    ttl      = 60,
    neg_ttl  = 10,
    resty_lock_opts = { timeout = 5 },
  })
  if not c then error("mlcache init failed: " .. tostring(err)) end
  cache = c
end

-- Validate target (shared by access and balancer)
local function parse_target()
  local var    = ngx.var
  local raw    = var.myproxy_host
  local port_s = var.myproxy_port
  local scheme = var.myproxy_scheme

  if not raw or raw == "" then return nil, "empty host" end
  if #raw > 253 then return nil, "host too long" end
  if scheme ~= "http" and scheme ~= "https" then return nil, "bad scheme" end

  -- Ensure map variables match the raw request line
  local prefix = "/" .. scheme .. "://" .. raw
  if sub(var.request_uri or "", 1, #prefix) ~= prefix then
    return nil, "request_uri mismatch"
  end

  local port = (scheme == "https") and 443 or 80
  if port_s and port_s ~= "" then
    if not re_find(port_s, [[^:[1-9][0-9]{0,4}$]], "jo") then return nil, "bad port" end
    port = tonumber(sub(port_s, 2))
    if port > 65535 then return nil, "bad port" end
  end
  if cfg.allowed_ports and not cfg.allowed_ports[port] then return nil, "port not allowed" end

  local uri = var.myproxy_uri
  if not uri or uri == "" or byte(uri, 1) ~= 47
     or re_find(uri, [==[[\x00-\x20\x7f\\#]]==], "jo") then
    return nil, "bad uri"
  end

  local host = lower(raw)
  if not re_find(host, HOST_RE, "jo") then return nil, "bad host chars" end
  if not host:find(".", 1, true) then return nil, "single-label host" end
  if re_find(host, LOCAL_SUFFIX_RE, "jo") then return nil, "local suffix" end
  if host == lower(var.host or "") then return nil, "self reference" end

  -- Reject non-standard IP notation; allow dotted decimal only
  local last = host:match("([^.]+)$")
  if re_find(last, [[^(?:\d+|0x[0-9a-f]*)$]], "jo") then
    local a, b, c, d = host:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then return nil, "non-standard ip" end
    for _, s in ipairs({ a, b, c, d }) do
      if (#s > 1 and s:sub(1, 1) == "0") or tonumber(s) > 255 then
        return nil, "bad ip octet"
      end
    end
    return { host = host, port = port, scheme = scheme, ips = host }
  end

  return { host = host, port = port, scheme = scheme }
end

-- Fail closed if any IP is blocked or invalid
local function has_blocked(ips_str)
  for ip in ips_str:gmatch("[^,]+") do
    local hit, err = BLOCK:match(ip)
    if hit or err then return true, ip end
  end
  return false
end

-- mlcache callback: return comma-separated A records
local function resolve(host)
  local r, err = dns:new{ nameservers = cfg.nameservers, retrans = 2, timeout = 2000 }
  if not r then return nil, "dns init: " .. tostring(err) end

  local opts = { qtype = r.TYPE_A }
  local answers, qerr = r:query(host, opts)  -- query() handles TCP fallback on truncation
  if not answers then return nil, "dns query: " .. tostring(qerr) end
  if answers.errcode then
    if answers.errcode == 3 then return nil, nil end   -- NXDOMAIN: negative cache
    return nil, "dns errcode " .. answers.errcode      -- Other errors: do not cache
  end

  local ips, ttl = {}, 300
  for _, a in ipairs(answers) do
    if a.type == r.TYPE_A and a.address then
      ips[#ips + 1] = a.address
      if a.ttl and a.ttl < ttl then ttl = a.ttl end
    end
  end
  if #ips == 0 then return nil, nil end

  if ttl < 10 then ttl = 10 end
  return concat(ips, ","), nil, ttl
end

local function deny(reason, host)
  ngx.log(ngx.WARN, "SSRF blocked: ", reason, " host=", tostring(host),
          " client=", ngx.var.remote_addr,
          " uri=", sub(ngx.var.request_uri or "", 1, 200))
  return ngx.exit(403)
end

-- access: validate, resolve, and warm cache
function _M.access()
  if not cache then
    ngx.log(ngx.ERR, "ssrf_guard not initialized, call init() in init_worker")
    return ngx.exit(500)
  end

  local t, err = parse_target()
  if not t then return deny(err, ngx.var.myproxy_host) end

  local ips = t.ips
  if not ips then
    local v, gerr = cache:get("dns:" .. t.host, nil, resolve, t.host)
    if gerr then
      ngx.log(ngx.ERR, "dns failed: ", t.host, " ", gerr)
      return ngx.exit(502)
    end
    if not v then return ngx.exit(502) end        -- NXDOMAIN or no A records
    ips = v
  end

  local blocked, ip = has_blocked(ips)
  if blocked then return deny("private ip " .. tostring(ip), t.host) end
end

-- balancer: re-validate and pin peer (no yield, cache only)
function _M.balance()
  local t, err = parse_target()
  if not t then
    ngx.log(ngx.ERR, "balancer reject: ", err)
    return ngx.exit(403)
  end

  local ips = t.ips
  if not ips then
    -- Allow stale entries for long downloads / slice subrequests
    local _, _, v = cache:peek("dns:" .. t.host, true)
    if not v then
      ngx.log(ngx.ERR, "balancer: no validated ip for ", t.host)
      return ngx.exit(502)
    end
    ips = v
  end

  local blocked, bip = has_blocked(ips)
  if blocked then
    ngx.log(ngx.ERR, "balancer reject private ip ", tostring(bip), " host=", t.host)
    return ngx.exit(403)
  end

  local list = {}
  for ip in ips:gmatch("[^,]+") do list[#list + 1] = ip end
  local ip = list[math.random(#list)]

  local ok, serr = balancer.set_current_peer(ip, t.port)
  if not ok then
    ngx.log(ngx.ERR, "set_current_peer failed: ", serr)
    return ngx.exit(500)
  end
end

return _M
