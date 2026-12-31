--[[--
Pure-Lua OpenCC-compatible Traditional <-> Simplified Chinese converter
with Taiwan publishing punctuation normalization.

Uses official OpenCC (Apache-2.0) dictionaries bundled under resources/opencc/
and lazy-loads them on first use so Original EPUB reading has zero memory
or startup overhead.
]]

local OpenCC = {}

local DEFAULT_DICT_DIR = "resources/opencc"

-- Conversion pipelines mirroring OpenCC configs (s2twp, s2tw, s2t, tw2sp, tw2s, t2s).
-- Within each stage, earlier dictionary files have higher priority on identical keys.
local PIPELINES = {
    s2t = {
        { "STPhrases.txt", "STCharacters.txt" },
    },
    s2tw = {
        { "STPhrases.txt", "STCharacters.txt" },
        { "TWVariantsPhrases.txt", "TWVariants.txt" },
    },
    s2twp = {
        { "STPhrases.txt", "STCharacters.txt" },
        { "TWPhrases.txt" },
        { "TWVariantsPhrases.txt", "TWVariants.txt" },
    },
    t2s = {
        { "TSPhrases.txt", "TSCharacters.txt" },
    },
    tw2s = {
        { "TWVariantsRevPhrases.txt", "TWVariantsRev.txt" },
        { "TSPhrases.txt", "TSCharacters.txt" },
    },
    tw2sp = {
        { "TWVariantsRevPhrases.txt", "TWVariantsRev.txt" },
        { "TWPhrasesRev.txt" },
        { "TSPhrases.txt", "TSCharacters.txt" },
    },
}

-- Cache of loaded stage tables keyed by "<dict_dir>::<joined_file_list>"
local stage_cache = {}
-- Cache of compiled pipelines keyed by "<dict_dir>::<mode>"
local pipeline_cache = {}

local byte = string.byte
local sub = string.sub
local concat = table.concat

--- Return UTF-8 sequence byte length from its leading byte.
local function utf8CharLen(b)
    if b < 0x80 then
        return 1
    elseif b < 0xE0 then
        return 2
    elseif b < 0xF0 then
        return 3
    else
        return 4
    end
end

--- Decode a UTF-8 character starting at byte index `i` into its Unicode codepoint.
local function utf8Codepoint(s, i, clen)
    if clen == 1 then
        return byte(s, i)
    elseif clen == 2 then
        local b1, b2 = byte(s, i, i + 1)
        if not b2 then return 0 end
        return (b1 - 0xC0) * 64 + (b2 - 0x80)
    elseif clen == 3 then
        local b1, b2, b3 = byte(s, i, i + 2)
        if not b3 then return 0 end
        return (b1 - 0xE0) * 4096 + (b2 - 0x80) * 64 + (b3 - 0x80)
    elseif clen == 4 then
        local b1, b2, b3, b4 = byte(s, i, i + 3)
        if not b4 then return 0 end
        return (b1 - 0xF0) * 262144 + (b2 - 0x80) * 4096 + (b3 - 0x80) * 64 + (b4 - 0x80)
    end
    return 0
end

local function isCjkUnified(cp)
    return (cp >= 0x4E00 and cp <= 0x9FFF)
        or (cp >= 0x3400 and cp <= 0x4DBF)
        or (cp >= 0xF900 and cp <= 0xFAFF)
        or (cp >= 0x20000 and cp <= 0x2EBEF)
end

local function hasCjkUnified(s)
    local len = #s
    local i = 1
    while i <= len do
        local b = byte(s, i)
        local clen = utf8CharLen(b)
        if clen >= 3 then
            local cp = utf8Codepoint(s, i, clen)
            if isCjkUnified(cp) then
                return true
            end
        end
        i = i + clen
    end
    return false
end

local function isAsciiLetter(b)
    return b and ((b >= 65 and b <= 90) or (b >= 97 and b <= 122))
end

local function resolveDictPath(dict_dir, filename)
    if dict_dir then
        return dict_dir .. "/" .. filename
    end
    local rel = DEFAULT_DICT_DIR .. "/" .. filename
    local probe = io.open(rel, "r")
    if probe then
        probe:close()
        return rel
    end
    local ko_dir = os.getenv("KOREADER_DIR")
    if ko_dir and ko_dir ~= "" then
        return ko_dir .. "/" .. DEFAULT_DICT_DIR .. "/" .. filename
    end
    return rel
end

