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

local API = {}

local TIMEOUT_SEC     = 10
local LAN_TIMEOUT_SEC = 3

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
        ["User-Agent"] = "KO-Reeder/0.5.0 (KOReader)",
    }
    if cfg.api_token and cfg.api_token ~= "" then
        headers["X-Auth-Token"] = cfg.api_token
    elseif cfg.username and cfg.username ~= "" then
        headers["Authorization"] = "Basic " .. mime.b64(cfg.username .. ":" .. (cfg.password or ""))
    end
    return headers
end

local function rawRequest(base_url, method, path, cfg, body_tbl, extra_headers)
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
    local client = is_https and https or http
    http.TIMEOUT = isPrivateLanUrl(base_url) and LAN_TIMEOUT_SEC or TIMEOUT_SEC
    if is_https then
        req_opts.protocol = "any"
        req_opts.verify = "none"
    end

    local ok, code, _, status_line = client.request(req_opts)
    if not ok then
        return nil, tostring(code or "network error")
    end

    local num_code = tonumber(code) or 0
    local raw = table.concat(resp_chunks)

    if num_code == 204 then
        return {}, nil
    end
    if num_code < 200 or num_code >= 300 then
        return nil, string.format("HTTP %d (%s)", num_code, tostring(status_line or raw:sub(1, 80)))
    end
    if raw == "" then
        return {}, nil
    end

    local decoded_ok, decoded = pcall(json.decode, raw)
    if not decoded_ok then
        return nil, "JSON decode failed"
    end
    return decoded, nil
end

-- Try last working URL first (avoids repeated LAN timeouts while away from home),
-- then primary server_url, then fallback_url.
local function request(cfg, method, path, body_tbl, extra_headers)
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
        local data, err = rawRequest(base_url, method, path, cfg, body_tbl, extra_headers)
        if data ~= nil then
            API.last_active_url = trimSlash(base_url)
            return data, nil
        end
        last_err = err
        logger.dbg("KO Reeder API failed on", base_url, path, ":", err)
    end
    return nil, last_err
end

function API.testConnection(cfg)
    return request(cfg, "GET", "/v1/me")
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
    return request(cfg, "GET", path)
end

function API.fetchStarredEntries(cfg, limit)
    limit = tonumber(limit) or 200
    local path = string.format("/v1/entries?starred=true&order=published_at&direction=desc&limit=%d", limit)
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

return API
