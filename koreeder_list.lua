-- KO Reeder: Reeder-style Minimalist Paginated Feed List
-- Text-first e-ink layout, zero thumbnail overhead, offline-first cache,
-- smart Wi-Fi sync via NetworkMgr:runWhenOnline, and Kindle Voyage key support.

local Blitbuffer      = require("ffi/blitbuffer")
local Button          = require("ui/widget/button")
local ButtonDialog    = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device          = require("device")
local Font            = require("ui/font")
local FrameContainer  = require("ui/widget/container/framecontainer")
local Geom            = require("ui/geometry")
local GestureRange    = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InfoMessage     = require("ui/widget/infomessage")
local InputContainer  = require("ui/widget/container/inputcontainer")
local LineWidget      = require("ui/widget/linewidget")
local Menu            = require("ui/widget/menu")
local NetworkMgr      = require("ui/network/manager")
local Notification    = require("ui/widget/notification")
local Screen          = require("device").screen
local TextBoxWidget   = require("ui/widget/textboxwidget")
local TextWidget      = require("ui/widget/textwidget")
local TitleBar        = require("ui/widget/titlebar")
local UIManager       = require("ui/uimanager")
local VerticalGroup   = require("ui/widget/verticalgroup")
local VerticalSpan    = require("ui/widget/verticalspan")

local Config        = require("koreeder_config")
local API           = require("koreeder_api")
local Store         = require("koreeder_store")
local ArticleReader = require("koreeder_reader")
local SettingsUI    = require("koreeder_settings_ui")
local T             = require("koreeder_i18n").t

-- Individual tappable article row
local ArticleRow = InputContainer:extend{
    entry        = nil,
    show_excerpt = true,
    select_mode  = false,
    selected     = false,
    width        = nil,
    height       = nil,
    on_tap       = nil,
    on_hold      = nil,
}

local function shortDate(iso)
    if not iso or iso == "" then return "" end
    local m, d, H, M = iso:match("^%d%d%d%d-(%d%d)-(%d%d)T(%d%d):(%d%d)")
    if m then return string.format("%s-%s %s:%s", m, d, H, M) end
    return iso:sub(1, 10)
end

function ArticleRow:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.ges_events = {
        Tap = {
            GestureRange:new{
                ges = "tap",
                range = function() return self.dimen end,
            },
        },
        Hold = {
            GestureRange:new{
                ges = "hold",
                range = function() return self.dimen end,
            },
        },
    }

    local is_unread = (self.entry.status ~= "read")
    local pad_x = Screen:scaleBySize(14)
    local pad_y = Screen:scaleBySize(8)
    local inner_w = self.width - pad_x * 2

    local title_face = is_unread and Font:getFace("smallinfofontbold", 19)
                                  or Font:getFace("smallinfofont", 18)
    local title_fg   = is_unread and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY_5

    local excerpt_text = ""
    if self.show_excerpt then
        excerpt_text = self.entry.excerpt
        if not excerpt_text or excerpt_text == "" then
            excerpt_text = Store.makeExcerpt(self.entry.content, 180)
            self.entry.excerpt = excerpt_text
        end
    end
    local has_excerpt = self.show_excerpt and excerpt_text ~= ""

    local title_max_h = math.floor(self.height * (has_excerpt and 0.44 or 0.58))
    local title_prefix = ""
    if self.select_mode then
        title_prefix = self.selected and "☑ " or "☐ "
    end
    local title_widget = TextBoxWidget:new{
        text = title_prefix .. (self.entry.title or "(Untitled)"),
        face = title_face,
        fgcolor = title_fg,
        width = inner_w,
        height = title_max_h,
        height_overflow_show_ellipsis = true,
    }

    local meta_parts = {}
    if self.entry.feed_title and self.entry.feed_title ~= "" then
        table.insert(meta_parts, self.entry.feed_title)
    end
    local dt = shortDate(self.entry.published_at)
    if dt ~= "" then
        table.insert(meta_parts, dt)
    end
    if self.entry.starred then
        table.insert(meta_parts, "★")
    end
    local meta_str = table.concat(meta_parts, " · ")
    local meta_widget = TextWidget:new{
        text = meta_str,
        face = Font:getFace("xx_smallinfofont", 13),
        fgcolor = Blitbuffer.COLOR_GRAY_5,
        max_width = inner_w,
    }

    local content_group = VerticalGroup:new{
        align = "left",
        title_widget,
    }
    if has_excerpt then
        table.insert(content_group, VerticalSpan:new{ width = Screen:scaleBySize(3) })
        table.insert(content_group, TextWidget:new{
            text = excerpt_text,
            face = Font:getFace("xx_smallinfofont", 15),
            fgcolor = is_unread and Blitbuffer.COLOR_GRAY_3 or Blitbuffer.COLOR_GRAY_5,
            max_width = inner_w,
        })
    end
    table.insert(content_group, VerticalSpan:new{ width = Screen:scaleBySize(4) })
    table.insert(content_group, meta_widget)

    self[1] = FrameContainer:new{
        width = self.width,
        height = self.height,
        bordersize = 0,
        padding_left = pad_x,
        padding_right = pad_x,
        padding_top = pad_y,
        padding_bottom = pad_y,
        background = Blitbuffer.COLOR_WHITE,
        content_group,
    }
