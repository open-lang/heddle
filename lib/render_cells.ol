//! render_cells — the cell grid, painting a frame into it, and the diff.
//!
//! A grid is `#{ w, h, ch, st, ly, cursor }`: `ch` and `st` are rows of
//! cells — the grapheme shown and its packed style (lib/theme.ol) — and
//! `ly` the layer that wrote each cell. A wide character takes its cell
//! and the next, which holds `""` (a continuation). The grid is never
//! left with half of a wide character: a write over either half turns
//! the other half into a space.
//!
//! `paint_frame_to_grid(frame, theme_context)` draws a frame's ops (lib/layout.ol) in order.
//! `grid_change_bytes(old, new, terminal_state, opts)` answers the bytes that turn a terminal
//! showing `old` into one showing `new`, and the terminal state after
//! them: only changed cells are written, runs of one style share one SGR,
//! small unchanged gaps are rewritten rather than jumped, and each cursor
//! move is the shortest of the absolute, relative, and carriage-return
//! forms. With `sync` the frame is wrapped in DEC 2026 synchronized
//! output; with `inline` every move is relative, so the frame can live
//! under a shell prompt, growing and shrinking.
//!
//! `terminal_state` is what the diff knows of the terminal between frames (and
//! `shown`: whether its cursor shows — a frame that changes nothing
//! writes nothing, the cursor included):
//! `#{ x, y }`, the cursor, `-1` when unknown.

use lib.theme { resolve_style, style_attrs, style_fg, style_bg, pack_style, style_with_painted_colors, BOLD, DIM, ITALIC, UNDERLINE, REVERSE_VIDEO, STRIKE }
use lib.text { cell_width, truncate, truncate_spans, spans_width, text_width, is_plain_ascii }
use lib.leaf { GLYPHS_UNICODE }

let ANSI_ESCAPE = "\u{1b}"
let ANSI_CONTROL_SEQUENCE_START = "\u{1b}["

// ── the grid ─────────────────────────────────────────────────────────

fn filled_grid_row(width, value) = col.filled(width, value)

/// A blank `width × height` grid: spaces in the default style, layer 0.
share fn new_cell_grid(width, height) = {
    let mut glyph_rows = []
    let mut style_rows = []
    let mut layer_rows = []
    for y in 0..height {
        glyph_rows = glyph_rows + [filled_grid_row(width, " ")]
        style_rows = style_rows + [filled_grid_row(width, 0)]
        layer_rows = layer_rows + [filled_grid_row(width, 0)]
    }
    { w: width, h: height, ch: glyph_rows, st: style_rows, ly: layer_rows, cursor: () }
}

/// The cell at `(x, y)`: `(grapheme, style)`; a continuation is `""`.
share fn grid_cell_at(grid, x, y) = (grid.ch[y][x], grid.st[y][x])

// One row being written: the three lists taken out of the grid so the
// writes land in place, and put back with `rc_put_row`.
fn write_glyph_to_row(cells_before, styles_before, layers_before, width, x, glyph, glyph_width, style, layer) = {
    let mut cells = cells_before
    let mut styles = styles_before
    let mut layers = layers_before
    // the cell we write over may be the tail of a wide char, or its head
    if cells[x] == "" && x > 0 => { cells = col.set(cells, x - 1, " ") }
    let span = if glyph_width == 2 => 2 else => 1
    let after = x + span
    if after < width && cells[after] == "" => { cells = col.set(cells, after, " ") }
    if glyph_width == 2 && x + 1 < width && cells[x + 1] != "" && x + 2 < width && cells[x + 2] == "" => { cells = col.set(cells, x + 2, " ") }
    cells = col.set(cells, x, glyph)
    styles = col.set(styles, x, style)
    layers = col.set(layers, x, layer)
    if glyph_width == 2 && x + 1 < width => {
        cells = col.set(cells, x + 1, "")
        styles = col.set(styles, x + 1, style)
        layers = col.set(layers, x + 1, layer)
    }
    (cells, styles, layers)
}

