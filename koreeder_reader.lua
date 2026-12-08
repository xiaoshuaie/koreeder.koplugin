-- KO Reeder: Clean Reeder-style Article Reader
-- Renders Miniflux HTML via KOReader's ScrollHtmlWidget with hardware page-turn
-- key support, on-demand server full-text fetch, star/read toggles, and QR link.

local Blitbuffer       = require("ffi/blitbuffer")
local Button           = require("ui/widget/button")
local ButtonDialog     = require("ui/widget/buttondialog")
local Device           = require("device")
local Font             = require("ui/font")
local FrameContainer   = require("ui/widget/container/framecontainer")
local Geom             = require("ui/geometry")
local GestureRange     = require("ui/gesturerange")
local HorizontalGroup  = require("ui/widget/horizontalgroup")
local InfoMessage      = require("ui/widget/infomessage")
local InputContainer   = require("ui/widget/container/inputcontainer")
local LineWidget       = require("ui/widget/linewidget")
local NetworkMgr       = require("ui/network/manager")
local Notification     = require("ui/widget/notification")
local QRMessage        = require("ui/widget/qrmessage")
local Screen           = require("device").screen
local ScrollHtmlWidget = require("ui/widget/scrollhtmlwidget")
local TitleBar         = require("ui/widget/titlebar")
local UIManager        = require("ui/uimanager")
local VerticalGroup    = require("ui/widget/verticalgroup")
local lfs              = require("libs/libkoreader-lfs")
local _                = require("gettext")

local Config   = require("koreeder_config")
local API      = require("koreeder_api")
local Store    = require("koreeder_store")
local ImgCache = require("koreeder_imgcache")

local ArticleReader = InputContainer:extend{
    entries      = nil,
    index        = 1,
    state        = nil,
    resume_view  = nil,
    on_update    = nil,
    on_back_home = nil,
    on_close_all = nil,
}

local function formatShortDate(iso)
    if not iso or iso == "" then return "" end
    local m, d, H, M = iso:match("^%d%d%d%d-(%d%d)-(%d%d)T(%d%d):(%d%d)")
    if m then
        return string.format("%s-%s %s:%s", m, d, H, M)
    end
    return iso:sub(1, 10)
end

local function buildSubtitle(entry)
    local parts = {}
    if entry.feed_title and entry.feed_title ~= "" then
        table.insert(parts, entry.feed_title)
    end
    if entry.author and entry.author ~= "" and entry.author ~= entry.feed_title then
        table.insert(parts, entry.author)
    end
    local dt = formatShortDate(entry.published_at)
    if dt ~= "" then
        table.insert(parts, dt)
    end
    return table.concat(parts, " · ")
end

local function escapeHtml(s)
    local out = (s or "")
        :gsub("&", "&amp;")
        :gsub("<", "&lt;")
        :gsub(">", "&gt;")
        :gsub('"', "&quot;")
    return out
end

local function buildHtml(entry, cfg)
    local body = Store.getEntryContent(entry)
    if not cfg.show_images then
        body = body:gsub("<img[^>]*>", "")
        body = body:gsub("<picture.-</picture>", "")
        body = body:gsub("<figure.-</figure>", "")
    else
        local is_online = NetworkMgr:isOnline()
        body = ImgCache.prepareHtml(body, cfg, {
            allow_network = is_online,
            max_images = 16,
            active_base_url = API.last_active_url,
        })
    end

    -- Show full title at top of page 1 if long enough to be truncated in TitleBar
    local title_block = ""
    if entry.title and #entry.title > 42 then
        title_block = "<h1>" .. escapeHtml(entry.title) .. "</h1><hr/>"
    end

    return table.concat({
        "<html><body>",
        title_block,
        "<div class='content'>", body, "</div>",
        "</body></html>",
    })
end

local FONT_PRESETS = {
    { id = "default", label = "Default",          css = "serif" },
    { id = "wenkai",  label = "LXGW WenKai",      css = '"LXGW WenKai", "LXGW WenKai Medium", serif' },
    { id = "serifcn", label = "Source Han Serif", css = '"Source Han Serif CN", "Noto Serif CJK SC", serif' },
    { id = "sans",    label = "Sans",             css = "sans-serif" },
}

