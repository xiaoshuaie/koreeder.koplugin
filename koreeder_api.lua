-- KO Reeder: Miniflux v1 REST API Client
-- Supports primary + fallback server URL (e.g. Home LAN -> Tailscale),
-- X-Auth-Token or HTTP Basic auth, unread/starred/feed queries, status updates,
-- bookmark toggling, and on-demand server-side full-text extraction.

local http   = require("socket.http")
local https  = require("ssl.https")
local ltn12  = require("ltn12")
local json   = require("json")
local mime   = require("mime")
local logger = require("logger")
local _ok_su, socketutil = pcall(require, "socketutil")
if not _ok_su then socketutil = nil end

local API = {}

local TIMEOUT_SEC          = 15
local TOTAL_TIMEOUT_SEC    = 45
local LAN_TIMEOUT_SEC      = 3
local LAN_TOTAL_TIMEOUT    = 15
local PROBE_TIMEOUT_SEC    = 6
local PROBE_TOTAL_TIMEOUT  = 10
local GZIP_CHUNK_SIZE = 65536           -- 64 KB reusable C inflate buffer
local GZIP_MAX_OUTPUT = 16 * 1024 * 1024 -- 16 MB hard cap (guards 512MB e-ink RAM)

-- Optional streaming gzip decompression via LuaJIT FFI + libz.
-- Actively self-tested at load time: if symbols or ABI differ on any platform,
-- _libz stays nil, Accept-Encoding: gzip is omitted, and plain JSON is used.
local _ok_ffi, _ffi = pcall(require, "ffi")
local _libz = nil

local function _rawGunzip(lib, data)
    if not lib or not data or #data < 2 then return nil, "zlib unavailable" end
    if data:byte(1) ~= 0x1f or data:byte(2) ~= 0x8b then
        return data, nil
    end
    local strm = _ffi.new("ko_z_stream")
    -- 16 + 15 = 31: enable gzip header decoding with max window bits
    local rc = lib.inflateInit2_(strm, 31, lib.zlibVersion(), _ffi.sizeof("ko_z_stream"))
    if rc ~= 0 then
        return nil, "inflateInit2 failed: " .. tostring(rc)
    end

    local out_buf = _ffi.new("unsigned char[?]", GZIP_CHUNK_SIZE)
    local chunks = {}
    local total_out = 0
    strm.next_in = _ffi.cast("const unsigned char *", data)
    strm.avail_in = #data

    local Z_STREAM_END = 1
    local Z_OK = 0
    local err_msg = nil
    while true do
        strm.next_out = out_buf
        strm.avail_out = GZIP_CHUNK_SIZE
        rc = lib.inflate(strm, 0)
        local produced = GZIP_CHUNK_SIZE - tonumber(strm.avail_out)
        if produced > 0 then
            total_out = total_out + produced
            if total_out > GZIP_MAX_OUTPUT then
                err_msg = "gzip output exceeded safety cap"
                break
            end
            table.insert(chunks, _ffi.string(out_buf, produced))
        end
        if rc == Z_STREAM_END then
            break
        elseif rc ~= Z_OK then
            err_msg = "inflate failed: " .. tostring(rc)
            break
        end
        if tonumber(strm.avail_in) == 0 and produced == 0 then
            break
        end
    end
    lib.inflateEnd(strm)
    if err_msg then
        return nil, err_msg
    end
    return table.concat(chunks), nil
end

if _ok_ffi and _ffi then
    local ok_def = pcall(_ffi.cdef, [[
        typedef struct ko_z_stream_s {
            const unsigned char *next_in;
            unsigned int avail_in;
            unsigned long total_in;
            unsigned char *next_out;
            unsigned int avail_out;
            unsigned long total_out;
            const char *msg;
            void *state;
            void *zalloc;
            void *zfree;
            void *opaque;
            int data_type;
            unsigned long adler;
            unsigned long reserved;
        } ko_z_stream;
        int inflateInit2_(ko_z_stream *strm, int windowBits, const char *version, int stream_size);
        int inflate(ko_z_stream *strm, int flush);
        int inflateEnd(ko_z_stream *strm);
        const char *zlibVersion(void);
    ]])
    if ok_def then
        local self_test_gz = "\31\139\8\0\0\0\0\0\2\255\171\86\202\207\86\178\42\41\42\77\213\81\202\45\78\87\178\82\202\72\205\201\201\87\200\206\47\74\77\77\73\45\82\170\5\0\234\128\51\181\34\0\0\0"
        local loaders = {}
        if _ffi.loadlib then
            table.insert(loaders, function() return _ffi.loadlib("z", 1) end)
        end
        table.insert(loaders, function() return _ffi.load("z") end)
        for _, loader in ipairs(loaders) do
            local ok_l, lib = pcall(loader)
            if ok_l and lib then
                local ok_t, out = pcall(_rawGunzip, lib, self_test_gz)
                if ok_t and out == '{"ok":true,"msg":"hello koreeder"}' then
                    _libz = lib
                    break
                end
            end
        end
    end
