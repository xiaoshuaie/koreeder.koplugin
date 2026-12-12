-- KO Reeder: Reeder-style Level-1 Home (Smart Views + Folders)
-- Clean, minimal e-ink navigation: tap a folder to read its articles,
-- long-press a folder to browse its feeds or mark it read.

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
local HorizontalSpan  = require("ui/widget/horizontalspan")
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

local Config     = require("koreeder_config")
local API        = require("koreeder_api")
local Store      = require("koreeder_store")
local FeedList   = require("koreeder_list")
local SettingsUI = require("koreeder_settings_ui")
local T          = require("koreeder_i18n").t

-- Single minimalist navigation row: [Label                    12]
local NavRow = InputContainer:extend{
    label   = "",
    count   = 0,
    bold    = false,
    width   = nil,
    height  = nil,
    on_tap  = nil,
    on_hold = nil,
}

function NavRow:init()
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

    local pad_x = Screen:scaleBySize(18)
    local inner_w = self.width - pad_x * 2
    local has_items = (tonumber(self.count) or 0) > 0

    local count_text = has_items and tostring(self.count) or ""
    local count_widget = TextWidget:new{
        text = count_text,
        face = Font:getFace(self.bold and "smallinfofontbold" or "smallinfofont", 17),
        fgcolor = has_items and Blitbuffer.COLOR_GRAY_3 or Blitbuffer.COLOR_GRAY_6,
    }
    local count_w = count_widget:getSize().w
    local gap = Screen:scaleBySize(12)

    local label_face = (self.bold or has_items)
        and Font:getFace("smallinfofontbold", 19)
        or  Font:getFace("smallinfofont", 19)
    local label_fg = (self.bold or has_items)
        and Blitbuffer.COLOR_BLACK
        or  Blitbuffer.COLOR_GRAY_5

    local label_widget = TextWidget:new{
        text = self.label,
        face = label_face,
        fgcolor = label_fg,
        max_width = math.max(10, inner_w - count_w - gap),
    }
    local spacer_w = math.max(gap, inner_w - label_widget:getSize().w - count_w)

    local row_content = HorizontalGroup:new{
        align = "center",
        label_widget,
        HorizontalSpan:new{ width = spacer_w },
        count_widget,
    }

    local pad_y = math.max(0, math.floor((self.height - row_content:getSize().h) / 2))

    self[1] = FrameContainer:new{
        width = self.width,
        height = self.height,
        bordersize = 0,
        padding_left = pad_x,
        padding_right = pad_x,
        padding_top = pad_y,
        padding_bottom = pad_y,
        background = Blitbuffer.COLOR_WHITE,
        row_content,
    }
end

function NavRow:paintTo(bb, x, y)
    self.dimen.x = x
    self.dimen.y = y
    self[1]:paintTo(bb, x, y)
end

function NavRow:onTap()
    if self.on_tap then self.on_tap() end
    return true
end

function NavRow:onHold()
    if self.on_hold then self.on_hold() end
    return true
end

-- Level-1 Reeder Home Screen
local ReederHome = InputContainer:extend{
    page = 1,
}

function ReederHome:init()
    self.cfg = Config.load()
    self.state = Store.load()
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

    if not Config.isConfigured(self.cfg) then
        UIManager:nextTick(function()
            SettingsUI.showServerDialog(function(new_cfg)
                self.cfg = new_cfg
                self:syncNow()
            end)
        end)
    end
end

function ReederHome:_computeStats()
    local unread_total = 0
    local starred_total = 0
    local all_total = #(self.state.entries or {})
    local cat_unread = {}
    local cat_set = {}
    local sub_unread = {} -- sub_unread[top][sub] = count

    for _, f in ipairs(self.state.feeds or {}) do
        local cat = (f.category and f.category ~= "") and f.category or "Uncategorized"
        cat_set[cat] = true
    end

    for _, e in ipairs(self.state.entries or {}) do
        if e.starred then
            starred_total = starred_total + 1
        end
        if e.status ~= "read" then
            unread_total = unread_total + 1
            local top, sub = Store.getCategoryParts(e)
            cat_set[top] = true
            cat_unread[top] = (cat_unread[top] or 0) + 1
            if sub then
                sub_unread[top] = sub_unread[top] or {}
                sub_unread[top][sub] = (sub_unread[top][sub] or 0) + 1
            end
        end
    end

    local folders = {}
    local non_empty = {}
    for cat, _ in pairs(cat_set) do
        local subs = nil
        if sub_unread[cat] then
            subs = {}
            for stitle, scnt in pairs(sub_unread[cat]) do
                table.insert(subs, {
                    title = stitle,
                    full = cat .. "/" .. stitle,
                    unread = scnt,
                })
            end
            table.sort(subs, function(a, b)
                return a.title:lower() < b.title:lower()
            end)
        end
        local item = {
            title = cat,
            unread = cat_unread[cat] or 0,
            subfolders = subs,
        }
        table.insert(folders, item)
        if item.unread > 0 then
            table.insert(non_empty, item)
        end
    end
    local display_folders = folders
    if self.cfg.hide_empty_folders and #non_empty > 0 then
        display_folders = non_empty
    end
    table.sort(display_folders, function(a, b)
        return a.title:lower() < b.title:lower()
    end)

    return unread_total, starred_total, all_total, display_folders
