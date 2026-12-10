-- KO Reeder: Offline Cache & Pending Sync Action Queue
-- Reeder-style time-window sync (7/14/30/90 days or All) with 3-tier storage:
--   1. cache_index.lua  : compact article metadata + feeds (fast startup even for 1000+ entries)
--   2. bodies/<id>.html : lazy-loaded article HTML bodies on disk
--   3. cache_state.lua  : < 2 KB read/star overrides + pending offline sync queue

local LuaSettings = require("luasettings")
local lfs         = require("libs/libkoreader-lfs")
local Config      = require("koreeder_config")
local ImgCache    = require("koreeder_imgcache")
local T           = require("koreeder_i18n").t

local Store = {}

local function getIndexPath()
    return Config.getBaseDir() .. "/cache_index.lua"
end

local function getStatePath()
    return Config.getBaseDir() .. "/cache_state.lua"
end

local function getBodiesDir()
    local dir = Config.getBaseDir() .. "/bodies"
    lfs.mkdir(dir)
    return dir
end

local function getBodyPath(entry_id)
    return string.format("%s/%s.html", getBodiesDir(), tostring(entry_id))
end

function Store.saveBody(entry_id, html)
    if not entry_id then return end
    html = html or ""
    local path = getBodyPath(entry_id)
    local attr = lfs.attributes(path)
    if attr and attr.mode == "file" and attr.size == #html then
        return
    end
    local f = io.open(path, "wb")
    if f then
        f:write(html)
        f:close()
    end
end

function Store.getEntryContent(entry)
    if not entry then return "" end
    if entry.content and entry.content ~= "" then
        return entry.content
    end
    if not entry.id then return "" end
    local f = io.open(getBodyPath(entry.id), "rb")
    if not f then return "" end
    local data = f:read("*a") or ""
    f:close()
    return data
end

local function pruneOrphanBodies(valid_ids)
    local dir = getBodiesDir()
    for name in lfs.dir(dir) do
        local id_str = name:match("^(%d+)%.html$")
        if id_str and not valid_ids[id_str] then
            os.remove(dir .. "/" .. name)
        end
    end
end

function Store.load()
    local i_store = LuaSettings:open(getIndexPath())
    local s_store = LuaSettings:open(getStatePath())

    local entries          = i_store:readSetting("entries") or {}
    local status_overrides = s_store:readSetting("status_overrides") or {}
    local star_overrides   = s_store:readSetting("star_overrides") or {}

    -- Apply lightweight local read/star overrides on top of cached index
    for _, e in ipairs(entries) do
        local key = tostring(e.id)
        if status_overrides[key] ~= nil then
            e.status = status_overrides[key]
        end
        if star_overrides[key] ~= nil then
            e.starred = star_overrides[key]
        end
    end

    return {
        entries          = entries,
        feeds            = i_store:readSetting("feeds") or {},
        last_sync        = i_store:readSetting("last_sync") or 0,
        pending_read     = s_store:readSetting("pending_read") or {},
        pending_unread   = s_store:readSetting("pending_unread") or {},
        pending_star     = s_store:readSetting("pending_star") or {},
        pending_skip     = s_store:readSetting("pending_skip") or {},
        status_overrides = status_overrides,
        star_overrides   = star_overrides,
    }
end

-- Fast (< 2 KB) save for read/star/skip toggles and pending sync queue
function Store.saveState(state)
    local s_store = LuaSettings:open(getStatePath())
    s_store:saveSetting("pending_read", state.pending_read or {})
    s_store:saveSetting("pending_unread", state.pending_unread or {})
    s_store:saveSetting("pending_star", state.pending_star or {})
    s_store:saveSetting("pending_skip", state.pending_skip or {})
    s_store:saveSetting("status_overrides", state.status_overrides or {})
    s_store:saveSetting("star_overrides", state.star_overrides or {})
    s_store:flush()
end

