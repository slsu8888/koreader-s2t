--[[--
ReaderChinese: per-book and global Traditional <-> Simplified Chinese script
switching for reflowable (CREngine) documents.

Defaults to "original" (loads the untouched original EPUB file directly).
When switched to "traditional" or "simplified", converts EPUB/XHTML/TXT text
nodes, TOC, and OPF metadata via pure-Lua OpenCC into KOReader's cache
directory while keeping DocSettings, bookmarks, highlights, and reading
history attached to the original file path.
]]

local ConfirmBox = require("ui/widget/confirmbox")
local EpubConverter = require("chinese/epub_converter")
local InfoMessage = require("ui/widget/infomessage")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local ReaderChinese = WidgetContainer:extend{
    chinese_script = "original",
    original_script = nil,
    original_script_detected = false,
    use_taiwan_phrases = true,
    convert_punctuation = true,
}

local function normalizeScript(value)
    if value == "traditional" or value == "simplified" or value == "original" then
        return value
    end
    return "original"
end

function ReaderChinese:init()
    self.ui.menu:registerToMainMenu(self)
end

function ReaderChinese:getConversionOptions()
    return {
        script = self.chinese_script,
        use_taiwan_phrases = self.use_taiwan_phrases,
        convert_punctuation = self.convert_punctuation,
    }
end

function ReaderChinese:getChineseScript()
    return self.chinese_script or "original"
end

function ReaderChinese:getOriginalScript(doc_props)
    if not self.original_script_detected then
        local file = self.document and self.document.file
        local props = doc_props or (self.ui and self.ui.doc_props)
        self.original_script = EpubConverter.detectOriginalScript(file, props)
        self.original_script_detected = true
    end
    return self.original_script
end

function ReaderChinese:isScriptSelectable(script)
    if script == "original" then
        return true
    end
    local orig = self:getOriginalScript()
    if orig == "traditional" and script == "traditional" then
        return false
    end
    if orig == "simplified" and script == "simplified" then
        return false
    end
    return true
end

function ReaderChinese:prepareEffectiveFile()
    if not self.document or not self.document.setEffectiveFile then
        return true
    end
    if self.chinese_script == "original" or not EpubConverter.isSupportedFile(self.document.file) then
        self.document:setEffectiveFile(nil)
        return true
    end

    local effective_path, err = EpubConverter.prepareDocument(self.document.file, self:getConversionOptions())
    if effective_path then
        self.document:setEffectiveFile(effective_path ~= self.document.file and effective_path or nil)
        return true
    end

    logger.err("ReaderChinese: conversion failed for", self.document.file, err)
    self.document:setEffectiveFile(nil)
    return false, err
end

function ReaderChinese:onReadSettings(config)
    if config:has("chinese_script") then
        self.chinese_script = normalizeScript(config:readSetting("chinese_script"))
    else
        self.chinese_script = normalizeScript(G_reader_settings:readSetting("chinese_script"))
    end

    if config:has("chinese_use_taiwan_phrases") then
        self.use_taiwan_phrases = config:nilOrTrue("chinese_use_taiwan_phrases")
    else
        self.use_taiwan_phrases = G_reader_settings:nilOrTrue("chinese_use_taiwan_phrases")
    end

    if config:has("chinese_convert_punctuation") then
        self.convert_punctuation = config:nilOrTrue("chinese_convert_punctuation")
    else
        self.convert_punctuation = G_reader_settings:nilOrTrue("chinese_convert_punctuation")
    end

    self.original_script = nil
    self.original_script_detected = false
    self:getOriginalScript(config:readSetting("doc_props"))
    if self.chinese_script ~= "original" and not self:isScriptSelectable(self.chinese_script) then
        self.chinese_script = "original"
    end

    self:prepareEffectiveFile()
end

function ReaderChinese:onReaderReady()
    if self.ui and self.ui.doc_props then
        local lang_hint = EpubConverter.detectScriptFromLanguage(self.ui.doc_props.language)
        if lang_hint == "other" then
            self.original_script = nil
        elseif self.original_script == nil
                and (lang_hint == "traditional" or lang_hint == "simplified") then
            self.original_script = lang_hint
        end
    end
end

function ReaderChinese:_applyAndReload(notification_text)
    if self.chinese_script ~= "original" and not EpubConverter.isSupportedFile(self.document.file) then
        Notification:notify(_("Chinese script conversion is not supported for this file format."))
        return true
    end

    local info
    if self.chinese_script ~= "original" then
        info = InfoMessage:new{
            text = _("Converting Chinese characters…"),
        }
        UIManager:show(info)
        UIManager:forceRePaint()
    end

    local ok, err = self:prepareEffectiveFile()
    if info then
        UIManager:close(info)
    end

    if not ok then
        UIManager:show(InfoMessage:new{
            text = T(_("Failed to convert document: %1"), tostring(err)),
            icon = "notice-warning",
        })
        return true
    end

    local after_open_callback
    if notification_text then
        after_open_callback = function()
            Notification:notify(notification_text)
        end
    end
    self.ui:reloadDocument(nil, nil, after_open_callback)
    return true
end

