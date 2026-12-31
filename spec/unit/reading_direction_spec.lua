describe("Reading direction (Original / Horizontal / Vertical)", function()
    local PageDirection

    setup(function()
        package.path = "frontend/?.lua;" .. package.path
        if not pcall(require, "logger") then
            package.loaded["logger"] = nil
            package.preload["logger"] = function()
                return { dbg = function() end, info = function() end, warn = function() end, err = function() end }
            end
        end
        PageDirection = require("util/page_direction")
    end)

    it("detects RTL and LTR from ComicInfo.xml", function()
        assert.are.equal("rtl", PageDirection.parseComicInfo("<ComicInfo><Manga>YesAndRightToLeft</Manga></ComicInfo>"))
        assert.are.equal("rtl", PageDirection.parseComicInfo("<ComicInfo><ReadingDirection>RTL</ReadingDirection></ComicInfo>"))
        assert.are.equal("ltr", PageDirection.parseComicInfo("<ComicInfo><ReadingDirection>LTR</ReadingDirection></ComicInfo>"))
        assert.is_nil(PageDirection.parseComicInfo("<ComicInfo><Manga>No</Manga></ComicInfo>"))
    end)

    it("defaults ReaderTypeset reading_direction to original and injects matching CSS overrides", function()
        local readertypeset_src = assert(io.open("frontend/apps/reader/modules/readertypeset.lua", "r")):read("*a")
        assert.is_truthy(readertypeset_src:find('reading_direction = "original"', 1, true))
        assert.is_truthy(readertypeset_src:find("writing-mode: horizontal-tb !important;", 1, true))
        assert.is_truthy(readertypeset_src:find("writing-mode: vertical-rl !important;", 1, true))
        assert.is_truthy(readertypeset_src:find("Original (EPUB default)", 1, true))
        assert.is_truthy(readertypeset_src:find("Horizontal (left to right)", 1, true))
        assert.is_truthy(readertypeset_src:find("Vertical (right to left)", 1, true))
        assert.is_truthy(readertypeset_src:find("-cr-hint: auto-tcy;", 1, true))
        assert.is_truthy(readertypeset_src:find("-cr-hint: centered-vert-punct;", 1, true))
        assert.is_truthy(readertypeset_src:find("Center vertical punctuation", 1, true))
        assert.is_truthy(readertypeset_src:find("Combine short letters and numbers", 1, true))
    end)

    it("defaults ReaderChinese chinese_script to original", function()
        local readerchinese_src = assert(io.open("frontend/apps/reader/modules/readerchinese.lua", "r")):read("*a")
        assert.is_truthy(readerchinese_src:find('chinese_script = "original"', 1, true))
        assert.is_truthy(readerchinese_src:find("Original (EPUB default)", 1, true))
        assert.is_truthy(readerchinese_src:find("Traditional Chinese", 1, true))
        assert.is_truthy(readerchinese_src:find("Simplified Chinese", 1, true))
    end)
end)