-- Compact index save (metadata only, no HTML bodies)
function Store.saveEntries(state)
    local i_store = LuaSettings:open(getIndexPath())
    i_store:saveSetting("entries", state.entries or {})
    i_store:saveSetting("feeds", state.feeds or {})
    i_store:saveSetting("last_sync", state.last_sync or 0)
    i_store:flush()
end

function Store.save(state)
    Store.saveEntries(state)
    Store.saveState(state)
end

-- Strip HTML and collapse whitespace into a clean single-line excerpt.
function Store.makeExcerpt(html, max_bytes)
    if not html or html == "" then return "" end
    max_bytes = max_bytes or 180
    local s = html
        :gsub("<script.-</script>", " ")
        :gsub("<style.-</style>", " ")
        :gsub("<[^>]+>", " ")
        :gsub("&nbsp;", " ")
        :gsub("&amp;", "&")
        :gsub("&lt;", "<")
        :gsub("&gt;", ">")
        :gsub("&quot;", '"')
        :gsub("&#39;", "'")
        :gsub("&#x27;", "'")
        :gsub("&mdash;", "—")
        :gsub("&ndash;", "–")
        :gsub("&hellip;", "…")
        :gsub("&#%d+;", " ")
        :gsub("%s+", " ")
        :gsub("^%s+", "")
        :gsub("%s+$", "")
    if #s > max_bytes then
        -- Trim without breaking a UTF-8 multibyte sequence
        local cut = max_bytes
        while cut > 1 do
            local b = s:byte(cut)
            if b < 0x80 or b >= 0xC0 then
                break
            end
            cut = cut - 1
        end
        if cut > 1 and s:byte(cut) >= 0xC0 then
            cut = cut - 1
        end
        s = s:sub(1, cut)
    end
    return s
end

-- Normalize a Miniflux entry into a compact index record (body stored separately).
function Store.normalizeEntry(raw)
    local cat = raw.feed and raw.feed.category
    local content = raw.content or ""
    local id = tonumber(raw.id)
    if id and content ~= "" then
        Store.saveBody(id, content)
    end
    return {
        id             = id,
        feed_id        = tonumber(raw.feed_id),
        feed_title     = (raw.feed and raw.feed.title) or "Unknown Feed",
        category_id    = cat and tonumber(cat.id) or 0,
        category_title = (cat and cat.title and cat.title ~= "") and cat.title or "Uncategorized",
        title          = raw.title or "(Untitled)",
        excerpt        = Store.makeExcerpt(content, 180),
        url            = raw.url or "",
        author         = raw.author or "",
        published_at   = raw.published_at or "",
        status         = raw.status or "unread",
        starred        = raw.starred == true,
        reading_time   = tonumber(raw.reading_time) or 0,
        tags           = type(raw.tags) == "table" and raw.tags or {},
    }
end

Store.SKIP_TAG = "koreeder:skipped"

local function ensureTag(tags, tag)
    local out = {}
    local found = false
    for _, t in ipairs(tags or {}) do
        table.insert(out, t)
        if t == tag then found = true end
    end
    if not found then
        table.insert(out, tag)
    end
    return out
end

-- Queue a batch read/unread status mutation locally (single lightweight save).
function Store.setEntriesStatus(state, entry_ids, new_status)
    if not entry_ids or #entry_ids == 0 then return 0 end
    local id_set = {}
    for _, id in ipairs(entry_ids) do
        id_set[id] = true
    end
    local changed = 0
    state.status_overrides = state.status_overrides or {}
    for _, e in ipairs(state.entries) do
        if id_set[e.id] and e.status ~= new_status then
            e.status = new_status
            local id_key = tostring(e.id)
            state.status_overrides[id_key] = new_status
            if new_status == "read" then
                state.pending_read[id_key] = true
                state.pending_unread[id_key] = nil
            else
                state.pending_unread[id_key] = true
                state.pending_read[id_key] = nil
            end
            changed = changed + 1
        end
    end
    if changed > 0 then
        Store.saveState(state)
    end
    return changed
end

-- Queue a read/unread status mutation locally (writes only lightweight state).
function Store.setEntryStatus(state, entry_id, new_status)
    Store.setEntriesStatus(state, { entry_id }, new_status)
