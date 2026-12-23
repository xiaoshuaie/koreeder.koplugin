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
        pending_progress = s_store:readSetting("pending_progress") or {},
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
    s_store:saveSetting("pending_progress", state.pending_progress or {})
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
Store.CAT_TAG_PREFIX = "cat:"

-- Resolve an entry's effective folder/category name:
-- Prefer article-level "cat:<Name>" tag (e.g. from AI triage) when present,
-- and fall back seamlessly to Miniflux's feed-level category_title.
function Store.getEffectiveCategory(entry)
    if not entry then return "Uncategorized" end
    if type(entry.tags) == "table" then
        for _, t in ipairs(entry.tags) do
            if type(t) == "string" and t:sub(1, 4) == Store.CAT_TAG_PREFIX and #t > 4 then
                return t:sub(5)
            end
        end
    end
    if entry.category_title and entry.category_title ~= "" then
        return entry.category_title
    end
    return "Uncategorized"
end

-- Split hierarchical "Top/Sub" categories (e.g. "论文精读/LLM与Agent") into
-- (top_category, sub_category_or_nil).
function Store.getCategoryParts(entry)
    local full = Store.getEffectiveCategory(entry)
    local top, sub = full:match("^([^/]+)/(.+)$")
    if top and sub and top ~= "" and sub ~= "" then
        return top, sub
    end
    return full, nil
end

-- Match an entry against either a full "Top/Sub" filter or a top-level "Top" filter.
function Store.matchesCategoryFilter(entry, filter_cat)
    if not filter_cat or filter_cat == "" then return true end
    local full = Store.getEffectiveCategory(entry)
    if full == filter_cat then return true end
    local top = Store.getCategoryParts(entry)
    return top == filter_cat
end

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
function Store.recordProgress(state, entry_id, pct)
    if not state or not entry_id then return end
    pct = tonumber(pct) or 0
    local bucket = 0
    if pct >= 90 then
        bucket = 100
    elseif pct >= 70 then
        bucket = 75
    elseif pct >= 45 then
        bucket = 50
    elseif pct >= 20 then
        bucket = 25
    else
        return
    end
    state.pending_progress = state.pending_progress or {}
    local k = tostring(entry_id)
    local prev = tonumber(state.pending_progress[k]) or 0
    if bucket > prev then
        state.pending_progress[k] = bucket
        Store.saveState(state)
    end
end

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

    if api.reportProgress and state.pending_progress then
        local prog_items = {}
        for k, pct in pairs(state.pending_progress) do
            local id_num = tonumber(k)
            local pct_num = tonumber(pct)
            if id_num and pct_num and pct_num >= 20 then
                table.insert(prog_items, { id = id_num, pct = pct_num })
            end
        end
        if #prog_items > 0 then
            local ok_p, res_p = pcall(api.reportProgress, cfg, prog_items)
            if ok_p and res_p ~= nil then
                state.pending_progress = {}
            end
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