// The packed style of a span over a base style: the span's attributes
// are added, and its colours win where it sets one. The per-cell path
// is written without `return`, so the bytecode tier takes it.
fn span_style_over_base(theme_context, base_style, span) = {
    if span == () => base_style else => {
        let span_style = resolve_style(theme_context, span)
        let fg = if style_fg(span_style) != 0 => style_fg(span_style) else => style_fg(base_style)
        let bg = if style_bg(span_style) != 0 => style_bg(span_style) else => style_bg(base_style)
        pack_style(style_attrs(base_style) | style_attrs(span_style), fg, bg)
    }
}

// Write a run of printable ASCII (one cell a character) at `x`, the
// cells' styles in `run_styles` (one per character): the visible part spliced
// in whole, the wide characters it cuts at either edge blanked. Answers
// the row lists. A run is every adjacent ASCII span of an op, so a row
// of many styled spans costs one splice, not one per span.
fn write_ascii_run_to_row(cells_before, styles_before, layers_before, width, x, text_, run_styles, clip_start, clip_end, layer) = {
    let run_length = str.length(text_)
    let first_column = max(x, clip_start)
    let end_column = min(x + run_length, clip_end)
    if end_column <= first_column => (cells_before, styles_before, layers_before) else => {
        let chars = str.chars(str.substring(text_, first_column - x, end_column - x))
        // a continuation at `first_column` loses its head; a head at
        // `end_column - 1` loses its tail
        let head_cut = cells_before[first_column] == "" && first_column > 0
        let tail_cut = end_column < width && cells_before[end_column] == ""
        let whole = first_column == 0 && end_column == width
        let mut cells = if whole => chars else => col.slice(cells_before, 0, first_column) + chars + col.slice(cells_before, end_column, width)
        if head_cut => { cells = col.set(cells, first_column - 1, " ") }
        if tail_cut => { cells = col.set(cells, end_column, " ") }
        let visible_styles = if first_column == x && end_column == x + run_length => run_styles else => col.slice(run_styles, first_column - x, end_column - x)
        let styles = if whole => visible_styles else => col.slice(styles_before, 0, first_column) + visible_styles + col.slice(styles_before, end_column, width)
        let layers = if whole => col.filled(width, layer) else => col.slice(layers_before, 0, first_column) + col.filled(end_column - first_column, layer) + col.slice(layers_before, end_column, width)
        (cells, styles, layers)
    }
}

// Write the spans of a text op into one row (lists `cells`, `styles`,
// `layers`) between columns `clip_start` and `clip_end`: the row after.
// Adjacent ASCII spans are gathered into one run (their text joined,
// their styles side by side) and written at once; a span with a wide or
// combining glyph goes glyph by glyph. The per-cell path is written
// without `return`.
fn write_spans_to_row(cells_before, styles_before, layers_before, width, start_x, spans, base, theme_context, clip_start, clip_end, layer) = {
    let mut cells = cells_before
    let mut styles = styles_before
    let mut layers = layers_before
    let mut x = start_x
    let mut run = ""
    let mut run_x = start_x
    let mut run_styles = []
    for span in spans {
        let span_text = span[0]
        let style = span_style_over_base(theme_context, base, span[1])
        if is_plain_ascii(span_text) => {
            if run == "" => { run_x = x }
            let span_length = str.length(span_text)
            run = run + span_text
            run_styles = run_styles + [col.filled(span_length, style)]
            x = x + span_length
        } else => {
            if run != "" => {
                let row = write_ascii_run_to_row(cells, styles, layers, width, run_x, run, flatten(run_styles), clip_start, clip_end, layer)
                cells = row[0]
                styles = row[1]
                layers = row[2]
                run = ""
                run_styles = []
            }
            for glyph in str.graphemes(span_text) {
                if x >= clip_end => break
                let glyph_width = cell_width(glyph)
                if glyph_width > 0 => {
                    if x >= clip_start && x + glyph_width <= clip_end => {
                        let row = write_glyph_to_row(cells, styles, layers, width, x, glyph, glyph_width, style, layer)
                        cells = row[0]
                        styles = row[1]
                        layers = row[2]
                    } else if x + glyph_width > clip_start => {
                        // a wide glyph cut by the clip: its visible cell is a space
                        let visible_x = if x < clip_start => clip_start else => x
                        let row = write_glyph_to_row(cells, styles, layers, width, visible_x, " ", 1, style, layer)
                        cells = row[0]
                        styles = row[1]
                        layers = row[2]
                    }
                    x = x + glyph_width
                }
            }
        }
    }
    if run != "" => {
        let row = write_ascii_run_to_row(cells, styles, layers, width, run_x, run, flatten(run_styles), clip_start, clip_end, layer)
        cells = row[0]
        styles = row[1]
        layers = row[2]
    }
    (cells, styles, layers)
}