end

-- Batch-skip (mark read in a separate skip queue so Miniflux receives batch-skipped
-- entries in a dedicated PUT /v1/entries call with X-KOReeder-Action: skip,
-- keeping normal opened/read entries strictly separate from skipped/disliked ones).
function Store.markEntriesSkipped(state, entry_ids)
    if not entry_ids or #entry_ids == 0 then return 0 end
    local id_set = {}
    for _, id in ipairs(entry_ids) do
        id_set[id] = true
    end
    local changed = 0
    state.status_overrides = state.status_overrides or {}
    state.pending_skip = state.pending_skip or {}
    for _, e in ipairs(state.entries) do
        if id_set[e.id] and e.status ~= "read" then
            e.status = "read"
            e.tags = ensureTag(e.tags, Store.SKIP_TAG)
            local id_key = tostring(e.id)
            state.status_overrides[id_key] = "read"
            state.pending_read[id_key] = nil
            state.pending_unread[id_key] = nil
            state.pending_skip[id_key] = true
            changed = changed + 1
        end
    end
    if changed > 0 then
        Store.saveState(state)
    end
    return changed
end

-- Queue a star toggle locally (two toggles cancel out before sync).
function Store.toggleEntryStar(state, entry_id)
    local id_key = tostring(entry_id)
    local new_starred = false
    for _, e in ipairs(state.entries) do
        if e.id == entry_id then
            e.starred = not e.starred
            new_starred = e.starred
            break
        end
    end
    state.star_overrides = state.star_overrides or {}
    state.star_overrides[id_key] = new_starred
    if state.pending_star[id_key] then
        state.pending_star[id_key] = nil
    else
        state.pending_star[id_key] = true
    end
    Store.saveState(state)
    return new_starred
end

function Store.updateEntryContent(state, entry_id, html)
    if html and html ~= "" then
        Store.saveBody(entry_id, html)
    end
    for _, e in ipairs(state.entries) do
        if e.id == entry_id then
            e.excerpt = Store.makeExcerpt(html or "", 180)
            break
        end
    end
    Store.saveEntries(state)
end

-- Flush queued offline mutations to Miniflux before pulling fresh entries.
function Store.flushPending(state, api, cfg)
    local read_ids = {}
    for k, v in pairs(state.pending_read or {}) do
        if v then table.insert(read_ids, tonumber(k)) end
    end
    if #read_ids > 0 then
        local _, err = api.updateEntriesStatus(cfg, read_ids, "read")
        if err then return false, "Sync read failed: " .. err end
        state.pending_read = {}
    end

    local unread_ids = {}
    for k, v in pairs(state.pending_unread or {}) do
        if v then table.insert(unread_ids, tonumber(k)) end
    end
    if #unread_ids > 0 then
        local _, err = api.updateEntriesStatus(cfg, unread_ids, "unread")
        if err then return false, "Sync unread failed: " .. err end
        state.pending_unread = {}
    end

    local skip_ids = {}
    for k, v in pairs(state.pending_skip or {}) do
        if v then table.insert(skip_ids, tonumber(k)) end
    end
    if #skip_ids > 0 then
        local _, err = api.updateEntriesStatus(cfg, skip_ids, "read", "skip")
        if err then return false, "Sync skip failed: " .. err end
        state.pending_skip = {}
    end

    for k, v in pairs(state.pending_star or {}) do
        if v then
            local _, err = api.toggleBookmark(cfg, tonumber(k))
            if err then return false, "Sync star failed: " .. err end
            state.pending_star[k] = nil
        end
    end

    Store.saveState(state)
    return true, nil
end

function Store.countPending(state)
    local n = 0
    for _, v in pairs(state.pending_read or {}) do if v then n = n + 1 end end
    for _, v in pairs(state.pending_unread or {}) do if v then n = n + 1 end end
    for _, v in pairs(state.pending_star or {}) do if v then n = n + 1 end end
    for _, v in pairs(state.pending_skip or {}) do if v then n = n + 1 end end
    return n