function ReaderChinese:onSetChineseScript(script)
    script = normalizeScript(script)
    if not self:isScriptSelectable(script) then
        if script == "traditional" then
            Notification:notify(_("Original document is already in Traditional Chinese."))
        elseif script == "simplified" then
            Notification:notify(_("Original document is already in Simplified Chinese."))
        end
        return true
    end
    if script == self.chinese_script then
        return true
    end
    self.chinese_script = script
    if script == "original" then
        self.ui.doc_settings:delSetting("chinese_script")
    else
        self.ui.doc_settings:saveSetting("chinese_script", script)
    end

    local msg
    if script == "traditional" then
        msg = _("Chinese script: Traditional Chinese.")
    elseif script == "simplified" then
        msg = _("Chinese script: Simplified Chinese.")
    else
        msg = _("Chinese script: Original (EPUB default).")
    end
    return self:_applyAndReload(msg)
end

function ReaderChinese:onToggleTaiwanPhrases()
    self.use_taiwan_phrases = not self.use_taiwan_phrases
    self.ui.doc_settings:saveSetting("chinese_use_taiwan_phrases", self.use_taiwan_phrases)
    if self.chinese_script ~= "original" then
        return self:_applyAndReload(self.use_taiwan_phrases
            and _("Taiwan phrases enabled.")
            or _("Taiwan phrases disabled."))
    end
    return true
end

function ReaderChinese:onToggleConvertPunctuation()
    self.convert_punctuation = not self.convert_punctuation
    self.ui.doc_settings:saveSetting("chinese_convert_punctuation", self.convert_punctuation)
    if self.chinese_script ~= "original" then
        return self:_applyAndReload(self.convert_punctuation
            and _("Punctuation normalization enabled.")
            or _("Punctuation normalization disabled."))
    end
    return true
end

function ReaderChinese:makeDefaultChineseScript(script, label, touchmenu_instance)
    UIManager:show(ConfirmBox:new{
        text = T(_("Set default Chinese script to %1?"), label),
        ok_callback = function()
            if script == "original" then
                G_reader_settings:delSetting("chinese_script")
            else
                G_reader_settings:saveSetting("chinese_script", script)
            end
            if touchmenu_instance then touchmenu_instance:updateItems() end
        end,
    })
end

function ReaderChinese:genChineseScriptMenu()
    local script_items = {
        {
            id = "original",
            text = _("Original (EPUB default)"),
            help_text = _("Display the original EPUB file without character conversion."),
        },
        {
            id = "traditional",
            text = _("Traditional Chinese"),
            help_text = _("Convert Simplified Chinese text to Traditional Chinese using OpenCC."),
        },
        {
            id = "simplified",
            text = _("Simplified Chinese"),
            help_text = _("Convert Traditional Chinese text to Simplified Chinese using OpenCC."),
        },
    }

    local sub_table = {}
    for idx, item in ipairs(script_items) do
        table.insert(sub_table, {
            text = item.text,
            help_text = item.help_text,
            radio = true,
            separator = idx == #script_items,
            enabled_func = function()
                return self:isScriptSelectable(item.id)
            end,
            checked_func = function()
                return self:getChineseScript() == item.id
            end,
            callback = function(touchmenu_instance)
                self:onSetChineseScript(item.id)
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end,
            hold_callback = function(touchmenu_instance)
                self:makeDefaultChineseScript(item.id, item.text, touchmenu_instance)
            end,
        })
    end

    table.insert(sub_table, {
        text = _("Use Taiwan phrases"),
        help_text = _("Convert regional vocabulary (e.g., 软件 ↔ 軟體, 鼠标 ↔ 滑鼠) in addition to character forms."),
        checked_func = function()
            return self.use_taiwan_phrases
        end,
        callback = function(touchmenu_instance)
            self:onToggleTaiwanPhrases()
            if touchmenu_instance then touchmenu_instance:updateItems() end
        end,
        hold_callback = function(touchmenu_instance)
            local next_val = not self.use_taiwan_phrases
            UIManager:show(ConfirmBox:new{
                text = next_val
                    and _("Enable Taiwan phrases by default?")
                    or _("Disable Taiwan phrases by default?"),
                ok_callback = function()
                    G_reader_settings:saveSetting("chinese_use_taiwan_phrases", next_val)
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
            })
        end,
    })

    table.insert(sub_table, {
        text = _("Normalize punctuation"),
        help_text = _("Convert quotation marks (“”/‘’ ↔ 「」/『』), ellipses, em-dashes, and halfwidth CJK punctuation."),
        checked_func = function()
            return self.convert_punctuation
        end,
        callback = function(touchmenu_instance)
            self:onToggleConvertPunctuation()
            if touchmenu_instance then touchmenu_instance:updateItems() end
        end,
        hold_callback = function(touchmenu_instance)
            local next_val = not self.convert_punctuation
            UIManager:show(ConfirmBox:new{
                text = next_val
                    and _("Enable punctuation normalization by default?")
                    or _("Disable punctuation normalization by default?"),
                ok_callback = function()
                    G_reader_settings:saveSetting("chinese_convert_punctuation", next_val)
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
            })
        end,
    })

    return sub_table
end

function ReaderChinese:addToMainMenu(menu_items)
    menu_items.chinese_script = {
        text = _("Chinese script"),
        enabled_func = function()
            return self.document and EpubConverter.isSupportedFile(self.document.file)
        end,
        sub_item_table = self:genChineseScriptMenu(),
    }
end

return ReaderChinese