// A border's label (its `title` or `title_end`) as spans with a space
// either side, cut to `room` cells: a string in `style`, a span list as
// it is; `[]` for none or no room.
fn border_label_spans(label, room, ellipsis, style) = {
    if label == () || room < 1 => [] else if typeof(label) == "List" => {
        let cut = truncate_spans(label, room, "end", ellipsis)
        if len(cut) == 0 => [] else => [(" ", ())] + cut + [(" ", ())]
    } else => [(" " + truncate(show(label), room, "end", ellipsis) + " ", if style == () => () else => style)]
}

// A border as the text ops that draw it: the top edge with its title,
// the bottom edge, and the two sides of each row between.
fn border_as_text_ops(op, glyphs) = {
    let (x, y, width, height) = (op.x, op.y, op.w, op.h)
    if width < 2 || height < 2 => [] else => {
        let glyph_set = map_get_or(glyphs, op.kind, glyphs.single)
        let (top_left, top_right, bottom_left, bottom_right, horizontal, vertical) = (glyph_set[0], glyph_set[1], glyph_set[2], glyph_set[3], glyph_set[4], glyph_set[5])
        let base = op.base
        let clip = op.clip
        let layer = op.layer ?? 0
        let title = op.title
        // what the top edge says at its right (`title_end`): kept whole
        // while the title is cut, then cut itself
        let end_room = max(0, width - 6 - (if title == () => 0 else => 3))
        let end_spans = border_label_spans(op.title_end, end_room, glyphs.ell, ())
        let end_width = spans_width(end_spans)
        let title_room = width - 4 - (if end_width > 0 => end_width + 1 else => 0)
        let title_spans = if width < 5 => [] else => border_label_spans(title, title_room, glyphs.ell, "bold")
        let title_width = spans_width(title_spans)
        // the end's label stands one line from the corner
        let end_part = if end_width == 0 => [] else => end_spans + [(horizontal, ())]
        let fill_width = max(0, width - 3 - title_width - (if end_width == 0 => 0 else => end_width + 1))
        let mut text_ops = [{ x: x, y: y, spans: [(top_left + horizontal, ())] + title_spans + [(str.repeat(horizontal, fill_width), ())] + end_part + [(top_right, ())], base: base, clip: clip, layer: layer },
                            { x: x, y: y + height - 1, spans: [(bottom_left + str.repeat(horizontal, width - 2) + bottom_right, ())], base: base, clip: clip, layer: layer }]
        for row_y in (y + 1)..(y + height - 1) {
            text_ops = text_ops + [{ x: x, y: row_y, spans: [(vertical, ())], base: base, clip: clip, layer: layer },
                                   { x: x + width - 1, y: row_y, spans: [(vertical, ())], base: base, clip: clip, layer: layer }]
        }
        text_ops
    }
}

// A fill as one text op of spaces a row, with the fill's own style.
fn fill_as_text_ops(op) = {
    let clip = op.clip
    let (fill_x, fill_y, fill_width, fill_height) = (op.x, op.y, op.w, op.h)
    let left = max(fill_x, clip[0])
    let right = min(fill_x + fill_width, clip[0] + clip[2])
    let top = max(fill_y, clip[1])
    let bottom = min(fill_y + fill_height, clip[1] + clip[3])
    if right <= left || bottom <= top => [] else => {
        let blank = str.repeat(" ", right - left)
        let layer = op.layer ?? 0
        map(range(top, bottom), (row_y) => { x: left, y: row_y, spans: [(blank, ())], base: op.base, clip: (left, row_y, right - left, 1), layer: layer })
    }
}