local function getFontCss(font_id)
    for _, p in ipairs(FONT_PRESETS) do
        if p.id == font_id then return p.css end
    end
    return "serif"
end

local function buildCss(cfg)
    local fs = tonumber(cfg.reader_font_size) or 22
    local lh = tonumber(cfg.reader_line_height) or 1.55
    local ff = getFontCss(cfg.reader_font_family)
    return string.format([[
        @page { margin: 0; }
        body {
            font-family: %s;
            font-size: %dpx;
            line-height: %.2f;
            margin: 0;
            padding: 0 8px 16px 8px;
            color: #000;
        }
        h1 {
            font-size: 1.35em;
            line-height: 1.3;
            margin: 0.2em 0 0.4em 0;
        }
        .meta {
            font-size: 0.78em;
            color: #444;
            margin-bottom: 0.6em;
        }
        hr {
            border: 0;
            border-top: 1px solid #999;
            margin: 0.5em 0 0.8em 0;
        }
        p {
            margin: 0.65em 0;
            text-align: justify;
        }
        img {
            max-width: 100%%;
            height: auto;
            display: block;
            margin: 0.6em auto;
        }
        pre, code {
            font-size: 0.85em;
            background: #eee;
        }
        blockquote {
            margin: 0.6em 0;
            padding-left: 0.8em;
            border-left: 3px solid #666;
            color: #333;
        }
        a {
            color: #000;
            text-decoration: underline;
        }
    ]], ff, fs, lh)
end

function ArticleReader:init()
    self.cfg = Config.load()
    self.dimen = Geom:new{
        x = 0, y = 0,
        w = Screen:getWidth(),
        h = Screen:getHeight(),
    }

    if Device:hasKeys() then
        self.key_events = {
            NextPage = { { "RPgFwd", "LPgFwd", "Right" } },
            PrevPage = { { "RPgBack", "LPgBack", "Left" } },
            Close    = { { "Back" } },
        }
    end

    self.ges_events = {
        Swipe = {
            GestureRange:new{
                ges = "swipe",
                range = self.dimen,
            },
        },
    }

    self:_openCurrent()
end

function ArticleReader:_currentEntry()
    if not self.entries or #self.entries == 0 then return nil end
    return self.entries[self.index]
end

function ArticleReader:_openCurrent()
    local entry = self:_currentEntry()
    if not entry then
        UIManager:close(self)
        return
    end

    if self.cfg.mark_read_on_open and entry.status ~= "read" then
        Store.setEntryStatus(self.state, entry.id, "read")
        if self.on_update then self.on_update() end
    end

    self:_buildLayout()
    UIManager:setDirty(self, "full")
end

