-- KO Reeder: Clean Reeder-style Article Reader
-- Renders Miniflux HTML via KOReader's ScrollHtmlWidget with hardware page-turn
-- key support, on-demand server full-text fetch, star/read toggles, and QR link.

local Blitbuffer       = require("ffi/blitbuffer")
local Button           = require("ui/widget/button")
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
local _                = require("gettext")

local Config   = require("koreeder_config")
local API      = require("koreeder_api")
local Store    = require("koreeder_store")
local ImgCache = require("koreeder_imgcache")

local ArticleReader = InputContainer:extend{
    entries = nil,
    index   = 1,
    state   = nil,
    on_update = nil,
}

local function formatDate(iso)
    if not iso or iso == "" then return "" end
    local y, m, d, H, M = iso:match("^(%d%d%d%d)-(%d%d)-(%d%d)T(%d%d):(%d%d)")
    if y then
        return string.format("%s-%s-%s %s:%s", y, m, d, H, M)
    end
    return iso:sub(1, 10)
end

local function escapeHtml(s)
    return (s or "")
        :gsub("&", "&amp;")
        :gsub("<", "&lt;")
        :gsub(">", "&gt;")
        :gsub('"', "&quot;")
end

local function buildHtml(entry, cfg)
    local body = entry.content or ""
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

    local meta_parts = {}
    if entry.feed_title and entry.feed_title ~= "" then
        table.insert(meta_parts, escapeHtml(entry.feed_title))
    end
    if entry.author and entry.author ~= "" then
        table.insert(meta_parts, escapeHtml(entry.author))
    end
    local dt = formatDate(entry.published_at)
    if dt ~= "" then
        table.insert(meta_parts, dt)
    end
    if entry.reading_time and entry.reading_time > 0 then
        table.insert(meta_parts, string.format("%d min", entry.reading_time))
    end

    return table.concat({
        "<html><body>",
        "<h1>", escapeHtml(entry.title), "</h1>",
        "<div class='meta'>", table.concat(meta_parts, " · "), "</div>",
        "<hr/>",
        "<div class='content'>", body, "</div>",
        "</body></html>",
    })
end

local function buildCss(cfg)
    local fs = tonumber(cfg.reader_font_size) or 22
    return string.format([[
        @page { margin: 0; }
        body {
            font-size: %dpx;
            line-height: 1.55;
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
    ]], fs)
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

function ArticleReader:_buildLayout()
    local entry = self:_currentEntry()
    local w = Screen:getWidth()
    local h = Screen:getHeight()
    local pad = Screen:scaleBySize(12)

    local title_bar = TitleBar:new{
        width = w,
        title = entry.feed_title or _("Article"),
        subtitle = string.format("%d / %d", self.index, #self.entries),
        title_shrink_font_to_fit = true,
        close_callback = function()
            UIManager:close(self)
        end,
    }

    local btn_w = math.floor(w / 6)
    local footer_buttons = HorizontalGroup:new{
        Button:new{
            text = "‹ " .. _("Prev"),
            width = btn_w,
            bordersize = 0,
            enabled = self.index > 1,
            callback = function() self:goPrevArticle() end,
        },
        Button:new{
            text = entry.starred and "★" or "☆",
            width = btn_w,
            bordersize = 0,
            callback = function() self:toggleStar() end,
        },
        Button:new{
            text = (entry.status == "read") and _("Unread") or _("Read"),
            width = btn_w,
            bordersize = 0,
            callback = function() self:toggleRead() end,
        },
        Button:new{
            text = _("Full"),
            width = btn_w,
            bordersize = 0,
            callback = function() self:fetchFullText() end,
        },
        Button:new{
            text = "QR",
            width = btn_w,
            bordersize = 0,
            enabled = entry.url ~= nil and entry.url ~= "",
            callback = function()
                UIManager:show(QRMessage:new{
                    text = entry.url,
                    width = math.floor(w * 0.75),
                })
            end,
        },
        Button:new{
            text = _("Next") .. " ›",
            width = w - btn_w * 5,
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

function ArticleReader:onNextPage()
    if self.html_widget then
        if self.html_widget.scrollText then
            self.html_widget:scrollText(1)
        elseif self.html_widget.scrollDown then
            self.html_widget:scrollDown()
        end
    end
    return true
end

function ArticleReader:onPrevPage()
    if self.html_widget then
        if self.html_widget.scrollText then
            self.html_widget:scrollText(-1)
        elseif self.html_widget.scrollUp then
            self.html_widget:scrollUp()
        end
    end
    return true
end

function ArticleReader:onSwipe(_, ges)
    if ges.direction == "west" then
        self:goNextArticle()
        return true
    elseif ges.direction == "east" then
        self:goPrevArticle()
        return true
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

function ArticleReader:toggleStar()
    local entry = self:_currentEntry()
    if not entry then return end
    local starred = Store.toggleEntryStar(self.state, entry.id)
    if self.on_update then self.on_update() end
    self:_buildLayout()
    UIManager:setDirty(self, "ui")
    UIManager:show(Notification:new{
        text = starred and _("Starred (will sync)") or _("Unstarred (will sync)"),
    })
end

function ArticleReader:toggleRead()
    local entry = self:_currentEntry()
    if not entry then return end
    local next_status = (entry.status == "read") and "unread" or "read"
    Store.setEntryStatus(self.state, entry.id, next_status)
    if self.on_update then self.on_update() end
    self:_buildLayout()
    UIManager:setDirty(self, "ui")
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

function ArticleReader:onClose()
    UIManager:close(self)
    return true
end

return ArticleReader