// The ops of a frame as text ops bucketed by row, in paint order.
fn text_ops_by_row(ops, height, glyphs) = {
    let mut buckets = map(range(0, height), (i) => [])
    for op in ops {
        let kind = op.op
        let parts = if kind == "text" => [op] else if kind == "fill" => fill_as_text_ops(op) else if kind == "border" => border_as_text_ops(op, glyphs) else => []
        for text_op in parts {
            let y = text_op.y
            if y >= 0 && y < height => {
                let mut bucket = buckets[y]
                buckets = col.set(buckets, y, [])
                bucket = bucket + [text_op]
                buckets = col.set(buckets, y, bucket)
            }
        }
    }
    buckets
}

// Paint one row from its ops: three fresh lists, written in place.
fn paint_grid_row(ops, y, width, theme_context) = {
    let mut cells = col.filled(width, " ")
    let mut styles = col.filled(width, 0)
    let mut layers = col.filled(width, 0)
    for op in ops {
        let clip = op.clip
        let clip_start = max(0, clip[0])
        let clip_end = min(width, clip[0] + clip[2])
        let inside = y >= clip[1] && y < clip[1] + clip[3] && clip_end > clip_start
        if inside => {
            let base = resolve_style(theme_context, op.base)
            let row = write_spans_to_row(cells, styles, layers, width, op.x, op.spans, base, theme_context, clip_start, clip_end, op.layer ?? 0)
            cells = row[0]
            styles = row[1]
            layers = row[2]
        }
    }
    (cells, styles, layers)
}

/// Paint `frame` into a fresh grid of its size, resolving styles with
/// theme context `theme_context` and borders with `glyphs`. Rows are painted one at
/// a time from the ops that touch them, so every write lands in place;
/// given the `previous` grid, a row whose ops are unchanged is taken from it.
/// The cursor is the frame's (the focused input's), kept only when it is
/// on the grid.
share fn paint_frame_to_grid(frame, theme_context, glyphs = GLYPHS_UNICODE, previous = ()) = {
    let width = frame.w
    let height = frame.h
    let buckets = text_ops_by_row(frame.ops, height, glyphs)
    // a row whose ops equal the previous frame's is the previous row
    let reuse = previous != () && previous.w == width && previous.tctx == theme_context && previous.buckets != ()
    let previous_buckets = if reuse => previous.buckets else => []
    let mut glyph_rows = []
    let mut style_rows = []
    let mut layer_rows = []
    for y in 0..height {
        if reuse && y < len(previous_buckets) && previous_buckets[y] == buckets[y] => {
            glyph_rows = glyph_rows + [previous.ch[y]]
            style_rows = style_rows + [previous.st[y]]
            layer_rows = layer_rows + [previous.ly[y]]
        } else => {
            let (cells, styles, layers) = paint_grid_row(buckets[y], y, width, theme_context)
            glyph_rows = glyph_rows + [cells]
            style_rows = style_rows + [styles]
            layer_rows = layer_rows + [layers]
        }
    }
    let cursor = frame.cursor
    let cursor_on_grid = cursor != () && cursor[0] >= 0 && cursor[0] < width && cursor[1] >= 0 && cursor[1] < height
    { w: width, h: height, ch: glyph_rows, st: style_rows, ly: layer_rows, cursor: if cursor_on_grid => cursor else => (), buckets: buckets, tctx: theme_context }
}

// ── reading a grid ───────────────────────────────────────────────────

/// Row `y` of a grid as text (continuations skipped, trailing spaces kept).
share fn grid_row_text(grid, y) = join(filter(grid.ch[y], (c) => c != ""), "")

