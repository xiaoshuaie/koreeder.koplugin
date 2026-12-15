-- KO Reeder: Minimalist Reeder-style Miniflux RSS client for KOReader

local Dispatcher      = require("dispatcher")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager       = require("ui/uimanager")
local _               = require("gettext")

local KOReeder = WidgetContainer:extend{
    name = "koreeder",
    is_doc_only = false,
}

function KOReeder:init()
    self.ui.menu:registerToMainMenu(self)
    self:onDispatcherRegisterActions()
    -- Register in active_widgets so QuickMenu / Dispatcher events ("OpenKOReeder")
    -- still reach KO Reeder even when simpleui homescreen or another overlay is on top.
    if self.ui and self.ui.active_widgets then
        table.insert(self.ui.active_widgets, self)
    end

    -- Wrap ReaderStatus:onEndOfBook so KO Reeder intercepts EndOfBook BEFORE
    -- KOReader's built-in "End of document" popup — ONLY when viewing a KO Reeder
    -- exported article; normal books pass through completely untouched.
    if self.ui and self.ui.status and self.ui.status.onEndOfBook
        and not self.ui.status._koreeder_wrapped then
        local orig_end_of_book = self.ui.status.onEndOfBook
        self.ui.status._koreeder_wrapped = true
        self.ui.status.onEndOfBook = function(status_self, ...)
            if self:_isViewingNativeArticle() then
                local handled = self:onEndOfBook()
                if handled then return true end
            end
            return orig_end_of_book(status_self, ...)
        end
    end

    -- Register offline QR plain-text share on Native Reader highlight dialog
    if self.ui and self.ui.highlight and self.ui.highlight.addToHighlightDialog then
        self.ui.highlight:addToHighlightDialog("99_koreeder_qr_share", function(this)
            local T = require("koreeder_i18n").t
            return {
                text = T("QR Share"),
                enabled = this.selected_text ~= nil and (this.selected_text.text or "") ~= "",
                callback = function()
                    local QRMessage = require("ui/widget/qrmessage")
                    local Screen = require("device").screen
                    local txt = (this.selected_text and this.selected_text.text) or ""
                    txt = txt:gsub("https?://%S+", ""):gsub("^%s+", ""):gsub("%s+$", "")
                    this:onClose()
                    if txt ~= "" then
                        UIManager:show(QRMessage:new{
                            text = txt,
                            width = math.floor(Screen:getWidth() * 0.78),
                        })
                    end
                end,
            }
        end)
    end
end

function KOReeder:onDispatcherRegisterActions()
    Dispatcher:registerAction("open_koreeder", {
        category = "none",
        event = "OpenKOReeder",
        title = _("KO Reeder (Miniflux)"),
        general = true,
    })
    Dispatcher:registerAction("koreeder_next_article", {
        category = "none",
        event = "KOReederNextArticle",
        title = _("KO Reeder: Next Article"),
        reader = true,
    })
    Dispatcher:registerAction("koreeder_prev_article", {
        category = "none",
        event = "KOReederPrevArticle",
        title = _("KO Reeder: Prev Article"),
        reader = true,
    })
    Dispatcher:registerAction("koreeder_toggle_bilingual", {
        category = "none",
        event = "KOReederToggleBilingual",
        title = _("KO Reeder: Toggle Bilingual"),
        reader = true,
    })
end

function KOReeder:_isViewingNativeArticle()
    local doc = self.ui and self.ui.document
    local file = doc and doc.file
    if type(file) ~= "string" then return false end
    return file:match("/koreeder/articles/article_[^/]+%.html$") ~= nil
end

function KOReeder:_stepNativeArticle(delta)
    local Config = require("koreeder_config")
    local session = Config._native_session
    if not session or not session.entries then return false end
    local target = (session.index or 1) + delta
    local Notification = require("ui/widget/notification")
    local T = require("koreeder_i18n").t
    if target < 1 then
        UIManager:show(Notification:new{ text = T("First article") })
        return true
    end
    if target > #session.entries then
        UIManager:show(Notification:new{ text = T("Last article") })
        return true
    end
    local ArticleReader = require("koreeder_reader")
    ArticleReader.openEntryInNativeReader(session.entries[target], {
        entries     = session.entries,
        index       = target,
        state       = session.state,
        resume_view = session.resume_view,
        show_hint   = false,
    })
    return true
end

function KOReeder:onKOReederNextArticle()
    if not self:_isViewingNativeArticle() then return false end
    self._native_end_ts = nil
    return self:_stepNativeArticle(1)
end

function KOReeder:onKOReederPrevArticle()
    if not self:_isViewingNativeArticle() then return false end
    self._native_end_ts = nil
    return self:_stepNativeArticle(-1)
end

function KOReeder:_applyBilingualModeInNative(mode)
    local Config = require("koreeder_config")
    local ArticleReader = require("koreeder_reader")
    local Notification = require("ui/widget/notification")
    local T = require("koreeder_i18n").t
    Config.set("bilingual_mode", mode)

    if self:_isViewingNativeArticle() then
        local session = Config._native_session
        local entry = session and session.entries and session.entries[session.index]
        if entry then
            local cfg = Config.load()
            local ok_r, ReaderUI = pcall(require, "apps/reader/readerui")
            if ok_r and ReaderUI and ReaderUI.instance and ReaderUI.instance.reloadDocument then
                -- Safe in-place reload: rewrite HTML AFTER crengine closes the open file handle!
                Config._switching_native = true
                ReaderUI.instance:reloadDocument(function()
                    ArticleReader.exportEntryToHtml(entry, cfg)
                end, true, function()
                    Config._switching_native = false
                end)
            else
                ArticleReader.openEntryInNativeReader(entry, {
                    entries     = session.entries,
                    index       = session.index,
                    state       = session.state,
                    resume_view = session.resume_view,
                    show_hint   = false,
                })
            end
        end
    end

    UIManager:show(Notification:new{
        text = T("Display: ") .. ArticleReader.bilingualModeLabel(mode),
        timeout = 2,
    })
    return true
