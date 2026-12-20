//! text — display width, wrapping, truncation, tabs, and sanitising.
//!
//! Heddle measures text in grapheme clusters (UAX #29, `str.graphemes`)
//! and their display width in terminal cells: 0 for a combining mark or a
//! zero-width format character standing alone, 2 for East Asian Wide and
//! Fullwidth characters and emoji presentation, 1 otherwise. Every
//! function here is pure and counts display width, never bytes or code
//! points.
//!
//! `cell_width(glyph)` is the one place width is decided, so it can later
//! delegate to olang's `str.cell_width` without changing a caller. The
//! range tables below follow Unicode 15.1 (East Asian Width W/F plus
//! Emoji_Presentation) in the compact form of a flat list of inclusive
//! `[lo, hi]` pairs searched by bisection.
//!
//! Rules the rest of the framework relies on:
//!
//! - A wide character never splits across a cut: `truncate` and
//!   `slice_cols` replace a half that would be cut by a space, and the
//!   result is always exactly the width asked for (or narrower when the
//!   text is).
//! - `sanitize` turns control characters into visible escapes (`^[`,
//!   `^M`, `M-^[`, `<U+202E>`), so data can never move the cursor,
//!   change the title, or reorder a line.
//! - `wrap` breaks at spaces, hard-breaks a word longer than the line,
//!   and never puts half of a wide character on either side.

// ── widths: olang's `str.cell_width` (Unicode 17) ────────────────────

// Caret notation for C0 controls: ^@ ^A … ^_ (index = code point).
let CARET_NOTATION_LETTERS = "@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_"
let UPPERCASE_HEX_DIGITS = "0123456789ABCDEF"

/// The ellipsis a cut shows.
share let ELLIPSIS = "…"

/// The display width of one grapheme cluster in terminal cells: 0, 1, or 2.
/// olang's `str.cell_width` decides (Unicode 17 East Asian Width and emoji
/// presentation, a control character 0); an empty string is 0.
share fn cell_width(glyph) = if glyph == "" => 0 else => str.cell_width(glyph)

/// Is `string` printable ASCII only — one cell a character, nothing to escape?
/// Decided natively, with no copy: ASCII whose width is its length has no
/// control character (each is 0 cells). The fast path of every text
/// function.
share fn is_plain_ascii(string) = str.is_ascii(string) && str.width(string) == str.length(string)

/// The display width of a string: the sum of its clusters' widths. ASCII
/// (a control character 0 cells, as `cell_width` says) is measured in one
/// native call.
share fn text_width(string) = if str.is_ascii(string) => str.width(string) else => {
    let mut width = 0
    for glyph in str.graphemes(string) { width = width + cell_width(glyph) }
    width
}

/// The clusters of `string` with their widths, as two parallel lists.
share fn glyphs_of(string) = if is_plain_ascii(string) => (str.chars(string), col.filled(str.length(string), 1)) else => {
    let glyphs = str.graphemes(string)
    let mut widths = []
    for glyph in glyphs { widths = widths + [cell_width(glyph)] }
    (glyphs, widths)
}

fn width_of_glyph_range(widths, from, to) = {
    let mut width = 0
    let mut i = from
    while i < to { width = width + widths[i]; i = i + 1 }
    width
}

fn text_of_glyph_range(glyphs, from, to) = {
    let mut joined = ""
    let mut i = from
    while i < to { joined = joined + glyphs[i]; i = i + 1 }
    joined
}

// ── sanitising ───────────────────────────────────────────────────────

fn four_digit_hex(number) = {
    let mut digits = ""
    let mut remaining = number
    for i in 0..4 {
        digits = str.char_at(UPPERCASE_HEX_DIGITS, remaining % 16) + digits
        remaining = remaining / 16
    }
    digits
}

fn escape_control_character(character) = {
    let code_point = str.char_code(character)
    if code_point < 32 => "^" + str.char_at(CARET_NOTATION_LETTERS, code_point)
    else if code_point == 0x7F => "^?"
    else if code_point >= 0x80 && code_point <= 0x9F => "M-^" + str.char_at(CARET_NOTATION_LETTERS, code_point - 0x80)
    else => "<U+" + four_digit_hex(code_point) + ">"
}