--- Load and merge a list of OpenCC tab-separated dictionary files into a single stage.
-- Earlier files in `filenames` win on duplicate keys (OpenCC short_circuit semantics).
local function loadStage(dict_dir, filenames)
    local cache_key = (dict_dir or DEFAULT_DICT_DIR) .. "::" .. concat(filenames, "+")
    if stage_cache[cache_key] then
        return stage_cache[cache_key]
    end

    local map = {}
    local max_len = {}

    for _, filename in ipairs(filenames) do
        local path = resolveDictPath(dict_dir, filename)
        local f, err = io.open(path, "r")
        if not f then
            return nil, "Failed to open OpenCC dictionary '" .. path .. "': " .. tostring(err)
        end
        for line in f:lines() do
            local first_byte = byte(line, 1)
            if first_byte and first_byte ~= 35 then -- skip empty lines and '#' comments
                local tab = line:find("\t", 1, true)
                if tab then
                    local key = sub(line, 1, tab - 1)
                    if #key > 0 and map[key] == nil then
                        local val = sub(line, tab + 1)
                        -- Strip trailing CR if present and take primary (first space-separated) candidate
                        val = val:gsub("\r$", "")
                        local sp = val:find(" ", 1, true)
                        if sp then
                            val = sub(val, 1, sp - 1)
                        end
                        map[key] = val
                        local klen = #key
                        local fclen = utf8CharLen(byte(key, 1))
                        local fchar = sub(key, 1, fclen)
                        local cur_max = max_len[fchar]
                        if not cur_max or klen > cur_max then
                            max_len[fchar] = klen
                        end
                    end
                end
            end
        end
        f:close()
    end

    local stage = {
        map = map,
        max_len = max_len,
    }
    stage_cache[cache_key] = stage
    return stage
end

