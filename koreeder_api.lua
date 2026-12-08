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

local TIMEOUT_SEC = 10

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

local function rawRequest(base_url, method, path, cfg, body_tbl)
    local full_url = trimSlash(base_url) .. path
    local headers = buildAuthHeaders(cfg)
    local req_body = nil
    if body_tbl ~= nil then
        req_body = json.encode(body_tbl)
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = tostring(#req_body)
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
    http.TIMEOUT = TIMEOUT_SEC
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

-- Try primary server_url first, then fallback_url if configured.
local function request(cfg, method, path, body_tbl)
    local urls = {}
    if cfg.server_url and cfg.server_url ~= "" then
        table.insert(urls, cfg.server_url)
    end
    if cfg.fallback_url and cfg.fallback_url ~= "" and cfg.fallback_url ~= cfg.server_url then
        table.insert(urls, cfg.fallback_url)
    end
    if #urls == 0 then
        return nil, "No server URL configured"
    end

    local last_err = "Unknown error"
    for _, base_url in ipairs(urls) do
        local data, err = rawRequest(base_url, method, path, cfg, body_tbl)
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

function API.fetchUnreadEntries(cfg, opts)
    opts = opts or {}
    local limit = tonumber(opts.limit) or 200
    local offset = tonumber(opts.offset) or 0
    local path = string.format(
        "/v1/entries?status=unread&order=published_at&direction=desc&limit=%d&offset=%d",
        limit, offset
    )
    if opts.published_after and tonumber(opts.published_after) and tonumber(opts.published_after) > 0 then
        path = path .. string.format("&published_after=%d", math.floor(tonumber(opts.published_after)))
    end
    return request(cfg, "GET", path)
end

function API.fetchStarredEntries(cfg, limit)
    limit = tonumber(limit) or 200
    local path = string.format("/v1/entries?starred=true&order=published_at&direction=desc&limit=%d", limit)
    return request(cfg, "GET", path)
end

function API.updateEntriesStatus(cfg, entry_ids, status)
    if not entry_ids or #entry_ids == 0 then
        return {}, nil
    end
    return request(cfg, "PUT", "/v1/entries", {
        entry_ids = entry_ids,
        status = status,
    })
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