end

function API.hasGzipSupport()
    return _libz ~= nil
end

function API.gunzip(data)
    if not _libz then return nil, "zlib unavailable" end
    local ok, out, err = pcall(_rawGunzip, _libz, data)
    if not ok then
        return nil, tostring(out)
    end
    return out, err
end

local function isPrivateLanUrl(url)
    if not url then return false end
    return url:match("^https?://10%.") ~= nil
        or url:match("^https?://192%.168%.") ~= nil
        or url:match("^https?://172%.1[6-9]%.") ~= nil
        or url:match("^https?://172%.2%d%.") ~= nil
        or url:match("^https?://172%.3[01]%.") ~= nil
end

local function trimSlash(url)
    if not url then return "" end
    return (url:gsub("/+$", ""))
end

local function buildAuthHeaders(cfg)
    local headers = {
        ["Accept"] = "application/json",
        ["User-Agent"] = "KO-Reeder/0.16.5 (KOReader)",
    }
    if _libz then
        headers["Accept-Encoding"] = "gzip"
    end
    if cfg.api_token and cfg.api_token ~= "" then
        headers["X-Auth-Token"] = cfg.api_token
    elseif cfg.username and cfg.username ~= "" then
        headers["Authorization"] = "Basic " .. mime.b64(cfg.username .. ":" .. (cfg.password or ""))
    end
    return headers
end