// Does `string` hold a character to escape? Plain ASCII never does (three
// native calls, nothing copied); anything else is read from its UTF-8 bytes: C0 is a byte
// below 32, DEL is 127, C1 is C2 80–9F, and the bidi controls are
// E2 80 AA–AE and E2 81 A6–A9. (A regex would do; this was written when
// `re` compiled its pattern on every call.)
fn has_character_to_escape(string, keep_newlines) = if is_plain_ascii(string) => false else => {
    let byte_values = bytes.to_list(bytes.from_string(string))
    let byte_count = len(byte_values)
    if byte_count == 0 => false
    else if min(byte_values) >= 32 && max(byte_values) < 127 => false
    else => {
        let mut found = false
        let mut i = 0
        while i < byte_count && !found {
            let byte = byte_values[i]
            if byte < 32 => { found = !keep_newlines || (byte != 9 && byte != 10) }
            else if byte == 127 => { found = true }
            else if byte == 0xC2 && i + 1 < byte_count && byte_values[i + 1] >= 0x80 && byte_values[i + 1] <= 0x9F => { found = true }
            else if byte == 0xE2 && i + 2 < byte_count && byte_values[i + 1] == 0x80 && byte_values[i + 2] >= 0xAA && byte_values[i + 2] <= 0xAE => { found = true }
            else if byte == 0xE2 && i + 2 < byte_count && byte_values[i + 1] == 0x81 && byte_values[i + 2] >= 0xA6 && byte_values[i + 2] <= 0xA9 => { found = true }
            i = i + 1
        }
        found
    }
}

/// `string` with every control character shown as a visible escape: C0 in
/// caret notation (`^[` for ESC, `^M` for CR), DEL as `^?`, C1 as
/// `M-^x`, and the bidi overrides as `<U+202E>`. Tab and newline are
/// kept (see `expand_tabs` and `sanitized_lines_of`); `keep_newlines = false`
/// escapes them too.
share fn sanitize(string, keep_newlines = true) = {
    if !has_character_to_escape(string, keep_newlines) => string else => {
        let mut escaped = ""
        for character in str.chars(string) {
            let code_point = str.char_code(character)
            let needs_escape = (code_point < 32 && (!keep_newlines || (code_point != 9 && code_point != 10))) || (code_point >= 0x7F && code_point <= 0x9F) || (code_point >= 0x202A && code_point <= 0x202E) || (code_point >= 0x2066 && code_point <= 0x2069)
            escaped = escaped + if needs_escape => escape_control_character(character) else => character
        }
        escaped
    }
}

/// Does `string` hold a character `sanitize` would escape?
share fn has_controls(string) = has_character_to_escape(string, true)

/// Tabs expanded to the next multiple of `stop` columns, counted in
/// display width from the start of each line.
share fn expand_tabs(string, stop = 8) = if !str.contains(string, "\t") => string else => expand_tabs_to_stop(string, if stop < 1 => 1 else => stop)

fn expand_tabs_to_stop(string, stop) = {
    let mut expanded = ""
    let mut column = 0
    for glyph in str.graphemes(string) {
        if glyph == "\t" => {
            let spaces = stop - (column % stop)
            expanded = expanded + str.repeat(" ", spaces)
            column = column + spaces
        } else if glyph == "\n" => {
            expanded = expanded + glyph
            column = 0
        } else => {
            expanded = expanded + glyph
            column = column + cell_width(glyph)
        }
    }
    expanded
}

/// Text made safe to paint and split into lines: tabs expanded, controls
/// escaped, `\r\n` and `\r` read as line ends.
share fn sanitized_lines_of(string, tab = 8) = {
    let with_line_feeds = str.replace(str.replace(string, "\r\n", "\n"), "\r", "\n")
    str.split(sanitize(expand_tabs(with_line_feeds, tab)), "\n")
}

// ── cutting to a width ───────────────────────────────────────────────

/// `string` padded with spaces on the right to display width `width` (never cut).
share fn pad_right(string, width) = {
    let missing = width - text_width(string)
    if missing > 0 => string + str.repeat(" ", missing) else => string
}

/// `string` padded on the left to display width `width` (never cut).
share fn pad_left(string, width) = {
    let missing = width - text_width(string)
    if missing > 0 => str.repeat(" ", missing) + string else => string
}

/// `string` centred in display width `width` (never cut).
share fn pad_center(string, width) = {
    let missing = width - text_width(string)
    if missing <= 0 => string else => str.repeat(" ", missing / 2) + string + str.repeat(" ", missing - missing / 2)
}