/// The grid as text: one line per row, trailing spaces trimmed.
share fn grid_text(grid) = {
    let mut lines = []
    for y in 0..grid.h { lines = lines + [str.trim_end(grid_row_text(grid, y))] }
    join(lines, "\n")
}

/// The grid's styles as text, one line per row: a letter per cell naming
/// its style by order of first appearance (`.` for the default style).
/// What a snapshot pins when it pins styles.
share fn grid_style_text(grid) = {
    let letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    let mut seen = #{}
    let mut letters_used = 0
    let mut lines = []
    for y in 0..grid.h {
        let mut line = ""
        let row_glyphs = grid.ch[y]
        let row_styles = grid.st[y]
        for x in 0..grid.w {
            if row_glyphs[x] == "" => continue
            let style = row_styles[x]
            if style == 0 => { line = line + "." } else => {
                let style_key = to_string(style)
                if !map_has_key(seen, style_key) => {
                    seen = map_set(seen, style_key, str.char_at(letters, letters_used % 62))
                    letters_used = letters_used + 1
                }
                line = line + map_get(seen, style_key)
            }
        }
        lines = lines + [str.trim_end(line)]
    }
    join(lines, "\n")
}

// ── the diff ─────────────────────────────────────────────────────────

fn sgr_color_params(code, is_foreground) = {
    if code == 0 => if is_foreground => "39" else => "49"
    else if code >= 16777216 => {
        let rgb = code - 16777216
        (if is_foreground => "38;2;" else => "48;2;") + to_string(rgb / 65536) + ";" + to_string((rgb / 256) % 256) + ";" + to_string(rgb % 256)
    } else => {
        let index = code - 1
        if index < 8 => to_string((if is_foreground => 30 else => 40) + index)
        else if index < 16 => to_string((if is_foreground => 90 else => 100) + index - 8)
        else => (if is_foreground => "38;5;" else => "48;5;") + to_string(index)
    }
}

fn sgr_attribute_params(attributes) = {
    let mut params = []
    if attributes & BOLD != 0 => { params = params + ["1"] }
    if attributes & DIM != 0 => { params = params + ["2"] }
    if attributes & ITALIC != 0 => { params = params + ["3"] }
    if attributes & UNDERLINE != 0 => { params = params + ["4"] }
    if attributes & REVERSE_VIDEO != 0 => { params = params + ["7"] }
    if attributes & STRIKE != 0 => { params = params + ["9"] }
    params
}

/// The SGR sequence that changes the terminal's style from packed style
/// `from` to `to`: `""` when they are equal, a reset when `to` is the
/// default or an attribute must be turned off, otherwise only what changed.
share fn style_change_sequence(from, to) = {
    if from == to => ""
    else if to == 0 => ANSI_CONTROL_SEQUENCE_START + "0m"
    else => {
        let from_attributes = style_attrs(from)
        let to_attributes = style_attrs(to)
        if from_attributes & to_attributes != from_attributes => {
            let mut params = ["0"] + sgr_attribute_params(to_attributes)
            if style_fg(to) != 0 => { params = params + [sgr_color_params(style_fg(to), true)] }
            if style_bg(to) != 0 => { params = params + [sgr_color_params(style_bg(to), false)] }
            ANSI_CONTROL_SEQUENCE_START + join(params, ";") + "m"
        } else => {
            let mut params = sgr_attribute_params(to_attributes - from_attributes)
            if style_fg(to) != style_fg(from) => { params = params + [sgr_color_params(style_fg(to), true)] }
            if style_bg(to) != style_bg(from) => { params = params + [sgr_color_params(style_bg(to), false)] }
            ANSI_CONTROL_SEQUENCE_START + join(params, ";") + "m"
        }
    }
}

fn cursor_move_count_text(move_count) = if move_count == 1 => "" else => to_string(move_count)

