//! Display width, cutting, wrapping, tabs, and sanitising, with the
//! scripts that break naive terminal code: CJK, emoji ZWJ sequences,
//! flags, keycaps, combining marks, and control characters.
use lib.text { is_plain_ascii, cell_width, text_width, sanitize, has_controls, expand_tabs, sanitized_lines_of, truncate, slice_cols, fit_width, wrap, wrap_spans, truncate_spans, spans_text, spans_width, pad_right, pad_left, pad_center, glyph_count }

test "ASCII is one cell a character, controls none" {
    assert_eq(cell_width("a"), 1)
    assert_eq(cell_width(" "), 1)
    assert_eq(cell_width("~"), 1)
    assert_eq(cell_width("\u{1b}"), 0)
    assert_eq(cell_width("\u{7f}"), 0)
    assert_eq(cell_width(""), 0)
    assert_eq(text_width("hello, world"), 12)
}

test "CJK, kana, hangul, and fullwidth forms are two cells" {
    assert_eq(cell_width("中"), 2)
    assert_eq(cell_width("文"), 2)
    assert_eq(cell_width("あ"), 2)
    assert_eq(cell_width("カ"), 2)
    assert_eq(cell_width("한"), 2)
    assert_eq(cell_width("Ａ"), 2)
    assert_eq(cell_width("。"), 2)
    assert_eq(text_width("中文字"), 6)
    assert_eq(text_width("a中b"), 4)
    // halfwidth katakana stays narrow
    assert_eq(cell_width("ｶ"), 1)
}

test "emoji: presentation, ZWJ sequences, flags, keycaps, and modifiers" {
    assert_eq(cell_width("😀"), 2)
    assert_eq(cell_width("🚀"), 2)
    // a family is one cluster, two cells
    assert_eq(glyph_count("👨‍👩‍👧"), 1)
    assert_eq(cell_width("👨‍👩‍👧"), 2)
    assert_eq(text_width("a👨‍👩‍👧b"), 4)
    // skin tone
    assert_eq(cell_width("👍🏽"), 2)
    // a flag is two regional indicators, one cluster
    assert_eq(glyph_count("🇺🇸"), 1)
    assert_eq(cell_width("🇺🇸"), 2)
    // text-default symbols: narrow alone, wide with VS16, narrow with VS15
    assert_eq(cell_width("❤"), 1)
    assert_eq(cell_width("❤️"), 2)
    assert_eq(cell_width("☺︎"), 1)
    // keycap
    assert_eq(cell_width("1️⃣"), 2)
}

test "combining marks join their base; a lone mark is zero" {
    assert_eq(glyph_count("e\u{301}"), 1)
    assert_eq(cell_width("e\u{301}"), 1)
    assert_eq(text_width("cafe\u{301}"), 4)
    assert_eq(text_width("Z\u{335}\u{321}a\u{334}"), 2)
    assert_eq(cell_width("\u{301}"), 0)
    assert_eq(cell_width("\u{200b}"), 0)
    assert_eq(cell_width("\u{feff}"), 0)
}

test "sanitize shows controls as visible escapes and leaves text alone" {
    assert_eq(sanitize("plain text"), "plain text")
    assert_eq(sanitize("\u{1b}[31mred\u{1b}[0m"), "^[[31mred^[[0m")
    assert_eq(sanitize("a\rb"), "a^Mb")
    assert_eq(sanitize("bell\u{7}"), "bell^G")
    assert_eq(sanitize("del\u{7f}"), "del^?")
    assert_eq(sanitize("csi\u{9b}"), "csiM-^[")
    assert_eq(sanitize("nul\u{0}"), "nul^@")
    assert_eq(sanitize("rtl\u{202e}x"), "rtl<U+202E>x")
    assert_eq(sanitize("a\tb\nc"), "a\tb\nc")
    assert_eq(sanitize("a\tb\nc", false), "a^Ib^Jc")
    // the title-setting escape cannot survive
    assert_false(str.contains(sanitize("\u{1b}]0;pwned\u{7}"), "\u{1b}"))
    assert_true(has_controls("x\u{1b}"))
    assert_false(has_controls("x\ty\n"))
    assert_eq(text_width(sanitize("\u{1b}")), 2)
}

test "tabs expand to the stop by display width" {
    assert_eq(expand_tabs("a\tb"), "a       b")
    assert_eq(expand_tabs("abcd\tx", 4), "abcd    x")
    assert_eq(expand_tabs("中\tx", 4), "中  x")
    assert_eq(expand_tabs("\tx\n\ty", 2), "  x\n  y")
    assert_eq(expand_tabs("no tabs"), "no tabs")
    assert_eq(sanitized_lines_of("a\tb\r\nc\u{1b}"), ["a       b", "c^["])
}