end

-- Perform a full time-windowed paginated sync:
-- push pending read/star -> pull unread (within sync_days, paginated) + starred + feeds.
function Store.sync(state, api, cfg, on_progress)
    local ok, err = Store.flushPending(state, api, cfg)
    if not ok then
        return false, err
    end

    local sync_days = tonumber(cfg.sync_days)
    if sync_days == nil then sync_days = 14 end
    local published_after = (sync_days > 0) and (os.time() - sync_days * 86400) or 0
    local max_entries = tonumber(cfg.max_sync_entries) or 1000
    local batch_size = 200

    local by_id = {}
    local merged = {}
    local valid_ids = {}
    local offset = 0

    while #merged < max_entries do
        local fetch_limit = math.min(batch_size, max_entries - #merged)
        local unread_res, uerr = api.fetchUnreadEntries(cfg, {
            limit = fetch_limit,
            offset = offset,
            published_after = published_after,
        })
        if not unread_res then
            if offset == 0 then
                return false, uerr
            end
            break
        end

        local batch = unread_res.entries or {}
        for _, raw in ipairs(batch) do
            local norm = Store.normalizeEntry(raw)
            if norm.id and not by_id[norm.id] then
                by_id[norm.id] = norm
                valid_ids[tostring(norm.id)] = true
                table.insert(merged, norm)
            end
        end

        if #batch < fetch_limit then
            break
        end
        offset = offset + #batch
        if on_progress then
            pcall(on_progress, string.format(T("Syncing… (%d)"), #merged))
        end
    end

    local starred_res, _ = api.fetchStarredEntries(cfg, 200)
    local feeds_res, _   = api.fetchFeeds(cfg)

    if starred_res and starred_res.entries then
        for _, raw in ipairs(starred_res.entries) do
            local norm = Store.normalizeEntry(raw)
            if norm.id then
                valid_ids[tostring(norm.id)] = true
                if not by_id[norm.id] then
                    by_id[norm.id] = norm
                    table.insert(merged, norm)
                else
                    by_id[norm.id].starred = true
                end
            end
        end
    end

    table.sort(merged, function(a, b)
        return (a.published_at or "") > (b.published_at or "")
    end)

    state.entries = merged
    if feeds_res and type(feeds_res) == "table" then
        local feeds = {}
        for _, f in ipairs(feeds_res) do
            table.insert(feeds, {
                id = tonumber(f.id),
                title = f.title or "Unknown",
                category_id = (f.category and tonumber(f.category.id)) or 0,
                category = (f.category and f.category.title and f.category.title ~= "") and f.category.title or "Uncategorized",
            })
        end
        table.sort(feeds, function(a, b) return a.title < b.title end)
        state.feeds = feeds
    end

    state.last_sync = os.time()
    state.status_overrides = {}
    state.star_overrides = {}
    Store.save(state)

    pcall(pruneOrphanBodies, valid_ids)
    pcall(ImgCache.prune, 7, cfg.image_cache_max_mb)
    if cfg.show_images and cfg.cache_images_on_sync then
        if on_progress then
            pcall(on_progress, T("Caching images…"))
        end
        pcall(ImgCache.prefetchEntries, merged, cfg, api.last_active_url, Store.getEntryContent)
    end

    return true, nil
end

function Store.getBodiesStats()
    local dir = getBodiesDir()
    local count = 0
    local bytes = 0
    local ok, iter, st = pcall(lfs.dir, dir)
    if ok then
        for name in iter, st do
            if name ~= "." and name ~= ".." then
                local attr = lfs.attributes(dir .. "/" .. name)
                if attr and attr.mode == "file" then
                    count = count + 1
                    bytes = bytes + (attr.size or 0)
                end
            end
        end
    end
    local idx_attr = lfs.attributes(getIndexPath())
    if idx_attr and idx_attr.size then
        bytes = bytes + idx_attr.size
    end
    return count, bytes
end

return Store