// The shortest bytes that move the cursor from (cursor_x, cursor_y) to (x, y).
// `inline` allows only relative moves (the region's rows are relative).
fn cursor_move_bytes(cursor_x, cursor_y, x, y, inline) = {
    if cursor_x == x && cursor_y == y => "" else => {
        let absolute = if x == 0 => ANSI_CONTROL_SEQUENCE_START + to_string(y + 1) + "H" else => ANSI_CONTROL_SEQUENCE_START + to_string(y + 1) + ";" + to_string(x + 1) + "H"
        if cursor_y >= 0 && cursor_x >= 0 => {
            let down_one = y == cursor_y + 1 && x == 0
            let vertical = if y > cursor_y => (if down_one => "" else => ANSI_CONTROL_SEQUENCE_START + cursor_move_count_text(y - cursor_y) + "B") else if y < cursor_y => ANSI_CONTROL_SEQUENCE_START + cursor_move_count_text(cursor_y - y) + "A" else => ""
            let horizontal_relative = if x > cursor_x => ANSI_CONTROL_SEQUENCE_START + cursor_move_count_text(x - cursor_x) + "C" else if x < cursor_x => ANSI_CONTROL_SEQUENCE_START + cursor_move_count_text(cursor_x - x) + "D" else => ""
            let horizontal_from_left = "\r" + (if x > 0 => ANSI_CONTROL_SEQUENCE_START + cursor_move_count_text(x) + "C" else => "")
            let horizontal = if str.length(horizontal_from_left) < str.length(horizontal_relative) => horizontal_from_left else => horizontal_relative
            let relative = if down_one => "\r\n" else if y == cursor_y + 1 && str.length(horizontal_from_left) <= str.length(horizontal_relative) => "\r\n" + (if x > 0 => ANSI_CONTROL_SEQUENCE_START + cursor_move_count_text(x) + "C" else => "") else => vertical + horizontal
            if inline || str.length(relative) < str.length(absolute) => relative else => absolute
        } else if cursor_y >= 0 && inline => {
            // the column is unknown: return to the left edge first
            let vertical = if y > cursor_y => ANSI_CONTROL_SEQUENCE_START + cursor_move_count_text(y - cursor_y) + "B" else if y < cursor_y => ANSI_CONTROL_SEQUENCE_START + cursor_move_count_text(cursor_y - y) + "A" else => ""
            "\r" + vertical + (if x > 0 => ANSI_CONTROL_SEQUENCE_START + cursor_move_count_text(x) + "C" else => "")
        } else => absolute
    }
}

// The first column where two rows differ (they are known to differ):
// a short scan first (a change is usually near the edge), then a
// bisection on native slice comparisons.
fn first_differing_column(old_cells, old_styles, new_cells, new_styles, width) = {
    let mut low = 0
    let scan_limit = min(width - 1, 12)
    while low < scan_limit && old_cells[low] == new_cells[low] && old_styles[low] == new_styles[low] { low = low + 1 }
    let mut high = width - 1
    while low < high && old_cells[low] == new_cells[low] && old_styles[low] == new_styles[low] {
        let mid = (low + high) / 2
        if col.slice(old_cells, low, mid + 1) == col.slice(new_cells, low, mid + 1) && col.slice(old_styles, low, mid + 1) == col.slice(new_styles, low, mid + 1) => { low = mid + 1 } else => { high = mid }
    }
    low
}

// The last column where two rows differ (they are known to differ),
// the same way from the other end.
fn last_differing_column(old_cells, old_styles, new_cells, new_styles, width) = {
    let mut low = 0
    let mut high = width - 1
    let scan_limit = max(0, width - 13)
    while high > scan_limit && old_cells[high] == new_cells[high] && old_styles[high] == new_styles[high] { high = high - 1 }
    while low < high && old_cells[high] == new_cells[high] && old_styles[high] == new_styles[high] {
        let mid = (low + high + 1) / 2
        if col.slice(old_cells, mid, high + 1) == col.slice(new_cells, mid, high + 1) && col.slice(old_styles, mid, high + 1) == col.slice(new_styles, mid, high + 1) => { high = mid - 1 } else => { low = mid }
    }
    high
}

