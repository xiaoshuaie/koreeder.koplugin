-- KO Reeder: Offline Image Cache & HTML Image Rewriter
-- Downloads article images into <data>/koreeder/img_cache with strict e-ink
-- guardrails (2 MB max size, magic-byte validation, tracking-pixel skip,
-- 7-day / 40 MB automatic LRU pruning) and rewrites <img src> to local
-- filenames resolved via ScrollHtmlWidget's html_resource_directory.

local http   = require("socket.http")
local https  = require("ssl.https")
local lfs    = require("libs/libkoreader-lfs")
local mime   = require("mime")
local logger = require("logger")
local _ok_su, socketutil = pcall(require, "socketutil")
if not _ok_su then socketutil = nil end

local Config = require("koreeder_config")

local ImgCache = {}

local TIMEOUT_SEC    = 2
local MAX_BYTES      = 2 * 1024 * 1024 -- 2 MB hard cap per image
local MIN_BYTES      = 200             -- skip 1x1 tracking pixels
local MAX_REDIRECTS  = 2

function ImgCache.getCacheDir()
    local dir = Config.getBaseDir() .. "/img_cache"
    lfs.mkdir(dir)
    return dir
end

-- Pure-Lua dual 32-bit FNV-1a hash (16 hex chars, zero external dependencies)
local function hashUrl(str)
    local h1 = 2166136261
    local h2 = 33554467
    for i = 1, #str do
        local b = str:byte(i)
        h1 = ((h1 * 16777619) + b) % 4294967296
        h2 = ((h2 * 16777619) + b + i) % 4294967296
    end
    return string.format("%08x%08x", h1, h2)
end

local function detectImageExt(bytes)
    if not bytes or #bytes < 12 then return nil end
    local b1, b2, b3, b4 = bytes:byte(1, 4)
    if b1 == 0xFF and b2 == 0xD8 and b3 == 0xFF then
        return ".jpg"
    elseif b1 == 0x89 and b2 == 0x50 and b3 == 0x4E and b4 == 0x47 then
        return ".png"
    elseif bytes:sub(1, 4) == "GIF8" then
        return ".gif"
    end
    -- Skip WebP/AVIF/SVG/BMP: MuPDF on legacy soft-float Kindle logs unknown image format (7)
    return nil
end

local function findExistingFile(hash)
    local dir = ImgCache.getCacheDir()
    for _, ext in ipairs({ ".jpg", ".png", ".gif" }) do
        local name = hash .. ext
        if lfs.attributes(dir .. "/" .. name, "mode") == "file" then
            return name
        end
    end
    return nil
end

local function hasSkipMarker(hash)
    local path = ImgCache.getCacheDir() .. "/" .. hash .. ".skip"
    return lfs.attributes(path, "mode") == "file"
end

local function writeSkipMarker(hash)
    local path = ImgCache.getCacheDir() .. "/" .. hash .. ".skip"
    local f = io.open(path, "wb")
    if f then
        f:close()
    end
end

local function trimSlash(u)
    if not u then return "" end
    return (u:gsub("/+$", ""))
end