test "truncate at the end, start, and middle, exactly to width" {
    assert_eq(truncate("hello world", 20), "hello world")
    assert_eq(truncate("hello world", 8), "hello w…")
    assert_eq(text_width(truncate("hello world", 8)), 8)
    assert_eq(truncate("hello world", 8, "start"), "…o world")
    assert_eq(truncate("hello world", 8, "middle"), "hell…rld")
    assert_eq(truncate("hello", 0), "")
    assert_eq(truncate("hello", 1), "…")
    assert_eq(truncate("hello", 2, "end", "..."), "..")
    assert_eq(truncate("hello", 2), "h…")
}

test "a wide character never straddles a truncation point" {
    // 中文字 is 6 cells; to 4: 中 (2) + space + … — never half of 文
    assert_eq(truncate("中文字", 4), "中 …")
    assert_eq(text_width(truncate("中文字", 4)), 4)
    assert_eq(truncate("中文字", 5), "中文…")
    assert_eq(truncate("中文字", 4, "start"), "… 字")
    assert_eq(text_width(truncate("中文字中文字", 7, "middle")), 7)
    assert_eq(truncate("👨‍👩‍👧👨‍👩‍👧", 3), "👨‍👩‍👧…")
    assert_eq(truncate("👨‍👩‍👧👨‍👩‍👧", 2), " …")
    assert_eq(truncate("a👨‍👩‍👧b", 3), "a …")
    assert_eq(text_width(truncate("ab👨‍👩‍👧cd", 4)), 4)
}

test "slice_cols cuts columns and blanks a split wide character" {
    assert_eq(slice_cols("hello", 1, 3), "ell")
    assert_eq(slice_cols("中文字", 1, 4), " 文 ")
    assert_eq(slice_cols("中文字", 2, 2), "文")
    assert_eq(slice_cols("ab", 0, 5), "ab   ")
    assert_eq(slice_cols("abc", 5, 2), "  ")
    assert_eq(slice_cols("cafe\u{301}", 3, 1), "e\u{301}")
    assert_eq(fit_width("abcdef", 4), "abc…")
    assert_eq(fit_width("ab", 4), "ab  ")
}

test "wrap breaks at spaces, hard-breaks long words, keeps wide glyphs whole" {
    assert_eq(wrap("the quick brown fox", 10), ["the quick", "brown fox"])
    assert_eq(wrap("abcdefghij", 4), ["abcd", "efgh", "ij"])
    assert_eq(wrap("", 5), [""])
    assert_eq(wrap("a\nb", 5), ["a", "b"])
    assert_eq(wrap("one  two", 3), ["one", "two"])
    assert_eq(wrap("中文字中", 5), ["中文", "字中"])
    assert_eq(wrap("中文", 1), ["中", "文"])
    assert_eq(wrap("anything", 0), [])
    for line in wrap("the 中文 quick 👨‍👩‍👧 brown fox jumps", 7) {
        assert(text_width(line) <= 7, "line too wide: " + line)
    }
}

test "spans wrap and truncate keeping each glyph's style" {
    let spans = [("hello ", "fg"), ("wide", "accent"), (" world", "muted")]
    assert_eq(spans_text(spans), "hello wide world")
    assert_eq(spans_width(spans), 16)
    let lines = wrap_spans(spans, 10)
    assert_eq(len(lines), 2)
    assert_eq(lines[0], [("hello ", "fg"), ("wide", "accent")])
    assert_eq(lines[1], [("world", "muted")])
    let cut = truncate_spans(spans, 9)
    assert_eq(spans_text(cut), "hello wi…")
    assert_eq(cut[1], ("wi", "accent"))
    assert_eq(cut[2], ("…", "accent"))
    assert_eq(truncate_spans(spans, 40), spans)
}

test "padding by display width" {
    assert_eq(pad_right("中", 4), "中  ")
    assert_eq(pad_left("ab", 4), "  ab")
    assert_eq(pad_center("ab", 5), " ab  ")
    assert_eq(pad_right("toolong", 3), "toolong")
}

test "an end cut of many spans keeps each span whole up to the cut (the fast path)" {
    let spans = [("12", ()), ("  ", ()), ("name", "accent"), ("", "ok"), ("  a long tail", "muted")]
    let cut = truncate_spans(spans, 12, "end", "…")
    assert_eq(spans_width(cut), 12)
    assert_eq(cut, [("12  ", ()), ("name", "accent"), ("  a", "muted"), ("…", "muted")])
    // the cut at a span's first glyph: the ellipsis takes the style before it
    assert_eq(truncate_spans([("ab", "accent"), ("cdef", "muted")], 3, "end", "…"), [("ab", "accent"), ("…", "accent")])
    // a wide glyph straddling the cut is left out, its cell a space
    assert_eq(truncate_spans([("ab", ()), ("中文字", "ok")], 6, "end", "…"), [("ab", ()), ("中", "ok"), (" …", "ok")])
    assert(is_plain_ascii("plain text") && !is_plain_ascii("tab\there") && !is_plain_ascii("…") && is_plain_ascii(""))
}