local function rawRequest(base_url, method, path, cfg, body_tbl, extra_headers, timeout_opts)
    local full_url = trimSlash(base_url) .. path
    local headers = buildAuthHeaders(cfg)
    if extra_headers then
        for k, v in pairs(extra_headers) do
            headers[k] = v
        end
    end
    local req_body = nil
    if body_tbl ~= nil then
        req_body = json.encode(body_tbl)
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = tostring(#req_body)
    elseif method == "PUT" or method == "POST" then
        headers["Content-Length"] = "0"
    end

    local resp_chunks = {}
    local req_opts = {
        url = full_url,
        method = method,
        headers = headers,
        sink = ltn12.sink.table(resp_chunks),
    }
    if req_body then
        req_opts.source = ltn12.source.string(req_body)
    end

    local is_https = full_url:match("^https://") ~= nil
    local is_lan = isPrivateLanUrl(base_url)
    local client = is_https and https or http
    local block_t = is_lan and LAN_TIMEOUT_SEC or TIMEOUT_SEC
    local total_t = is_lan and LAN_TOTAL_TIMEOUT or TOTAL_TIMEOUT_SEC
    if timeout_opts then
        if timeout_opts.block then block_t = math.min(block_t, timeout_opts.block) end
        if timeout_opts.total then total_t = math.min(total_t, timeout_opts.total) end
    end

    http.TIMEOUT = block_t
    https.TIMEOUT = block_t
    if is_https then
        req_opts.protocol = "any"
        req_opts.verify = "none"
    end

    if socketutil and socketutil.set_timeout then
        pcall(socketutil.set_timeout, socketutil, block_t, total_t)
    end
    local call_ok, ok, code, resp_headers, status_line = pcall(client.request, req_opts)
    if socketutil and socketutil.reset_timeout then
        pcall(socketutil.reset_timeout, socketutil)
    end
    if not call_ok then
        return nil, tostring(ok or "request error")
    end
    if not ok then
        return nil, tostring(code or "network error")
    end

    local num_code = tonumber(code) or 0
    local raw = table.concat(resp_chunks)
    resp_chunks = nil

    if num_code == 204 then
        return {}, nil
    end
    if num_code < 200 or num_code >= 300 then
        return nil, string.format("HTTP %d (%s)", num_code, tostring(status_line or raw:sub(1, 80)))
    end
    if raw == "" then
        return {}, nil
    end

    -- Decompress gzip response transparently if server returned Content-Encoding: gzip
    local ce = ""
    if type(resp_headers) == "table" then
        for k, v in pairs(resp_headers) do
            if type(k) == "string" and k:lower() == "content-encoding" then
                ce = tostring(v):lower()
                break
            end
        end
    end
    if ce:find("gzip", 1, true) or (#raw >= 2 and raw:byte(1) == 0x1f and raw:byte(2) == 0x8b) then
        local unzipped, zerr = API.gunzip(raw)
        if not unzipped then
            return nil, "Gzip decode failed: " .. tostring(zerr)
        end
        raw = unzipped
    end

    local decoded_ok, decoded = pcall(json.decode, raw)
    if not decoded_ok then
        return nil, "JSON decode failed"
    end
    return decoded, nil
end

-- Try last working URL first (avoids repeated LAN timeouts while away from home),
-- then primary server_url, then fallback_url.
local function request(cfg, method, path, body_tbl, extra_headers, timeout_opts)
    local urls = {}
    local seen = {}
    local function addUrl(u)
        local clean = trimSlash(u)
        if clean ~= "" and not seen[clean] then
            seen[clean] = true
            table.insert(urls, clean)
        end
    end
    if API.last_active_url then
        addUrl(API.last_active_url)
    end
    addUrl(cfg.server_url)
    addUrl(cfg.fallback_url)
    if #urls == 0 then
        return nil, "No server URL configured"
    end

    local last_err = "Unknown error"
    for _, base_url in ipairs(urls) do
        local data, err = rawRequest(base_url, method, path, cfg, body_tbl, extra_headers, timeout_opts)
        if data ~= nil then
            API.last_active_url = trimSlash(base_url)
            return data, nil
        end
        last_err = err
        logger.dbg("KO Reeder API failed on", base_url, path, ":", err)
    end
    return nil, last_err
end

function API.quickCheck(cfg)
    return request(cfg, "GET", "/v1/me", nil, nil, {
        block = PROBE_TIMEOUT_SEC,
        total = PROBE_TOTAL_TIMEOUT,
    })
end

function API.testConnection(cfg)
    return API.quickCheck(cfg)
end

function API.fetchFeeds(cfg)
    return request(cfg, "GET", "/v1/feeds")
end

function API.fetchFeedCounters(cfg)
    return request(cfg, "GET", "/v1/feeds/counters")
end

function API.fetchUnreadEntries(cfg, opts)
    opts = opts or {}
    local limit = tonumber(opts.limit) or 100
    local offset = tonumber(opts.offset) or 0
    local base_path = opts.feed_id
        and string.format("/v1/feeds/%d/entries", tonumber(opts.feed_id))
        or  "/v1/entries"
    local path = string.format(
        "%s?status=unread&globally_visible=true&order=published_at&direction=desc&limit=%d&offset=%d",
        base_path, limit, offset
    )
    if opts.published_after and tonumber(opts.published_after) and tonumber(opts.published_after) > 0 then
        path = path .. string.format("&published_after=%d", math.floor(tonumber(opts.published_after)))
    end
    if opts.after_entry_id and tonumber(opts.after_entry_id) and tonumber(opts.after_entry_id) > 0 then
        path = path .. string.format("&after_entry_id=%d", math.floor(tonumber(opts.after_entry_id)))
    end
    if opts.changed_after and tonumber(opts.changed_after) and tonumber(opts.changed_after) > 0 then
        path = path .. string.format("&changed_after=%d", math.floor(tonumber(opts.changed_after)))
    end
    return request(cfg, "GET", path)
end

function API.fetchStarredEntries(cfg, limit)
    limit = tonumber(limit) or 200
    local path = string.format("/v1/entries?starred=true&order=published_at&direction=desc&limit=%d", limit)
    return request(cfg, "GET", path)
end

-- Fetch entries recently marked read on another device (e.g. iOS Reeder / Web)
-- so incremental sync removes them even when feed counters exceed the local time window.
function API.fetchRecentlyRead(cfg, changed_after, limit)
    limit = tonumber(limit) or 200
    local path = string.format(
        "/v1/entries?status=read&order=changed_at&direction=desc&limit=%d",
        limit
    )
    if changed_after and tonumber(changed_after) and tonumber(changed_after) > 0 then
        path = path .. string.format("&changed_after=%d", math.floor(tonumber(changed_after)))
    end
    return request(cfg, "GET", path)
end

function API.updateEntriesStatus(cfg, entry_ids, status, reason)
    if not entry_ids or #entry_ids == 0 then
        return {}, nil
    end
    local extra = reason and { ["X-KOReeder-Action"] = reason } or nil
    return request(cfg, "PUT", "/v1/entries", {
        entry_ids = entry_ids,
        status = status,
    }, extra)
end

function API.toggleBookmark(cfg, entry_id)
    return request(cfg, "PUT", string.format("/v1/entries/%d/bookmark", tonumber(entry_id)))
end

function API.fetchOriginalContent(cfg, entry_id)
    return request(cfg, "GET", string.format("/v1/entries/%d/fetch-content?update_content=true", tonumber(entry_id)))
end

function API.refreshAllFeeds(cfg)
    return request(cfg, "PUT", "/v1/feeds/refresh")
end

function API.reportProgress(cfg, items)
    if not items or #items == 0 then
        return {}, nil
    end
    return request(cfg, "POST", "/v1/koreeder/progress", { items = items })
end

return API
