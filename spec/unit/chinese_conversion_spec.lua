describe("Chinese script conversion (OpenCC & EPUB)", function()
    local OpenCC
    local EpubConverter

    setup(function()
        package.path = "frontend/?.lua;" .. package.path
        OpenCC = require("chinese/opencc")
        EpubConverter = require("chinese/epub_converter")
    end)

    describe("OpenCC character and phrase conversion", function()
        it("converts Simplified Chinese to Traditional Chinese with Taiwan phrases (s2twp)", function()
            assert.are.equal("軟體工程師使用滑鼠管理資料庫與作業系統", OpenCC.convert("软件工程师使用鼠标管理数据库与操作系统", "s2twp"))
            assert.are.equal("發現頭髮乾燥、麵條很乾淨", OpenCC.convert("发现头发干燥、面条很干净", "s2twp"))
            assert.are.equal("皇后後來來到裡面", OpenCC.convert("皇后后来来到里面", "s2twp"))
            assert.are.equal("請不要干擾他幹活", OpenCC.convert("请不要干扰他干活", "s2twp"))
        end)

        it("converts Simplified Chinese to Taiwan standard without regional phrases (s2tw)", function()
            assert.are.equal("軟件工程師使用鼠標", OpenCC.convert("软件工程师使用鼠标", "s2tw"))
            assert.are.equal("發現頭髮乾燥", OpenCC.convert("发现头发干燥", "s2tw"))
        end)

        it("converts Traditional Chinese to Simplified Chinese with Mainland phrases (tw2sp)", function()
            assert.are.equal("软件工程师使用鼠标管理数据库与操作系统", OpenCC.convert("軟體工程師使用滑鼠管理資料庫與作業系統", "tw2sp"))
            assert.are.equal("发现头发干燥、面条很干净", OpenCC.convert("發現頭髮乾燥、麵條很乾淨", "tw2sp"))
            assert.are.equal("皇后后来来到里面", OpenCC.convert("皇后後來來到裡面", "tw2sp"))
        end)

        it("converts Traditional Chinese to Simplified Chinese (tw2s / t2s)", function()
            assert.are.equal("发现头发干燥", OpenCC.convert("發現頭髮乾燥", "tw2s"))
            assert.are.equal("发现头发干燥", OpenCC.convert("發現頭髮乾燥", "t2s"))
        end)

        it("leaves ASCII and non-Chinese text untouched", function()
            local ascii = "Hello, world! 12345 https://example.com/path?a=1&b=2"
            assert.are.equal(ascii, OpenCC.convert(ascii, "s2twp"))
            assert.are.equal(ascii, OpenCC.convert(ascii, "tw2sp"))
        end)
    end)

    describe("Punctuation normalization", function()
        it("converts Mainland quotes and punctuation to Taiwan conventions safely", function()
            assert.are.equal("他說：「這是『測試』。」", OpenCC.convertTaiwanPunctuation("他說：“這是‘測試’。”"))
            assert.are.equal("不要這樣……真的嗎？", OpenCC.convertTaiwanPunctuation("不要這樣...真的嗎?"))
            assert.are.equal("天空——無邊無際。", OpenCC.convertTaiwanPunctuation("天空--無邊無際。"))
            assert.are.equal("你好，世界！（測試）", OpenCC.convertTaiwanPunctuation("你好,世界!(測試)"))
            assert.are.equal("他說：「你好。」", OpenCC.convertTaiwanPunctuation("他說：「 你好 。」"))
        end)

        it("preserves English apostrophes and URLs", function()
            assert.are.equal("It’s a test — don’t break https://example.com",
                OpenCC.convertTaiwanPunctuation("It’s a test — don’t break https://example.com"))
        end)

        it("converts Taiwan corner quotes to Simplified curly quotes", function()
            assert.are.equal("他说：“这是‘测试’。”", OpenCC.convertSimplifiedPunctuation("他说：「这是『测试』。」"))
        end)
    end)

    describe("XML/XHTML and OPF safe conversion", function()
        it("converts XHTML text nodes without corrupting tags, attributes, comments, style, script, or entities", function()
            local xhtml = [[<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" lang="zh-CN" xml:lang="zh-CN">
<head>
  <title>软件开发</title>
  <style type="text/css">/* 软件注释 */ p { content: "软件"; writing-mode: vertical-rl; }</style>
  <script>var s = "软件";</script>
</head>
<body>
  <!-- 注释里的软件不要改 -->
  <p class="软件" data-note="a>b">他说：&ldquo;发现头发很干净&rdquo;&amp;好用&nbsp;!</p>
</body>
</html>]]
            local out = EpubConverter.convertXmlTextNodes(xhtml, {
                script = "traditional",
                use_taiwan_phrases = true,
                convert_punctuation = true,
            }, { target_language = "zh-Hant" })

            assert.is_truthy(out:find('lang="zh-Hant"', 1, true))
            assert.is_truthy(out:find('xml:lang="zh-Hant"', 1, true))
            assert.is_truthy(out:find("<title>軟體開發</title>", 1, true))
            -- Style, script, comments, and tag attributes must stay untouched
            assert.is_truthy(out:find('content: "软件"; writing-mode: vertical-rl;', 1, true))
            assert.is_truthy(out:find('var s = "软件";', 1, true))
            assert.is_truthy(out:find("<!-- 注释里的软件不要改 -->", 1, true))
            assert.is_truthy(out:find('class="软件" data-note="a>b"', 1, true))
            -- Body text and quotation entities converted, &amp; and &nbsp; preserved
            assert.is_truthy(out:find("他說：「發現頭髮很乾淨」&amp;好用&nbsp;!", 1, true))
        end)

        it("converts OPF metadata and language while preserving spine direction", function()
            local opf = [[<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" xml:lang="zh-CN">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>软件与鼠标</dc:title>
    <dc:creator>张无忌</dc:creator>
    <dc:language>zh-CN</dc:language>
  </metadata>
  <spine page-progression-direction="rtl">
    <itemref idref="ch1"/>
  </spine>
</package>]]
            local out = EpubConverter.convertOpfXml(opf, {
                script = "traditional",
                use_taiwan_phrases = true,
                convert_punctuation = true,
            })
            assert.is_truthy(out:find('xml:lang="zh-Hant"', 1, true))
            assert.is_truthy(out:find("<dc:language>zh-Hant</dc:language>", 1, true))
            assert.is_truthy(out:find("<dc:title>軟體與滑鼠</dc:title>", 1, true))
            assert.is_truthy(out:find("<dc:creator>張無忌</dc:creator>", 1, true))
            assert.is_truthy(out:find('page-progression-direction="rtl"', 1, true))
        end)

        it("returns original path untouched when script is original", function()
            local orig = "/books/original.epub"
            assert.are.equal(orig, EpubConverter.prepareDocument(orig, { script = "original" }))
            assert.are.equal(orig, EpubConverter.prepareDocument(orig, {}))
            assert.are.equal(orig, EpubConverter.prepareDocument(orig, nil))
        end)

        it("converts an EPUB archive preserving mimetype first uncompressed and copying binary assets verbatim", function()
            local src_entries = {
                { path = "OEBPS/style.css", mode = "file", data = "body { writing-mode: vertical-rl; }" },
                { path = "mimetype", mode = "file", data = "application/epub+zip" },
                { path = "OEBPS/content.opf", mode = "file", data = '<package xml:lang="zh-CN"><metadata><dc:title>软件</dc:title><dc:language>zh-CN</dc:language></metadata><spine page-progression-direction="ltr"/></package>' },
                { path = "OEBPS/toc.ncx", mode = "file", data = "<ncx><navLabel><text>第一章 软件</text></navLabel></ncx>" },
                { path = "OEBPS/ch1.xhtml", mode = "file", data = '<html lang="zh-CN"><body><p>“鼠标与软件”</p></body></html>' },
                { path = "OEBPS/cover.jpg", mode = "file", size = 14, data = "\255\216\255\224BINARY_JPG" },
                { path = "OEBPS/empty.txt", mode = "file", size = 0, data = "" },
            }

            local written = {}
            local mock_archiver = {
                Reader = {
                    new = function()
                        return {
                            open = function() return true end,
                            iterate = function()
                                local idx = 0
                                return function()
                                    idx = idx + 1
                                    return src_entries[idx]
                                end
                            end,
                            extractToMemory = function(_, p)
                                for _, e in ipairs(src_entries) do
                                    if e.path == p then return e.data end
                                end
                                return nil
                            end,
                            close = function() end,
                        }
                    end,
                },
                Writer = {
                    new = function()
                        local comp = "deflate"
                        local tmp_out
                        return {
                            open = function(_, path)
                                tmp_out = path
                                return true
                            end,
                            setZipCompression = function(_, mode)
                                comp = mode
                                return true
                            end,
                            addFileFromMemory = function(_, path, data)
                                written[#written + 1] = { path = path, data = data, compression = comp }
                                return true
                            end,
                            close = function()
                                local f = assert(io.open(tmp_out, "wb"))
                                f:write("OK")
                                f:close()
                            end,
                        }
                    end,
                },
            }

            local tmp_dir = os.tmpname()
            os.remove(tmp_dir)
            os.execute('mkdir -p "' .. tmp_dir .. '"')
            local dst = tmp_dir .. "/converted.epub"
            local ok, err = EpubConverter.convertEpubFile("/fake/source.epub", dst, {
                script = "traditional",
                use_taiwan_phrases = true,
                convert_punctuation = true,
            }, mock_archiver)
            os.remove(dst)
            os.execute('rmdir "' .. tmp_dir .. '"')

            assert.is_true(ok, err)
            -- mimetype must be written first with "store" compression
            assert.are.equal("mimetype", written[1].path)
            assert.are.equal("store", written[1].compression)
            assert.are.equal("application/epub+zip", written[1].data)

            local by_path = {}
            for _, w in ipairs(written) do
                by_path[w.path] = w
            end
            assert.are.equal("body { writing-mode: vertical-rl; }", by_path["OEBPS/style.css"].data)
            assert.are.equal("\255\216\255\224BINARY_JPG", by_path["OEBPS/cover.jpg"].data)
            assert.are.equal("store", by_path["OEBPS/cover.jpg"].compression)
            assert.is_truthy(by_path["OEBPS/toc.ncx"].data:find("第一章 軟體", 1, true))
            assert.is_truthy(by_path["OEBPS/ch1.xhtml"].data:find("「滑鼠與軟體」", 1, true))
            assert.is_truthy(by_path["OEBPS/content.opf"].data:find("<dc:title>軟體</dc:title>", 1, true))
        end)
    end)

    describe("Original script detection", function()
        it("detects Traditional vs Simplified Chinese from text while ignoring CSS and Japanese", function()
            assert.are.equal("traditional", EpubConverter.detectScriptFromText(
                "這是一個關於軟體與資訊閱讀器的繁體中文測試段落，用來確認閱讀方向與標點符號。"
            ))
            assert.are.equal("simplified", EpubConverter.detectScriptFromText(
                "这是一个关于软件与信息阅读器的简体中文测试段落，用来确认阅读方向与标点符号。"
            ))
            -- Ignores CSS font names in <style> blocks
            local simp_with_tc_css = [[
                <html><head><style>body { font-family: "微軟正黑體", "思源宋體", "標楷體"; }</style></head>
                <body><p>这是一个关于软件与信息阅读器的简体中文测试段落，用来确认阅读方向。</p></body></html>
            ]]
            assert.are.equal("simplified", EpubConverter.detectScriptFromText(simp_with_tc_css, true))
            -- Does not misclassify Japanese text with Shinjitai kanji as Simplified Chinese
            local jp_text = "これは日本語の小説のテストです。国や学校や図書館についての文章を読んでいます。"
            assert.are.equal("other", EpubConverter.detectScriptFromText(jp_text))
        end)

        it("detects script from original EPUB content even when metadata is generic or missing", function()
            local function makeMockArchiver(html)
                local entries = {
                    { path = "OEBPS/ch1.xhtml", mode = "file", size = #html, data = html },
                }
                return {
                    Reader = {
                        new = function()
                            return {
                                open = function() return true end,
                                iterate = function()
                                    local idx = 0
                                    return function()
                                        idx = idx + 1
                                        return entries[idx]
                                    end
                                end,
                                extractToMemory = function(_, path)
                                    for _, e in ipairs(entries) do
                                        if e.path == path then return e.data end
                                    end
                                end,
                                close = function() end,
                            }
                        end,
                    },
                }
            end

            local trad_html = "<p>這本書的內容全部使用繁體中文撰寫，討論閱讀器與軟體開發。</p>"
            local simp_html = "<p>这本书的内容全部使用简体中文撰写，讨论阅读器与软件开发。</p>"
            -- Generic "zh" metadata still resolves from content
            assert.are.equal("traditional", EpubConverter.detectOriginalScript(
                "/fake/trad.epub", { language = "zh" }, makeMockArchiver(trad_html)
            ))
            assert.are.equal("simplified", EpubConverter.detectOriginalScript(
                "/fake/simp.epub", { language = "zh" }, makeMockArchiver(simp_html)
            ))
            -- Content wins even if metadata was mislabeled
            assert.are.equal("simplified", EpubConverter.detectOriginalScript(
                "/fake/simp.epub", { language = "zh-TW" }, makeMockArchiver(simp_html)
            ))
            -- Falls back to metadata when text has no Chinese characters (e.g. image-only book)
            assert.are.equal("traditional", EpubConverter.detectOriginalScript(
                "/fake/img.epub", { language = "zh-TW" }, makeMockArchiver("<p><img src='p1.jpg'/></p>")
            ))
            -- Returns nil for Japanese documents
            assert.is_nil(EpubConverter.detectOriginalScript(
                "/fake/jp.epub", { language = "ja" }, makeMockArchiver("<p>これは日本語の本です。</p>")
            ))
        end)
    end)
end)