// The longest prefix of glyphs from `from` that fits `room` cells:
// the index after it and the width used.
fn fit_glyphs_forward(widths, from, room) = {
    let mut end_index = from
    let mut used = 0
    while end_index < len(widths) && used + widths[end_index] <= room {
        used = used + widths[end_index]
        end_index = end_index + 1
    }
    (end_index, used)
}

// The longest suffix of glyphs ending at `to` that fits `room` cells:
// its start index and the width used.
fn fit_glyphs_backward(widths, to, room) = {
    let mut start_index = to
    let mut used = 0
    while start_index > 0 && used + widths[start_index - 1] <= room {
        used = used + widths[start_index - 1]
        start_index = start_index - 1
    }
    (start_index, used)
}

/// `string` cut to display width `width` with an ellipsis where the cut is:
/// `where` is `"end"` (the default), `"start"`, or `"middle"`. Text that
/// fits is returned as it is. A wide character that would straddle the
/// cut is left out and its cell filled with a space, so the result is
/// exactly `width` cells.
share fn truncate(string, width, where = "end", ellipsis = ELLIPSIS) = {
    if width <= 0 => "" else => {
        let (glyphs, widths) = glyphs_of(string)
        let total = width_of_glyph_range(widths, 0, len(widths))
        let ellipsis_width = text_width(ellipsis)
        if total <= width => string
        else if width < ellipsis_width => str.repeat(".", width)
        else if width == ellipsis_width => ellipsis
        else => cut_glyphs_with_ellipsis(glyphs, widths, width - ellipsis_width, where, ellipsis)
    }
}

fn cut_glyphs_with_ellipsis(glyphs, widths, room, where, ellipsis) = {
    if where == "start" => {
        let (cut, used) = fit_glyphs_backward(widths, len(widths), room)
        ellipsis + str.repeat(" ", room - used) + text_of_glyph_range(glyphs, cut, len(glyphs))
    } else if where == "middle" => {
        let (cut, left_used) = fit_glyphs_forward(widths, 0, room - room / 2)
        let (right_fit, right_fit_used) = fit_glyphs_backward(widths, len(widths), room - left_used)
        let right_cut = if right_fit < cut => cut else => right_fit
        let right_used = width_of_glyph_range(widths, right_cut, len(widths))
        text_of_glyph_range(glyphs, 0, cut) + ellipsis + str.repeat(" ", room - left_used - right_used) + text_of_glyph_range(glyphs, right_cut, len(glyphs))
    } else => {
        let (cut, used) = fit_glyphs_forward(widths, 0, room)
        text_of_glyph_range(glyphs, 0, cut) + str.repeat(" ", room - used) + ellipsis
    }
}

/// The columns `[from, from + width)` of `string`: a wide character cut by either
/// edge becomes a space, and the result is padded to exactly `width` cells.
/// What a horizontally scrolled line shows.
share fn slice_cols(string, from, width) = if width <= 0 => "" else => slice_columns_of_text(string, from, width)

fn slice_columns_of_text(string, from, width) = {
    let (glyphs, widths) = glyphs_of(string)
    let mut sliced = ""
    let mut column = 0
    let mut used = 0
    let stop = from + width
    let mut index = 0
    while index < len(glyphs) && column < stop {
        let glyph_width = widths[index]
        let glyph_end = column + glyph_width
        if glyph_width == 0 => {
            if column > from && column <= stop => { sliced = sliced + glyphs[index] }
        } else if column >= from && glyph_end <= stop => {
            sliced = sliced + glyphs[index]
            used = used + glyph_width
        } else if glyph_end > from && column < stop => {
            // straddles an edge: the visible half becomes a space
            let visible = min(glyph_end, stop) - max(column, from)
            sliced = sliced + str.repeat(" ", visible)
            used = used + visible
        }
        column = glyph_end
        index = index + 1
    }
    sliced + str.repeat(" ", width - used)
}

/// `string` cut or padded to exactly display width `width`, truncating at the end.
share fn fit_width(string, width, where = "end") = pad_right(truncate(string, width, where), width)

// ── wrapping ─────────────────────────────────────────────────────────

