-- KO Reeder Automated Test Suite (runs under LuaJIT, zero external dependencies)
-- Usage: luajit tests/run_tests.lua

package.path = "./?.lua;" .. package.path

local passed = 0
local failed = 0

local function assertEq(actual, expected, msg)
    if actual ~= expected then
        error(string.format("%s: expected %s, got %s", msg or "assertEq", tostring(expected), tostring(actual)), 2)
    end
end

local function assertTrue(val, msg)
    if not val then
        error(msg or "expected truthy value", 2)
    end
end

local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("[PASS] " .. name)
    else
        failed = failed + 1
        print("[FAIL] " .. name .. " -> " .. tostring(err))
    end
end

-- ============================================================================
-- 1. Syntax check every plugin Lua file
-- ============================================================================
local PLUGIN_FILES = {
    "_meta.lua",
    "main.lua",
    "koreeder_config.lua",
    "koreeder_i18n.lua",
    "koreeder_api.lua",
    "koreeder_store.lua",
    "koreeder_imgcache.lua",
    "koreeder_home.lua",
    "koreeder_list.lua",
    "koreeder_reader.lua",
    "koreeder_settings_ui.lua",
}

for _, file in ipairs(PLUGIN_FILES) do
    test("syntax: " .. file, function()
        local chunk, err = loadfile(file)
        assertTrue(chunk ~= nil, "loadfile failed: " .. tostring(err))
    end)
end

-- ============================================================================
-- 2. Lightweight KOReader Runtime Mock
-- ============================================================================
local TMP_DIR = "/tmp/koreeder_test_" .. tostring(os.time())
os.execute("rm -rf " .. TMP_DIR .. " && mkdir -p " .. TMP_DIR)

local mock_files = {} -- in-memory LuaSettings backing store
local mock_scroll_calls = {}
local mock_reader_opened = nil
local mock_shown_widgets = {}
local mock_http_handler = nil

local function makeWidgetClass(name)
    local cls = { _name = name }
    cls.__index = cls
    function cls:extend(sub)
        sub = sub or {}
        sub.__index = sub
        setmetatable(sub, { __index = self })
        return sub
    end
    function cls:new(o)
        o = o or {}
        setmetatable(o, { __index = self })
        if o.init then o:init() end
        return o
    end
    function cls:getSize()
        return { w = self.width or 100, h = self.height or 40 }
    end
    function cls:getHeight()
        return self.height or 50
    end
    function cls:paintTo(bb, x, y)
        if self[1] and self[1].paintTo then
            self[1]:paintTo(bb, x, y)
        end
    end
    function cls:onShowKeyboard() end
    return cls
end

package.preload["datastorage"] = function()
    return { getDataDir = function() return TMP_DIR end }
end

package.preload["luasettings"] = function()
    return {
        open = function(_, path)
            mock_files[path] = mock_files[path] or {}
            local store = mock_files[path]
            return {
                readSetting = function(_, k) return store[k] end,
                saveSetting = function(_, k, v) store[k] = v end,
                flush = function() end,
            }
        end,
    }
end

package.preload["libs/libkoreader-lfs"] = function()
    return {
        mkdir = function(path)
            os.execute(string.format("mkdir -p %q", path))
            return true
        end,
        attributes = function(path, field)
            local f = io.open(path, "rb")
            if not f then return nil end
            local size = f:seek("end")
            f:close()
            local attr = { mode = "file", size = size, modification = os.time() }
            if field then return attr[field] end
            return attr
        end,
        dir = function(path)
            local p = io.popen(string.format("ls -a %q 2>/dev/null", path))
            local list = {}
            if p then
                for line in p:lines() do table.insert(list, line) end
                p:close()
            end
            local i = 0
            return function()
                i = i + 1
                return list[i]
            end
        end,
    }
end

package.preload["socket.http"] = function()
    return {
        TIMEOUT = 5,
        request = function(opts)
            if mock_http_handler then
                return mock_http_handler(opts)
            end
            return nil, "no mock handler"
        end,
    }
end

package.preload["ssl.https"] = function()
    return package.preload["socket.http"]()
end

package.preload["ltn12"] = function()
    return {
        sink = {
            table = function(t)
                return function(chunk)
                    if chunk then table.insert(t, chunk) end
                    return 1
                end
            end,
        },
        source = {
            string = function(s) return function() return s end end,
        },
    }
end

package.preload["json"] = function()
    return {
        encode = function() return "{}" end,
        decode = function() return {} end,
    }
end

package.preload["mime"] = function()
    return { b64 = function(s) return "b64(" .. s .. ")" end }
end

package.preload["logger"] = function()
    return { dbg = function() end, info = function() end, warn = function() end }
end

package.preload["gettext"] = function()
    return function(s) return s end
end

package.preload["dispatcher"] = function()
    return { registerAction = function() end }
end

package.preload["device"] = function()
    return {
        hasKeys = function() return true end,
        screen = {
            getWidth = function() return 1072 end,
            getHeight = function() return 1448 end,
            scaleBySize = function(_, n) return n end,
        },
    }
end

package.preload["ffi/blitbuffer"] = function()
    return {
        COLOR_WHITE = 0,
        COLOR_BLACK = 15,
        COLOR_GRAY = 8,
        COLOR_GRAY_3 = 3,
        COLOR_GRAY_4 = 4,
        COLOR_GRAY_5 = 5,
        COLOR_GRAY_6 = 6,
        COLOR_GRAY_E = 14,
    }
end

package.preload["ui/font"] = function()
    return { getFace = function(_, name, size) return { name = name, size = size } end }
end

package.preload["ui/geometry"] = function()
    local Geom = {}
    Geom.__index = Geom
    function Geom:new(o)
        o = o or {}
        o.x = o.x or 0
        o.y = o.y or 0
        o.w = o.w or 0
        o.h = o.h or 0
        return setmetatable(o, self)
    end
    return Geom
end

package.preload["ui/gesturerange"] = function()
    local GR = {}
    GR.__index = GR
    function GR:new(o) return setmetatable(o or {}, self) end
    return GR
end

package.preload["ui/network/manager"] = function()
    return {
        isOnline = function() return false end,
        runWhenOnline = function(_, cb) cb() end,
    }
end

package.preload["ui/uimanager"] = function()
    return {
        show = function(_, w) table.insert(mock_shown_widgets, w) end,
        close = function() end,
        setDirty = function() end,
        forceRePaint = function() end,
        nextTick = function(_, fn) fn() end,
        scheduleIn = function(_, _, fn) fn() end,
    }
end

package.preload["apps/reader/readerui"] = function()
    return {
        showReader = function(_, path)
            mock_reader_opened = path
        end,
    }
end

local ScrollHtmlWidget = makeWidgetClass("ScrollHtmlWidget")
function ScrollHtmlWidget:init()
    self.htmlbox_widget = { page_number = 1, page_count = 2 }
end
function ScrollHtmlWidget:scrollText(dir)
    table.insert(mock_scroll_calls, dir)
    if dir > 0 and self.htmlbox_widget.page_number < self.htmlbox_widget.page_count then
        self.htmlbox_widget.page_number = self.htmlbox_widget.page_number + 1
    elseif dir < 0 and self.htmlbox_widget.page_number > 1 then
        self.htmlbox_widget.page_number = self.htmlbox_widget.page_number - 1
    end
end
package.preload["ui/widget/scrollhtmlwidget"] = function() return ScrollHtmlWidget end