end

function KOReeder:onKOReederToggleBilingual()
    local ButtonDialog = require("ui/widget/buttondialog")
    local Config = require("koreeder_config")
    local T = require("koreeder_i18n").t
    local cur = Config.load().bilingual_mode or "both"
    local dialog
    local function pick(mode)
        UIManager:close(dialog)
        self:_applyBilingualModeInNative(mode)
    end
    dialog = ButtonDialog:new{
        title = T("Display Mode"),
        buttons = {
            {
                {
                    text = (cur == "both" and "✓ " or "") .. T("Bilingual"),
                    callback = function() pick("both") end,
                },
                {
                    text = (cur == "zh" and "✓ " or "") .. T("Chinese Only"),
                    callback = function() pick("zh") end,
                },
            },
            {
                {
                    text = (cur == "en" and "✓ " or "") .. T("Original Only"),
                    callback = function() pick("en") end,
                },
                {
                    text = (cur == "digest" and "✓ " or "") .. T("Digest"),
                    callback = function() pick("digest") end,
                },
            },
            {
                {
                    text = T("Cancel"),
                    callback = function() UIManager:close(dialog) end,
                },
            },
        },
    }
    UIManager:show(dialog)
    return true
end

-- When reading a KO Reeder article in KOReader's native ReaderUI, require 2
-- Next-Page presses at the end of the article to seamlessly advance to the
-- next RSS article (suppresses KOReader's default End-of-Book popup).
function KOReeder:onPageUpdate(pageno)
    if not self:_isViewingNativeArticle() then return false end
    local Config = require("koreeder_config")
    local Store = require("koreeder_store")
    local session = Config._native_session
    if session and session.state and session.entries and session.index then
        local entry = session.entries[session.index]
        if entry and entry.id then
            local total = (self.ui and self.ui.document and self.ui.document.getPageCount and self.ui.document:getPageCount()) or 1
            local cur = tonumber(pageno) or 1
            local pct = (total <= 1 or cur >= total) and 100 or math.floor((cur / total) * 100 + 0.5)
            pcall(Store.recordProgress, session.state, entry.id, pct)
        end
    end
    return false
end

function KOReeder:onEndOfBook()
    if not self:_isViewingNativeArticle() then return false end
    local Config = require("koreeder_config")
    local Store = require("koreeder_store")
    local session = Config._native_session
    if not session or not session.entries then return false end
    if session.state and session.index and session.entries[session.index] then
        pcall(Store.recordProgress, session.state, session.entries[session.index].id, 100)
    end
    if Config.shouldDebouncePageTurn(self) then return true end

    local Notification = require("ui/widget/notification")
    local T = require("koreeder_i18n").t
    if (session.index or 1) >= #session.entries then
        self._native_end_ts = nil
        UIManager:show(Notification:new{ text = T("Last article") })
        return true
    end

    local now = Config.nowSec()
    local win = Config.END_CONFIRM_WINDOW_SEC or 4.0
    if self._native_end_ts and (now - self._native_end_ts) >= 0 and (now - self._native_end_ts) <= win then
        self._native_end_ts = nil
        return self:_stepNativeArticle(1)
    end

    self._native_end_ts = now
    UIManager:show(Notification:new{
        text = T("End of article · Press again for next"),
        timeout = 2,
    })
    return true
end

function KOReeder.closeAllInstances()
    local Config = require("koreeder_config")
    local stack = Config._open_stack
    if stack then
        for i = #stack, 1, -1 do
            UIManager:close(stack[i])
        end
    end
    Config._open_stack = {}
end

function KOReeder:onExit()
    local Config = require("koreeder_config")
    KOReeder.closeAllInstances()
    Config._resume_view = nil
    Config._native_session = nil
    return false
end

function KOReeder:onShowHomescreen()
    KOReeder.closeAllInstances()
    return false
end

function KOReeder:onOpenKOReeder()
    -- Defer closing/showing windows to nextTick so we NEVER mutate
    -- UIManager._window_stack while UIManager:sendEvent is iterating it.
    UIManager:nextTick(function()
        local Config = require("koreeder_config")
        local ReederHome = require("koreeder_home")

        KOReeder.closeAllInstances()

        local home = ReederHome:new{}
        Config._open_stack = { home }
        UIManager:show(home)

        local resume = Config._resume_view
        if resume then
            Config._resume_view = nil
            home:openList(resume.mode, {
                category_title = resume.category_title,
                feed_id        = resume.feed_id,
                feed_title     = resume.feed_title,
                page           = resume.page,
            })
        end
    end)
    return true
end

function KOReeder:addToMainMenu(menu_items)
    menu_items.koreeder = {
        text = _("KO Reeder"),
        sorting_hint = "search",
        callback = function()
            self:onOpenKOReeder()
        end,
    }
    menu_items.koreeder_bilingual = {
        text_func = function()
            local Config = require("koreeder_config")
            local ArticleReader = require("koreeder_reader")
            local T = require("koreeder_i18n").t
            return T("Display: ") .. ArticleReader.bilingualModeLabel(Config.load().bilingual_mode)
        end,
        sorting_hint = "search",
        enabled_func = function()
            return self:_isViewingNativeArticle()
        end,
        callback = function()
            self:onKOReederToggleBilingual()
        end,
    }
end

return KOReeder