/// Line breaks for glyphs `glyphs` (widths `widths`) at `width`: a list of
/// `(start, end)` index ranges, end exclusive. Breaks at spaces (the
/// space is dropped), hard-breaks a run longer than the line, starts a
/// new line at each `"\n"` glyph, and never splits a glyph. A glyph wider
/// than the whole line gets a line of its own.
share fn break_lines(glyphs, widths, width) = if width <= 0 => [] else => {
    let glyph_total = len(glyphs)
    let mut ranges = []
    let mut start = 0
    let mut index = 0
    let mut line_width = 0
    let mut last_space = -1
    while index < glyph_total {
        let glyph = glyphs[index]
        if glyph == "\n" => {
            ranges = ranges + [(start, index)]
            index = index + 1
            start = index
            line_width = 0
            last_space = -1
        } else => {
            let glyph_width = widths[index]
            if line_width + glyph_width <= width => {
                if glyph == " " => { last_space = index }
                line_width = line_width + glyph_width
                index = index + 1
            } else if glyph == " " => {
                ranges = ranges + [(start, index)]
                index = index + 1
                while index < glyph_total && glyphs[index] == " " { index = index + 1 }
                start = index
                line_width = 0
                last_space = -1
            } else if last_space >= start => {
                ranges = ranges + [(start, last_space)]
                start = last_space + 1
                line_width = width_of_glyph_range(widths, start, index)
                last_space = -1
            } else if line_width == 0 => {
                ranges = ranges + [(index, index + 1)]
                index = index + 1
                start = index
            } else => {
                ranges = ranges + [(start, index)]
                start = index
                line_width = 0
                last_space = -1
            }
        }
    }
    if start < glyph_total || len(ranges) == 0 || glyphs[glyph_total - 1] == "\n" => ranges + [(start, glyph_total)] else => ranges
}

/// `string` wrapped to display width `width`: a list of lines, each at most
/// `width` cells (a single glyph wider than the line excepted). Newlines
/// in `string` start new lines; an empty string is one empty line.
share fn wrap(string, width) = if width <= 0 => [] else => {
    let (glyphs, widths) = glyphs_of(string)
    let mut lines = []
    for (start, end) in break_lines(glyphs, widths, width) { lines = lines + [text_of_glyph_range(glyphs, start, end)] }
    lines
}

// ── styled spans ─────────────────────────────────────────────────────
// A span list is `[(text, style)]`. The functions below cut and wrap a
// span list as one text, keeping each glyph's style.

/// The plain text of a span list.
share fn spans_text(spans) = {
    let mut joined = ""
    for span in spans { joined = joined + span[0] }
    joined
}

/// A span list flattened to parallel glyph, width, and style lists.
share fn span_glyphs(spans) = {
    let mut glyphs = []
    let mut widths = []
    let mut styles = []
    for span in spans {
        let (own_glyphs, own_widths) = glyphs_of(span[0])
        glyphs = glyphs + own_glyphs
        widths = widths + own_widths
        styles = styles + col.filled(len(own_glyphs), span[1])
    }
    (glyphs, widths, styles)
}

/// Glyphs `[from, to)` regrouped into spans of equal style.
share fn regroup_glyphs_into_spans(glyphs, styles, from, to) = {
    let mut regrouped = []
    let mut run = ""
    let mut run_style = ()
    let mut index = from
    while index < to {
        if index == from => { run_style = styles[index]; run = glyphs[index] }
        else if styles[index] == run_style => { run = run + glyphs[index] }
        else => {
            regrouped = regrouped + [(run, run_style)]
            run_style = styles[index]
            run = glyphs[index]
        }
        index = index + 1
    }
    if to > from => regrouped + [(run, run_style)] else => regrouped
}

/// A span list wrapped to `width`: a list of span lists, one per line.
share fn wrap_spans(spans, width) = if width <= 0 => [] else => {
    // one line that fits — most text, measured and drawn every frame — is
    // itself: no glyph is split out and put back together
    if len(spans) > 0 && has_no_line_break(spans) && spans_width(spans) <= width => return [spans]
    let (glyphs, widths, styles) = span_glyphs(spans)
    let mut lines = []
    for (start, end) in break_lines(glyphs, widths, width) { lines = lines + [regroup_glyphs_into_spans(glyphs, styles, start, end)] }
    lines
}

// Whether no span of a list holds a line break.
fn has_no_line_break(spans) = {
    for span in spans { if str.contains(span[0], "\n") => return false }
    true
}

/// The display width of a span list.
share fn spans_width(spans) = {
    let mut width = 0
    for span in spans { width = width + text_width(span[0]) }
    width
}