function ArticleReader:_buildLayout(restore_ratio)
    local entry = self:_currentEntry()
    local w = Screen:getWidth()
    local h = Screen:getHeight()
    local pad = Screen:scaleBySize(12)

    local title_bar = TitleBar:new{
        width = w,
        title = entry.title or _("Article"),
        subtitle = buildSubtitle(entry),
        title_shrink_font_to_fit = true,
        subtitle_truncate_left = false,
        left_icon = "appbar.menu",
        left_icon_tap_callback = function()
            self:showArticleMenu()
        end,
        close_callback = function()
            self:onClose()
        end,
    }
    self.title_bar = title_bar

    local btn_w = math.floor(w / 5)
    local icon_sz = Screen:scaleBySize(26)
    self.star_btn = Button:new{
        icon = entry.starred and "star.full" or "star.empty",
        icon_width = icon_sz,
        icon_height = icon_sz,
        width = btn_w,
        bordersize = 0,
        callback = function() self:toggleStar() end,
    }
    local footer_buttons = HorizontalGroup:new{
        align = "center",
        Button:new{
            icon = "chevron.left",
            icon_width = icon_sz,
            icon_height = icon_sz,
            width = btn_w,
            bordersize = 0,
            enabled = self.index > 1,
            callback = function() self:goPrevArticle() end,
        },
        self.star_btn,
        Button:new{
            icon = "appbar.textsize",
            icon_width = icon_sz,
            icon_height = icon_sz,
            width = btn_w,
            bordersize = 0,
            callback = function() self:showTypographyDialog() end,
        },
        Button:new{
            icon = "book.opened",
            icon_width = icon_sz,
            icon_height = icon_sz,
            width = btn_w,
            bordersize = 0,
            callback = function() self:openInNativeReader() end,
        },
        Button:new{
            icon = "chevron.right",
            icon_width = icon_sz,
            icon_height = icon_sz,
            width = w - btn_w * 4,
            bordersize = 0,
            enabled = self.index < #self.entries,
            callback = function() self:goNextArticle() end,
        },
    }

    local sep_h = Screen:scaleBySize(1)
    local footer_h = footer_buttons:getSize().h + Screen:scaleBySize(10)
    local html_h = h - title_bar:getHeight() - footer_h - sep_h - pad

    self.html_widget = ScrollHtmlWidget:new{
        html_body = buildHtml(entry, self.cfg),
        css = buildCss(self.cfg),
        html_resource_directory = ImgCache.getCacheDir(),
        default_font_size = tonumber(self.cfg.reader_font_size) or 22,
        width = w - pad * 2,
        height = html_h,
        dialog = self,
    }

    -- Hook ScrollHtmlWidget boundary handlers so side keys, tap, and vertical
    -- swipe all advance cleanly to next/prev article at the top/bottom edge.
    local orig_scroll = self.html_widget.scrollText
    self.html_widget.onScrollDown = function(hw)
        local hb = hw.htmlbox_widget
        if hb and hb.page_count and hb.page_number >= hb.page_count then
            self:goNextArticle()
            return true
        end
        if orig_scroll then orig_scroll(hw, 1) end
        return true
    end
    self.html_widget.onScrollUp = function(hw)
        local hb = hw.htmlbox_widget
        if hb and hb.page_number and hb.page_number <= 1 then
            self:goPrevArticle()
            return true
        end
        if orig_scroll then orig_scroll(hw, -1) end
        return true
    end
    if orig_scroll then
        self.html_widget.scrollText = function(hw, direction)
            if direction > 0 then
                hw:onScrollDown()
            elseif direction < 0 then
                hw:onScrollUp()
            end
        end
    end

    if restore_ratio and restore_ratio > 0 and self.html_widget.scrollToRatio then
        pcall(self.html_widget.scrollToRatio, self.html_widget, restore_ratio)
    end

    self[1] = FrameContainer:new{
        width = w,
        height = h,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            align = "center",
            title_bar,
            FrameContainer:new{
                bordersize = 0,
                padding_left = pad,
                padding_right = pad,
                padding_top = math.floor(pad / 2),
                padding_bottom = math.floor(pad / 2),
                self.html_widget,
            },
            LineWidget:new{
                dimen = Geom:new{ w = w, h = sep_h },
                background = Blitbuffer.COLOR_GRAY,
            },
            FrameContainer:new{
                bordersize = 0,
                padding_top = Screen:scaleBySize(4),
                padding_bottom = Screen:scaleBySize(4),
                footer_buttons,
            },
        },
    }
end

function ArticleReader:onScrollDown()
    return self:onNextPage()
end

function ArticleReader:onScrollUp()
    return self:onPrevPage()
end

function ArticleReader:onNextPage()
    if self.html_widget and self.html_widget.onScrollDown then
        return self.html_widget:onScrollDown()
    end
    self:goNextArticle()
    return true
end

function ArticleReader:onPrevPage()
    if self.html_widget and self.html_widget.onScrollUp then
        return self.html_widget:onScrollUp()
    end
    self:goPrevArticle()
    return true
end

function ArticleReader:onSwipe(_, ges)
    if ges.direction == "west" then
        self:goNextArticle()
        return true
    elseif ges.direction == "east" then
        self:goPrevArticle()
        return true
    elseif ges.direction == "north" then
        return self:onNextPage()
    elseif ges.direction == "south" then
        return self:onPrevPage()
    end
    return false