local WIDGET_MODS = {
    "ui/widget/button",
    "ui/widget/buttondialog",
    "ui/widget/container/centercontainer",
    "ui/widget/container/framecontainer",
    "ui/widget/container/inputcontainer",
    "ui/widget/container/widgetcontainer",
    "ui/widget/horizontalgroup",
    "ui/widget/horizontalspan",
    "ui/widget/infomessage",
    "ui/widget/linewidget",
    "ui/widget/menu",
    "ui/widget/multiinputdialog",
    "ui/widget/notification",
    "ui/widget/qrmessage",
    "ui/widget/spinwidget",
    "ui/widget/textboxwidget",
    "ui/widget/textwidget",
    "ui/widget/titlebar",
    "ui/widget/verticalgroup",
    "ui/widget/verticalspan",
}
for _, mod in ipairs(WIDGET_MODS) do
    package.preload[mod] = function() return makeWidgetClass(mod) end
end

-- ============================================================================
-- 3. Unit Tests
-- ============================================================================
local Config   = require("koreeder_config")
local Store    = require("koreeder_store")
local ImgCache = require("koreeder_imgcache")

test("config: no hardcoded personal server or credentials", function()
    local cfg = Config.load()
    assertEq(cfg.server_url, "", "server_url default")
    assertEq(cfg.fallback_url, "", "fallback_url default")
    assertEq(cfg.username, "", "username default")
    assertEq(cfg.password, "", "password default")
    assertEq(cfg.api_token, "", "api_token default")
    assertEq(Config.isConfigured(cfg), false, "isConfigured default")

    Config.set("server_url", "http://example.local:8080")
    Config.set("api_token", "tok123")
    local cfg2 = Config.load()
    assertEq(Config.isConfigured(cfg2), true, "isConfigured with token")
end)