--- Apply a single dictionary stage using greedy longest-match segmentation.
local function applyStage(text, stage)
    local len = #text
    if len == 0 then
        return text
    end

    local map = stage.map
    local max_len = stage.max_len
    local out = nil
    local copy_start = 1
    local i = 1
    local ends = {}

    while i <= len do
        local b = byte(text, i)
        local clen = utf8CharLen(b)
        local next_i = i + clen
        if next_i - 1 > len then
            break
        end
        local fchar = sub(text, i, next_i - 1)
        local ml = max_len[fchar]

        if not ml then
            i = next_i
        elseif ml == clen then
            local rep = map[fchar]
            if rep and rep ~= fchar then
                if not out then out = {} end
                if i > copy_start then
                    out[#out + 1] = sub(text, copy_start, i - 1)
                end
                out[#out + 1] = rep
                copy_start = next_i
            end
            i = next_i
        else
            -- Collect UTF-8 character end boundaries starting at `i` up to `ml` bytes
            local limit = i + ml - 1
            if limit > len then limit = len end
            local n = 1
            ends[1] = next_i - 1
            local j = next_i
            while j <= limit do
                local jb = byte(text, j)
                local jlen = utf8CharLen(jb)
                local jend = j + jlen - 1
                if jend > limit then
                    break
                end
                n = n + 1
                ends[n] = jend
                j = jend + 1
            end

            local matched_rep = nil
            local matched_end = next_i - 1
            for k = n, 1, -1 do
                local epos = ends[k]
                local cand = sub(text, i, epos)
                local rep = map[cand]
                if rep ~= nil then
                    matched_rep = rep
                    matched_end = epos
                    break
                end
            end

            if matched_rep ~= nil then
                local orig = sub(text, i, matched_end)
                if matched_rep ~= orig then
                    if not out then out = {} end
                    if i > copy_start then
                        out[#out + 1] = sub(text, copy_start, i - 1)
                    end
                    out[#out + 1] = matched_rep
                    copy_start = matched_end + 1
                end
                i = matched_end + 1
            else
                i = next_i
            end
        end
    end

    if not out then
        return text
    end
    if copy_start <= len then
        out[#out + 1] = sub(text, copy_start, len)
    end
    return concat(out)
end

--- Resolve and cache a multi-stage OpenCC converter for `mode`.
-- @tparam string mode One of "s2twp", "s2tw", "s2t", "tw2sp", "tw2s", "t2s"
-- @tparam[opt] string dict_dir Directory containing OpenCC .txt files
function OpenCC.getConverter(mode, dict_dir)
    local spec = PIPELINES[mode]
    if not spec then
        return nil, "Unsupported OpenCC conversion mode: " .. tostring(mode)
    end
    local cache_key = (dict_dir or DEFAULT_DICT_DIR) .. "::" .. mode
    if pipeline_cache[cache_key] then
        return pipeline_cache[cache_key]
    end

    local stages = {}
    for idx, filenames in ipairs(spec) do
        local stage, err = loadStage(dict_dir, filenames)
        if not stage then
            return nil, err
        end
        stages[idx] = stage
    end

    local function convert(text)
        if not text or text == "" then
            return text
        end
        local current = text
        for _, stage in ipairs(stages) do
            current = applyStage(current, stage)
        end
        return current
    end

    pipeline_cache[cache_key] = convert
    return convert
end

--- Convenience one-shot conversion function.
function OpenCC.convert(text, mode, dict_dir)
    if not text or text == "" then
        return text
    end
    local conv, err = OpenCC.getConverter(mode, dict_dir)
    if not conv then
        return nil, err
    end
    return conv(text)
end

-- ── Punctuation normalization (ported from vertical-simplified-to-traditional) ──

local CJK_CONTEXT_CHARS = {
    ["，"] = true, ["。"] = true, ["！"] = true, ["？"] = true,
    ["："] = true, ["；"] = true, ["、"] = true,
    ["「"] = true, ["」"] = true, ["『"] = true, ["』"] = true,
    ["《"] = true, ["》"] = true, ["〈"] = true, ["〉"] = true,
    ["（"] = true, ["）"] = true,
}

local TRIM_BEFORE_PUNCT = {
    ["，"] = true, ["。"] = true, ["！"] = true, ["？"] = true,
    ["；"] = true, ["："] = true, ["、"] = true,
    ["」"] = true, ["』"] = true, ["》"] = true, ["〉"] = true, ["）"] = true,
}

local TRIM_AFTER_PUNCT = {
    ["「"] = true, ["『"] = true, ["《"] = true, ["〈"] = true, ["（"] = true,
}

local HALFWIDTH_TO_FULLWIDTH = {
    [","] = "，",
    ["!"] = "！",
    ["?"] = "？",
    [";"] = "；",
    [":"] = "：",
}

local function isCjkOrPunct(ch)
    if not ch or #ch == 0 then return false end
    if CJK_CONTEXT_CHARS[ch] then return true end
    local clen = utf8CharLen(byte(ch, 1))
    if clen >= 3 then
        return isCjkUnified(utf8Codepoint(ch, 1, clen))
    end
    return false
end

local function isCjkChar(ch)
    if not ch or #ch < 3 then return false end
    local clen = utf8CharLen(byte(ch, 1))
    return clen >= 3 and isCjkUnified(utf8Codepoint(ch, 1, clen))
end

local function splitUtf8Chars(s)
    local chars = {}
    local len = #s
    local i = 1
    while i <= len do
        local clen = utf8CharLen(byte(s, i))
        local e = i + clen - 1
        if e > len then e = len end
        chars[#chars + 1] = sub(s, i, e)
        i = e + 1
    end
    return chars
end

--- Convert a single line or short paragraph to Taiwan publishing punctuation.
local function convertTaiwanPunctuationChunk(text)
    if not text or text == "" then
        return text
    end

    -- 1. Direct double-quote & corner-quote replacements
    text = text:gsub("“", "「")
               :gsub("”", "」")
               :gsub("〝", "「")
               :gsub("〞", "」")

    -- 2. Straight double quotes wrapping text containing CJK characters
    if text:find('"', 1, true) then
        text = text:gsub('"([^"\r\n]+)"', function(inner)
            if hasCjkUnified(inner) then
                return "「" .. inner .. "」"
            end
            return '"' .. inner .. '"'
        end)
    end

    -- 3. Parentheses wrapping text containing CJK characters
    if text:find("(", 1, true) then
        text = text:gsub("%(([^()\r\n]+)%)", function(inner)
            if hasCjkUnified(inner) then
                return "（" .. inner .. "）"
            end
            return "(" .. inner .. ")"
        end)
    end

    -- 4. Normalize 3..6 ASCII dots to standard 6-dot ellipsis ……
    if text:find("...", 1, true) then
        text = text:gsub("(%.+)", function(dots)
            local n = #dots
            if n >= 3 and n <= 6 then
                return "……"
            end
            return dots
        end)
    end

    -- Fast path: skip UTF-8 table allocation if no context-sensitive punctuation exists
    if not (text:find("[,!?;:%- \t]")
            or text:find("‘", 1, true) or text:find("’", 1, true)
            or text:find("…", 1, true) or text:find("—", 1, true)) then
        return text
    end

    -- 5. Character-level context-sensitive rules (single curly quotes, ellipsis, dashes,
    --    halfwidth punctuation after CJK, and stray spaces around CJK punctuation)
    local chars = splitUtf8Chars(text)
    local n = #chars
    local out = {}
    local i = 1

    while i <= n do
        local ch = chars[i]
        local prev = i > 1 and chars[i - 1] or nil
        local next_ch = i < n and chars[i + 1] or nil

        if ch == "‘" then
            -- Avoid converting English leading apostrophe after ASCII letter
            if not (prev and #prev == 1 and isAsciiLetter(byte(prev, 1))) then
                out[#out + 1] = "『"
            else
                out[#out + 1] = ch
            end
            i = i + 1
        elseif ch == "’" then
            -- Preserve English apostrophes like don’t / it’s
            if not (next_ch and #next_ch == 1 and isAsciiLetter(byte(next_ch, 1))) then
                out[#out + 1] = "』"
            else
                out[#out + 1] = ch
            end
            i = i + 1
        elseif ch == "…" then
            local run_end = i
            while run_end < n and chars[run_end + 1] == "…" do
                run_end = run_end + 1
            end
            local run_len = run_end - i + 1
            if run_len >= 3 then
                out[#out + 1] = "……"
            elseif run_len == 1 and isCjkOrPunct(prev) then
                out[#out + 1] = "……"
            else
                for k = i, run_end do
                    out[#out + 1] = chars[k]
                end
            end
            i = run_end + 1
        elseif ch == "—" then
            local run_end = i
            while run_end < n and chars[run_end + 1] == "—" do
                run_end = run_end + 1
            end
            local run_len = run_end - i + 1
            if run_len >= 3 then
                out[#out + 1] = "——"
            else
                for k = i, run_end do
                    out[#out + 1] = chars[k]
                end
            end
            i = run_end + 1
        elseif ch == "-" then
            local run_end = i
            while run_end < n and chars[run_end + 1] == "-" do
                run_end = run_end + 1
            end
            local run_len = run_end - i + 1
            local after = run_end < n and chars[run_end + 1] or nil
            if run_len >= 2 and run_len <= 4 and isCjkOrPunct(prev) and (isCjkChar(after) or after == "「" or after == "『" or after == "（") then
                out[#out + 1] = "——"
            else
                for k = i, run_end do
                    out[#out + 1] = chars[k]
                end
            end
            i = run_end + 1
        elseif HALFWIDTH_TO_FULLWIDTH[ch] and isCjkOrPunct(prev) then
            -- Avoid mangling URL schemes like http:// or https://
            if ch == ":" and next_ch == "/" and i + 2 <= n and chars[i + 2] == "/" then
                out[#out + 1] = ch
            else
                out[#out + 1] = HALFWIDTH_TO_FULLWIDTH[ch]
            end
            i = i + 1
        elseif ch == " " or ch == "\t" then
            local run_end = i
            while run_end < n and (chars[run_end + 1] == " " or chars[run_end + 1] == "\t") do
                run_end = run_end + 1
            end
            local after = run_end < n and chars[run_end + 1] or nil
            local last_out = out[#out]
            local should_trim = (isCjkChar(last_out) and TRIM_BEFORE_PUNCT[after])
                or (TRIM_AFTER_PUNCT[last_out] and isCjkChar(after))
            if not should_trim then
                for k = i, run_end do
                    out[#out + 1] = chars[k]
                end
            end
            i = run_end + 1
        else
            out[#out + 1] = ch
            i = i + 1
        end
    end

    return concat(out)
end

--- Convert Mainland/Western quotes & punctuation to Taiwan publishing conventions
-- without corrupting English words, contractions, URLs, or numbers.
-- Large multi-line inputs are processed line-by-line to keep peak RAM low on e-readers.
function OpenCC.convertTaiwanPunctuation(text)
    if not text or text == "" then
        return text
    end
    if #text <= 8192 or not text:find("\n", 1, true) then
        return convertTaiwanPunctuationChunk(text)
    end
    local parts = {}
    local pos = 1
    local len = #text
    while pos <= len do
        local nl = text:find("\n", pos, true)
        if nl then
            parts[#parts + 1] = convertTaiwanPunctuationChunk(sub(text, pos, nl))
            pos = nl + 1
        else
            parts[#parts + 1] = convertTaiwanPunctuationChunk(sub(text, pos, len))
            break
        end
    end
    return concat(parts)
end

--- Convert Taiwan corner brackets to Mainland Simplified Chinese curly quotes.
function OpenCC.convertSimplifiedPunctuation(text)
    if not text or text == "" then
        return text
    end
    return (text:gsub("「", "“")
                :gsub("」", "”")
                :gsub("『", "‘")
                :gsub("』", "’")
                :gsub("〝", "“")
                :gsub("〞", "”"))
end

--- Clear cached dictionaries (useful for freeing memory or unit tests).
function OpenCC.clearCache()
    stage_cache = {}
    pipeline_cache = {}
end

return OpenCC
