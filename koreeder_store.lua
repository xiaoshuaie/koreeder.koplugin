-- KO Reeder: Offline Cache & Pending Sync Action Queue
-- Keeps articles readable offline and queues read/unread/star mutations
-- until the next online sync with Miniflux.

local LuaSettings = require("luasettings")
local Config      = require("koreeder_config")
local ImgCache    = require("koreeder_imgcache")

local Store = {}

local function getEntriesPath()
    return Config.getBaseDir() .. "/cache_entries.lua"
end

local function getStatePath()
    return Config.getBaseDir() .. "/cache_state.lua"
end

function Store.load()
    local e_store = LuaSettings:open(getEntriesPath())
    local s_store = LuaSettings:open(getStatePath())

    local entries          = e_store:readSetting("entries") or {}
    local status_overrides = s_store:readSetting("status_overrides") or {}
    local star_overrides   = s_store:readSetting("star_overrides") or {}

    -- Apply lightweight local read/star overrides on top of cached entries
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
        feeds            = e_store:readSetting("feeds") or {},
        last_sync        = e_store:readSetting("last_sync") or 0,
        pending_read     = s_store:readSetting("pending_read") or {},
        pending_unread   = s_store:readSetting("pending_unread") or {},
        pending_star     = s_store:readSetting("pending_star") or {},
        status_overrides = status_overrides,
        star_overrides   = star_overrides,
    }
end

-- Fast (< 2 KB) save for read/star toggles and pending sync queue
function Store.saveState(state)
    local s_store = LuaSettings:open(getStatePath())
    s_store:saveSetting("pending_read", state.pending_read or {})
    s_store:saveSetting("pending_unread", state.pending_unread or {})
    s_store:saveSetting("pending_star", state.pending_star or {})
    s_store:saveSetting("status_overrides", state.status_overrides or {})
    s_store:saveSetting("star_overrides", state.star_overrides or {})
    s_store:flush()
end

-- Heavy save for full article HTML and feeds (only on sync / full-text fetch)
function Store.saveEntries(state)
    local e_store = LuaSettings:open(getEntriesPath())
    e_store:saveSetting("entries", state.entries or {})
    e_store:saveSetting("feeds", state.feeds or {})
    e_store:saveSetting("last_sync", state.last_sync or 0)
    e_store:flush()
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

-- Normalize a Miniflux entry into a compact local table.
function Store.normalizeEntry(raw)
    local cat = raw.feed and raw.feed.category
    local content = raw.content or ""
    return {
        id             = tonumber(raw.id),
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
        content        = content,
    }
end

-- Queue a read/unread status mutation locally (writes only lightweight state).
function Store.setEntryStatus(state, entry_id, new_status)
    local id_key = tostring(entry_id)
    for _, e in ipairs(state.entries) do
        if e.id == entry_id then
            e.status = new_status
            break
        end
    end
    state.status_overrides = state.status_overrides or {}
    state.status_overrides[id_key] = new_status
    if new_status == "read" then
        state.pending_read[id_key] = true
        state.pending_unread[id_key] = nil
    else
        state.pending_unread[id_key] = true
        state.pending_read[id_key] = nil
    end
    Store.saveState(state)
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
    for _, e in ipairs(state.entries) do
        if e.id == entry_id then
            e.content = html or e.content
            e.excerpt = Store.makeExcerpt(e.content, 180)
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
    return n
end

-- Perform a full sync: push pending read/star -> pull unread + starred + feeds.
function Store.sync(state, api, cfg, on_progress)
    local ok, err = Store.flushPending(state, api, cfg)
    if not ok then
        return false, err
    end

    local unread_res, uerr = api.fetchUnreadEntries(cfg, cfg.sync_limit)
    if not unread_res then
        return false, uerr
    end

    local starred_res, _ = api.fetchStarredEntries(cfg, 50)
    local feeds_res, _   = api.fetchFeeds(cfg)

    local by_id = {}
    local merged = {}

    for _, raw in ipairs(unread_res.entries or {}) do
        local norm = Store.normalizeEntry(raw)
        by_id[norm.id] = norm
        table.insert(merged, norm)
    end
    if starred_res and starred_res.entries then
        for _, raw in ipairs(starred_res.entries) do
            local norm = Store.normalizeEntry(raw)
            if not by_id[norm.id] then
                by_id[norm.id] = norm
                table.insert(merged, norm)
            else
                by_id[norm.id].starred = true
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

    -- Prune old cached images and prefetch images for newest unread entries
    pcall(ImgCache.prune, 7, cfg.image_cache_max_mb)
    if cfg.show_images and cfg.cache_images_on_sync then
        if on_progress then
            pcall(on_progress, "Caching images…")
        end
        pcall(ImgCache.prefetchEntries, merged, cfg, api.last_active_url)
    end

    return true, nil
end

return Store