-- Perform an incremental (or full initial) time-windowed sliding-queue sync:
-- 1. Push pending read/unread/skip/star mutations
-- 2. If local cache exists & server supports /v1/feeds/counters, pull ONLY new
--    entries (after_entry_id) + drop feeds cleared on server (e.g. Mark all as
--    read) + refresh only feeds whose unread count decreased on another device
-- 3. Use 100-entry batches + per-batch GC to stay safely under 512MB Kindle RAM
-- 4. Maintain a newest-first sliding queue capped at max_sync_entries
function Store.sync(state, api, cfg, on_progress, opts)
    opts = opts or {}
    local full_offline = opts.full_offline == true
    -- Fast fail-fast connectivity preflight so offline / captive-portal / weak Wi-Fi
    -- aborts in a few seconds instead of hanging across a 10-request cascade.
    if api.quickCheck then
        local me, qerr = api.quickCheck(cfg)
        if not me then
            return false, tostring(qerr or "Server unreachable")
        end
    end
    local ok, err = Store.flushPending(state, api, cfg)
    if not ok then
        return false, err
    end

    local sync_days = tonumber(cfg.sync_days)
    if sync_days == nil then sync_days = 10 end
    local published_after = (sync_days > 0) and (os.time() - sync_days * 86400) or 0
    -- 0 = unlimited (sync every unread entry within sync_days)
    local max_entries = tonumber(cfg.max_sync_entries)
    if max_entries == nil then max_entries = 0 end
    local unlimited = (max_entries <= 0)
    local is_lan = api.last_active_url and (
        api.last_active_url:match("^https?://10%.") ~= nil
        or api.last_active_url:match("^https?://192%.168%.") ~= nil
        or api.last_active_url:match("^https?://172%.1[6-9]%.") ~= nil
        or api.last_active_url:match("^https?://172%.2%d%.") ~= nil
        or api.last_active_url:match("^https?://172%.3[01]%.") ~= nil
    )
    -- Smaller pages over remote/Funnel links finish faster, update progress often,
    -- and survive transient packet drops without losing a huge 100-entry response.
    local batch_size = is_lan and 60 or 30

    local by_id = {}
    local merged = {}

    local function upsertEntry(norm)
        if not norm or not norm.id then return end
        local existing = by_id[norm.id]
        if existing then
            existing.title = norm.title or existing.title
            existing.excerpt = norm.excerpt or existing.excerpt
            existing.status = norm.status
            existing.starred = norm.starred or existing.starred
            existing.published_at = norm.published_at or existing.published_at
            existing.reading_time = norm.reading_time or existing.reading_time
        else
            by_id[norm.id] = norm
            table.insert(merged, norm)
        end
    end

    local function pullPages(base_opts, cap)
        local offset = 0
        local pulled = 0
        local has_cap = (cap ~= nil and cap > 0)
        while (not has_cap) or (pulled < cap) do
            local fetch_limit = has_cap and math.min(batch_size, cap - pulled) or batch_size
            local req_opts = {
                limit           = fetch_limit,
                offset          = offset,
                published_after = base_opts.published_after,
                after_entry_id  = base_opts.after_entry_id,
                changed_after   = base_opts.changed_after,
                feed_id         = base_opts.feed_id,
            }
            local res, uerr = api.fetchUnreadEntries(cfg, req_opts)
            if not res then
                -- One automatic retry for transient network blips on complex Wi-Fi/Funnel
                res, uerr = api.fetchUnreadEntries(cfg, req_opts)
            end
            if not res then
                if offset == 0 then
                    return false, uerr
                end
                break
            end

            local batch = res.entries or {}
            for _, raw in ipairs(batch) do
                local norm = Store.normalizeEntry(raw)
                raw.content = nil
                upsertEntry(norm)
            end
            pulled = pulled + #batch
            collectgarbage("step", 200)

            if #batch < fetch_limit then
                break
            end
            offset = offset + #batch
            if on_progress then
                pcall(on_progress, string.format(T("Syncing… (%d)"), #merged))
            end
        end
        return true, nil
    end

    -- Decide between fast incremental sync and full pull (forced when full_offline = true)
    local existing_entries = state.entries or {}
    local counters = nil
    if (not full_offline) and (state.last_sync or 0) > 0 and #existing_entries > 0 and api.fetchFeedCounters then
        local c_res = api.fetchFeedCounters(cfg)
        if type(c_res) == "table" and type(c_res.unreads) == "table" then
            counters = c_res.unreads
        end
    end

    local did_incremental = false
    if counters then
        -- 1. Seed from existing local unread entries, immediately dropping any
        --    feed whose server unread count is now 0 (e.g. "Mark all as read")
        --    or outside the configured time window.
        local cutoff_iso = (published_after > 0) and os.date("!%Y-%m-%dT%H:%M:%SZ", published_after) or nil
        local max_local_id = 0
        for _, e in ipairs(existing_entries) do
            if (e.id or 0) > max_local_id then
                max_local_id = e.id
            end
            local fid_key = tostring(e.feed_id or 0)
            local srv_unread = tonumber(counters[fid_key]) or 0
            local in_window = (not cutoff_iso) or ((e.published_at or "") >= cutoff_iso)
            if e.status ~= "read" and srv_unread > 0 and in_window then
                upsertEntry(e)
            end
        end

        -- 2. Pull ONLY brand-new unread entries created after max_local_id
        local ok_new, new_err = pullPages({
            published_after = published_after,
            after_entry_id  = max_local_id,
        }, max_entries)
        if not ok_new then
            return false, new_err
        end

        -- 2b. Pull existing unread entries modified on server since last_sync
        --     (e.g. newly added bilingual translation or <aside> executive digest)
        local changed_since = math.max(1, (state.last_sync or 0) - 120)
        pullPages({
            published_after = published_after,
            changed_after   = changed_since,
        }, max_entries)

        -- 2c. Pull entries marked READ on another device since last_sync
        --     and remove them from the local unread set (handles feeds whose
        --     server unread count includes older entries outside sync_days).
        if api.fetchRecentlyRead then
            local rr_res = api.fetchRecentlyRead(cfg, changed_since, 200)
            if type(rr_res) == "table" and type(rr_res.entries) == "table" and #rr_res.entries > 0 then
                local read_ids = {}
                for _, raw in ipairs(rr_res.entries) do
                    local rid = tonumber(raw.id)
                    if rid then read_ids[rid] = true end
                end
                if next(read_ids) ~= nil then
                    local still_unread = {}
                    by_id = {}
                    for _, e in ipairs(merged) do
                        if not read_ids[tonumber(e.id)] then
                            table.insert(still_unread, e)
                            by_id[e.id] = e
                        end
                    end
                    merged = still_unread
                end
            end
        end

        -- 3. Detect feeds whose local unread count still exceeds server count
        --    (e.g. read on iPhone Reeder) and reconcile ONLY those feeds.
        local local_by_feed = {}
        for _, e in ipairs(merged) do
            if e.status ~= "read" then
                local fid = tonumber(e.feed_id) or 0
                local_by_feed[fid] = (local_by_feed[fid] or 0) + 1
            end
        end
        local diverged_feeds = {}
        for fid, lcnt in pairs(local_by_feed) do
            local scnt = tonumber(counters[tostring(fid)]) or 0
            if lcnt > scnt then
                table.insert(diverged_feeds, { fid = fid, scnt = scnt })
            end
        end

        if #diverged_feeds <= 5 then
            for _, df in ipairs(diverged_feeds) do
                -- Remove stale local entries for this feed and pull its current unread set
                local kept = {}
                by_id = {}
                for _, e in ipairs(merged) do
                    if tonumber(e.feed_id) ~= df.fid then
                        table.insert(kept, e)
                        by_id[e.id] = e
                    end
                end
                merged = kept
                if df.scnt > 0 then
                    local feed_cap = unlimited and 0 or math.min(df.scnt, max_entries)
                    pullPages({
                        feed_id         = df.fid,
                        published_after = published_after,
                    }, feed_cap)
                end
            end
            did_incremental = true
        else
            -- Too many feeds diverged on another client; fall back to clean full pull
            by_id = {}
            merged = {}
        end
    end

    if not did_incremental then
        local ok_full, full_err = pullPages({
            published_after = published_after,
        }, max_entries)
        if not ok_full then
            return false, full_err
        end
    end

    -- Sort newest-first; only trim if an explicit positive max_sync_entries cap is set
    table.sort(merged, function(a, b)
        return (a.published_at or "") > (b.published_at or "")
    end)
    if (not unlimited) and #merged > max_entries then
        local trimmed = {}
        by_id = {}
        for i = 1, max_entries do
            trimmed[i] = merged[i]
            by_id[merged[i].id] = merged[i]
        end
        merged = trimmed
    end

    local valid_ids = {}
    for _, e in ipairs(merged) do
        valid_ids[tostring(e.id)] = true
    end

    local starred_res, _ = api.fetchStarredEntries(cfg, 200)
    local feeds_res, _   = api.fetchFeeds(cfg)

    -- Filter out globally hidden feeds from feed list & unread queue
    local hidden_feeds = {}
    if feeds_res and type(feeds_res) == "table" then
        for _, f in ipairs(feeds_res) do
            if f.hide_globally then
                hidden_feeds[tonumber(f.id)] = true
            end
        end
    end
    if next(hidden_feeds) ~= nil then
        local visible = {}
        by_id = {}
        valid_ids = {}
        for _, e in ipairs(merged) do
            if not hidden_feeds[tonumber(e.feed_id)] then
                table.insert(visible, e)
                by_id[e.id] = e
                valid_ids[tostring(e.id)] = true
            end
        end
        merged = visible
    end

    if starred_res and starred_res.entries then
        local srv_starred_ids = {}
        local oldest_srv_starred_pub = nil
        local srv_starred_capped = (#starred_res.entries >= 200)
        for _, raw in ipairs(starred_res.entries) do
            local norm = Store.normalizeEntry(raw)
            raw.content = nil
            if norm.id then
                srv_starred_ids[norm.id] = true
                if norm.published_at and norm.published_at ~= "" then
                    if (not oldest_srv_starred_pub) or norm.published_at < oldest_srv_starred_pub then
                        oldest_srv_starred_pub = norm.published_at
                    end
                end
                valid_ids[tostring(norm.id)] = true
                if not by_id[norm.id] then
                    by_id[norm.id] = norm
                    table.insert(merged, norm)
                else
                    by_id[norm.id].starred = true
                    by_id[norm.id].status = norm.status or by_id[norm.id].status
                end
            end
        end
        -- Clear stale local starred flags for entries unstarred on another device
        for _, e in ipairs(merged) do
            if e.starred and not srv_starred_ids[e.id] then
                local in_checked_range = (not srv_starred_capped)
                    or (not oldest_srv_starred_pub)
                    or ((e.published_at or "") >= oldest_srv_starred_pub)
                if in_checked_range then
                    e.starred = false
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
            if not f.hide_globally then
                table.insert(feeds, {
                    id = tonumber(f.id),
                    title = f.title or "Unknown",
                    category_id = (f.category and tonumber(f.category.id)) or 0,
                    category = (f.category and f.category.title and f.category.title ~= "") and f.category.title or "Uncategorized",
                })
            end
        end
        table.sort(feeds, function(a, b) return a.title < b.title end)
        state.feeds = feeds
    end

    state.last_sync = os.time()
    state.status_overrides = {}
    state.star_overrides = {}
    Store.save(state)

    pcall(pruneOrphanBodies, valid_ids)
    Store._bodies_stats_cache = nil
    local cache_mb_cap = full_offline and math.max(tonumber(cfg.image_cache_max_mb) or 100, 300) or cfg.image_cache_max_mb
    pcall(ImgCache.prune, 7, cache_mb_cap)
    collectgarbage("collect")
    if cfg.show_images and (cfg.cache_images_on_sync or full_offline) then
        pcall(ImgCache.prefetchEntriesAsync, merged, cfg, api.last_active_url, Store.getEntryContent, {
            full_offline = full_offline,
        })
    end
    collectgarbage("collect")

    return true, nil
end

function Store.getBodiesStats(force)
    if (not force) and Store._bodies_stats_cache then
        return Store._bodies_stats_cache.count, Store._bodies_stats_cache.bytes
    end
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
    Store._bodies_stats_cache = { count = count, bytes = bytes }
    return count, bytes
end

return Store