end

function ReederHome:_refreshView()
    local w = Screen:getWidth()
    local h = Screen:getHeight()

    local unread_total, starred_total, all_total, folders = self:_computeStats()
    local pending = Store.countPending(self.state)
    local subtitle = pending > 0
        and string.format(T("%d unread · %d pending"), unread_total, pending)
        or  string.format(T("%d unread"), unread_total)

    local title_bar = TitleBar:new{
        width = w,
        title = "KO Reeder",
        subtitle = subtitle,
        left_icon = "appbar.menu",
        left_icon_tap_callback = function() self:showMainMenu() end,
        close_callback = function() self:onClose() end,
    }

    local row_h = Screen:scaleBySize(56)
    local sep_h = Screen:scaleBySize(1)
    local sec_sep_h = Screen:scaleBySize(2)

    local btn_w = math.floor(w / 4)
    local icon_sz = Screen:scaleBySize(26)
    local dummy_footer = HorizontalGroup:new{
        Button:new{ icon = "chevron.left", icon_width = icon_sz, icon_height = icon_sz, width = btn_w, bordersize = 0 },
    }
    local footer_h = dummy_footer:getSize().h + Screen:scaleBySize(10)
    local body_h = h - title_bar:getHeight() - footer_h - sep_h

    local smart_rows_count = 3
    local smart_h = smart_rows_count * (row_h + sep_h) + sec_sep_h
    local folder_area_h = math.max(row_h, body_h - smart_h)
    self.folders_per_page = math.max(1, math.floor(folder_area_h / (row_h + sep_h)))

    local total_pages = math.max(1, math.ceil(#folders / self.folders_per_page))
    if self.page > total_pages then self.page = total_pages end
    if self.page < 1 then self.page = 1 end

    local center_btn = total_pages > 1
        and Button:new{
            text = string.format("%d / %d", self.page, total_pages),
            width = btn_w,
            bordersize = 0,
            callback = function() self:showFeedPicker(nil) end,
        }
        or Button:new{
            icon = "appbar.filebrowser",
            icon_width = icon_sz,
            icon_height = icon_sz,
            width = btn_w,
            bordersize = 0,
            callback = function() self:showFeedPicker(nil) end,
        }

    local footer_bar = HorizontalGroup:new{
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
        center_btn,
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
            width = w - btn_w * 3,
            bordersize = 0,
            enabled = self.page < total_pages,
            callback = function() self:onNextPage() end,
        },
    }

    local list = VerticalGroup:new{ align = "left" }
    local used_h = 0

    local function addRow(opts)
        table.insert(list, NavRow:new{
            label   = opts.label,
            count   = opts.count,
            bold    = opts.bold,
            width   = w,
            height  = row_h,
            on_tap  = opts.on_tap,
            on_hold = opts.on_hold,
        })
        table.insert(list, LineWidget:new{
            dimen = Geom:new{ w = w, h = sep_h },
            background = Blitbuffer.COLOR_GRAY_E,
        })
        used_h = used_h + row_h + sep_h
    end

    -- Smart Views (Reeder top section)
    addRow{
        label = T("Unread"),
        count = unread_total,
        bold  = true,
        on_tap = function() self:openList("unread") end,
    }
    addRow{
        label = T("Starred"),
        count = starred_total,
        bold  = true,
        on_tap = function() self:openList("starred") end,
    }
    addRow{
        label = T("All"),
        count = all_total,
        bold  = false,
        on_tap = function() self:openList("all") end,
    }

    -- Section divider between Smart Views and Folders
    table.insert(list, LineWidget:new{
        dimen = Geom:new{ w = w, h = sec_sep_h },
        background = Blitbuffer.COLOR_GRAY,
    })
    used_h = used_h + sec_sep_h

    -- Folders section
    if #folders == 0 then
        local empty_h = math.max(0, body_h - used_h)
        local empty_msg = Config.isConfigured(self.cfg)
            and T("No folders.\nTap Sync below.")
            or  T("Server not set.\nTap ☰ → Server.")
        table.insert(list, CenterContainer:new{
            dimen = Geom:new{ w = w, h = empty_h },
            TextBoxWidget:new{
                text = empty_msg,
                face = Font:getFace("infofont", 18),
                width = w - Screen:scaleBySize(64),
                alignment = "center",
            },
        })
        used_h = body_h
    else
        local start_idx = (self.page - 1) * self.folders_per_page + 1
        local end_idx = math.min(#folders, start_idx + self.folders_per_page - 1)
        for i = start_idx, end_idx do
            local folder = folders[i]
            local label = folder.title
            if folder.subfolders and #folder.subfolders > 0 then
                label = label .. " ▸"
            end
            addRow{
                label = label,
                count = folder.unread,
                bold  = false,
                on_tap = function()
                    if folder.subfolders and #folder.subfolders > 0 then
                        self:showSubfolderPicker(folder)
                    else
                        self:openList("category", { category_title = folder.title })
                    end
                end,
                on_hold = function()
                    self:showFolderActions(folder.title)
                end,
            }
        end
    end

    if body_h > used_h then
        table.insert(list, VerticalSpan:new{ width = body_h - used_h })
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
            list,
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

function ReederHome:openList(mode, opts)
    opts = opts or {}
    local list_view
    list_view = FeedList:new{
        filter_mode           = mode,
        filter_category_title = opts.category_title,
        filter_feed_id        = opts.feed_id,
        filter_feed_title     = opts.feed_title,
        page                  = opts.page or 1,
        state                 = self.state,
        on_update = function()
            self:_refreshView()
        end,
        on_close_all = function()
            UIManager:close(list_view)
            UIManager:close(self)
            Config._open_stack = {}
        end,
        on_back_home = function()
            UIManager:close(list_view)
            Config._open_stack = { self }
            self:_refreshView()
        end,
    }
    Config._open_stack = { self, list_view }
    UIManager:show(list_view)
end

function ReederHome:showSubfolderPicker(folder)
    local buttons = {
        {
            {
                text = string.format("%s (%d)", T("All"), folder.unread or 0),
                callback = function()
                    UIManager:close(self._sub_dialog)
                    self:openList("category", { category_title = folder.title })
                end,
            },
        },
    }
    for _, sf in ipairs(folder.subfolders or {}) do
        local full_cat = sf.full
        table.insert(buttons, {
            {
                text = string.format("%s (%d)", sf.title, sf.unread or 0),
                callback = function()
                    UIManager:close(self._sub_dialog)
                    self:openList("category", { category_title = full_cat })
                end,
            },
        })
    end
    table.insert(buttons, {
        {
            text = T("Cancel"),
            callback = function() UIManager:close(self._sub_dialog) end,
        },
    })
    self._sub_dialog = ButtonDialog:new{
        title = folder.title,
        buttons = buttons,
    }
    UIManager:show(self._sub_dialog)
end

function ReederHome:showFolderActions(category_title)
    local dialog
    dialog = ButtonDialog:new{
        title = category_title,
        buttons = {
            {
                {
                    text = T("Feeds in Folder…"),
                    callback = function()
                        UIManager:close(dialog)
                        self:showFeedPicker(category_title)
                    end,
                },
            },
            {
                {
                    text = T("Mark Read"),
                    callback = function()
                        UIManager:close(dialog)
                        self:markFolderRead(category_title)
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

function ReederHome:markFolderRead(category_title)
    local ids = {}
    for _, e in ipairs(self.state.entries or {}) do
        if Store.matchesCategoryFilter(e, category_title) and e.status ~= "read" then
            table.insert(ids, e.id)
        end
    end
    local changed = Store.markEntriesSkipped(self.state, ids)
    if changed > 0 and NetworkMgr:isOnline() and Config.isConfigured(self.cfg) then
        pcall(Store.flushPending, self.state, API, self.cfg)
    end
    self:_refreshView()
    UIManager:show(Notification:new{
        text = string.format(T("Skipped %d"), changed),
    })
end

function ReederHome:showFeedPicker(category_title)
    local items = {}
    for _, f in ipairs(self.state.feeds or {}) do
        local feed_cat = (f.category and f.category ~= "") and f.category or "Uncategorized"
        local unread_cnt = 0
        for _, e in ipairs(self.state.entries or {}) do
            if e.feed_id == f.id and e.status ~= "read" then
                if not category_title or Store.matchesCategoryFilter(e, category_title) then
                    unread_cnt = unread_cnt + 1
                end
            end
        end
        if not category_title or feed_cat == category_title or unread_cnt > 0 then
            table.insert(items, {
                text = f.title,
                mandatory = unread_cnt > 0 and tostring(unread_cnt) or "",
                feed_id = f.id,
                feed_title = f.title,
            })
        end
    end
    local picker
    picker = Menu:new{
        title = category_title or T("All Feeds"),
        item_table = items,
        onMenuSelect = function(_, item)
            UIManager:close(picker)
            self:openList("feed", {
                feed_id = item.feed_id,
                feed_title = item.feed_title,
            })
        end,
    }
    UIManager:show(picker)
end

function ReederHome:showMainMenu()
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
                    text = T("Server"),
                    callback = function()
                        UIManager:close(dialog)
                        SettingsUI.showServerDialog(function(new_cfg)
                            self.cfg = new_cfg
                            self:syncNow()
                        end)
                    end,
                },
            },
            {
                {
                    text = T("Hide Empty: ") .. (self.cfg.hide_empty_folders and T("On") or T("Off")),
                    callback = function()
                        UIManager:close(dialog)
                        self.cfg = Config.set("hide_empty_folders", not self.cfg.hide_empty_folders)
                        self.page = 1
                        self:_refreshView()
                    end,
                },
            },
            {
                {
                    text = T("All Feeds…"),
                    callback = function()
                        UIManager:close(dialog)
                        self:showFeedPicker(nil)
                    end,
                },
                {
                    text = T("Refresh Server"),
                    callback = function()
                        UIManager:close(dialog)
                        self:triggerServerRefresh()
                    end,
                },
            },
            {
                {
                    text = T("Preferences"),
                    callback = function()
                        UIManager:close(dialog)
                        SettingsUI.showMenu(function()
                            self.cfg = Config.load()
                            self:_refreshView()
                        end)
                    end,
                },
                {
                    text = T("Close"),
                    callback = function() UIManager:close(dialog) end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

function ReederHome:showSyncModeMenu()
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

function ReederHome:syncNow(opts)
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

function ReederHome:triggerServerRefresh()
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

function ReederHome:onKeyRepeat()
    return true
end

function ReederHome:onNextPage()
    if Config.shouldDebouncePageTurn(self) then return true end
    local _, _, _, folders = self:_computeStats()
    local total_pages = math.max(1, math.ceil(#folders / (self.folders_per_page or 1)))
    if self.page < total_pages then
        self.page = self.page + 1
        self:_refreshView()
    end
    return true
end

function ReederHome:onPrevPage()
    if Config.shouldDebouncePageTurn(self) then return true end
    if self.page > 1 then
        self.page = self.page - 1
        self:_refreshView()
    end
    return true
end

function ReederHome:onSwipe(_, ges)
    if ges.direction == "west" then
        return self:onNextPage()
    elseif ges.direction == "east" then
        return self:onPrevPage()
    end
    return false
end

function ReederHome:onClose()
    UIManager:close(self)
    Config._open_stack = {}
    Config._resume_view = nil
    Config._native_session = nil
    -- If KOReader's underlying ReaderUI is currently holding a KO Reeder
    -- exported RSS article (not a user's real book), close it AND ensure
    -- FileManager / Homescreen is shown so UIManager never exits on an empty stack.
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    if ok and ReaderUI and ReaderUI.instance and ReaderUI.instance.document then
        local f = ReaderUI.instance.document.file
        if type(f) == "string" and f:match("koreeder/articles/article_[^/]+%.html$") then
            UIManager:nextTick(function()
                if ReaderUI.instance then
                    if ReaderUI.instance.onClose then
                        ReaderUI.instance:onClose()
                    end
                    local ok_fm, FileManager = pcall(require, "apps/filemanager/filemanager")
                    if ok_fm and FileManager and not FileManager.instance and FileManager.showFiles then
                        FileManager:showFiles()
                    end
                end
            end)
        end
    end
    return true
end

return ReederHome