/// A span list cut to `width` cells with an ellipsis (styled like the glyph
/// before it) at the end, the start, or the middle — `truncate` for spans.
share fn truncate_spans(spans, width, where = "end", ellipsis = ELLIPSIS) = {
    if width <= 0 => [] else if spans_width(spans) <= width => spans
    else if where == "end" && width > text_width(ellipsis) => cut_spans_at_end(spans, width - text_width(ellipsis), ellipsis)
    else => {
        let (glyphs, widths, styles) = span_glyphs(spans)
        let total = width_of_glyph_range(widths, 0, len(widths))
        let ellipsis_width = text_width(ellipsis)
        if total <= width => spans
        else if width <= ellipsis_width => [(if width == ellipsis_width => ellipsis else => str.repeat(".", width), if len(styles) > 0 => styles[0] else => ())]
        else => cut_span_glyphs_with_ellipsis(glyphs, widths, styles, width - ellipsis_width, where, ellipsis)
    }
}

// The end cut span by span: the spans that fit are kept whole and only
// the one the cut falls in is split into glyphs, so a long row of many
// spans costs what its last span does.
fn cut_spans_at_end(spans, room, ellipsis) = {
    let mut kept_spans = []
    let mut used = 0
    let mut done = false
    let mut last_style = ()
    for span in spans {
        if done => break
        let span_width = text_width(span[0])
        if used + span_width <= room => {
            kept_spans = kept_spans + [span]
            used = used + span_width
            if span[0] != "" => { last_style = [span[1]] }
        } else => {
            let (glyphs, widths) = glyphs_of(span[0])
            let (cut, cut_used) = fit_glyphs_forward(widths, 0, room - used)
            let kept = text_of_glyph_range(glyphs, 0, cut)
            let ellipsis_style = if cut > 0 || last_style == () => span[1] else => last_style[0]
            used = used + cut_used
            kept_spans = merge_spans(kept_spans + [(kept, span[1])]) + [(str.repeat(" ", room - used) + ellipsis, ellipsis_style)]
            done = true
        }
    }
    // the ellipsis stays a span of its own, so the text before it keeps
    // the painter's ASCII fast path
    kept_spans
}

fn cut_span_glyphs_with_ellipsis(glyphs, widths, styles, room, where, ellipsis) = {
    if where == "start" => {
        let (cut, used) = fit_glyphs_backward(widths, len(widths), room)
        let ellipsis_style = if cut < len(styles) => styles[cut] else => ()
        merge_spans([(ellipsis + str.repeat(" ", room - used), ellipsis_style)] + regroup_glyphs_into_spans(glyphs, styles, cut, len(glyphs)))
    } else if where == "middle" => {
        let (cut, left_used) = fit_glyphs_forward(widths, 0, room - room / 2)
        let (right_fit, right_fit_used) = fit_glyphs_backward(widths, len(widths), room - left_used)
        let right_cut = if right_fit < cut => cut else => right_fit
        let right_used = width_of_glyph_range(widths, right_cut, len(widths))
        let ellipsis_style = if cut > 0 => styles[cut - 1] else => styles[0]
        merge_spans(regroup_glyphs_into_spans(glyphs, styles, 0, cut) + [(ellipsis + str.repeat(" ", room - left_used - right_used), ellipsis_style)] + regroup_glyphs_into_spans(glyphs, styles, right_cut, len(glyphs)))
    } else => {
        let (cut, used) = fit_glyphs_forward(widths, 0, room)
        let ellipsis_style = if cut > 0 => styles[cut - 1] else => styles[0]
        merge_spans(regroup_glyphs_into_spans(glyphs, styles, 0, cut) + [(str.repeat(" ", room - used) + ellipsis, ellipsis_style)])
    }
}

/// Adjacent spans of one style joined, empty spans dropped.
share fn merge_spans(spans) = {
    let mut merged = []
    for span in spans {
        if span[0] == "" => continue
        let merged_count = len(merged)
        if merged_count > 0 && merged[merged_count - 1][1] == span[1] => {
            let previous = merged[merged_count - 1]
            merged = col.set(merged, merged_count - 1, (previous[0] + span[0], span[1]))
        } else => { merged = merged + [span] }
    }
    merged
}

/// Split `string` into its first grapheme-wise `first_count` clusters and the rest.
share fn split_at_glyph(string, first_count) = {
    let glyphs = str.graphemes(string)
    (text_of_glyph_range(glyphs, 0, min(first_count, len(glyphs))), text_of_glyph_range(glyphs, min(first_count, len(glyphs)), len(glyphs)))
}

/// The number of grapheme clusters in `string`.
share fn glyph_count(string) = len(str.graphemes(string))