end

function ArticleRow:paintTo(bb, x, y)
    self.dimen.x = x
    self.dimen.y = y
    self[1]:paintTo(bb, x, y)
end

function ArticleRow:onTap()
    if self.on_tap then self.on_tap(self.entry) end
    return true
end

function ArticleRow:onHold()
    if self.on_hold then self.on_hold(self.entry) end
    return true
end

-- Main Reeder Article List Screen
local FeedList = InputContainer:extend{
    filter_mode           = "unread", -- "unread" | "starred" | "all" | "category" | "feed"
    unread_only           = nil,      -- nil = auto by filter_mode; true = ● unread only; false = ○ all
    select_mode           = false,    -- multi-page batch selection mode
    selected_ids          = nil,      -- map: [entry.id] = true (persists across pages!)
    filter_category_title = nil,
    filter_feed_id        = nil,
    filter_feed_title     = nil,
    state                 = nil,      -- optional shared state from Home
    on_update             = nil,      -- callback when read/star/sync mutates state
    on_close_all          = nil,      -- callback to dismiss all KO Reeder overlays
    on_back_home          = nil,      -- callback to jump directly back to Home
    page                  = 1,
}

function FeedList:init()
    self.cfg = Config.load()
    self.state = self.state or Store.load()
    self.selected_ids = {}
    if self.unread_only == nil then
        self.unread_only = (self.filter_mode == "unread" or self.filter_mode == "category")
    end
    self.dimen = Geom:new{
        x = 0, y = 0,
        w = Screen:getWidth(),
        h = Screen:getHeight(),
    }

    if Device:hasKeys() then
        local group = Device.input and Device.input.group
        self.key_events = {
            NextPage = group and { { group.PgFwd }, { "Right" } } or { { "RPgFwd" }, { "LPgFwd" }, { "Right" } },
            PrevPage = group and { { group.PgBack }, { "Left" } } or { { "RPgBack" }, { "LPgBack" }, { "Left" } },
            Close    = group and { { group.Back } } or { { "Back" } },
        }
    end

    self.ges_events = {
        Swipe = {
            GestureRange:new{ ges = "swipe", range = self.dimen },
        },
    }

    self:_refreshView()

    -- First-run helper: open server settings if unconfigured
    if not Config.isConfigured(self.cfg) then
        UIManager:nextTick(function()
            SettingsUI.showServerDialog(function(new_cfg)
                self.cfg = new_cfg
                self:syncNow()
            end)
        end)
    end
end

function FeedList:_notifyParent()
    if self.on_update then
        self.on_update()
    end
end

function FeedList:_getFilteredEntries()
    local out = {}
    for _, e in ipairs(self.state.entries or {}) do
        local match_scope = true
        if self.filter_mode == "starred" then
            match_scope = (e.starred == true)
        elseif self.filter_mode == "category" then
            local cat = (e.category_title and e.category_title ~= "") and e.category_title or "Uncategorized"
            match_scope = (cat == self.filter_category_title)
        elseif self.filter_mode == "feed" then
            match_scope = (e.feed_id == self.filter_feed_id)
        end
        if match_scope then
            if (not self.unread_only) or (e.status ~= "read") then
                table.insert(out, e)
            end
        end
    end
    return out
end

function FeedList:toggleUnreadOnly()
    self.unread_only = not self.unread_only
    self.page = 1
    self:_refreshView()
