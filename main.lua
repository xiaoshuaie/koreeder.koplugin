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
end

function KOReeder:onDispatcherRegisterActions()
    Dispatcher:registerAction("open_koreeder", {
        category = "none",
        event = "OpenKOReeder",
        title = _("KO Reeder (Miniflux)"),
        general = true,
    })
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
end

return KOReeder