/// The bytes that turn a terminal showing grid `old` (or nothing, when
/// `old` is `()`) into one showing `new`, with the terminal state after
/// them: `(bytes, terminal_state)`. `opts`: `sync` (DEC 2026 around the frame),
/// `inline` (relative moves only; the region may grow or shrink),
/// `clear` (erase the screen first when there is no old grid; full-screen),
/// `paint` (`(fg, bg)` colour codes written where a cell's style leaves
/// the terminal's own: lib/theme.ol's `painted_colors`; the screen is
/// erased in them too).
share fn grid_change_bytes(old, new, terminal_state, opts = #{}) = {
    let inline = opts.inline == true
    let paint = opts.paint
    // an erase fills with the current background: the painted one, when
    // the theme paints one
    let erase_style = if paint == () => "" else => style_change_sequence(0, style_with_painted_colors(0, paint))
    let erase_end = if paint == () => "" else => ANSI_CONTROL_SEQUENCE_START + "0m"
    let width = new.w
    let height = new.h
    // full-screen, any change of size is a new screen: a terminal made
    // shorter or taller may scroll what it shows, so the old grid no
    // longer says what is there. Inline, the region grows and shrinks.
    let same_size = old != () && old.w == width && (inline || old.h == height)
    let mut output = ""
    let mut cursor_x = terminal_state.x ?? -1
    let mut cursor_y = terminal_state.y ?? -1
    // whether the terminal's cursor shows now (it is hidden while cells
    // are written, and shown again where the frame wants it)
    let shown = terminal_state.shown == true
    let mut base = old
    if !same_size => {
        if inline => {
            // redraw the region from its first row
            let old_height = if old == () => 1 else => max(1, old.h)
            let up = if cursor_y > 0 => cursor_y else => 0
            output = output + "\r" + (if up > 0 => ANSI_CONTROL_SEQUENCE_START + cursor_move_count_text(up) + "A" else => "") + erase_style + ANSI_CONTROL_SEQUENCE_START + "J" + erase_end
            cursor_x = 0
            cursor_y = 0
            base = new_cell_grid(width, 1)
        } else => {
            output = output + (if opts.clear == false => "" else => ANSI_CONTROL_SEQUENCE_START + "H" + erase_style + ANSI_CONTROL_SEQUENCE_START + "2J" + erase_end)
            cursor_x = 0
            cursor_y = 0
            base = new_cell_grid(width, height)
        }
    }
    let old_height = base.h
    if inline => {
        // grow: make room below with newlines (they scroll at the bottom)
        let have = max(1, old_height)
        if height > have => {
            let move_bytes = cursor_move_bytes(cursor_x, cursor_y, 0, have - 1, true)
            output = output + move_bytes + str.repeat("\r\n", height - have)
            cursor_x = 0
            cursor_y = height - 1
        }
        if height < old_height => {
            output = output + cursor_move_bytes(cursor_x, cursor_y, 0, height, true) + erase_style + ANSI_CONTROL_SEQUENCE_START + "J" + erase_end
            cursor_x = 0
            cursor_y = height
        }
    }
    let mut current_style = 0
    let old_glyph_rows = base.ch
    let old_style_rows = base.st
    let new_glyph_rows = new.ch
    let new_style_rows = new.st
    let blank_cells = filled_grid_row(width, " ")
    let blank_styles = filled_grid_row(width, 0)
    for y in 0..height {
        let old_cells = if y < old_height => old_glyph_rows[y] else => blank_cells
        let old_styles = if y < old_height => old_style_rows[y] else => blank_styles
        let new_cells = new_glyph_rows[y]
        let new_styles = new_style_rows[y]
        if old_cells == new_cells && old_styles == new_styles => continue
        // the changed span, found natively by bisecting on slices
        let first_changed = if old_cells[0] != new_cells[0] || old_styles[0] != new_styles[0] => 0 else => first_differing_column(old_cells, old_styles, new_cells, new_styles, width)
        let last_changed = if old_cells[width - 1] != new_cells[width - 1] || old_styles[width - 1] != new_styles[width - 1] => width - 1 else => last_differing_column(old_cells, old_styles, new_cells, new_styles, width)
        let mut x = first_changed
        while x <= last_changed {
            if old_cells[x] == new_cells[x] && old_styles[x] == new_styles[x] => { x = x + 1; continue }
            // a run: from x (backed up to a wide head) to the last change
            // followed by no more than four unchanged cells
            let mut run_start = x
            if new_cells[run_start] == "" && run_start > 0 => { run_start = run_start - 1 }
            let mut run_end = x + 1
            let mut gap = 0
            let mut scan = x + 1
            while scan < width && gap <= 4 {
                if old_cells[scan] != new_cells[scan] || old_styles[scan] != new_styles[scan] => { run_end = scan + 1; gap = 0 } else => { gap = gap + 1 }
                scan = scan + 1
            }
            if run_end < width && new_cells[run_end] == "" => { run_end = run_end + 1 }
            output = output + cursor_move_bytes(cursor_x, cursor_y, run_start, y, inline)
            cursor_x = run_start
            cursor_y = y
            // one SGR and one native join for each same-style segment; a
            // continuation cell joins as nothing, so cells are columns
            let mut segment_start = run_start
            while segment_start < run_end {
                let cell_style = new_styles[segment_start]
                let mut segment_end = segment_start + 1
                while segment_end < run_end && new_styles[segment_end] == cell_style { segment_end = segment_end + 1 }
                let style = if paint == () => cell_style else => style_with_painted_colors(cell_style, paint)
                if style != current_style => {
                    output = output + style_change_sequence(current_style, style)
                    current_style = style
                }
                output = output + join(col.slice(new_cells, segment_start, segment_end), "")
                cursor_x = cursor_x + (segment_end - segment_start)
                segment_start = segment_end
            }
            if cursor_x >= width => { cursor_x = -1 }
            x = run_end
        }
    }
    if current_style != 0 => { output = output + ANSI_CONTROL_SEQUENCE_START + "0m" }
    let cursor = new.cursor
    let wrote = output != ""
    // the cursor: where the frame wants it, shown — written only when
    // cells were written, it moved, or it was hidden; hidden when the
    // frame wants none
    let mut tail = ""
    let mut cursor_shown = shown && !wrote
    if cursor != () && (wrote || !shown || cursor_x != cursor[0] || cursor_y != cursor[1]) => {
        tail = cursor_move_bytes(cursor_x, cursor_y, cursor[0], cursor[1], inline) + ANSI_CONTROL_SEQUENCE_START + "?25h"
        cursor_x = cursor[0]
        cursor_y = cursor[1]
        cursor_shown = true
    } else if cursor == () && shown && !wrote => {
        tail = ANSI_CONTROL_SEQUENCE_START + "?25l"
        cursor_shown = false
    }
    if !wrote && tail == "" => return ("", { x: cursor_x, y: cursor_y, shown: cursor_shown })
    let head = (if opts.sync == true => ANSI_CONTROL_SEQUENCE_START + "?2026h" else => "") + (if wrote && shown => ANSI_CONTROL_SEQUENCE_START + "?25l" else => "")
    (head + output + tail + (if opts.sync == true => ANSI_CONTROL_SEQUENCE_START + "?2026l" else => ""), { x: cursor_x, y: cursor_y, shown: cursor_shown })
}

/// The bytes that leave an inline region: the cursor below its last row
/// on a fresh line, so the final frame stays in the scrollback.
share fn inline_exit_bytes(grid, terminal_state) = {
    let height = if grid == () => 0 else => grid.h
    let cursor_x = terminal_state.x ?? -1
    let cursor_y = terminal_state.y ?? -1
    if height == 0 => ANSI_CONTROL_SEQUENCE_START + "0m" + ANSI_CONTROL_SEQUENCE_START + "?25h"
    else => cursor_move_bytes(cursor_x, cursor_y, 0, height - 1, true) + "\r\n" + ANSI_CONTROL_SEQUENCE_START + "0m" + ANSI_CONTROL_SEQUENCE_START + "?25h"
}