local function resolveUrl(raw_url, cfg, active_base_url)
    if not raw_url or raw_url == "" then return nil end
    local url = raw_url
        :gsub("&amp;", "&")
        :gsub("^%s+", "")
        :gsub("%s+$", "")

    if url == "" or url:match("^data:") or url:match("^file:") then
        return nil
    end
    if url:match("^//") then
        return "https:" .. url
    end
    if url:match("^/") then
        local base = trimSlash(active_base_url or (cfg and cfg.server_url) or "")
        if base == "" then return nil end
        return base .. url
    end
    -- Rewrite Miniflux media-proxy URLs pointing to localhost/127.0.0.1 (when
    -- BASE_URL is unset) or the inactive primary/fallback host to active_base_url.
    local proxy_path = url:match("^https?://localhost:?%d*(/proxy/.+)$")
        or url:match("^https?://127%.0%.0%.1:?%d*(/proxy/.+)$")
    if not proxy_path and cfg then
        for _, b in ipairs({ cfg.server_url, cfg.fallback_url }) do
            local clean = trimSlash(b)
            if clean ~= "" and url:sub(1, #clean) == clean then
                local rest = url:sub(#clean + 1)
                if rest:match("^/proxy/.+") then
                    proxy_path = rest
                    break
                end
            end
        end
    end
    if proxy_path then
        local base = trimSlash(active_base_url or (cfg and cfg.server_url) or "")
        if base ~= "" then
            return base .. proxy_path
        end
    end
    if url:match("^https?://") then
        return url
    end
    return nil
end

local function shouldSendMinifluxAuth(url, cfg, active_base_url)
    if not cfg then return false end
    local bases = { active_base_url, cfg.server_url, cfg.fallback_url }
    for _, b in ipairs(bases) do
        local clean = trimSlash(b)
        if clean ~= "" and url:sub(1, #clean) == clean then
            return true
        end
    end
    return false
end

local function fetchBytes(url, cfg, active_base_url, depth)
    depth = depth or 0
    if depth > MAX_REDIRECTS then return nil end

    local headers = {
        ["User-Agent"] = "KO-Reeder/0.15.2 (KOReader)",
        ["Accept"] = "image/jpeg,image/png,image/gif;q=0.9,*/*;q=0.5",
        ["X-KOReeder-No-WebP"] = "1",
    }
    if shouldSendMinifluxAuth(url, cfg, active_base_url) then
        if cfg.api_token and cfg.api_token ~= "" then
            headers["X-Auth-Token"] = cfg.api_token
        elseif cfg.username and cfg.username ~= "" then
            headers["Authorization"] = "Basic " .. mime.b64(cfg.username .. ":" .. (cfg.password or ""))
        end
    end

    local chunks = {}
    local total = 0
    local aborted = false

    local function boundedSink(chunk, err)
        if not chunk then
            return 1
        end
        total = total + #chunk
        if total > MAX_BYTES then
            aborted = true
            return nil, "image too large"
        end
        table.insert(chunks, chunk)
        return 1
    end

    local is_https = url:match("^https://") ~= nil
    local client = is_https and https or http
    http.TIMEOUT = TIMEOUT_SEC
    https.TIMEOUT = TIMEOUT_SEC

    local req_opts = {
        url = url,
        method = "GET",
        headers = headers,
        sink = boundedSink,
        redirect = false,
    }
    if is_https then
        req_opts.protocol = "any"
        req_opts.verify = "none"
    end

    if socketutil and socketutil.set_timeout then
        pcall(socketutil.set_timeout, socketutil, TIMEOUT_SEC, TIMEOUT_SEC * 2 + 1)
    end
    local call_ok, ok, code, resp_headers = pcall(client.request, req_opts)
    if socketutil and socketutil.reset_timeout then
        pcall(socketutil.reset_timeout, socketutil)
    end
    if (not call_ok) or aborted or (not ok) then
        return nil
    end

    local num_code = tonumber(code) or 0
    if (num_code == 301 or num_code == 302 or num_code == 303 or num_code == 307 or num_code == 308)
        and resp_headers and resp_headers.location then
        local next_url = resolveUrl(resp_headers.location, cfg, active_base_url)
        if next_url then
            return fetchBytes(next_url, cfg, active_base_url, depth + 1)
        end
        return nil
    end

    if num_code < 200 or num_code >= 300 then
        return nil
    end

    if total < MIN_BYTES then
        return nil
    end

    return table.concat(chunks)
end

-- Download a single image into cache if not already present;
-- returns (local_filename_or_nil, did_network_request).
function ImgCache.ensureCached(raw_url, cfg, active_base_url, allow_network)
    local url = resolveUrl(raw_url, cfg, active_base_url)
    if not url then return nil, false end

    local hash = hashUrl(url)
    local existing = findExistingFile(hash)
    if existing then
        return existing, false
    end

    if hasSkipMarker(hash) then
        return nil, false
    end

    if not allow_network then
        return nil, false
    end

    local data = fetchBytes(url, cfg, active_base_url, 0)
    if not data then
        writeSkipMarker(hash)
        return nil, true
    end

    local ext = detectImageExt(data)
    if not ext then
        logger.dbg("KO Reeder ImgCache: skipped non-image payload for", url)
        writeSkipMarker(hash)
        return nil, true
    end

    local filename = hash .. ext
    local full_path = ImgCache.getCacheDir() .. "/" .. filename
    local tmp_path = full_path .. ".tmp"

    local f = io.open(tmp_path, "wb")
    if not f then return nil, true end
    f:write(data)
    f:close()
    os.rename(tmp_path, full_path)
    ImgCache._stats_cache = nil

    return filename, true
end

local function extractImgSrc(tag)
    local src = tag:match('[%s]src%s*=%s*"([^"]+)"')
        or tag:match("[%s]src%s*=%s*'([^']+)'")
        or tag:match('[%s]data%-src%s*=%s*"([^"]+)"')
        or tag:match("[%s]data%-src%s*=%s*'([^']+)'")
        or tag:match('[%s]data%-original%s*=%s*"([^"]+)"')
    return src
end

-- Rewrite <img> tags in article HTML to local cached filenames.
-- When allow_network is false, only already-cached images are kept and uncached
-- remote images are cleanly omitted so offline e-ink rendering never breaks.
function ImgCache.prepareHtml(html, cfg, opts)
    if not html or html == "" then return "" end
    opts = opts or {}
    local allow_network = opts.allow_network == true
    local max_images = opts.max_images or 16
    local max_seconds = opts.max_seconds or 2.0
    local active_base_url = opts.active_base_url
    local started_at = Config.nowSec()
    local fetched = 0

    local rewritten = html:gsub("<img%s+[^>]+>", function(tag)
        local src = extractImgSrc(tag)
        if not src then
            return ""
        end
        if src:match("^data:image/") then
            -- Only keep MuPDF-safe inline data URIs (skip data:image/svg+xml or webp)
            if src:match("^data:image/png") or src:match("^data:image/jpe?g") or src:match("^data:image/gif") then
                return tag
            end
            return ""
        end
        local in_budget = (Config.nowSec() - started_at) < max_seconds
        local can_net = allow_network and in_budget and (fetched < max_images)
        local filename, did_net = ImgCache.ensureCached(src, cfg, active_base_url, can_net)
        if did_net then fetched = fetched + 1 end
        if filename then
            return '<img src="' .. filename .. '"/>'
        end
        return ""
    end)

    return rewritten
end

-- Prefetch images for unread entries during sync, bounded by a wall-clock
-- time budget (or full offline mode when opts.full_offline is true).
function ImgCache.prefetchEntries(entries, cfg, active_base_url, get_body_fn, on_progress, opts)
    if not cfg or not cfg.show_images or not cfg.cache_images_on_sync then
        return 0
    end
    opts = opts or {}
    local full_offline = opts.full_offline == true
    local max_entries = full_offline and 0 or (tonumber(opts.max_entries) or tonumber(cfg.image_cache_entries) or 40)
    local max_per_entry = tonumber(opts.max_per_entry) or (full_offline and 8 or 6)
    local max_seconds = tonumber(opts.max_seconds) or (full_offline and 300 or (tonumber(cfg.image_cache_budget_sec) or 18))
    local started_at = Config.nowSec()
    local last_progress_at = 0
    local starred_budget = full_offline and 300 or math.max(max_seconds * 2, 30)
    local seen_entries = 0
    local cached_count = 0

    local total_target = max_entries
    if total_target <= 0 then
        total_target = 0
        for _, e in ipairs(entries or {}) do
            if e.status ~= "read" then total_target = total_target + 1 end
        end
    end

    local function prefetchOne(e, count_toward_cap)
        local content = (get_body_fn and get_body_fn(e)) or e.content
        if content and content:find("<img", 1, true) then
            if count_toward_cap then
                seen_entries = seen_entries + 1
            end
            local per_entry = 0
            local entry_did_net = false
            for tag in content:gmatch("<img%s+[^>]+>") do
                if (not e.starred) and per_entry >= max_per_entry then break end
                local budget = e.starred and starred_budget or max_seconds
                if (Config.nowSec() - started_at) >= budget then break end
                local src = extractImgSrc(tag)
                if src and not src:match("^data:") then
                    local fn, did_net = ImgCache.ensureCached(src, cfg, active_base_url, true)
                    if did_net then entry_did_net = true end
                    if fn then
                        per_entry = per_entry + 1
                        cached_count = cached_count + 1
                    end
                end
            end
            -- Throttle e-ink progress popups: skip fully-cached articles and rate-limit to >=1.5s
            if on_progress and entry_did_net then
                local now_s = Config.nowSec()
                if last_progress_at == 0 or (now_s - last_progress_at) >= 1.5 then
                    last_progress_at = now_s
                    pcall(on_progress, seen_entries, total_target)
                end
            end
        end
    end

    -- Pass 1: ALL starred entries first — completely exempt from the 40-article cap
    -- (and cached even if already marked read) so Starred folder is always offline-ready.
    for _, e in ipairs(entries or {}) do
        if e.starred then
            prefetchOne(e, false)
        end
    end

    -- Pass 2: Normal unstarred unread entries, bounded by max_entries & time budget.
    for _, e in ipairs(entries or {}) do
        if max_entries > 0 and seen_entries >= max_entries then break end
        if (Config.nowSec() - started_at) >= max_seconds then break end
        if (not e.starred) and e.status ~= "read" then
            prefetchOne(e, true)
        end
    end
    return cached_count
end

-- Active async prefetch session handle so a new sync or plugin exit can cancel cleanly.
ImgCache._active_prefetch = nil

function ImgCache.cancelPrefetch()
    local sess = ImgCache._active_prefetch
    if sess then
        sess.cancelled = true
        if sess.task then
            local ok_ui, UIManager = pcall(require, "ui/uimanager")
            if ok_ui and UIManager and UIManager.unschedule then
                pcall(UIManager.unschedule, UIManager, sess.task)
            end
            sess.task = nil
        end
        if sess.msg then
            local ok_ui, UIManager = pcall(require, "ui/uimanager")
            if ok_ui and UIManager and UIManager.close then
                pcall(UIManager.close, UIManager, sess.msg)
            end
            sess.msg = nil
        end
        ImgCache._active_prefetch = nil
    end
end

-- Build a deduplicated list of ONLY genuinely uncached, non-skipped remote image URLs.
-- Already-cached (.jpg/.png/.gif) and negative-cached (.skip) URLs are skipped in 0ms.
function ImgCache.collectUncachedUrls(entries, cfg, active_base_url, get_body_fn, opts)
    opts = opts or {}
    local full_offline = opts.full_offline == true
    local max_entries = full_offline and 0 or (tonumber(opts.max_entries) or tonumber(cfg.image_cache_entries) or 40)
    local max_per_entry = tonumber(opts.max_per_entry) or (full_offline and 8 or 6)
    local max_queue = full_offline and 200 or 30
    local queue = {}
    local seen_urls = {}
    local scanned = 0

    local function scanEntry(e)
        if #queue >= max_queue then
            return false
        end
        scanned = scanned + 1
        if scanned % 20 == 0 then
            collectgarbage("step", 200)
        end
        local content = (get_body_fn and get_body_fn(e)) or e.content
        if not content or not content:find("<img", 1, true) then
            return false
        end
        local per_entry = 0
        for tag in content:gmatch("<img%s+[^>]+>") do
            if #queue >= max_queue then break end
            if (not e.starred) and per_entry >= max_per_entry then break end
            local raw_src = extractImgSrc(tag)
            if raw_src and not raw_src:match("^data:") then
                local url = resolveUrl(raw_src, cfg, active_base_url)
                if url and not seen_urls[url] then
                    seen_urls[url] = true
                    local hash = hashUrl(url)
                    if (not findExistingFile(hash)) and (not hasSkipMarker(hash)) then
                        table.insert(queue, { url = url, starred = e.starred == true })
                        per_entry = per_entry + 1
                    end
                end
            end
        end
        return true
    end

    -- Pass 1: ALL starred entries first (exempt from 40-article cap, bounded by max_queue for low-RAM Kindle)
    for _, e in ipairs(entries or {}) do
        if #queue >= max_queue then break end
        if e.starred then
            scanEntry(e)
        end
    end

    -- Pass 2: Unstarred unread entries up to max_entries
    local seen_normal = 0
    for _, e in ipairs(entries or {}) do
        if #queue >= max_queue then break end
        if max_entries > 0 and seen_normal >= max_entries then break end
        if (not e.starred) and e.status ~= "read" then
            if scanEntry(e) then
                seen_normal = seen_normal + 1
            end
        end
    end
    collectgarbage("collect")
    return queue
end

-- Non-blocking, tap-to-cancel cooperative image prefetch via UIManager:scheduleIn.
-- Falls back cleanly to synchronous prefetchEntries in headless test environments.
function ImgCache.prefetchEntriesAsync(entries, cfg, active_base_url, get_body_fn, opts)
    if not cfg or not cfg.show_images or not (cfg.cache_images_on_sync or (opts and opts.full_offline)) then
        return 0
    end
    ImgCache.cancelPrefetch()
    opts = opts or {}
    local full_offline = opts.full_offline == true
    local queue = ImgCache.collectUncachedUrls(entries, cfg, active_base_url, get_body_fn, opts)
    if #queue == 0 then
        return 0
    end

    local ok_ui, UIManager = pcall(require, "ui/uimanager")
    local ok_im, InfoMessage = pcall(require, "ui/widget/infomessage")
    if (not ok_ui) or (not UIManager) or (not UIManager.scheduleIn) or (not ok_im) or (not InfoMessage) then
        return ImgCache.prefetchEntries(entries, cfg, active_base_url, get_body_fn, nil, opts)
    end

    local ok_i18n, I18n = pcall(require, "koreeder_i18n")
    local T = (ok_i18n and I18n and I18n.t) or function(s) return s end

    local max_seconds = tonumber(opts.max_seconds) or (full_offline and 300 or (tonumber(cfg.image_cache_budget_sec) or 18))
    local starred_budget = full_offline and 300 or math.max(max_seconds * 2, 30)
    local started_at = Config.nowSec()
    local total = #queue
    local idx = 1
    local last_ui_at = 0

    local sess = { cancelled = false, updating = false, msg = nil, task = nil }
    ImgCache._active_prefetch = sess

    local function showProgress(cur)
        if sess.msg then
            local old_m = sess.msg
            sess.msg = nil
            sess.updating = true
            pcall(UIManager.close, UIManager, old_m)
            sess.updating = false
        end
        local m = InfoMessage:new{
            text = string.format(T("Caching images… (%d/%d)\nTap to cancel"), cur, total),
            dismiss_callback = function()
                if (not sess.updating) and (not sess.cancelled) and ImgCache._active_prefetch == sess then
                    sess.cancelled = true
                    sess.msg = nil
                    if sess.task then
                        pcall(UIManager.unschedule, UIManager, sess.task)
                        sess.task = nil
                    end
                    ImgCache._active_prefetch = nil
                    UIManager:show(InfoMessage:new{
                        text = T("Image caching cancelled"),
                        timeout = 1.5,
                    })
                end
            end,
        }
        sess.msg = m
        UIManager:show(m)
        last_ui_at = Config.nowSec()
    end

    local function finish()
        if sess.msg then
            local m = sess.msg
            sess.msg = nil
            -- Prevent dismiss_callback from firing "cancelled" on normal completion
            sess.cancelled = true
            pcall(UIManager.close, UIManager, m)
        end
        sess.task = nil
        if ImgCache._active_prefetch == sess then
            ImgCache._active_prefetch = nil
        end
    end

    local function step()
        if sess.cancelled or ImgCache._active_prefetch ~= sess then
            return
        end
        if idx > total then
            finish()
            return
        end
        local item = queue[idx]
        local budget = item.starred and starred_budget or max_seconds
        if (Config.nowSec() - started_at) >= budget then
            finish()
            return
        end
        if last_ui_at == 0 or (Config.nowSec() - last_ui_at) >= 1.5 then
            showProgress(idx)
        end
        pcall(ImgCache.ensureCached, item.url, cfg, active_base_url, true)
        collectgarbage("step", 200)
        idx = idx + 1
        if idx > total or sess.cancelled then
            finish()
            return
        end
        sess.task = step
        UIManager:scheduleIn(0.05, step)
    end

    sess.task = step
    UIManager:scheduleIn(0.05, step)
    return total
end

-- Remove images older than max_age_days and trim oldest if exceeding max_total_mb.
function ImgCache.prune(max_age_days, max_total_mb)
    max_age_days = tonumber(max_age_days) or 7
    max_total_mb = tonumber(max_total_mb) or 40
    local max_age_sec = max_age_days * 86400
    local max_total_bytes = max_total_mb * 1024 * 1024
    local now = os.time()
    local dir = ImgCache.getCacheDir()

    local files = {}
    local total_bytes = 0

    for name in lfs.dir(dir) do
        if name ~= "." and name ~= ".." and not name:match("^_active_font")
            and not name:match("%.skip$") and not name:match("%.tmp$") then
            local path = dir .. "/" .. name
            local attr = lfs.attributes(path)
            if attr and attr.mode == "file" then
                if name:match("%.tmp$") or (now - (attr.modification or 0) > max_age_sec) then
                    os.remove(path)
                else
                    total_bytes = total_bytes + (attr.size or 0)
                    table.insert(files, {
                        path = path,
                        size = attr.size or 0,
                        mtime = attr.modification or 0,
                    })
                end
            end
        end
    end

    if total_bytes > max_total_bytes then
        table.sort(files, function(a, b) return a.mtime < b.mtime end)
        for _, f in ipairs(files) do
            if total_bytes <= max_total_bytes then break end
            os.remove(f.path)
            total_bytes = total_bytes - f.size
        end
    end
    ImgCache._stats_cache = nil
end

function ImgCache.getStats(force)
    if (not force) and ImgCache._stats_cache then
        return ImgCache._stats_cache.count, ImgCache._stats_cache.bytes
    end
    local dir = ImgCache.getCacheDir()
    local count = 0
    local bytes = 0
    for name in lfs.dir(dir) do
        if name ~= "." and name ~= ".." and not name:match("^_active_font")
            and not name:match("%.skip$") and not name:match("%.tmp$") then
            local attr = lfs.attributes(dir .. "/" .. name)
            if attr and attr.mode == "file" then
                count = count + 1
                bytes = bytes + (attr.size or 0)
            end
        end
    end
    ImgCache._stats_cache = { count = count, bytes = bytes }
    return count, bytes
end

function ImgCache.clearAll()
    local dir = ImgCache.getCacheDir()
    local removed = 0
    for name in lfs.dir(dir) do
        if name ~= "." and name ~= ".." and not name:match("^_active_font")
            and not name:match("%.skip$") and not name:match("%.tmp$") then
            if os.remove(dir .. "/" .. name) then
                removed = removed + 1
            end
        end
    end
    ImgCache._stats_cache = nil
    return removed
end

return ImgCache