end

function FeedList:_getTitle()
    if self.filter_mode == "unread" then
        return self.unread_only and T("Unread") or T("All")
    elseif self.filter_mode == "starred" then
        return T("Starred")
    elseif self.filter_mode == "all" then
        return self.unread_only and T("Unread") or T("All")
    elseif self.filter_mode == "category" then
        return self.filter_category_title or T("Folder")
    elseif self.filter_mode == "feed" then
        return self.filter_feed_title or T("Feed")
    end
    return "KO Reeder"
end

function FeedList:_countSelected()
    local n = 0
    for _, v in pairs(self.selected_ids or {}) do
        if v then n = n + 1 end
    end
    return n
end

function FeedList:enterSelectMode()
    self.select_mode = true
    self.selected_ids = self.selected_ids or {}
    self:_refreshView()
end

function FeedList:exitSelectMode()
    self.select_mode = false
    self.selected_ids = {}
    self:_refreshView()
end

function FeedList:toggleSelectEntry(entry_id)
    self.selected_ids = self.selected_ids or {}
    if self.selected_ids[entry_id] then
        self.selected_ids[entry_id] = nil
    else
        self.selected_ids[entry_id] = true
    end
    self:_refreshView()
end

function FeedList:toggleSelectCurrentPage()
    local items_per_page = tonumber(self.cfg.items_per_page) or 6
    local filtered = self:_getFilteredEntries()
    local start_idx = (self.page - 1) * items_per_page + 1
    local end_idx = math.min(#filtered, start_idx + items_per_page - 1)
    local all_selected = true
    for idx = start_idx, end_idx do
        if not self.selected_ids[filtered[idx].id] then
            all_selected = false
            break
        end
    end
    for idx = start_idx, end_idx do
        self.selected_ids[filtered[idx].id] = not all_selected or nil
    end
    self:_refreshView()
end

function FeedList:archiveSelected()
    local ids = {}
    for id, v in pairs(self.selected_ids or {}) do
        if v then table.insert(ids, id) end
    end
    if #ids == 0 then
        self:exitSelectMode()
        return
    end
    local changed = Store.markEntriesSkipped(self.state, ids)
    self.select_mode = false
    self.selected_ids = {}
    self:_flushIfOnline()
    self:_refreshView()
    self:_notifyParent()
    UIManager:show(Notification:new{
        text = string.format(T("Archived %d"), changed),
    })
end

function FeedList:_getSubtitle(count)
    if self.select_mode then
        return string.format(T("Selected %d"), self:_countSelected())
    end
    local pending = Store.countPending(self.state)
    if pending > 0 then
        return string.format(T("%d · %d pending"), count, pending)
    end
    return string.format("%d", count)
end

function FeedList:_refreshView()
    local w = Screen:getWidth()
    local h = Screen:getHeight()
    local items_per_page = tonumber(self.cfg.items_per_page) or 6

    local filtered = self:_getFilteredEntries()
    local total_pages = math.max(1, math.ceil(#filtered / items_per_page))
    if self.page > total_pages then self.page = total_pages end
    if self.page < 1 then self.page = 1 end

    local title_bar = TitleBar:new{
        width = w,
        title = self:_getTitle(),
        subtitle = self:_getSubtitle(#filtered),
        title_shrink_font_to_fit = true,
        left_icon = "appbar.menu",
        left_icon_tap_callback = function() self:showMainMenu() end,
        close_callback = function() UIManager:close(self) end,
    }

    local btn_w = math.floor(w / 5)
    local icon_sz = Screen:scaleBySize(26)
    local footer_bar
    if self.select_mode then
        local sel_cnt = self:_countSelected()
        footer_bar = HorizontalGroup:new{
            align = "center",
            Button:new{
                icon = "chevron.left",
                icon_width = icon_sz,
                icon_height = icon_sz,
                width = btn_w,
                bordersize = 0,
                enabled = self.page > 1,
                callback = function() self:onPrevPage() end,
            },
            Button:new{
                text = T("Select Page"),
                width = btn_w,
                bordersize = 0,
                enabled = #filtered > 0,
                callback = function() self:toggleSelectCurrentPage() end,
            },
            Button:new{
                text = sel_cnt > 0 and string.format(T("Archive (%d)"), sel_cnt) or T("Archive"),
                width = btn_w,
                bordersize = 0,
                enabled = sel_cnt > 0,
                callback = function() self:archiveSelected() end,
            },
            Button:new{
                text = T("Cancel"),
                width = btn_w,
                bordersize = 0,
                callback = function() self:exitSelectMode() end,
            },
            Button:new{
                icon = "chevron.right",
                icon_width = icon_sz,
                icon_height = icon_sz,
                width = w - btn_w * 4,
                bordersize = 0,
                enabled = self.page < total_pages,
                callback = function() self:onNextPage() end,
            },
        }
    else
        footer_bar = HorizontalGroup:new{
            align = "center",
            Button:new{
                icon = "chevron.left",
                icon_width = icon_sz,
                icon_height = icon_sz,
                width = btn_w,
                bordersize = 0,
                enabled = self.page > 1,
                callback = function() self:onPrevPage() end,
            },
            Button:new{
                text = self.unread_only and "●" or "○",
                width = btn_w,
                bordersize = 0,
                callback = function() self:toggleUnreadOnly() end,
                hold_callback = function() self:enterSelectMode() end,
            },
            Button:new{
                text = string.format("%d / %d", self.page, total_pages),
                width = btn_w,
                bordersize = 0,
                callback = function() self:showFilterMenu() end,
                hold_callback = function() self:showBatchReadMenu() end,
            },
            Button:new{
                icon = "cre.render.reload",
                icon_width = icon_sz,
                icon_height = icon_sz,
                width = btn_w,
                bordersize = 0,
                callback = function() self:syncNow() end,
                hold_callback = function() self:showSyncModeMenu() end,
            },
            Button:new{
                icon = "chevron.right",
                icon_width = icon_sz,
                icon_height = icon_sz,
                width = w - btn_w * 4,
                bordersize = 0,
                enabled = self.page < total_pages,
                callback = function() self:onNextPage() end,
            },
        }
    end

    local sep_h = Screen:scaleBySize(1)
    local footer_h = footer_bar:getSize().h + Screen:scaleBySize(10)
    local list_h = h - title_bar:getHeight() - footer_h - sep_h
    local row_h = math.floor((list_h - sep_h * items_per_page) / items_per_page)

    local rows = VerticalGroup:new{ align = "left" }
    local start_idx = (self.page - 1) * items_per_page + 1
    local end_idx = math.min(#filtered, start_idx + items_per_page - 1)

    if #filtered == 0 then
        table.insert(rows, CenterContainer:new{
            dimen = Geom:new{ w = w, h = list_h },
            TextBoxWidget:new{
                text = T("No articles.\nTap Sync below."),
                face = Font:getFace("infofont", 18),
                width = w - Screen:scaleBySize(64),
                alignment = "center",
            },
        })
    else
        for idx = start_idx, end_idx do
            local entry = filtered[idx]
            local captured_idx = idx
            table.insert(rows, ArticleRow:new{
                entry = entry,
                show_excerpt = self.cfg.show_excerpt ~= false,
                select_mode = self.select_mode,
                selected = self.select_mode and (self.selected_ids[entry.id] == true) or false,
                width = w,
                height = row_h,
                on_tap = function()
                    if self.select_mode then
                        self:toggleSelectEntry(entry.id)
                    else
                        self:openArticle(filtered, captured_idx)
                    end
                end,
                on_hold = function(e)
                    if self.select_mode then
                        self:toggleSelectEntry(e.id)
                    else
                        self:showArticleActions(e, filtered, captured_idx)
                    end
                end,
            })
            table.insert(rows, LineWidget:new{
                dimen = Geom:new{ w = w, h = sep_h },
                background = Blitbuffer.COLOR_GRAY_E,
            })
        end
        local used_h = (end_idx - start_idx + 1) * (row_h + sep_h)
        if list_h > used_h then
            table.insert(rows, VerticalSpan:new{ width = list_h - used_h })
        end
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
            rows,
            LineWidget:new{
                dimen = Geom:new{ w = w, h = sep_h },
                background = Blitbuffer.COLOR_GRAY,
            },
            FrameContainer:new{
                bordersize = 0,
                padding_top = Screen:scaleBySize(4),
                padding_bottom = Screen:scaleBySize(4),
                footer_bar,
            },
        },
    }
    UIManager:setDirty(self, "ui")
end

function FeedList:openArticle(filtered_list, idx, force_builtin)
    local resume_view = {
        mode           = self.filter_mode,
        category_title = self.filter_category_title,
        feed_id        = self.filter_feed_id,
        feed_title     = self.filter_feed_title,
        page           = self.page,
    }
    if self.cfg.open_in_native_by_default and not force_builtin then
        local entry = filtered_list and filtered_list[idx]
        if entry then
            ArticleReader.openEntryInNativeReader(entry, {
                cfg         = self.cfg,
                entries     = filtered_list,
                index       = idx,
                state       = self.state,
                resume_view = resume_view,
                on_update   = function()
                    self:_refreshView()
                    self:_notifyParent()
                end,
                close_ui    = function()
                    if self.on_close_all then
                        self.on_close_all()
                    else
                        UIManager:close(self)
                    end
                end,
            })
            return
        end
    end

    local reader
    reader = ArticleReader:new{
        entries = filtered_list,
        index = idx,
        state = self.state,
        resume_view = resume_view,
        on_update = function()
            self:_refreshView()
            self:_notifyParent()
        end,
        on_back_home = function()
            UIManager:close(reader)
            if self.on_back_home then
                self.on_back_home()
            else
                UIManager:close(self)
            end
        end,
        on_close_all = function()
            UIManager:close(reader)
            if self.on_close_all then
                self.on_close_all()
            else
                UIManager:close(self)
            end
        end,
    }
    Config._open_stack = Config._open_stack or {}
    table.insert(Config._open_stack, reader)
    UIManager:show(reader)
end

function FeedList:showArticleActions(entry, filtered_list, idx)
    local dialog
    dialog = ButtonDialog:new{
        title = entry.title,
        buttons = {
            {
                {
                    text = (entry.status == "read") and T("Mark Unread") or T("Mark Read (Single)"),
                    callback = function()
                        UIManager:close(dialog)
                        local next_st = (entry.status == "read") and "unread" or "read"
                        Store.setEntryStatus(self.state, entry.id, next_st)
                        self:_flushIfOnline()
                        self:_refreshView()
                        self:_notifyParent()
                    end,
                },
                {
                    text = entry.starred and T("Unstar") or T("Star"),
                    callback = function()
                        UIManager:close(dialog)
                        Store.toggleEntryStar(self.state, entry.id)
                        self:_flushIfOnline()
                        self:_refreshView()
                        self:_notifyParent()
                    end,
                },
            },
            {
                {
                    text = self.cfg.open_in_native_by_default and T("Quick Preview") or T("Native Reader"),
                    enabled = filtered_list ~= nil and idx ~= nil,
                    callback = function()
                        UIManager:close(dialog)
                        if self.cfg.open_in_native_by_default then
                            self:openArticle(filtered_list, idx, true)
                        else
                            ArticleReader.openEntryInNativeReader(entry, {
                                cfg         = self.cfg,
                                entries     = filtered_list,
                                index       = idx,
                                state       = self.state,
                                resume_view = {
                                    mode           = self.filter_mode,
                                    category_title = self.filter_category_title,
                                    feed_id        = self.filter_feed_id,
                                    feed_title     = self.filter_feed_title,
                                    page           = self.page,
                                },
                                on_update   = function()
                                    self:_refreshView()
                                    self:_notifyParent()
                                end,
                                close_ui    = function()
                                    if self.on_close_all then
                                        self.on_close_all()
                                    else
                                        UIManager:close(self)
                                    end
                                end,
                            })
                        end
                    end,
                },
                {
                    text = T("Mark Above Read"),
                    enabled = filtered_list ~= nil and idx ~= nil,
                    callback = function()
                        UIManager:close(dialog)
                        self:markAboveRead(filtered_list, idx)
                    end,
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
end

function FeedList:showFilterMenu()
    local dialog
    dialog = ButtonDialog:new{
        title = T("Filter"),
        buttons = {
            {
                {
                    text = T("Unread"),
                    callback = function()
                        UIManager:close(dialog)
                        self.filter_mode = "unread"
                        self.unread_only = true
                        self.page = 1
                        self:_refreshView()
                    end,
                },
                {
                    text = T("Starred"),
                    callback = function()
                        UIManager:close(dialog)
                        self.filter_mode = "starred"
                        self.unread_only = false
                        self.page = 1
                        self:_refreshView()
                    end,
                },
            },
            {
                {
                    text = T("By Feed…"),
                    callback = function()
                        UIManager:close(dialog)
                        self:showFeedPicker()
                    end,
                },
                {
                    text = T("All"),
                    callback = function()
                        UIManager:close(dialog)
                        self.filter_mode = "all"
                        self.unread_only = false
                        self.page = 1
                        self:_refreshView()
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

function FeedList:showFeedPicker()
    local items = {}
    for _, f in ipairs(self.state.feeds or {}) do
        local unread_cnt = 0
        for _, e in ipairs(self.state.entries or {}) do
            if e.feed_id == f.id and e.status ~= "read" then
                unread_cnt = unread_cnt + 1
            end
        end
        table.insert(items, {
            text = f.title,
            mandatory = unread_cnt > 0 and tostring(unread_cnt) or "",
            feed_id = f.id,
            feed_title = f.title,
        })
    end
    local picker
    picker = Menu:new{
        title = T("Feed"),
        item_table = items,
        onMenuSelect = function(_, item)
            UIManager:close(picker)
            self.filter_mode = "feed"
            self.filter_feed_id = item.feed_id
            self.filter_feed_title = item.feed_title
            self.unread_only = false
            self.page = 1
            self:_refreshView()
        end,
    }
    UIManager:show(picker)
end

function FeedList:showMainMenu()
    local dialog
    dialog = ButtonDialog:new{
        title = "KO Reeder",
        buttons = {
            {
                {
                    text = T("Sync"),
                    callback = function()
                        UIManager:close(dialog)
                        self:syncNow()
                    end,
                },
                {
                    text = T("Filter"),
                    callback = function()
                        UIManager:close(dialog)
                        self:showFilterMenu()
                    end,
                },
            },
            {
                {
                    text = T("Multi-Select"),
                    callback = function()
                        UIManager:close(dialog)
                        self:enterSelectMode()
                    end,
                },
                {
                    text = T("Batch Archive"),
                    callback = function()
                        UIManager:close(dialog)
                        self:showBatchReadMenu()
                    end,
                },
            },
            {
                {
                    text = T("Refresh Server"),
                    callback = function()
                        UIManager:close(dialog)
                        self:triggerServerRefresh()
                    end,
                },
                {
                    text = T("Settings"),
                    callback = function()
                        UIManager:close(dialog)
                        SettingsUI.showMenu(function()
                            self.cfg = Config.load()
                            self:_refreshView()
                        end)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

function FeedList:_flushIfOnline()
    if not self.state or Store.countPending(self.state) == 0 then return end
    if not NetworkMgr:isOnline() then return end
    if not Config.isConfigured(self.cfg) then return end
    pcall(Store.flushPending, self.state, API, self.cfg)
end

function FeedList:showBatchReadMenu()
    local filtered = self:_getFilteredEntries()
    local unread_cnt = 0
    for _, e in ipairs(filtered) do
        if e.status ~= "read" then unread_cnt = unread_cnt + 1 end
    end
    local dialog
    dialog = ButtonDialog:new{
        title = T("Batch Archive"),
        buttons = {
            {
                {
                    text = T("Multi-Select"),
                    enabled = #filtered > 0,
                    callback = function()
                        UIManager:close(dialog)
                        self:enterSelectMode()
                    end,
                },
                {
                    text = T("Archive Page"),
                    enabled = unread_cnt > 0,
                    callback = function()
                        UIManager:close(dialog)
                        self:markCurrentPageRead()
                    end,
                },
            },
            {
                {
                    text = string.format(T("Archive All (%d)"), unread_cnt),
                    enabled = unread_cnt > 0,
                    callback = function()
                        UIManager:close(dialog)
                        self:markAllRead()
                    end,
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
end

function FeedList:markCurrentPageRead()
    local items_per_page = tonumber(self.cfg.items_per_page) or 6
    local filtered = self:_getFilteredEntries()
    local start_idx = (self.page - 1) * items_per_page + 1
    local end_idx = math.min(#filtered, start_idx + items_per_page - 1)
    local ids = {}
    for idx = start_idx, end_idx do
        if filtered[idx].status ~= "read" then
            table.insert(ids, filtered[idx].id)
        end
    end
    local changed = Store.markEntriesSkipped(self.state, ids)
    self:_flushIfOnline()
    self:_refreshView()
    self:_notifyParent()
    UIManager:show(Notification:new{
        text = changed > 0 and string.format(T("Skipped %d"), changed) or T("Page marked read"),
    })
end

function FeedList:markAboveRead(filtered_list, end_idx)
    local ids = {}
    for idx = 1, math.min(#filtered_list, end_idx) do
        if filtered_list[idx].status ~= "read" then
            table.insert(ids, filtered_list[idx].id)
        end
    end
    local changed = Store.markEntriesSkipped(self.state, ids)
    self:_flushIfOnline()
    self:_refreshView()
    self:_notifyParent()
    UIManager:show(Notification:new{
        text = string.format(T("Skipped %d"), changed),
    })
end

function FeedList:markAllRead()
    local filtered = self:_getFilteredEntries()
    local ids = {}
    for _, e in ipairs(filtered) do
        if e.status ~= "read" then
            table.insert(ids, e.id)
        end
    end
    local changed = Store.markEntriesSkipped(self.state, ids)
    self:_flushIfOnline()
    self.page = 1
    self:_refreshView()
    self:_notifyParent()
    UIManager:show(Notification:new{
        text = string.format(T("Skipped %d"), changed),
    })
end

function FeedList:showSyncModeMenu()
    local dialog
    dialog = ButtonDialog:new{
        title = T("Sync Mode"),
        buttons = {
            {
                {
                    text = T("Daily Sync (Incremental)"),
                    callback = function()
                        UIManager:close(dialog)
                        self:syncNow({ full_offline = false })
                    end,
                },
            },
            {
                {
                    text = T("Offline Full (Text + All Imgs)"),
                    callback = function()
                        UIManager:close(dialog)
                        self:syncNow({ full_offline = true })
                    end,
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
end

function FeedList:syncNow(opts)
    self.cfg = Config.load()
    if not Config.isConfigured(self.cfg) then
        SettingsUI.showServerDialog(function(new_cfg)
            self.cfg = new_cfg
            self:syncNow(opts)
        end)
        return
    end

    NetworkMgr:runWhenOnline(function()
        local msg = InfoMessage:new{ text = T("Syncing…") }
        UIManager:show(msg)
        UIManager:forceRePaint()

        local ok, err = Store.sync(self.state, API, self.cfg, function(stage_text)
            UIManager:close(msg)
            msg = InfoMessage:new{ text = stage_text }
            UIManager:show(msg)
            UIManager:forceRePaint()
        end, opts)
        UIManager:close(msg)

        if ok then
            self.page = 1
            self:_refreshView()
            self:_notifyParent()
            UIManager:show(Notification:new{
                text = string.format(T("Synced %d"), #(self.state.entries or {})),
            })
        else
            UIManager:show(InfoMessage:new{
                text = T("Sync failed:\n") .. tostring(err),
            })
        end
    end)
end

function FeedList:triggerServerRefresh()
    self.cfg = Config.load()
    NetworkMgr:runWhenOnline(function()
        local _, err = API.refreshAllFeeds(self.cfg)
        if err then
            UIManager:show(InfoMessage:new{ text = T("Refresh failed: ") .. tostring(err) })
        else
            UIManager:show(Notification:new{ text = T("Server refresh triggered") })
        end
    end)
end

function FeedList:onKeyRepeat()
    return true
end

function FeedList:onNextPage()
    if Config.shouldDebouncePageTurn(self) then return true end
    local items_per_page = tonumber(self.cfg.items_per_page) or 6
    local filtered = self:_getFilteredEntries()
    local total_pages = math.max(1, math.ceil(#filtered / items_per_page))
    if self.page < total_pages then
        self.page = self.page + 1
        self:_refreshView()
    end
    return true
end

function FeedList:onPrevPage()
    if Config.shouldDebouncePageTurn(self) then return true end
    if self.page > 1 then
        self.page = self.page - 1
        self:_refreshView()
    end
    return true
end

function FeedList:onSwipe(_, ges)
    if ges.direction == "west" then
        return self:onNextPage()
    elseif ges.direction == "east" then
        return self:onPrevPage()
    end
    return false
end

function FeedList:onClose()
    UIManager:close(self)
    return true
end

return FeedList