end

function ArticleReader:goNextArticle()
    if self.index < #self.entries then
        self.index = self.index + 1
        self:_openCurrent()
    else
        UIManager:show(Notification:new{ text = _("Already at last article") })
    end
end

function ArticleReader:goPrevArticle()
    if self.index > 1 then
        self.index = self.index - 1
        self:_openCurrent()
    else
        UIManager:show(Notification:new{ text = _("Already at first article") })
    end
end

function ArticleReader:_currentScrollRatio()
    if self.html_widget and self.html_widget.getCurrentRatio then
        local ok, r = pcall(self.html_widget.getCurrentRatio, self.html_widget)
        if ok and type(r) == "number" then return r end
    end
    return 0
end

-- Silently push queued read/star mutations if Wi-Fi is ALREADY online
-- (never wakes Wi-Fi when offline, keeps iPhone Reeder & Miniflux in sync immediately).
function ArticleReader:_flushIfOnline()
    if not self.state or Store.countPending(self.state) == 0 then return end
    if not NetworkMgr:isOnline() then return end
    if not Config.isConfigured(self.cfg) then return end
    local ok = pcall(Store.flushPending, self.state, API, self.cfg)
    if ok and self.on_update then
        self.on_update()
    end
end

function ArticleReader:toggleStar()
    local entry = self:_currentEntry()
    if not entry then return end
    local starred = Store.toggleEntryStar(self.state, entry.id)
    if self.on_update then self.on_update() end
    -- Update star icon in place without resetting reading scroll position!
    if self.star_btn and self.star_btn.setIcon then
        self.star_btn:setIcon(starred and "star.full" or "star.empty", self.star_btn.width)
        UIManager:setDirty(self, "ui")
    else
        local ratio = self:_currentScrollRatio()
        self:_buildLayout(ratio)
        UIManager:setDirty(self, "ui")
    end
    local synced = false
    if NetworkMgr:isOnline() and Config.isConfigured(self.cfg) then
        local ok, flush_ok = pcall(Store.flushPending, self.state, API, self.cfg)
        synced = ok and flush_ok
        if synced and self.on_update then self.on_update() end
    end
    UIManager:show(Notification:new{
        text = starred
            and (synced and _("Starred (synced)") or _("Starred (will sync)"))
            or  (synced and _("Unstarred (synced)") or _("Unstarred (will sync)")),
    })
end

function ArticleReader:toggleRead()
    local entry = self:_currentEntry()
    if not entry then return end
    local next_status = (entry.status == "read") and "unread" or "read"
    Store.setEntryStatus(self.state, entry.id, next_status)
    self:_flushIfOnline()
    if self.on_update then self.on_update() end
    UIManager:show(Notification:new{
        text = (next_status == "read") and _("Marked read") or _("Marked unread"),
    })
end

function ArticleReader:fetchFullText()
    local entry = self:_currentEntry()
    if not entry then return end
    NetworkMgr:runWhenOnline(function()
        local msg = InfoMessage:new{ text = _("Fetching full text from Miniflux…") }
        UIManager:show(msg)
        UIManager:forceRePaint()
        local res, err = API.fetchOriginalContent(self.cfg, entry.id)
        UIManager:close(msg)
        if res and res.content and res.content ~= "" then
            Store.updateEntryContent(self.state, entry.id, res.content)
            self:_buildLayout()
            UIManager:setDirty(self, "full")
        else
            UIManager:show(InfoMessage:new{
                text = _("Full-text fetch failed:\n") .. tostring(err or "empty content"),
                timeout = 3,
            })
        end
    end)
end

