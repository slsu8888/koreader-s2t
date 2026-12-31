--[[--
EPUB / XHTML / TXT Traditional <-> Simplified Chinese converter with transparent
disk caching for KOReader.

Preserves original EPUB files untouched and writes converted copies into
KOReader's cache directory so DocSettings, bookmarks, highlights, and reading
history remain bound to the original book path.
]]

local OpenCC = require("chinese/opencc")

local EpubConverter = {}

-- Increment whenever conversion output format changes so stale cache files refresh automatically.
EpubConverter.CACHE_VERSION = 1
EpubConverter.MAX_CACHED_FILES = 20

local sub = string.sub
local concat = table.concat

--- Resolve the OpenCC pipeline name from user-facing Chinese script options.
-- @tparam table opts { script = "traditional"|"simplified"|"original", use_taiwan_phrases = bool }
-- @treturn string|nil OpenCC mode name, or nil when script is "original"
function EpubConverter.resolveOpenCCMode(opts)
    if not opts then return nil end
    local script = opts.script
    if script == "traditional" then
        if opts.use_taiwan_phrases == false then
            return "s2tw"
        end
        return "s2twp"
    elseif script == "simplified" then
        if opts.use_taiwan_phrases == false then
            return "tw2s"
        end
        return "tw2sp"
    end
    return nil
end

--- Convert a plain text string according to script, Taiwan phrase, and punctuation options.
function EpubConverter.convertText(text, opts)
    if not text or text == "" then
        return text
    end
    local mode = EpubConverter.resolveOpenCCMode(opts)
    if not mode then
        return text
    end

    local converted, err = OpenCC.convert(text, mode, opts.dict_dir)
    if not converted then
        return nil, err
    end

    if opts.convert_punctuation ~= false then
        if opts.script == "traditional" then
            converted = OpenCC.convertTaiwanPunctuation(converted)
        elseif opts.script == "simplified" then
            converted = OpenCC.convertSimplifiedPunctuation(converted)
        end
    end

    return converted
end

local function escapeXmlText(s)
    return (s:gsub("&", "&amp;")
             :gsub("<", "&lt;")
             :gsub(">", "&gt;"))
end

--- Update or insert `lang` and `xml:lang` attributes on an `<html ...>` start tag.
local function updateHtmlLangAttributes(tag, lang)
    if not lang or lang == "" then
        return tag
    end
    -- Self-closing or regular start tag suffix
    local is_self_closing = tag:sub(-2) == "/>"
    local closing = is_self_closing and "/>" or ">"
    local body = is_self_closing and tag:sub(1, -3) or tag:sub(1, -2)

    if body:find("%f[%w_-]xml:lang%s*=") then
        body = body:gsub('(%f[%w_-]xml:lang%s*=%s*)(["\'])[^"\']*%2', '%1"' .. lang .. '"', 1)
    else
        body = body .. ' xml:lang="' .. lang .. '"'
    end

    -- Match standalone `lang=` (not preceded by `:` or word/hyphen char)
    local lang_replaced = false
    body = body:gsub('([%s])lang(%s*=%s*)(["\'])[^"\']*%3', function(ws, eq)
        if not lang_replaced then
            lang_replaced = true
            return ws .. 'lang' .. eq .. '"' .. lang .. '"'
        end
    end)
    if not lang_replaced then
        body = body .. ' lang="' .. lang .. '"'
    end

    return body .. closing
end