test("store: makeExcerpt strips HTML, entities, and preserves UTF-8", function()
    local html = "<script>alert(1)</script><p>Hello &amp; <b>你好世界</b> — &quot;test&quot;</p>"
    local ex = Store.makeExcerpt(html, 180)
    assertEq(ex, 'Hello & 你好世界 — "test"', "excerpt text")

    -- Long UTF-8 string truncation must not break multibyte char
    local cn = string.rep("中文测试", 30) -- 360 bytes
    local cut = Store.makeExcerpt(cn, 25)
    assertTrue(#cut <= 25 and #cut >= 21, "utf8 cut length: " .. #cut)
    assertEq(#cut % 3, 0, "utf8 char boundary alignment")
end)

test("store: split cache_entries vs cache_state preserves read/star overrides", function()
    local state = Store.load()
    state.entries = {
        Store.normalizeEntry({
            id = 101,
            feed_id = 1,
            feed = { title = "TechFeed", category = { id = 10, title = "Tech" } },
            title = "Article 1",
            status = "unread",
            starred = false,
            content = "<p>Body 1</p>",
        }),
    }
    Store.saveEntries(state)

    -- Toggle read & star (only touches cache_state.lua)
    Store.setEntryStatus(state, 101, "read")
    Store.toggleEntryStar(state, 101)
    assertEq(Store.countPending(state), 2, "pending count")

    -- Reload from disk and verify overrides applied on top of entries
    local reloaded = Store.load()
    assertEq(reloaded.entries[1].status, "read", "reloaded read override")
    assertEq(reloaded.entries[1].starred, true, "reloaded star override")

    -- Double-toggle star cancels out pending star
    Store.toggleEntryStar(reloaded, 101)
    assertEq(Store.countPending(reloaded), 1, "pending count after star cancel")
end)

test("store: time-window sync, index/body split, lazy read, and orphan pruning", function()
    local flushed_read = nil
    local captured_opts = nil
    local progress_stages = {}
    local mock_api = {
        last_active_url = "http://example.local:8080",
        updateEntriesStatus = function(_, ids, status)
            if status == "read" then flushed_read = ids end
            return {}, nil
        end,
        toggleBookmark = function() return {}, nil end,
        fetchUnreadEntries = function(_, opts)
            captured_opts = opts
            return {
                entries = {
                    { id = 201, feed_id = 2, feed = { title = "F2", category = { id = 20, title = "News" } }, title = "U1", status = "unread", starred = false, published_at = "2026-12-08T10:00:00Z", content = "<p>Hi Lazy Body</p>" },
                },
            }, nil
        end,
        fetchStarredEntries = function()
            return {
                entries = {
                    { id = 201, feed_id = 2, feed = { title = "F2", category = { id = 20, title = "News" } }, title = "U1", status = "unread", starred = true, published_at = "2026-12-08T10:00:00Z", content = "<p>Hi Lazy Body</p>" },
                    { id = 202, feed_id = 2, feed = { title = "F2", category = { id = 20, title = "News" } }, title = "S2", status = "read", starred = true, published_at = "2026-12-07T10:00:00Z", content = "<p>Starred</p>" },
                },
            }, nil
        end,
        fetchFeeds = function()
            return {
                { id = 2, title = "F2", category = { id = 20, title = "News" } },
                { id = 3, title = "EmptyFeed", category = { id = 30, title = "EmptyCat" } },
            }, nil
        end,
    }

    local state = Store.load()
    local cfg = Config.load()
    assertEq(cfg.sync_days, 10, "default sync_days is 10")
    assertEq(cfg.max_sync_entries, 0, "default max_sync_entries is 0 (unlimited)")
    local ok, err = Store.sync(state, mock_api, cfg, function(stage)
        table.insert(progress_stages, stage)
    end)
    assertTrue(ok, "sync ok: " .. tostring(err))
    assertTrue(captured_opts ~= nil and captured_opts.published_after > 0, "published_after passed for 14-day window")
    assertTrue(flushed_read ~= nil and flushed_read[1] == 101, "flushed pending read 101")
    assertEq(#state.entries, 2, "merged entries deduped")
    assertEq(state.entries[1].starred, true, "entry 201 merged starred=true")
    assertEq(state.entries[1].content, nil, "index entry does NOT embed HTML content")
    assertEq(Store.getEntryContent(state.entries[1]), "<p>Hi Lazy Body</p>", "lazy body read from bodies/201.html")
    assertEq(Store.getEntryContent({ id = 101 }), "", "orphan body 101 pruned after sync")
    assertEq(Store.countPending(state), 0, "pending cleared after sync")
    assertEq(#progress_stages, 0, "no blocking image toast when entries have 0 uncached images")
end)

test("imgcache: downloads valid PNG, rejects HTML 403, rewrites HTML offline", function()
    local fake_png = "\137PNG\13\10\26\10" .. string.rep("A", 300)
    mock_http_handler = function(opts)
        if opts.url:find("good.png", 1, true) then
            opts.sink(fake_png)
            return 1, 200, {}
        elseif opts.url:find("bad403.png", 1, true) then
            opts.sink("<html><body>403 Forbidden</body></html>" .. string.rep(" ", 300))
            return 1, 200, {}
        end
        return nil, "timeout"
    end

    local cfg = Config.load()
    local html = '<p><img data-src="https://img.example.com/good.png"/><img src="https://img.example.com/bad403.png"/><img src="data:image/png;base64,abc"/></p>'
    local out_online = ImgCache.prepareHtml(html, cfg, { allow_network = true })
    assertTrue(out_online:find('<img src="[0-9a-f]+%.png"/>') ~= nil, "cached good.png rewritten")
    assertTrue(out_online:find("bad403", 1, true) == nil, "invalid HTML image stripped")
    assertTrue(out_online:find("data:image/png;base64,abc", 1, true) ~= nil, "data URI preserved")

    -- Offline mode must still render the cached good.png with zero network
    mock_http_handler = function() error("network should not be called offline") end
    local out_offline = ImgCache.prepareHtml(html, cfg, { allow_network = false })
    assertTrue(out_offline:find('<img src="[0-9a-f]+%.png"/>') ~= nil, "offline cache hit")

    local cnt, bytes = ImgCache.getStats()
    assertEq(cnt, 1, "1 cached image")
    assertTrue(bytes >= 300, "cached bytes > 300")
end)

test("ui: ReederHome hide_empty_folders and NavRow paintTo updates dimen", function()
    local ReederHome = require("koreeder_home")
    local home = ReederHome:new{}
    local unread, starred, all_cnt, folders = home:_computeStats()
    assertEq(unread, 1, "unread total")
    assertEq(starred, 2, "starred total")
    assertEq(all_cnt, 2, "all total")
    -- EmptyCat has 0 unread and hide_empty_folders=true -> only News shown
    assertEq(#folders, 1, "only non-empty folder shown")
    assertEq(folders[1].title, "News", "visible folder is News")

    -- Verify NavRow paintTo updates screen-absolute coordinates
    local list_group = home[1][1][2]
    local first_row = list_group[1]
    first_row:paintTo(nil, 0, 140)
    assertEq(first_row.dimen.y, 140, "NavRow dimen.y updated in paintTo")
    assertEq(first_row.ges_events.Tap[1].range().y, 140, "NavRow Tap GestureRange dynamic y")
end)

test("ui: ArticleReader scrollText, bottom auto-next + offline mark-read, and native Reader export", function()
    local ArticleReader = require("koreeder_reader")
    local state = Store.load()
    Store.setEntryStatus(state, 201, "unread")
    Store.setEntryStatus(state, 202, "unread")
    state.entries[2].starred = false
    mock_scroll_calls = {}
    mock_reader_opened = nil

    local fake_now = 1000.0
    Config._clock = function()
        fake_now = fake_now + 1.0
        return fake_now
    end
    local reader = ArticleReader:new{
        entries = state.entries,
        index = 1,
        state = state,
    }
    -- Page 1 -> Page 2 inside article 1 (2-page article: reaches 100% -> true Read!)
    reader:onNextPage()
    assertEq(mock_scroll_calls[1], 1, "page 1 -> page 2 via scrollText(1)")
    assertEq(reader.index, 1, "still on article 1 at page 2")
    assertEq(state.entries[1].status, "read", "article 1 marked true read at 100%")
    assertEq(state.pending_read["201"], true, "article 1 queued in pending_read (interested)")
    assertEq(state.pending_skip["201"], nil, "article 1 NOT in pending_skip")
    assertEq(reader.title_bar.title, "U1", "TitleBar displays article title")
    assertTrue(reader.title_bar.subtitle:find("F2", 1, true) ~= nil, "TitleBar subtitle includes feed name")

    -- Toggling star on page 2 MUST NOT jump back to page 1!
    reader.star_btn.setIcon = function(btn, ic) btn.icon = ic end
    reader:toggleStar()
    assertEq(reader.html_widget.htmlbox_widget.page_number, 2, "toggleStar preserves page 2 without jumping to page 1")

    -- Page 2 (bottom!): 1st press shows end-of-article confirm, 2nd press advances to article 2
    reader:onScrollDown()
    assertEq(reader.index, 1, "at bottom, 1st press confirms end-of-article without jumping")
    reader:onScrollDown()
    assertEq(reader.index, 2, "at bottom, 2nd press advances to article 2")
    assertEq(state.entries[2].status, "unread", "multi-page article 2 stays unread until finished or exited")

    -- Leaving article 2 early on page 1 (< 100%, unstarred) -> Archive (pending_skip, NOT pending_read!)
    reader:onPrevPage()
    assertEq(reader.index, 1, "at top of article 2, onPrevPage returns to article 1")
    assertEq(state.entries[2].status, "read", "article 2 locally marked read/archived on early exit")
    assertEq(state.pending_skip["202"], true, "early-exit article 2 queued in pending_skip (archived)")
    assertEq(state.pending_read["202"], nil, "early-exit article 2 NOT in pending_read")

    -- Opening in native Reader marks article as true Read (interested, not skipped)
    Store.setEntryStatus(state, 201, "unread")
    state.pending_read["201"] = nil
    state.pending_skip["201"] = nil
    reader:openInNativeReader()
    assertEq(state.entries[1].status, "read", "openInNativeReader marks article read")
    assertEq(state.pending_read["201"], true, "openInNativeReader queues true read (interested)")
    assertEq(state.pending_skip["201"], nil, "openInNativeReader NOT queued as skipped")
    assertTrue(mock_reader_opened ~= nil and mock_reader_opened:match("article_201%.html$") ~= nil, "ReaderUI:showReader path")
    local f = io.open(mock_reader_opened, "rb")
    assertTrue(f ~= nil, "exported html file exists")
    local html_content = f:read("*a")
    f:close()
    assertTrue(html_content:find('<meta charset="utf-8"/>', 1, true) ~= nil, "UTF-8 meta tag present")
    assertTrue(html_content:find("<h1>U1</h1>", 1, true) ~= nil, "article title present")
    Config._clock = nil
end)

test("ui: FeedList category filter, ArticleRow paintTo, and SettingsUI smoke", function()
    local FeedList = require("koreeder_list")
    local SettingsUI = require("koreeder_settings_ui")
    local state = Store.load()
    Store.setEntryStatus(state, 201, "unread")
    local list = FeedList:new{
        filter_mode = "category",
        filter_category_title = "News",
        state = state,
    }
    local filtered = list:_getFilteredEntries()
    assertEq(#filtered, 1, "News unread filtered count")
    assertEq(filtered[1].id, 201, "filtered entry id")

    -- Reeder ● / ○ unread-only toggle: turning unread_only off reveals read entry 202 in News too
    list:toggleUnreadOnly()
    assertEq(list.unread_only, false, "unread_only toggled to false (○)")
    assertEq(#list:_getFilteredEntries(), 2, "all News entries shown when ○")
    list:toggleUnreadOnly()
    assertEq(list.unread_only, true, "unread_only toggled back to true (●)")
    assertEq(#list:_getFilteredEntries(), 1, "only unread News entry shown when ●")

    local rows_group = list[1][1][2]
    local first_row = rows_group[1]
    first_row:paintTo(nil, 0, 220)
    assertEq(first_row.dimen.y, 220, "ArticleRow dimen.y updated in paintTo")
    assertEq(first_row.ges_events.Tap[1].range().y, 220, "ArticleRow Tap GestureRange dynamic y")

    -- Verify key_events are single-key bindings (not broken multi-key chords!)
    for _, chord in ipairs(list.key_events.NextPage) do
        assertEq(#chord, 1, "NextPage key binding must be single key/group, not multi-key chord")
    end
    for _, chord in ipairs(list.key_events.PrevPage) do
        assertEq(#chord, 1, "PrevPage key binding must be single key/group, not multi-key chord")
    end

    -- Test multi-page select mode (selection persists across pages -> archiveSelected)
    Store.setEntriesStatus(state, { 201, 202 }, "unread")
    list.unread_only = true
    list:enterSelectMode()
    assertEq(list.select_mode, true, "entered select mode")
    list:toggleSelectEntry(201)
    list:onNextPage()
    list:onPrevPage()
    assertEq(list.selected_ids[201], true, "selection persists across page turns")
    list:toggleSelectCurrentPage()
    assertEq(list:_countSelected(), 2, "select current page selects both items")
    list:archiveSelected()
    assertEq(list.select_mode, false, "exited select mode after archiveSelected")
    assertEq(#list:_getFilteredEntries(), 0, "0 unread after archiveSelected")
    assertEq(state.pending_skip["201"], true, "entry 201 queued in pending_skip")

    local flushed_skip_ids = nil
    local flushed_reason = nil
    local ok_f = Store.flushPending(state, {
        updateEntriesStatus = function(_, ids, status, reason)
            if reason == "skip" then
                flushed_skip_ids = ids
                flushed_reason = reason
            end
            return {}, nil
        end,
        toggleBookmark = function() return {}, nil end,
    }, Config.load())
    assertTrue(ok_f, "flushPending with skip batch succeeds")
    assertEq(flushed_reason, "skip", "dedicated skip batch sent with reason='skip'")
    assertTrue(flushed_skip_ids ~= nil and #flushed_skip_ids == 2, "both skipped entries sent together")
    assertEq(Store.countPending(state), 0, "pending queue empty after flush")

    -- SettingsUI smoke test (must not crash on build)
    SettingsUI.showMenu(function() end)
    SettingsUI.showServerDialog(function() end)
end)

test("main: singleton stack prevents duplicate layers & registers in active_widgets", function()
    local KOReeder = require("main")
    local active_widgets = {}
    local plugin = KOReeder:new{
        ui = {
            menu = { registerToMainMenu = function() end },
            active_widgets = active_widgets,
        },
    }
    assertEq(active_widgets[1], plugin, "registered in ui.active_widgets for post-sleep/simpleui QuickMenu")
    assertEq(plugin:onOpenKOReeder(), true, "first onOpenKOReeder returns true")
    assertEq(#(Config._open_stack or {}), 1, "stack has 1 window after first open")
    assertEq(plugin:onOpenKOReeder(), true, "second onOpenKOReeder returns true")
    assertEq(#(Config._open_stack or {}), 1, "singleton closes old stack so windows never pile up")
    assertEq(plugin.onCloseDocument, nil, "no intrusive onCloseDocument hook hijacking KOReader exit/home")
end)

test("i18n: switches cleanly between zh, en, and auto", function()
    local I18n = require("koreeder_i18n")
    Config.set("language", "zh")
    assertEq(I18n.getLang(), "zh", "explicit zh")
    assertEq(I18n.t("Unread"), "未读", "zh Unread")
    assertEq(I18n.t("Starred"), "星标", "zh Starred")

    Config.set("language", "en")
    assertEq(I18n.getLang(), "en", "explicit en")
    assertEq(I18n.t("Unread"), "Unread", "en Unread")

    Config.set("language", "auto")
    G_reader_settings = { readSetting = function(_, k) return k == "language" and "zh_CN" or nil end }
    assertEq(I18n.getLang(), "zh", "auto detects zh_CN from KOReader")
    G_reader_settings = nil

    -- Completeness check: every T("...") call in plugin Lua files must have a ZH translation
    local i18n_f = assert(io.open("koreeder_i18n.lua", "rb"))
    local i18n_src = i18n_f:read("*a")
    i18n_f:close()
    local zh_keys = {}
    for k in i18n_src:gmatch('%["([^"]+)"%]%s*=') do
        zh_keys[k] = true
    end
    for _, file in ipairs(PLUGIN_FILES) do
        if file ~= "koreeder_i18n.lua" and file ~= "_meta.lua" then
            local f = assert(io.open(file, "rb"))
            local src = f:read("*a")
            f:close()
            for key in src:gmatch('%f[%w_]T%("([^"]+)"%)') do
                assertTrue(zh_keys[key], string.format("missing ZH translation for %q in %s", key, file))
            end
        end
    end
end)

test("reader: custom .ttf font staged to _active_font.ttf and preserved by ImgCache.clearAll", function()
    local fonts_dir = TMP_DIR .. "/fonts"
    os.execute("mkdir -p " .. fonts_dir)
    local fake_font = fonts_dir .. "/TestWenKai.ttf"
    local f = io.open(fake_font, "wb")
    f:write("\0\1\0\0" .. string.rep("F", 1024))
    f:close()

    Config.set("reader_font_family", fake_font)
    local ArticleReader = require("koreeder_reader")
    local state = Store.load()
    local fake_now = 1000.0
    Config._clock = function()
        fake_now = fake_now + 1.0
        return fake_now
    end
    local reader = ArticleReader:new{
        entries = state.entries,
        index = 1,
        state = state,
    }
    assertTrue(reader.html_widget.css:find('@font-face', 1, true) ~= nil, "@font-face injected in CSS")
    assertTrue(reader.html_widget.css:find('url("_active_font.ttf")', 1, true) ~= nil, "staged _active_font.ttf referenced")

    -- ImgCache.clearAll() must NOT delete _active_font.ttf
    ImgCache.clearAll()
    local staged_path = ImgCache.getCacheDir() .. "/_active_font.ttf"
    local check_f = io.open(staged_path, "rb")
    assertTrue(check_f ~= nil, "_active_font.ttf preserved after ImgCache.clearAll()")
    check_f:close()
    Config.set("reader_font_family", "default")
end)

test("reader/list: page-turn debounce, onKeyRepeat swallow, and page_turns_disable_tap", function()
    local ArticleReader = require("koreeder_reader")
    local FeedList = require("koreeder_list")
    local ReederHome = require("koreeder_home")

    -- 1. Respect global page_turns_disable_tap on ScrollHtmlWidget
    G_reader_settings = {
        isTrue = function(_, k) return k == "page_turns_disable_tap" end,
        readSetting = function() return nil end,
    }
    local state = Store.load()
    local now = 500.0
    Config._clock = function() return now end

    local reader = ArticleReader:new{
        entries = state.entries,
        index = 1,
        state = state,
    }
    assertEq(reader.html_widget.ignore_taps, true, "ScrollHtmlWidget disables tap turns when page_turns_disable_tap is true")
    assertEq(reader:onKeyRepeat(), true, "ArticleReader swallows KeyRepeat")
    assertEq(reader.html_widget.htmlbox_widget.page_number, 1, "KeyRepeat did not advance page")

    -- 2. Rapid double press within 0.10s (< 0.28s debounce) only turns 1 page
    reader:onNextPage()
    assertEq(reader.html_widget.htmlbox_widget.page_number, 2, "first press advances to page 2")
    now = now + 0.10
    reader:onNextPage()
    assertEq(reader.index, 1, "bounce press 100ms later is debounced (stays on article 1)")
    assertEq(reader.html_widget.htmlbox_widget.page_number, 2, "bounce press 100ms later stays on page 2")

    -- 3. Intentional press 0.35s later at bottom: 1st press confirms, 2nd press advances to article 2
    now = now + 0.35
    reader:onNextPage()
    assertEq(reader.index, 1, "1st press at bottom shows confirm and stays on article 1")
    now = now + 0.35
    reader:onNextPage()
    assertEq(reader.index, 2, "2nd press at bottom advances to article 2")

    -- 4. FeedList & ReederHome also swallow KeyRepeat and debounce rapid page turns
    local list_view = FeedList:new{
        state = state,
        filter_mode = "all",
    }
    assertEq(list_view:onKeyRepeat(), true, "FeedList swallows KeyRepeat")
    local home_view = ReederHome:new{ state = state }
    assertEq(home_view:onKeyRepeat(), true, "ReederHome swallows KeyRepeat")

    Config._clock = nil
    G_reader_settings = nil
end)

test("native reader: EndOfBook double-press advances article, ignores normal books, preserves .sdr notes", function()
    local KOReeder = require("main")
    local ArticleReader = require("koreeder_reader")
    local state = Store.load()
    local now = 2000.0
    Config._clock = function() return now end

    -- Seed a native reading session at article 1 of 2
    ArticleReader.openEntryInNativeReader(state.entries[1], {
        entries = state.entries,
        index = 1,
        state = state,
        resume_view = { mode = "unread", page = 1 },
    })
    assertTrue(mock_reader_opened ~= nil and mock_reader_opened:match("article_201%.html$") ~= nil, "opened article 1 in native reader")

    -- 1. Normal non-KO-Reeder book: status.onEndOfBook passes through to KOReader's original handler
    local orig_eob_called = 0
    local normal_status = {
        onEndOfBook = function()
            orig_eob_called = orig_eob_called + 1
            return true
        end,
    }
    local normal_plugin = KOReeder:new{
        ui = {
            menu = { registerToMainMenu = function() end },
            status = normal_status,
            document = { file = "/mnt/us/documents/normal_book.epub" },
        },
    }
    normal_status:onEndOfBook()
    assertEq(orig_eob_called, 1, "normal book EndOfBook passes through untouched to ReaderStatus")

    -- 2. KO Reeder article: wrapped ReaderStatus:onEndOfBook intercepts BEFORE native popup!
    local rss_orig_called = 0
    local rss_status = {
        onEndOfBook = function()
            rss_orig_called = rss_orig_called + 1
            return true
        end,
    }
    local rss_plugin = KOReeder:new{
        ui = {
            menu = { registerToMainMenu = function() end },
            status = rss_status,
            document = { file = mock_reader_opened },
        },
    }
    mock_reader_opened = nil
    assertEq(rss_status:onEndOfBook(), true, "1st EndOfBook intercepted via ReaderStatus wrapper")
    assertEq(rss_orig_called, 0, "native EndOfBook popup NOT triggered on KO Reeder article")
    assertEq(mock_reader_opened, nil, "1st EndOfBook does not jump yet")
    assertEq(Config._native_session.index, 1, "still on article 1 after 1st press")

    now = now + 0.5
    assertEq(rss_status:onEndOfBook(), true, "2nd EndOfBook intercepted via ReaderStatus wrapper")
    assertEq(rss_orig_called, 0, "native EndOfBook popup still NOT triggered")
    assertTrue(mock_reader_opened ~= nil and mock_reader_opened:match("article_202%.html$") ~= nil, "2nd EndOfBook seamlessly switches to article 2")
    assertEq(Config._native_session.index, 2, "session index updated to 2")

    -- 3. Articles with .sdr sidecar directory are NEVER pruned even when > 30 files exist
    local articles_dir = Config.getBaseDir() .. "/articles"
    local noted_html = articles_dir .. "/article_99999.html"
    local noted_sdr = articles_dir .. "/article_99999.sdr"
    local nf = assert(io.open(noted_html, "wb"))
    nf:write("<html><body>noted</body></html>")
    nf:close()
    os.execute("mkdir -p " .. noted_sdr)
    for i = 1, 35 do
        local p = string.format("%s/article_tmp_%02d.html", articles_dir, i)
        local tf = assert(io.open(p, "wb"))
        tf:write("<html><body>tmp</body></html>")
        tf:close()
    end
    ArticleReader.exportEntryToHtml(state.entries[1], Config.load())
    local check_noted = io.open(noted_html, "rb")
    assertTrue(check_noted ~= nil, "noted article with .sdr preserved by pruneExportedArticles")
    check_noted:close()

    Config._clock = nil
end)

test("store: incremental sync uses after_entry_id, drops cleared feeds via counters, skips hide_globally", function()
    local state = Store.load()
    local cfg = Config.load()
    cfg.sync_days = 0
    cfg.max_sync_entries = 100
    cfg.cache_images_on_sync = false

    -- Seed local cache with 2 feeds: feed 10 (Product Hunt, 2 unread) and feed 20 (Tech, 1 unread)
    state.last_sync = os.time() - 600
    state.entries = {
        { id = 501, feed_id = 10, feed_title = "Product Hunt", title = "PH 1", status = "unread", starred = false, published_at = "2026-12-10T10:00:00Z" },
        { id = 502, feed_id = 10, feed_title = "Product Hunt", title = "PH 2", status = "unread", starred = false, published_at = "2026-12-10T11:00:00Z" },
        { id = 503, feed_id = 20, feed_title = "Tech",         title = "T 1",  status = "unread", starred = false, published_at = "2026-12-10T12:00:00Z" },
    }
    state.pending_read = {}
    state.pending_unread = {}
    state.pending_star = {}
    state.pending_skip = {}

    local seen_after_id = nil
    local seen_changed_after = nil
    local mock_api = {
        fetchFeedCounters = function()
            -- Feed 10 was cleared ("Mark all as read" -> unreads = 0); Feed 20 has 2 unread (1 existing + 1 new)
            return { unreads = { ["10"] = 0, ["20"] = 2, ["30"] = 1 } }, nil
        end,
        fetchUnreadEntries = function(_, opts)
            if opts.changed_after then
                seen_changed_after = opts.changed_after
                -- Server updated existing entry #503 with bilingual title & digest
                return {
                    entries = {
                        { id = 503, feed_id = 20, title = "中文标题 | T 1", status = "unread", starred = false, published_at = "2026-12-10T12:00:00Z", content = "<aside><h2>提炼导读</h2></aside><hr/><p>updated</p>", feed = { title = "Tech", category = { id = 1, title = "Dev" } } },
                    },
                }, nil
            end
            seen_after_id = opts.after_entry_id
            return {
                entries = {
                    { id = 504, feed_id = 20, title = "T 2 (new)", status = "unread", starred = false, published_at = "2026-12-11T09:00:00Z", content = "<p>new</p>", feed = { title = "Tech", category = { id = 1, title = "Dev" } } },
                    { id = 505, feed_id = 30, title = "Hidden",    status = "unread", starred = false, published_at = "2026-12-11T09:05:00Z", content = "<p>hid</p>", feed = { title = "Noisy", category = { id = 1, title = "Dev" } } },
                },
            }, nil
        end,
        fetchStarredEntries = function() return { entries = {} }, nil end,
        fetchFeeds = function()
            return {
                { id = 10, title = "Product Hunt", hide_globally = false, category = { id = 1, title = "AI" } },
                { id = 20, title = "Tech",         hide_globally = false, category = { id = 1, title = "Dev" } },
                { id = 30, title = "Noisy",        hide_globally = true,  category = { id = 1, title = "Dev" } },
            }, nil
        end,
    }

    local ok, err = Store.sync(state, mock_api, cfg)
    assertTrue(ok, "incremental sync succeeds: " .. tostring(err))
    assertEq(seen_after_id, 503, "incremental pull requested only after_entry_id=503")
    assertTrue(seen_changed_after ~= nil and seen_changed_after > 0, "incremental pull also queried changed_after")
    assertEq(#state.entries, 2, "feed 10 (cleared) and feed 30 (hide_globally) dropped, keeping 504 and 503")
    assertEq(state.entries[1].id, 504, "newest entry 504 is first in sliding queue")
    assertEq(state.entries[2].id, 503, "existing entry 503 preserved")
    assertEq(state.entries[2].title, "中文标题 | T 1", "existing entry 503 title updated in place via changed_after")
    assertTrue(Store.getEntryContent(state.entries[2]):find("提炼导读", 1, true) ~= nil, "existing entry 503 body updated with digest")
    assertEq(#state.feeds, 2, "hide_globally feed excluded from local feed list")

    -- full_offline = true bypasses incremental after_entry_id and forces full re-pull
    seen_after_id = "UNSET"
    local ok_full = Store.sync(state, mock_api, cfg, nil, { full_offline = true })
    assertTrue(ok_full, "full_offline sync succeeds")
    assertEq(seen_after_id, nil, "full_offline sync pulls full window without after_entry_id")
end)

test("bilingual: CSS modes (both/zh/en/digest), Page-1 digest lead, and safe reloadDocument", function()
    local ArticleReader = require("koreeder_reader")
    local KOReeder = require("main")
    local ReaderUI = require("apps/reader/readerui")

    assertTrue(ArticleReader.bilingualCss("both", true):find("border-left", 1, true) ~= nil, "both mode styles .ko-zh")
    assertTrue(ArticleReader.bilingualCss("zh", true):find(".ko-en { display: none", 1, true) ~= nil, "zh mode hides .ko-en")
    assertTrue(ArticleReader.bilingualCss("en", true):find(".ko-zh { display: none", 1, true) ~= nil, "en mode hides .ko-zh")
    assertTrue(ArticleReader.bilingualCss("both", true):find("page-break-after: always", 1, true) ~= nil, "Page-1 digest has clean page break before full text")

    -- Native reader mode switch uses safe reloadDocument(after_close_cb, true) instead of overwriting open file
    local reload_called = 0
    ReaderUI.instance = {
        reloadDocument = function(_, after_close_cb, seamless, after_open_cb)
            reload_called = reload_called + 1
            assertEq(seamless, true, "reloadDocument uses seamless=true")
            if after_close_cb then after_close_cb() end
            if after_open_cb then after_open_cb() end
        end,
    }
    local state = Store.load()
    Config._native_session = { entries = state.entries, index = 1, state = state }
    local plugin = KOReeder:new{
        ui = {
            menu = { registerToMainMenu = function() end },
            document = { file = "/mnt/us/koreader/koreeder/articles/article_201.html" },
        },
    }
    assertEq(plugin:onKOReederToggleBilingual(), true, "opens 4-button Display Mode picker")
    assertEq(plugin:_applyBilingualModeInNative("zh"), true, "direct switch to zh succeeds")
    assertEq(Config.load().bilingual_mode, "zh", "mode saved as zh")
    assertEq(reload_called, 1, "safe reloadDocument called once")
    ReaderUI.instance = nil

    -- Sanitizer-proof applyDisplayMode tests (no class/data-* attributes required!)
    local sample = "<aside><h2>提炼导读 · SCQA 工程导读</h2><p>核心结论</p></aside><hr/><p>Cloudflare mitigates massive DDoS attacks at the edge.</p><p>Cloudflare 在边缘节点缓解大规模 DDoS 攻击。</p>"
    assertTrue(ArticleReader.hasDigest(sample), "detects <aside> digest")
    local m_digest = ArticleReader.applyDisplayMode(sample, "digest")
    assertTrue(m_digest:find("提炼导读", 1, true) ~= nil, "digest mode keeps digest")
    assertTrue(m_digest:find("Cloudflare mitigates", 1, true) == nil, "digest mode omits body")
    local m_zh = ArticleReader.applyDisplayMode(sample, "zh", { include_digest_lead = false })
    assertTrue(m_zh:find("缓解大规模", 1, true) ~= nil, "zh mode keeps Chinese")
    assertTrue(m_zh:find("Cloudflare mitigates", 1, true) == nil, "zh mode strips English")
    assertTrue(m_zh:find("ko-digest-lead", 1, true) == nil, "built-in zh mode starts directly at full text")
    local m_zh_native = ArticleReader.applyDisplayMode(sample, "zh", { include_digest_lead = true })
    assertTrue(m_zh_native:find("ko-digest-lead", 1, true) ~= nil, "native zh mode keeps Page-1 digest lead before full text")
    local m_en = ArticleReader.applyDisplayMode(sample, "en", { include_digest_lead = false })
    assertTrue(m_en:find("Cloudflare mitigates", 1, true) ~= nil, "en mode keeps English")
    assertTrue(m_en:find("缓解大规模", 1, true) == nil, "en mode strips Chinese")
    assertTrue(m_en:find("提炼导读", 1, true) == nil, "built-in en mode omits digest so Page 1 is pure original")
    local m_both = ArticleReader.applyDisplayMode(sample, "both")
    assertTrue(m_both:find('class="ko-zh"', 1, true) ~= nil, "both mode tags Chinese with ko-zh for styling")
    assertTrue(m_both:find("Cloudflare mitigates", 1, true) ~= nil, "both mode keeps English")

    -- Smart auto-showing mode tab bar below TitleBar
    assertEq(ArticleReader.hasBilingual("<p>这是一篇纯中文短文，没有英文对照。</p>"), false, "plain ZH is not bilingual")
    -- Chinese article with broken escaped < img ...> + short English product name must NOT falsely trigger bilingual!
    local qbitai_zh = '<aside><h2>提炼导读 · 深度萃取导读</h2><p>结论</p></aside><hr/>'
        .. '<p>&lt; img id="wx_img" src="https://www.qbitai.com/wp-content/uploads/imgs/qbitai-logo-1.png" width="400" height="400"&gt;</p>'
        .. '<p>相关阅读</p><p>SenseNova Realita</p><p>金磊 发自 凹非寺</p>'
        .. '<p>这是第一段中文正文。</p><p>这是第二段中文正文。</p><p>这是第三段中文正文。</p>'
    assertEq(ArticleReader.hasBilingual(qbitai_zh), false, "Chinese article with escaped <img> & English brand name is NOT bilingual")
    local cleaned_zh = ArticleReader.applyDisplayMode(qbitai_zh, "both", { include_digest_lead = false })
    assertTrue(cleaned_zh:find("wx_img", 1, true) == nil, "strips broken escaped < img ...> junk from body")
    -- General code-block-safe escaped HTML cleaner: strips raw <p>&lt;div ...&gt;</p>
    -- outside code blocks, while preserving XSS payloads inside <code>/<pre>.
    local sec_html = '<p>&lt;div class="promo-banner"&gt;</p>'
        .. '<p>XSS payload example:</p>'
        .. '<pre><code>&lt;img src=x onerror=alert(1)&gt;</code></pre>'
    local sec_clean = ArticleReader.applyDisplayMode(sec_html, "both", { include_digest_lead = false })
    assertTrue(sec_clean:find("promo-banner", 1, true) == nil, "strips escaped raw HTML tag paragraph outside code block")
    assertTrue(sec_clean:find("onerror=alert(1)", 1, true) ~= nil, "preserves escaped HTML XSS payload inside <pre><code>")

    -- Explicit server tag contract (koreeder:bilingual / koreeder:digest)
    local exp_digest_only = { id = 9904, tags = { "koreeder:digest" } }
    local exp_bilingual   = { id = 9905, tags = { "koreeder:bilingual", "koreeder:digest" } }
    assertEq(ArticleReader.entryHasBilingual(exp_digest_only, sample), false, "explicit digest-only tag prevents bilingual false positive")
    assertEq(ArticleReader.entryHasDigest(exp_digest_only, "<p>plain</p>"), true, "explicit koreeder:digest tag recognized")
    assertEq(ArticleReader.entryHasBilingual(exp_bilingual, "<p>plain</p>"), true, "explicit koreeder:bilingual tag recognized")

    assertEq(ArticleReader.hasBilingual(sample), true, "interleaved EN/ZH detected as bilingual")

    local plain_entry = { id = 9901, title = "纯中文", content = "<p>这是一篇纯中文短文。</p>", status = "read" }
    local bi_entry    = { id = 9902, title = "双语",   content = "<p>Cloudflare mitigates massive DDoS attacks at the edge.</p><p>Cloudflare 在边缘节点缓解大规模 DDoS 攻击。</p>", status = "read" }
    local full_entry  = { id = 9903, title = "全套",   content = sample, status = "read" }

    local r_plain = ArticleReader:new{ entries = { plain_entry }, index = 1, state = state }
    assertEq(r_plain.mode_tabs, nil, "plain single-language article hides mode bar completely")
    local r_bi = ArticleReader:new{ entries = { bi_entry }, index = 1, state = state }
    assertEq(#(r_bi.mode_tabs or {}), 3, "bilingual-only article shows 3 tabs (双语/中文/原文)")
    local r_full = ArticleReader:new{ entries = { full_entry }, index = 1, state = state }
    assertEq(#(r_full.mode_tabs or {}), 4, "bilingual+digest article shows 4 tabs (双语/中文/原文/导读)")
end)

test("api: streaming gzip decompression via libz FFI", function()
    local API = require("koreeder_api")
    assertTrue(API.hasGzipSupport(), "libz FFI gzip support available")
    -- Real gzip stream of '{"ok":true,"msg":"hello koreeder"}'
    local gz = "\31\139\8\0\0\0\0\0\2\255\171\86\202\207\86\178\42\41\42\77\213\81\202\45\78\87\178\82\202\72\205\201\201\87\200\206\47\74\77\77\73\45\82\170\5\0\234\128\51\181\34\0\0\0"
    local out, err = API.gunzip(gz)
    assertEq(err, nil, "gunzip succeeds without error")
    assertEq(out, '{"ok":true,"msg":"hello koreeder"}', "gunzip restores exact JSON payload")
end)

test("home: onClose also closes underlying KO Reeder RSS article in ReaderUI, keeps real books", function()
    local ReederHome = require("koreeder_home")
    local ReaderUI = require("apps/reader/readerui")
    local closed_cnt = 0
    local fm_shown = 0
    package.loaded["apps/filemanager/filemanager"] = {
        instance = nil,
        showFiles = function() fm_shown = fm_shown + 1 end,
    }

    -- 1. Underlying doc is a KO Reeder RSS article -> closed cleanly AND FileManager shown
    ReaderUI.instance = {
        document = { file = "./koreeder/articles/article_1864.html" },
        onClose = function() closed_cnt = closed_cnt + 1 end,
    }
    local home = ReederHome:new{ state = Store.load() }
    home:onClose()
    assertEq(closed_cnt, 1, "Home ✕ closes underlying KO Reeder RSS article")
    assertEq(fm_shown, 1, "Home ✕ opens FileManager/Homescreen so UIManager stack is never empty")

    -- 2. Underlying doc is a real book -> kept open on Home ✕
    ReaderUI.instance = {
        document = { file = "/mnt/us/documents/my_book.epub" },
        onClose = function() closed_cnt = closed_cnt + 1 end,
    }
    home:onClose()
    assertEq(closed_cnt, 1, "Home ✕ does NOT close user's real book")
    assertEq(fm_shown, 1, "Home ✕ does NOT force FileManager over real book")
    ReaderUI.instance = nil
    package.loaded["apps/filemanager/filemanager"] = nil
end)

test("store/ui: article-level cat:* tag overrides feed category cleanly", function()
    local Store = require("koreeder_store")
    local ReederHome = require("koreeder_home")
    local FeedList = require("koreeder_list")

    local e_tagged = { id = 1, feed_id = 10, category_title = "All", tags = { "cat:AI 前沿" }, status = "unread" }
    local e_plain  = { id = 2, feed_id = 10, category_title = "工程架构", tags = {}, status = "unread" }
    assertEq(Store.getEffectiveCategory(e_tagged), "AI 前沿", "cat:* tag takes precedence over feed category")
    assertEq(Store.getEffectiveCategory(e_plain), "工程架构", "falls back to feed category_title when untagged")

    local st = {
        entries = { e_tagged, e_plain },
        feeds = { { id = 10, title = "InfoQ", category = "All" } },
    }
    local home = ReederHome:new{}
    home.state = st
    home.cfg.hide_empty_folders = true
    local _, _, _, folders = home:_computeStats()
    local folder_map = {}
    for _, f in ipairs(folders) do folder_map[f.title] = f.unread end
    assertEq(folder_map["AI 前沿"], 1, "ReederHome groups tagged entry under AI 前沿")
    assertEq(folder_map["工程架构"], 1, "ReederHome keeps untagged entry under fallback category")
    assertEq(folder_map["All"], nil, "empty legacy All folder hidden once entries are re-tagged")

    local list = FeedList:new{
        state = st,
        filter_mode = "category",
        filter_category_title = "AI 前沿",
        unread_only = true,
    }
    local filtered = list:_getFilteredEntries()
    assertEq(#filtered, 1, "FeedList filters by effective cat:* category")
    assertEq(filtered[1].id, 1, "FeedList returns the AI 前沿 tagged entry")

    -- Hierarchical 2-level sub-categories ("cat:论文精读/LLM与Agent")
    local p1 = { id = 11, feed_id = 74, category_title = "AI&大数据", tags = { "cat:论文精读/LLM与Agent", "koreeder:paper" }, status = "unread" }
    local p2 = { id = 12, feed_id = 74, category_title = "AI&大数据", tags = { "cat:论文精读/红蓝与AI安全", "koreeder:paper" }, status = "unread" }
    local top1, sub1 = Store.getCategoryParts(p1)
    assertEq(top1, "论文精读", "getCategoryParts extracts top category")
    assertEq(sub1, "LLM与Agent", "getCategoryParts extracts sub category")
    assertEq(Store.matchesCategoryFilter(p1, "论文精读"), true, "top-level filter matches sub-category entry")
    assertEq(Store.matchesCategoryFilter(p1, "论文精读/LLM与Agent"), true, "exact sub-category filter matches")
    assertEq(Store.matchesCategoryFilter(p1, "论文精读/红蓝与AI安全"), false, "different sub-category does not match")

    local st2 = { entries = { p1, p2 }, feeds = {} }
    home.state = st2
    local _, _, _, folders2 = home:_computeStats()
    assertEq(#folders2, 1, "Home collapses sub-categories into 1 top-level 论文精读 folder")
    assertEq(folders2[1].title, "论文精读", "top-level folder title is 论文精读")
    assertEq(folders2[1].unread, 2, "top-level folder sums unread across sub-categories")
    assertEq(#folders2[1].subfolders, 2, "top-level folder tracks 2 sub-categories")

    local list_sub = FeedList:new{
        state = st2,
        filter_mode = "category",
        filter_category_title = "论文精读/LLM与Agent",
        unread_only = true,
    }
    assertEq(#list_sub:_getFilteredEntries(), 1, "FeedList filters by exact 2-level sub-category")
    assertEq(list_sub:_getFilteredEntries()[1].id, 11, "FeedList returns matching sub-category paper")

    -- onExit / onShowHomescreen must close any buried KO Reeder stack without blocking exit
    local Config = require("koreeder_config")
    local KOReeder = require("main")
    local ArticleReader = require("koreeder_reader")
    -- Plain-text share strips HTML tags and raw URLs cleanly
    local share_txt = ArticleReader.extractPlainShareText({
        id = 9999,
        title = "中文标题 | English Title",
        content = "<aside><h2>提炼导读</h2><p>核心结论见 https://example.com/secret 。</p></aside><p>正文</p>",
    }, 420)
    assertTrue(share_txt:find("中文标题", 1, true) ~= nil, "share text keeps Chinese title")
    assertTrue(share_txt:find("https://example.com", 1, true) == nil, "share text strips all URLs")
    assertTrue(share_txt:find("<aside>", 1, true) == nil, "share text strips all HTML tags")
    Config._open_stack = { { _dummy = 1 }, { _dummy = 2 } }
    Config._resume_view = { mode = "unread" }
    local p = KOReeder:new{ ui = { menu = { registerToMainMenu = function() end } } }
    assertEq(p:onExit(), false, "onExit returns false so KOReader continues exiting")
    assertEq(#Config._open_stack, 0, "onExit closes all buried KO Reeder windows")
    assertEq(Config._resume_view, nil, "onExit clears resume_view")

    -- Sliding-window bilingual mode: lone untranslated <p>November 2022</p> must NEVER desync pairs
    local pg_html = table.concat({
        "<p>November 2022</p>",
        "<p>In the science fiction books I read as a kid, reading had often been replaced.</p>",
        "<p>在我小时候读的科幻小说里，阅读往往已被更高效的知识获取方式所取代。</p>",
        "<p>That sort of thing is unlikely to happen anytime soon in practice.</p>",
        "<p>这类事情短期内不太可能真正发生。</p>",
        "<blockquote><p>Reading teaches you how to write clearly and think deeply.</p>",
        "<p>阅读教会你如何清晰地写作和深入地思考。</p></blockquote>",
    }, "\n")
    assertTrue(ArticleReader.hasBilingual(pg_html), "sliding-window detects bilingual after lone date <p>")
    local zh_only = ArticleReader.applyDisplayMode(pg_html, "zh")
    assertTrue(zh_only:find("在我小时候读的科幻小说里", 1, true) ~= nil, "zh mode keeps Chinese para")
    assertTrue(zh_only:find("In the science fiction books", 1, true) == nil, "zh mode strips English para after lone date <p>")
    assertTrue(zh_only:find("阅读教会你如何清晰地写作", 1, true) ~= nil, "zh mode keeps Chinese blockquote <p>")
    assertTrue(zh_only:find("Reading teaches you how to write", 1, true) == nil, "zh mode strips English blockquote <p>")
    local en_only = ArticleReader.applyDisplayMode(pg_html, "en")
    assertTrue(en_only:find("In the science fiction books", 1, true) ~= nil, "en mode keeps English para")
    assertTrue(en_only:find("在我小时候读的科幻小说里", 1, true) == nil, "en mode strips Chinese para")

    -- Short headings & English-heavy tech/author translations must also pair cleanly
    local short_html = table.concat({
        "<h3>2.1 Task Construction</h3>",
        "<h3>2.1 任务构建</h3>",
        "<h3>Table of contents</h3>",
        "<h3>目录</h3>",
        "<p>Thanks to Trevor Blackwell, Maria Daniels, Jessica Livingston.</p>",
        "<p>感谢 Trevor Blackwell、Maria Daniels、Jessica Livingston。</p>",
    }, "\n")
    local short_zh = ArticleReader.applyDisplayMode(short_html, "zh")
    assertTrue(short_zh:find("2.1 任务构建", 1, true) ~= nil, "zh mode keeps short heading translation")
    assertTrue(short_zh:find("Task Construction", 1, true) == nil, "zh mode strips short English heading")
    assertTrue(short_zh:find("目录", 1, true) ~= nil, "zh mode keeps 2-char Chinese heading")
    assertTrue(short_zh:find("Table of contents", 1, true) == nil, "zh mode strips short English TOC heading")
    assertTrue(short_zh:find("感谢 Trevor Blackwell", 1, true) ~= nil, "zh mode keeps English-heavy Chinese sentence")
    assertTrue(short_zh:find("Thanks to Trevor Blackwell", 1, true) == nil, "zh mode strips English author credit")

    -- Offline reading progress monotonic bucketing & batch flush
    local pst = { pending_progress = {}, pending_read = {}, pending_unread = {}, pending_star = {}, pending_skip = {} }
    Store.recordProgress(pst, 501, 30)
    assertEq(pst.pending_progress["501"], 25, "30% buckets to 25")
    Store.recordProgress(pst, 501, 80)
    assertEq(pst.pending_progress["501"], 75, "80% upgrades monotonically to 75")
    Store.recordProgress(pst, 501, 50)
    assertEq(pst.pending_progress["501"], 75, "lower 50% never downgrades 75")
    local flushed_prog = nil
    local ok_fl = Store.flushPending(pst, {
        updateEntriesStatus = function() return {}, nil end,
        toggleBookmark = function() return {}, nil end,
        reportProgress = function(_, items) flushed_prog = items; return { ok = true }, nil end,
    }, {})
    assertTrue(ok_fl, "flushPending with pending_progress succeeds")
    assertTrue(flushed_prog ~= nil and #flushed_prog == 1 and flushed_prog[1].id == 501 and flushed_prog[1].pct == 75, "flushed progress batch")
    assertEq(next(pst.pending_progress), nil, "pending_progress cleared after flush")
end)

test("sync: fail-fast quickCheck aborts immediately without cascading calls when offline", function()
    local st = Store.load()
    local cfg = Config.load()
    local cascade_calls = 0
    local mock_offline_api = {
        quickCheck = function() return nil, "timeout" end,
        fetchFeedCounters = function() cascade_calls = cascade_calls + 1; return nil, "timeout" end,
        fetchUnreadEntries = function() cascade_calls = cascade_calls + 1; return nil, "timeout" end,
        fetchStarredEntries = function() cascade_calls = cascade_calls + 1; return nil, "timeout" end,
        fetchFeeds = function() cascade_calls = cascade_calls + 1; return nil, "timeout" end,
        updateEntriesStatus = function() cascade_calls = cascade_calls + 1; return nil, "timeout" end,
    }
    local ok, err = Store.sync(st, mock_offline_api, cfg)
    assertEq(ok, false, "Store.sync returns false when quickCheck fails")
    assertTrue(tostring(err):find("timeout", 1, true) ~= nil, "returns preflight error message")
    assertEq(cascade_calls, 0, "zero cascading API requests made after failed preflight")
end)

test("sync: incremental sync clears unstarred flags and removes entries read on another device", function()
    local st = {
        last_sync = os.time() - 3600,
        entries = {
            {
                id = 9354, feed_id = 10, feed_title = "运营派", category_title = "产品运营",
                title = "手搓的确幸生活", published_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() - 86400),
                status = "unread", starred = true, tags = {},
            },
            {
                id = 9355, feed_id = 10, feed_title = "运营派", category_title = "产品运营",
                title = "仍未读但已取消收藏", published_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() - 43200),
                status = "unread", starred = true, tags = {},
            },
        },
        feeds = {},
        pending_read = {}, pending_unread = {}, pending_star = {}, pending_skip = {}, pending_progress = {},
        status_overrides = {}, star_overrides = {},
    }
    local cfg = Config.load()
    cfg.sync_days = 10
    cfg.max_sync_entries = 0
    cfg.cache_images_on_sync = false

    -- Server still has 50 older unread items in feed 10 (so lcnt <= scnt),
    -- while 9354 was read+unstarred on iOS Reeder and 9355 was unstarred (still unread).
    local mock_api = {
        quickCheck = function() return { id = 1 }, nil end,
        fetchFeedCounters = function() return { unreads = { ["10"] = 50 } }, nil end,
        fetchUnreadEntries = function() return { entries = {} }, nil end,
        fetchRecentlyRead = function()
            return { entries = { { id = 9354, status = "read" } } }, nil
        end,
        fetchStarredEntries = function() return { entries = {} }, nil end,
        fetchFeeds = function()
            return { { id = 10, title = "运营派", hide_globally = false, category = { id = 1, title = "产品运营" } } }, nil
        end,
    }
    local ok, err = Store.sync(st, mock_api, cfg)
    assertTrue(ok, "incremental sync succeeded: " .. tostring(err))
    local found_9354, found_9355 = nil, nil
    for _, e in ipairs(st.entries) do
        if e.id == 9354 then found_9354 = e end
        if e.id == 9355 then found_9355 = e end
    end
    assertEq(found_9354, nil, "9354 read+unstarred on iOS Reeder removed from Kindle local list")
    assertTrue(found_9355 ~= nil, "9355 still unread remains in Kindle list")
    assertEq(found_9355.starred, false, "9355 unstarred on iOS Reeder has starred cleared to false")
end)

-- Cleanup temp dir
os.execute("rm -rf " .. TMP_DIR)

print(string.format("\nSummary: %d passed, %d failed", passed, failed))
if failed > 0 then
    os.exit(1)
end