function ArticleReader:showArticleMenu()
    local entry = self:_currentEntry()
    if not entry then return end
    local w = Screen:getWidth()
    local dialog
    dialog = ButtonDialog:new{
        title = entry.feed_title or _("Article"),
        buttons = {
            {
                {
                    text = _("Back to Folders"),
                    callback = function()
                        UIManager:close(dialog)
                        self:_flushIfOnline()
                        if self.on_back_home then
                            self.on_back_home()
                        else
                            UIManager:close(self)
                        end
                    end,
                },
                {
                    text = _("Open in KOReader Reader"),
                    callback = function()
                        UIManager:close(dialog)
                        self:openInNativeReader()
                    end,
                },
            },
            {
                {
                    text = (entry.status == "read") and _("Mark as Unread") or _("Mark as Read"),
                    callback = function()
                        UIManager:close(dialog)
                        self:toggleRead()
                    end,
                },
                {
                    text = entry.starred and _("Unstar") or _("Star"),
                    callback = function()
                        UIManager:close(dialog)
                        self:toggleStar()
                    end,
                },
            },
            {
                {
                    text = _("Fetch Full Text"),
                    callback = function()
                        UIManager:close(dialog)
                        self:fetchFullText()
                    end,
                },
                {
                    text = _("QR Link"),
                    enabled = entry.url ~= nil and entry.url ~= "",
                    callback = function()
                        UIManager:close(dialog)
                        UIManager:show(QRMessage:new{
                            text = entry.url,
                            width = math.floor(w * 0.75),
                        })
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

function ArticleReader:showTypographyDialog()
    local cfg = Config.load()
    self.cfg = cfg
    local fs = tonumber(cfg.reader_font_size) or 22
    local lh = tonumber(cfg.reader_line_height) or 1.55
    local ff = cfg.reader_font_family or "default"

    local dialog
    local function applyAndReopen()
        UIManager:close(dialog)
        local ratio = self:_currentScrollRatio()
        self.cfg = Config.load()
        self:_buildLayout(ratio)
        UIManager:setDirty(self, "ui")
        self:showTypographyDialog()
    end

    local font_row = {}
    for _, preset in ipairs(FONT_PRESETS) do
        local label = (preset.id == ff) and ("[" .. preset.label .. "]") or preset.label
        table.insert(font_row, {
            text = label,
            callback = function()
                Config.set("reader_font_family", preset.id)
                applyAndReopen()
            end,
        })
    end

    dialog = ButtonDialog:new{
        title = _("Typography"),
        buttons = {
            {
                {
                    text = "A-",
                    enabled = fs > 14,
                    callback = function()
                        Config.set("reader_font_size", math.max(14, fs - 2))
                        applyAndReopen()
                    end,
                },
                {
                    text = string.format(_("Size: %d"), fs),
                    enabled = false,
                },
                {
                    text = "A+",
                    enabled = fs < 36,
                    callback = function()
                        Config.set("reader_font_size", math.min(36, fs + 2))
                        applyAndReopen()
                    end,
                },
            },
            {
                {
                    text = _("Tighter"),
                    enabled = lh > 1.25,
                    callback = function()
                        local next_lh = math.max(1.25, math.floor((lh - 0.1) * 100 + 0.5) / 100)
                        Config.set("reader_line_height", next_lh)
                        applyAndReopen()
                    end,
                },
                {
                    text = string.format(_("Line: %.2f"), lh),
                    enabled = false,
                },
                {
                    text = _("Wider"),
                    enabled = lh < 2.05,
                    callback = function()
                        local next_lh = math.min(2.05, math.floor((lh + 0.1) * 100 + 0.5) / 100)
                        Config.set("reader_line_height", next_lh)
                        applyAndReopen()
                    end,
                },
            },
            { font_row[1], font_row[2] },
            { font_row[3], font_row[4] },
            {
                {
                    text = _("Done"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

local function pruneExportedArticles(dir, keep_max)
    keep_max = keep_max or 30
    local files = {}
    for name in lfs.dir(dir) do
        if name:match("%.html$") then
            local path = dir .. "/" .. name
            local attr = lfs.attributes(path)
            if attr and attr.mode == "file" then
                table.insert(files, { path = path, mtime = attr.modification or 0 })
            end
        end
    end
    if #files <= keep_max then return end
    table.sort(files, function(a, b) return a.mtime > b.mtime end)
    for i = keep_max + 1, #files do
        os.remove(files[i].path)
    end
end

-- Export current article to a standalone UTF-8 HTML file and open in KOReader's
-- native crengine ReaderUI (unlocks custom Chinese fonts, offline StarDict
-- dictionaries, highlights, and Assistant AI).
function ArticleReader:openInNativeReader()
    local entry = self:_currentEntry()
    if not entry then return end

    local articles_dir = Config.getBaseDir() .. "/articles"
    lfs.mkdir(articles_dir)
    pcall(pruneExportedArticles, articles_dir, 30)

    local body = Store.getEntryContent(entry)
    if not self.cfg.show_images then
        body = body:gsub("<img[^>]*>", "")
        body = body:gsub("<picture.-</picture>", "")
        body = body:gsub("<figure.-</figure>", "")
    else
        body = ImgCache.prepareHtml(body, self.cfg, {
            allow_network = NetworkMgr:isOnline(),
            max_images = 16,
            active_base_url = API.last_active_url,
        })
        -- Resolve cached images relative to koreeder/articles/ -> koreeder/img_cache/
        body = body:gsub('<img src="([^"]+)"', '<img src="../img_cache/%1"')
    end

    local meta_parts = {}
    if entry.feed_title and entry.feed_title ~= "" then
        table.insert(meta_parts, escapeHtml(entry.feed_title))
    end
    if entry.author and entry.author ~= "" then
        table.insert(meta_parts, escapeHtml(entry.author))
    end
    local dt = formatShortDate(entry.published_at)
    if dt ~= "" then table.insert(meta_parts, dt) end
    if entry.reading_time and entry.reading_time > 0 then
        table.insert(meta_parts, string.format("%d min", entry.reading_time))
    end

    local html = table.concat({
        '<!DOCTYPE html><html><head><meta charset="utf-8"/>',
        "<title>", escapeHtml(entry.title), "</title>",
        "<style>",
        "body { margin: 0; padding: 0; }",
        "h1 { font-size: 1.35em; line-height: 1.3; margin: 0.4em 0; }",
        ".meta { font-size: 0.8em; color: #555; margin-bottom: 0.8em; }",
        "hr { border: 0; border-top: 1px solid #999; margin: 0.6em 0 1em 0; }",
        "img { max-width: 100%; height: auto; display: block; margin: 0.6em auto; }",
        "blockquote { margin: 0.6em 0; padding-left: 0.8em; border-left: 3px solid #666; }",
        "</style></head><body>",
        "<h1>", escapeHtml(entry.title), "</h1>",
        '<div class="meta">', table.concat(meta_parts, " · "), "</div>",
        "<hr/>",
        body,
        "</body></html>",
    })

    local html_path = string.format("%s/article_%s.html", articles_dir, tostring(entry.id or os.time()))
    local f = io.open(html_path, "wb")
    if not f then
        UIManager:show(InfoMessage:new{ text = _("Failed to write temporary HTML file.") })
        return
    end
    f:write(html)
    f:close()

    -- Save current folder/page so returning from native Reader restores exact context
    Config._resume_view = self.resume_view
    self:_flushIfOnline()
    -- Guard against main.lua onCloseDocument() firing while replacing an older article in ReaderUI
    Config._switching_native = true

    if self.on_close_all then
        self.on_close_all()
    else
        UIManager:close(self)
    end

    UIManager:scheduleIn(0.1, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance and ReaderUI.instance.switchDocument then
            ReaderUI.instance:switchDocument(html_path)
        else
            ReaderUI:showReader(html_path)
        end
        UIManager:scheduleIn(0.6, function()
            Config._switching_native = false
        end)
        UIManager:scheduleIn(0.3, function()
            UIManager:show(Notification:new{
                text = _("Tap top edge to exit, or hold top-left → KO Reeder"),
                timeout = 3,
            })
        end)
    end)
end

function ArticleReader:onClose()
    self:_flushIfOnline()
    UIManager:close(self)
    return true
end

return ArticleReader