--- Convert a text node containing optional XML entities without corrupting entities.
local function convertTextNodeSegment(segment, opts)
    if segment == "" or not segment:find("%S") then
        return segment
    end

    local out = {}
    local pos = 1
    local len = #segment
    local convert_punct = opts.convert_punctuation ~= false
    local is_trad = opts.script == "traditional"

    while pos <= len do
        local amp = segment:find("&", pos, true)
        if not amp then
            local tail = sub(segment, pos)
            if tail:find("%S") then
                local conv = EpubConverter.convertText(tail, opts)
                out[#out + 1] = escapeXmlText(conv or tail)
            else
                out[#out + 1] = tail
            end
            break
        end

        -- Check if `&` starts a valid XML entity (`&name;`, `&#123;`, `&#x1F;`)
        local ent_s, ent_e = segment:find("^&[#%w][%w%.-]*;", amp)
        if ent_s then
            if amp > pos then
                local chunk = sub(segment, pos, amp - 1)
                if chunk:find("%S") then
                    local conv = EpubConverter.convertText(chunk, opts)
                    out[#out + 1] = escapeXmlText(conv or chunk)
                else
                    out[#out + 1] = chunk
                end
            end

            local entity = sub(segment, ent_s, ent_e)
            if is_trad and convert_punct then
                if entity == "&ldquo;" then
                    out[#out + 1] = "「"
                elseif entity == "&rdquo;" then
                    out[#out + 1] = "」"
                elseif entity == "&lsquo;" then
                    out[#out + 1] = "『"
                elseif entity == "&rsquo;" then
                    out[#out + 1] = "』"
                elseif entity == "&hellip;" then
                    out[#out + 1] = "……"
                elseif entity == "&mdash;" then
                    out[#out + 1] = "——"
                else
                    out[#out + 1] = entity
                end
            else
                out[#out + 1] = entity
            end
            pos = ent_e + 1
        else
            -- Bare `&` not forming an entity: convert up to and including `&`
            local chunk = sub(segment, pos, amp)
            local conv = EpubConverter.convertText(chunk, opts)
            out[#out + 1] = escapeXmlText(conv or chunk)
            pos = amp + 1
        end
    end

    return concat(out)
end

--- Find the closing `>` of an XML tag, respecting single and double quoted attribute values.
local function findTagEnd(xml, start_pos)
    local len = #xml
    local i = start_pos
    while i <= len do
        local p = xml:find('[>"\']', i)
        if not p then
            return len
        end
        local ch = sub(xml, p, p)
        if ch == ">" then
            return p
        end
        -- Skip to matching quote
        local close_q = xml:find(ch, p + 1, true)
        if not close_q then
            return len
        end
        i = close_q + 1
    end
    return len
end

--- Safely convert text nodes inside XML/XHTML/HTML/NCX/FB2 without touching
-- tags, attributes, comments, CDATA, processing instructions, DOCTYPE,
-- `<style>`, or `<script>` blocks.
function EpubConverter.convertXmlTextNodes(xml, opts, extra)
    if not xml or xml == "" then
        return xml
    end
    if not EpubConverter.resolveOpenCCMode(opts) then
        return xml
    end

    local target_language = extra and extra.target_language
    local out = {}
    local len = #xml
    local pos = 1

    while pos <= len do
        local lt = xml:find("<", pos, true)
        if not lt then
            out[#out + 1] = convertTextNodeSegment(sub(xml, pos), opts)
            break
        end

        if lt > pos then
            out[#out + 1] = convertTextNodeSegment(sub(xml, pos, lt - 1), opts)
        end

        local next4 = sub(xml, lt, lt + 3)
        local next2 = sub(xml, lt, lt + 1)

        if next4 == "<!--" then
            -- XML comment
            local close = xml:find("-->", lt + 4, true)
            local tok_end = close and (close + 2) or len
            out[#out + 1] = sub(xml, lt, tok_end)
            pos = tok_end + 1
        elseif sub(xml, lt, lt + 8) == "<![CDATA[" then
            -- CDATA block
            local close = xml:find("]]>", lt + 9, true)
            local tok_end = close and (close + 2) or len
            out[#out + 1] = sub(xml, lt, tok_end)
            pos = tok_end + 1
        elseif next2 == "<?" then
            -- Processing instruction
            local close = xml:find("?>", lt + 2, true)
            local tok_end = close and (close + 1) or len
            out[#out + 1] = sub(xml, lt, tok_end)
            pos = tok_end + 1
        elseif next2 == "<!" then
            -- DOCTYPE or other declaration
            local tok_end = findTagEnd(xml, lt + 2)
            out[#out + 1] = sub(xml, lt, tok_end)
            pos = tok_end + 1
        else
            local tok_end = findTagEnd(xml, lt + 1)
            local tag = sub(xml, lt, tok_end)
            local lower_name = tag:match("^<%s*([%a][%w:%-_]*)")
            if lower_name then
                lower_name = lower_name:lower()
            end

            if (lower_name == "style" or lower_name == "script") and tag:sub(-2) ~= "/>" then
                -- Skip entire <style>...</style> or <script>...</script> block verbatim
                local lower_rest = sub(xml, tok_end + 1):lower()
                local _, close_e = lower_rest:find("</%s*" .. lower_name .. "%s*>")
                if close_e then
                    local abs_end = tok_end + close_e
                    out[#out + 1] = sub(xml, lt, abs_end)
                    pos = abs_end + 1
                else
                    out[#out + 1] = tag
                    pos = tok_end + 1
                end
            elseif target_language and lower_name == "html" then
                out[#out + 1] = updateHtmlLangAttributes(tag, target_language)
                pos = tok_end + 1
            else
                out[#out + 1] = tag
                pos = tok_end + 1
            end
        end
    end

    return concat(out)
end

--- Convert Chinese metadata elements and update language declarations in OPF XML
-- while preserving spine direction, manifest, and all other EPUB structure.
function EpubConverter.convertOpfXml(opf_xml, opts)
    if not opf_xml or opf_xml == "" then
        return opf_xml
    end
    if not EpubConverter.resolveOpenCCMode(opts) then
        return opf_xml
    end

    local target_lang = opts.script == "traditional" and "zh-Hant" or "zh-Hans"
    local opf = opf_xml

    -- Update <package ... xml:lang="..."> only if currently Chinese or already set
    opf = opf:gsub("(<package%f[%s>][^>]*>)", function(pkg_tag)
        if pkg_tag:find('%f[%w_-]xml:lang%s*=%s*["\'][zZ][hH]') then
            return pkg_tag:gsub('(%f[%w_-]xml:lang%s*=%s*)(["\'])[^"\']*%2', '%1"' .. target_lang .. '"', 1)
        end
        return pkg_tag
    end, 1)

    -- Update Chinese <dc:language> tags to match converted script
    opf = opf:gsub("(<dc:language%f[%s>][^>]*>)([^<]*)(</dc:language>)", function(open_t, val, close_t)
        local trimmed = val:match("^%s*(.-)%s*$")
        if trimmed:lower():match("^zh") then
            return open_t .. target_lang .. close_t
        end
        return open_t .. val .. close_t
    end)

    -- Convert human-readable Dublin Core metadata fields
    local dc_fields = { "title", "creator", "publisher", "description", "subject" }
    for _, field in ipairs(dc_fields) do
        opf = opf:gsub("(<dc:" .. field .. "%f[%s>][^>]*>)(.-)(</dc:" .. field .. ">)", function(open_t, inner, close_t)
            return open_t .. convertTextNodeSegment(inner, opts) .. close_t
        end)
    end

    return opf
end

-- Simple deterministic 64-bit FNV-1a-style hex hash (two 32-bit halves) with zero external deps
local function simpleHashHex(str)
    local h1 = 2166136261
    local h2 = 33554467
    for i = 1, #str do
        local b = string.byte(str, i)
        h1 = (h1 * 16777619 + b) % 4294967296
        h2 = (h2 * 16777213 + b * (i % 251 + 1)) % 4294967296
    end
    return string.format("%08x%08x", h1, h2)
end

local function getFileExtension(path)
    if not path then return "" end
    local ext = path:match("%.([^/%.]+)$")
    return ext and ext:lower() or ""
end

local ALREADY_COMPRESSED_EXTS = {
    jpg = true, jpeg = true, png = true, gif = true, webp = true,
    woff = true, woff2 = true, mp3 = true, mp4 = true, ogg = true, zip = true,
}

local XML_CONTENT_EXTS = {
    xhtml = true, html = true, htm = true,
}

--- Convert an EPUB archive into `dst_path` using KOReader's Archiver (libarchive).
-- Streams entries one-by-one so large illustrated EPUBs do not exhaust RAM on
-- memory-constrained e-readers (e.g., 256 MB Kindle PW2).
function EpubConverter.convertEpubFile(src_path, dst_path, opts, archiver_mod)
    local Archiver = archiver_mod or require("ffi/archiver")
    local reader = Archiver.Reader:new()
    if not reader:open(src_path) then
        return false, "Failed to open EPUB archive: " .. tostring(src_path)
    end

    local tmp_path = dst_path .. ".tmp"
    local writer = Archiver.Writer:new{}
    if not writer:open(tmp_path, "epub") then
        reader:close()
        return false, "Failed to create converted EPUB: " .. tostring(tmp_path)
    end

    local target_lang = opts.script == "traditional" and "zh-Hant" or "zh-Hans"
    local mtime = os.time()

    local function failWrite(msg)
        reader:close()
        writer:close()
        os.remove(tmp_path)
        return false, msg
    end

    -- 1. Write `mimetype` first and uncompressed per EPUB OCF specification
    writer:setZipCompression("store")
    if not writer:addFileFromMemory("mimetype", "application/epub+zip", mtime) then
        return failWrite("Failed to write EPUB mimetype entry: " .. tostring(writer.err))
    end

    -- 2. Stream remaining entries one-by-one, converting XHTML/HTML, NCX, and OPF text nodes
    local current_comp = "store"
    for entry in reader:iterate() do
        if entry.mode == "file" and entry.path ~= "mimetype" then
            local data
            if entry.size == 0 then
                data = ""
            else
                data = reader:extractToMemory(entry.path)
            end
            if data == nil then
                return failWrite("Failed to extract EPUB entry '" .. tostring(entry.path) .. "': " .. tostring(reader.err))
            end

            local ext = getFileExtension(entry.path)
            local out_data = data

            if XML_CONTENT_EXTS[ext] then
                out_data = EpubConverter.convertXmlTextNodes(data, opts, {
                    target_language = target_lang,
                })
            elseif ext == "ncx" then
                out_data = EpubConverter.convertXmlTextNodes(data, opts)
            elseif ext == "opf" then
                out_data = EpubConverter.convertOpfXml(data, opts)
            end

            local desired_comp = ALREADY_COMPRESSED_EXTS[ext] and "store" or "deflate"
            if desired_comp ~= current_comp then
                writer:setZipCompression(desired_comp)
                current_comp = desired_comp
            end
            if not writer:addFileFromMemory(entry.path, out_data, mtime) then
                return failWrite("Failed to write EPUB entry '" .. tostring(entry.path) .. "': " .. tostring(writer.err))
            end
        end
    end

    reader:close()
    writer:close()
    os.remove(dst_path)
    local ok, rename_err = os.rename(tmp_path, dst_path)
    if not ok then
        os.remove(tmp_path)
        return false, "Failed to finalize converted EPUB: " .. tostring(rename_err)
    end
    return true
end

--- Convert a standalone text / HTML / FB2 file into `dst_path`.
-- Plain TXT/MD files are streamed line-by-line so multi-megabyte web novels stay
-- within a tiny memory footprint on 256 MB Kindles.
function EpubConverter.convertSingleFile(src_path, dst_path, opts)
    local ext = getFileExtension(src_path)
    local is_xml = (ext == "html" or ext == "htm" or ext == "xhtml" or ext == "fb2" or ext == "xml")
    local tmp_path = dst_path .. ".tmp"

    if not is_xml then
        local f, err = io.open(src_path, "rb")
        if not f then
            return false, "Failed to open source file: " .. tostring(err)
        end
        local out_f, werr = io.open(tmp_path, "wb")
        if not out_f then
            f:close()
            return false, "Failed to write converted file: " .. tostring(werr)
        end
        while true do
            local line = f:read("*L")
            if not line then break end
            local converted, cerr = EpubConverter.convertText(line, opts)
            if not converted then
                f:close()
                out_f:close()
                os.remove(tmp_path)
                return false, cerr or "Failed to convert text content"
            end
            local wok, write_err = out_f:write(converted)
            if not wok then
                f:close()
                out_f:close()
                os.remove(tmp_path)
                return false, "Failed to write converted file: " .. tostring(write_err)
            end
        end
        f:close()
        out_f:close()
    else
        local f, err = io.open(src_path, "rb")
        if not f then
            return false, "Failed to open source file: " .. tostring(err)
        end
        local content = f:read("*a")
        f:close()

        local target_lang = opts.script == "traditional" and "zh-Hant" or "zh-Hans"
        local converted = EpubConverter.convertXmlTextNodes(content, opts, {
            target_language = (ext == "html" or ext == "htm" or ext == "xhtml") and target_lang or nil,
        })
        if not converted then
            return false, "Failed to convert text content"
        end

        local out_f, werr = io.open(tmp_path, "wb")
        if not out_f then
            return false, "Failed to write converted file: " .. tostring(werr)
        end
        local wok, write_err = out_f:write(converted)
        out_f:close()
        if not wok then
            os.remove(tmp_path)
            return false, "Failed to write converted file: " .. tostring(write_err)
        end
    end

    os.remove(dst_path)
    local ok, rename_err = os.rename(tmp_path, dst_path)
    if not ok then
        os.remove(tmp_path)
        return false, "Failed to finalize converted file: " .. tostring(rename_err)
    end
    return true
end

local function ensureDir(dir_path, lfs_mod)
    if lfs_mod then
        local mode = lfs_mod.attributes(dir_path, "mode")
        if mode == "directory" then
            return true
        end
        -- Create parent directories iteratively
        local acc = dir_path:sub(1, 1) == "/" and "/" or ""
        for part in dir_path:gmatch("[^/]+") do
            acc = (acc == "" or acc == "/") and (acc .. part) or (acc .. "/" .. part)
            if lfs_mod.attributes(acc, "mode") ~= "directory" then
                lfs_mod.mkdir(acc)
            end
        end
        return lfs_mod.attributes(dir_path, "mode") == "directory"
    end
    os.execute('mkdir -p "' .. dir_path:gsub('"', '\\"') .. '"')
    return true
end

local function pruneCacheDir(cache_dir, max_files, lfs_mod)
    if not lfs_mod or not max_files or max_files <= 0 then
        return
    end
    local files = {}
    for name in lfs_mod.dir(cache_dir) do
        if name ~= "." and name ~= ".." and not name:match("%.tmp$") then
            local full = cache_dir .. "/" .. name
            local attr = lfs_mod.attributes(full)
            if attr and attr.mode == "file" then
                files[#files + 1] = { path = full, mtime = attr.modification or 0 }
            end
        end
    end
    if #files <= max_files then
        return
    end
    table.sort(files, function(a, b) return a.mtime < b.mtime end)
    local to_remove = #files - max_files
    for i = 1, to_remove do
        os.remove(files[i].path)
    end
end

local SUPPORTED_EXTS = {
    epub = true, epub3 = true,
    html = true, htm = true, xhtml = true,
    txt = true, md = true, fb2 = true,
}

--- Check whether a file extension is supported for Chinese script conversion.
function EpubConverter.isSupportedFile(file_path)
    local ext = getFileExtension(file_path)
    return SUPPORTED_EXTS[ext] == true
end

-- Strictly disjoint high-frequency Simplified-only vs Traditional-only characters
-- (verified against OpenCC STCharacters.txt, TSCharacters.txt, and TWVariants.txt
-- so ambiguous one-to-many characters such as 后/台/干/面/里/只/余 are excluded).
local SIMPLIFIED_ONLY_CHARS_STR =
    "这为国来时说们对经会发过还从现实两样动进学点电机关开长问间头书体车东风马鱼鸟见贝页门飞气无应与专业万"
    .. "个没让认话该请读变资质费错钱难离题类愿爱觉听写画给结统继续网线练终级约红纪纯纸细组织维综绿编缩运远"
    .. "连迟选递逻遗边达违邓郑邻邮钟铁银铜锦键镇镜链销锁锅锋锐陆陈阳阴阶际险随隐杂鸡雾顶项顺顽顾顿颁颂预领颇"
    .. "颈频颗额颜颠饭饮饰饱饲饼馆驱驻驾骂验骑骗骚骤鲜鸣鸭鸿鹅鹰麦党齐齿龄龙龟"
    .. "义习乡买乱争产亲亿仅仓仪价众优伤伦伪传俩债倾偿储儿兰兴养兽册军农决况冻净减几凤凭凯击刘则刚创删剂剑剧"
    .. "劝办务励劲劳势勋医区华协单卖卫却厂厅历压厌厕厨厦县参双叠叶号叹吓吗吨启员呜响唤啸喷严团园围图圆圣场块"
    .. "坚坛坝坟坠垒垦垫墙壮声壳处备够夸夹夺奋奖奥妆妇妈娇娱婴婶孙宁宝审宪宫宽宾寝寻导寿将尔尘尝尧尴尽层属岁"
    .. "岂岗岛岭岳峡崭币帅师帐帘带帧帮常帽广庄庆库庙庞废异弃张弥弯弹强归录彻径复忆忧怀态怜总恋恒恳恶恼悦悬"
    .. "悯闷惊惧惨惩惫惯懒戏战扑执扩扫扬扰抚抛抢护报担拟拥拦拧拨择挚挡挣挤挥损捡换捣据掷搀搁搂搅携摄摆摇摊撑"
    .. "词诚评识诉诊译试诗询详语误诱谨谦谢谣谱议许设访证记讲论诸课调谈谋谓谜"

local TRADITIONAL_ONLY_CHARS_STR =
    "這爲為國來時說們對經會發過還從現實兩樣動進學點電機關開長問間頭書體車東風馬魚鳥見貝頁門飛氣無應與專業萬"
    .. "個沒讓認話該請讀變資質費錯錢難離題類願愛覺聽寫畫給結統繼續網線練終級約紅紀純紙細組織維綜綠編縮運遠"
    .. "連遲選遞邏遺邊達違鄧鄭鄰郵鍾鐘鐵銀銅錦鍵鎮鏡鏈銷鎖鍋鋒銳陸陳陽陰階際險隨隱雜雞霧頂項順頑顧頓頒頌預領頗"
    .. "頸頻顆額顏顛飯飲飾飽飼餅館驅駐駕罵驗騎騙騷驟鮮鳴鴨鴻鵝鷹麥黨齊齒齡龍龜"
    .. "義習鄉買亂爭產親億僅倉儀價衆眾優傷倫僞偽傳倆債傾償儲兒蘭興養獸冊軍農決況凍淨減幾鳳憑凱擊劉則剛創刪劑劍劇"
    .. "勸辦務勵勁勞勢勳醫區華協單賣衛卻廠廳歷壓厭廁廚廈縣參雙疊葉號嘆嚇嗎噸啓啟員嗚響喚嘯噴嚴團園圍圖圓聖場塊"
    .. "堅壇壩墳墜壘墾墊牆壯聲殼處備夠誇夾奪奮獎奧妝婦媽嬌娛嬰嬸孫寧寶審憲宮寬賓寢尋導壽將爾塵嘗堯尷盡層屬歲"
    .. "豈崗島嶺嶽峽嶄幣帥師帳簾帶幀幫常帽廣莊慶庫廟龐廢異棄張彌彎彈強歸錄徹徑復憶憂懷態憐總戀恆懇惡惱悅懸"
    .. "憫悶驚懼慘懲憊慣懶戲戰撲執擴掃揚擾撫拋搶護報擔擬擁攔擰撥擇摯擋掙擠揮損撿換搗據擲攙擱摟攪攜攝擺搖攤撐"
    .. "詞誠評識訴診譯試詩詢詳語誤誘謹謙謝謠譜議許設訪證記講論諸課調談謀謂謎裏裡麼"

local SIMPLIFIED_CHAR_SET
local TRADITIONAL_CHAR_SET

local function buildCharSet(str)
    local set = {}
    local i = 1
    local len = #str
    while i <= len do
        local b = string.byte(str, i)
        local clen = b < 0x80 and 1 or (b < 0xE0 and 2 or (b < 0xF0 and 3 or 4))
        set[sub(str, i, i + clen - 1)] = true
        i = i + clen
    end
    return set
end

local function ensureDetectionTables()
    if not SIMPLIFIED_CHAR_SET then
        SIMPLIFIED_CHAR_SET = buildCharSet(SIMPLIFIED_ONLY_CHARS_STR)
        TRADITIONAL_CHAR_SET = buildCharSet(TRADITIONAL_ONLY_CHARS_STR)
    end
end

local function tallyPlainText(counts, text, max_bytes)
    ensureDetectionTables()
    local simp_set = SIMPLIFIED_CHAR_SET
    local trad_set = TRADITIONAL_CHAR_SET
    local len = #text
    local limit = max_bytes and math.min(len, max_bytes) or len
    local i = 1
    while i <= limit do
        local b1 = string.byte(text, i)
        if b1 < 0x80 then
            i = i + 1
        elseif b1 < 0xE0 then
            i = i + 2
        elseif b1 < 0xF0 then
            if i + 2 <= len then
                if b1 == 0xE3 then
                    local b2 = string.byte(text, i + 1)
                    -- Hiragana / Katakana (U+3040..U+30FF -> E3 81 80 .. E3 83 BF)
                    if b2 >= 0x81 and b2 <= 0x83 then
                        counts.kana = counts.kana + 1
                    end
                elseif b1 >= 0xE4 and b1 <= 0xE9 then
                    counts.cjk = counts.cjk + 1
                    local ch = sub(text, i, i + 2)
                    if trad_set[ch] then
                        counts.trad = counts.trad + 1
                    elseif simp_set[ch] then
                        counts.simp = counts.simp + 1
                    end
                end
            end
            i = i + 3
        else
            i = i + 4
        end
    end
    counts.bytes = counts.bytes + limit
end

local function tallyMarkupText(counts, xml, max_bytes)
    local len = #xml
    local pos = 1
    local scanned = 0
    while pos <= len and scanned < max_bytes do
        local lt = xml:find("<", pos, true)
        if not lt then
            local tail = sub(xml, pos)
            local rem = max_bytes - scanned
            tallyPlainText(counts, tail, rem)
            break
        end
        if lt > pos then
            local seg = sub(xml, pos, lt - 1)
            local rem = max_bytes - scanned
            local take = math.min(#seg, rem)
            tallyPlainText(counts, seg, take)
            scanned = scanned + take
        end
        local next4 = sub(xml, lt, lt + 3)
        local next2 = sub(xml, lt, lt + 1)
        if next4 == "<!--" then
            local close = xml:find("-->", lt + 4, true)
            pos = close and (close + 3) or (len + 1)
        elseif sub(xml, lt, lt + 8) == "<![CDATA[" then
            local close = xml:find("]]>", lt + 9, true)
            pos = close and (close + 3) or (len + 1)
        elseif next2 == "<?" then
            local close = xml:find("?>", lt + 2, true)
            pos = close and (close + 2) or (len + 1)
        else
            local tok_end = findTagEnd(xml, lt + 1)
            local tag = sub(xml, lt, tok_end)
            local lower_name = tag:match("^<%s*([%a][%w:%-_]*)")
            if lower_name then
                lower_name = lower_name:lower()
            end
            if (lower_name == "style" or lower_name == "script") and tag:sub(-2) ~= "/>" then
                local lower_rest = sub(xml, tok_end + 1):lower()
                local _, close_e = lower_rest:find("</%s*" .. lower_name .. "%s*>")
                pos = close_e and (tok_end + close_e + 1) or (tok_end + 1)
            else
                pos = tok_end + 1
            end
        end
    end
end

local function classifyCounts(counts)
    local cjk_and_kana = counts.cjk + counts.kana
    -- Japanese books contain Hiragana/Katakana alongside Shinjitai kanji; do not misclassify them as Simplified Chinese.
    if counts.kana >= 10 and cjk_and_kana > 0 and counts.kana * 10 >= cjk_and_kana then
        return "other"
    end
    local total = counts.trad + counts.simp
    if total >= 5 then
        if counts.trad * 4 >= total * 3 then
            return "traditional"
        elseif counts.simp * 4 >= total * 3 then
            return "simplified"
        end
    end
    return nil
end

--- Detect whether a text sample is primarily Traditional or Simplified Chinese.
-- @tparam string text Plain text or HTML/XHTML markup
-- @tparam[opt] boolean is_markup Whether to strip tags and `<style>`/`<script>` blocks
-- @treturn string|nil `"traditional"`, `"simplified"`, `"other"` (e.g. Japanese), or `nil` if inconclusive
function EpubConverter.detectScriptFromText(text, is_markup)
    if type(text) ~= "string" or text == "" then
        return nil
    end
    local counts = { trad = 0, simp = 0, cjk = 0, kana = 0, bytes = 0 }
    if is_markup then
        tallyMarkupText(counts, text, 32768)
    else
        tallyPlainText(counts, text, 32768)
    end
    return classifyCounts(counts)
end

--- Detect script hint from a BCP-47 / EPUB language tag (`doc_props.language`).
-- Returns `"traditional"`, `"simplified"`, `"other"` (Japanese), or `nil`.
function EpubConverter.detectScriptFromLanguage(lang)
    if type(lang) ~= "string" or lang == "" then
        return nil
    end
    local lower = lang:lower():match("^%s*(.-)%s*$")
    if lower == "ja" or lower:match("^ja[_%-]") or lower == "jpn" then
        return "other"
    end
    if lower:match("^zh[_%-]tw") or lower:match("^zh[_%-]hk")
            or lower:match("^zh[_%-]mo") or lower:match("^zh[_%-]hant") then
        return "traditional"
    end
    if lower:match("^zh[_%-]cn") or lower:match("^zh[_%-]sg")
            or lower:match("^zh[_%-]hans") then
        return "simplified"
    end
    return nil
end

local MARKUP_DETECT_EXTS = {
    xhtml = true, html = true, htm = true, ncx = true, fb2 = true,
}

--- Detect whether the original document at `file_path` is Traditional or Simplified Chinese.
-- Samples text from the original file (fast, low-memory) and falls back to `doc_props.language`
-- only when text sampling is inconclusive.
-- @treturn string|nil `"traditional"`, `"simplified"`, or `nil` (non-Chinese / mixed / unknown)
function EpubConverter.detectOriginalScript(file_path, doc_props, archiver_mod)
    local lang_hint = EpubConverter.detectScriptFromLanguage(doc_props and doc_props.language)
    if lang_hint == "other" then
        return nil
    end

    if type(file_path) == "string" and file_path ~= "" and EpubConverter.isSupportedFile(file_path) then
        local ext = getFileExtension(file_path)
        local counts = { trad = 0, simp = 0, cjk = 0, kana = 0, bytes = 0 }

        if ext == "epub" or ext == "epub3" then
            local ok_arch, Archiver = pcall(function()
                return archiver_mod or require("ffi/archiver")
            end)
            if ok_arch and Archiver then
                local reader = Archiver.Reader:new()
                if reader:open(file_path) then
                    local inspected = 0
                    for entry in reader:iterate() do
                        if entry.mode == "file" and entry.size and entry.size > 0 then
                            local e_ext = getFileExtension(entry.path)
                            if XML_CONTENT_EXTS[e_ext] or e_ext == "ncx" then
                                local data = reader:extractToMemory(entry.path)
                                if data and data ~= "" then
                                    local budget = 32768 - counts.bytes
                                    if budget <= 0 then
                                        break
                                    end
                                    tallyMarkupText(counts, data, budget)
                                    inspected = inspected + 1
                                    if counts.trad + counts.simp >= 80
                                            or (counts.kana >= 40 and counts.kana * 10 >= counts.cjk + counts.kana)
                                            or inspected >= 12
                                            or counts.bytes >= 32768 then
                                        break
                                    end
                                end
                            end
                        end
                    end
                    reader:close()
                end
            end
        else
            local fh = io.open(file_path, "rb")
            if fh then
                local sample = fh:read(32768)
                fh:close()
                if sample and sample ~= "" then
                    if MARKUP_DETECT_EXTS[ext] then
                        tallyMarkupText(counts, sample, 32768)
                    else
                        tallyPlainText(counts, sample, 32768)
                    end
                end
            end
        end

        local detected = classifyCounts(counts)
        if detected == "traditional" or detected == "simplified" then
            return detected
        elseif detected == "other" then
            return nil
        end
    end

    if lang_hint == "traditional" or lang_hint == "simplified" then
        return lang_hint
    end
    return nil
end

--- Build the deterministic cache file path for a converted document.
function EpubConverter.getCachePath(original_path, opts, lfs_mod)
    local cache_dir = opts.cache_dir
    if not cache_dir then
        local DataStorage = require("datastorage")
        local base_dir = (DataStorage.getFullDataDir and DataStorage:getFullDataDir())
            or DataStorage:getDataDir()
        cache_dir = base_dir .. "/cache/chinese_conv"
    end

    local size, mtime = 0, 0
    if lfs_mod then
        local attr = lfs_mod.attributes(original_path)
        if attr then
            size = attr.size or 0
            mtime = attr.modification or 0
        end
    end

    local mode = EpubConverter.resolveOpenCCMode(opts) or "original"
    local punct_flag = opts.convert_punctuation == false and "nopunct" or "punct"
    local key_str = table.concat({
        "v" .. tostring(EpubConverter.CACHE_VERSION),
        tostring(original_path),
        tostring(size),
        tostring(mtime),
        tostring(opts.script or "original"),
        mode,
        punct_flag,
    }, "|")

    local ext = getFileExtension(original_path)
    local suffix = ext ~= "" and ("." .. ext) or ""
    return cache_dir .. "/" .. simpleHashHex(key_str) .. "_" .. mode .. suffix, cache_dir
end

--- Return the path that CREngine should load for `original_path` under `opts`.
-- When `opts.script` is `"original"` or unsupported, returns `original_path` directly.
-- Otherwise converts once into the cache directory and returns the cached file path.
function EpubConverter.prepareDocument(original_path, opts, deps)
    if not opts or not EpubConverter.resolveOpenCCMode(opts) then
        return original_path
    end
    if not EpubConverter.isSupportedFile(original_path) then
        return original_path
    end

    local lfs_mod = deps and deps.lfs
    if not lfs_mod then
        local ok, l = pcall(require, "libs/libkoreader-lfs")
        if ok then lfs_mod = l end
    end
    local archiver_mod = deps and deps.archiver

    local cache_path, cache_dir = EpubConverter.getCachePath(original_path, opts, lfs_mod)

    -- Fast path: reuse valid cached file
    if lfs_mod then
        local attr = lfs_mod.attributes(cache_path)
        if attr and attr.mode == "file" and (attr.size or 0) > 0 then
            return cache_path
        end
    else
        local probe = io.open(cache_path, "rb")
        if probe then
            probe:close()
            return cache_path
        end
    end

    ensureDir(cache_dir, lfs_mod)

    local ext = getFileExtension(original_path)
    local ok, err
    if ext == "epub" or ext == "epub3" then
        ok, err = EpubConverter.convertEpubFile(original_path, cache_path, opts, archiver_mod)
    else
        ok, err = EpubConverter.convertSingleFile(original_path, cache_path, opts)
    end

    -- Release ~6 MB of OpenCC tables once the converted file is written to disk,
    -- keeping memory usage low on older Kindle devices (e.g., 256 MB PW2).
    if not (opts and opts.keep_dict_cache) then
        OpenCC.clearCache()
        collectgarbage("collect")
    end

    if not ok then
        return nil, err
    end

    pruneCacheDir(cache_dir, EpubConverter.MAX_CACHED_FILES, lfs_mod)
    return cache_path
end

return EpubConverter
