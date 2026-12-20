//! leaf — measuring and drawing the nodes that hold content.
//!
//! `layout` (lib/layout.ol) owns the boxes; this module owns what goes
//! in them: text, lists, tables, trees, inputs, controls, logs, status
//! lines, progress, and spinners. Each leaf answers two questions:
//!
//! - `measure_leaf(node, available_width, context)` — its natural `(w, h)`;
//! - `draw_leaf(node, x, y, w, h, environment)` — an *out*: the draw ops for its
//!   rectangle, the problems (content cut without an overflow rule), the
//!   scroll memory it updates, and the cursor when it holds focus.
//!
//! Lists, tables, trees, and logs are virtualized: they touch only the
//! rows on screen, so a million items cost what twenty do. Their scroll
//! position is *memory* the runtime keeps by key (`ctx.mem`), moved just
//! enough to keep the selection in view.
//!
//! An op is data the painter (lib/render_cells.ol) turns into cells:
//! `text` (spans at a position, clipped), `fill` (a styled rectangle),
//! and `border` (a box outline with an optional title).

use lib.text { text_width, truncate_spans, wrap_spans, spans_width, spans_text, sanitize, expand_tabs, glyphs_of, slice_cols, truncate, pad_right, ELLIPSIS, merge_spans }
use lib.view { prop, prop_or, key_of, role_of, label_of }
use lib.components.tree { tree_rows }
use lib.components.log { log_count, log_line }

/// Box-drawing and marker glyphs for a terminal that shows Unicode.
share let GLYPHS_UNICODE = {
    single: ["┌", "┐", "└", "┘", "─", "│"],
    round: ["╭", "╮", "╰", "╯", "─", "│"],
    double: ["╔", "╗", "╚", "╝", "═", "║"],
    heavy: ["┏", "┓", "┗", "┛", "━", "┃"],
    marker: "›", ell: "…",
    check_on: "[x]", check_off: "[ ]", radio_on: "(•)", radio_off: "( )",
    bar_full: "█", bar_empty: "░", open: "▾", closed: "▸", drop: "▾",
    spin: ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"],
    track: "│", thumb: "┃", up: "▲", down: "▼"
}

/// The ASCII fallback, for a terminal or locale that cannot draw boxes.
share let GLYPHS_ASCII = {
    single: ["+", "+", "+", "+", "-", "|"],
    round: ["+", "+", "+", "+", "-", "|"],
    double: ["+", "+", "+", "+", "=", "|"],
    heavy: ["+", "+", "+", "+", "-", "|"],
    marker: ">", ell: "~",
    check_on: "[x]", check_off: "[ ]", radio_on: "(*)", radio_off: "( )",
    bar_full: "#", bar_empty: ".", open: "v", closed: ">", drop: "v",
    spin: ["|", "/", "-", "\\"],
    track: "|", thumb: "#", up: "^", down: "v"
}

// ── ops and outs ─────────────────────────────────────────────────────

/// A text op: `spans` drawn from `(x, y)`, clipped to `clip`, over
/// `base` style (a span's own style wins where it sets something).
share fn new_text_draw_op(x, y, spans, base, clip) = { op: "text", x: x, y: y, spans: spans, base: base, clip: clip }

/// A fill op: the rectangle painted with spaces in `style`.
share fn new_fill_draw_op(x, y, w, h, style, clip) = { op: "fill", x: x, y: y, w: w, h: h, base: style, clip: clip }

/// A border op: an outline of `kind` with `title` set into its top edge.
share fn new_border_draw_op(x, y, w, h, kind, title, style, clip) = { op: "border", x: x, y: y, w: w, h: h, kind: kind, title: title, base: style, clip: clip }

/// An empty out.
share fn new_empty_layout_out() = { ops: [], nodes: [], problems: [], mem: #{}, cursor: (), lifted: [] }

/// Two outs as one: `second_out`'s ops after `first_out`'s (drawn on top).
share fn merge_layout_outs(first_out, second_out) = {
    ops: first_out.ops + second_out.ops,
    nodes: first_out.nodes + second_out.nodes,
    problems: first_out.problems + second_out.problems,
    mem: map_merge(first_out.mem, second_out.mem),
    cursor: second_out.cursor ?? first_out.cursor,
    lifted: first_out.lifted + second_out.lifted,
    memos: merged_memo_layouts(first_out.memos ?? (), second_out.memos ?? ())
}

// The memos' kept layouts of two outs (`()` while there are none).
fn merged_memo_layouts(first_memos, second_memos) = {
    if first_memos == () => second_memos
    else if second_memos == () => first_memos
    else => map_merge(first_memos, second_memos)
}

/// A problem: content of node `key` (role `role`) cut without a rule.
share fn new_node_problem(kind, node, detail) = { kind: kind, key: key_of(node), role: role_of(node), detail: detail }

/// The intersection of two rectangles `(x, y, w, h)`; an empty one has
/// zero width or height.
share fn rect_intersection(rect, other) = {
    let left = max(rect[0], other[0])
    let top = max(rect[1], other[1])
    let right = min(rect[0] + rect[2], other[0] + other[2])
    let bottom = min(rect[1] + rect[3], other[1] + other[3])
    (left, top, max(0, right - left), max(0, bottom - top))
}

fn layout_context_of_environment(environment) = environment.ctx
fn environment_glyph(environment, name) = map_get(layout_context_of_environment(environment).glyphs, name)
fn leaf_node_memory(environment, key) = map_get_or(layout_context_of_environment(environment).mem ?? #{}, to_string(key), #{})
fn is_leaf_focused(environment, node) = key_of(node) != () && layout_context_of_environment(environment).focus == key_of(node)
fn leaf_clip_rect(environment, x, y, w, h) = rect_intersection(environment.clip, (x, y, w, h))
fn is_leaf_clipping_allowed(environment, node) = environment.clip_ok == true || prop(node, "overflow") == "clip"

fn new_leaf_layout_out(ops, problems, memory, cursor) = { ops: ops, nodes: [], problems: problems, mem: memory, cursor: cursor, lifted: [] }

// A string or span list as spans, made safe to paint.
fn content_to_safe_spans(content, style) = {
    if content == () => []
    else if typeof(content) == "String" => [(sanitize(expand_tabs(content)), style)]
    else if typeof(content) == "List" => map(content, (span) => if typeof(span) == "String" => (sanitize(expand_tabs(span)), style) else => (sanitize(expand_tabs(to_string(span[0]))), span[1]))
    else => [(sanitize(show(content)), style)]
}

// One line of spans as one line: newlines escaped (one sanitising pass).
fn sanitize_to_one_line(line_text) = sanitize(expand_tabs(line_text), false)
fn span_on_one_line(span, style) = if typeof(span) == "String" => (sanitize_to_one_line(span), style) else => (sanitize_to_one_line(to_string(span[0])), span[1])
fn content_to_one_line_spans(content, style) = {
    if content == () => []
    else if typeof(content) == "String" => [(sanitize_to_one_line(content), style)]
    else if typeof(content) == "List" => map(content, (span) => span_on_one_line(span, style))
    else => [(sanitize(show(content), false), style)]
}

fn is_content_nonempty(content) = {
    if content == () => false
    else if typeof(content) == "String" => content != ""
    else if typeof(content) == "List" => len(content) > 0
    else => true
}

fn no_room_problems(node, environment, w, h, content) =
    if (w <= 0 || h <= 0) && is_content_nonempty(content) && !is_leaf_clipping_allowed(environment, node) => [new_node_problem("clipped", node, "no room: " + to_string(w) + "x" + to_string(h))] else => []

// ── measuring ────────────────────────────────────────────────────────

// Wider than any line: text that is not wrapped breaks only at its
// newlines.
let UNWRAPPED_WIDTH = 1000000000

fn wrapped_content_lines(content, style, wrap_width) = {
    let spans = content_to_safe_spans(content, style)
    // unwrapped text on one line is that line, measured by no one here
    if wrap_width == UNWRAPPED_WIDTH && len(spans) > 0 && is_one_line_of_spans(spans) => [spans]
    else => wrap_spans(spans, wrap_width)
}

fn is_one_line_of_spans(spans) = {
    for span in spans { if str.contains(span[0], "\n") => return false }
    true
}

// The size of a text leaf the program fixed the width of and does not
// wrap: `(width, its lines)`, or `()` when it must be measured.
fn fixed_text_leaf_size(node, content) = {
    let width = prop(node, "width")
    if typeof(width) != "Int" || prop(node, "wrap") == true => return ()
    if typeof(content) == "String" => return (width, 1 + str.count(content, "\n"))
    if typeof(content) != "List" || len(content) == 0 => return ()
    let mut breaks = 0
    for span in content {
        if typeof(span) == "String" => { breaks = breaks + str.count(span, "\n") }
        else if typeof(span) == "Tuple" && typeof(span[0]) == "String" => { breaks = breaks + str.count(span[0], "\n") }
        else => return ()
    }
    (width, 1 + breaks)
}

fn widest_line_width(lines) = fold(lines, 0, (widest, line) => max(widest, spans_width(line)))

// ── list items ───────────────────────────────────────────────────────
// A list item is a string, a span list, or `#{ content, label, cells }`:
// `content` is what is painted (a string or spans); `label` is what a
// screen reader hears instead, or `cells` — `[(name, value)]` — read
// out as `name: value, …` (a grid row on a list).

fn is_item_record(item) = typeof(item) == "Map" || typeof(item) == "Object"

/// What a list item paints: its `content` (a map item), else itself.
share fn item_content(item) = {
    if is_item_record(item) => item.content ?? (item.text ?? "")
    else if typeof(item) == "Tuple" => [item]
    else => item
}

/// A list item's text, on one line, as plain output prints it.
share fn item_text(item) = spans_text(content_to_one_line_spans(item_content(item), ()))

/// What a screen reader hears for a list item: its `label`, else its
/// `cells` as `name: value, …` (empty values left out), else its text.
share fn item_words(item) = {
    if is_item_record(item) && item.label != () => sanitize(show(item.label), false)
    else if is_item_record(item) && item.cells != () => join(filter(map(item.cells, (cell) => item_cell_spoken_phrase(cell)), (phrase) => phrase != ""), ", ")
    else => item_text(item)
}

fn item_cell_spoken_phrase(cell) = {
    let name = if typeof(cell) == "Tuple" || typeof(cell) == "List" => sanitize(show(cell[0]), false) else => ""
    let words = if typeof(cell) == "Tuple" || typeof(cell) == "List" => cell_words(cell[1]) else => cell_words(cell)
    if str.trim(words) == "" => "" else if name == "" => words else => name + ": " + words
}

fn list_item_width(item) = spans_width(content_to_one_line_spans(item_content(item), ()))

fn list_item_count(node) = {
    let items = prop(node, "items")
    if items != () => len(items) else => prop_or(node, "count", 0)
}

fn list_item_at(node, index) = {
    let items = prop(node, "items")
    if items != () => items[index] else => (prop(node, "row"))(index)
}

fn sampled_list_items_width(node, count) = {
    let mut widest = 0
    for i in 0..min(count, 100) { widest = max(widest, list_item_width(list_item_at(node, i))) }
    widest
}

fn input_node_lines(node) = {
    let state = prop_or(node, "state", #{})
    let value = state.value ?? ""
    if prop(node, "multiline") == true => str.split(value, "\n") else => [value]
}

/// The natural size of a leaf, `(w, h)`, given `available_width` columns (text
/// that wraps is measured at that width).
share fn measure_leaf(node, available_width, context) = {
    let role = role_of(node)
    let label = prop(node, "label")
    match role {
        "text" => {
            let content = prop(node, "content")
            // a line the program gave a width, unwrapped, is that wide and
            // as tall as its lines: nothing to measure
            let fixed = fixed_text_leaf_size(node, content)
            if fixed != () => return fixed
            let wrap = prop(node, "wrap") == true
            let lines = wrapped_content_lines(content, (), if wrap => max(1, available_width) else => UNWRAPPED_WIDTH)
            let width = prop(node, "width")
            (if typeof(width) == "Int" && !wrap => width else => widest_line_width(lines), len(lines))
        },
        "status" => (spans_width(content_to_one_line_spans(prop(node, "content"), ())), 1),
        "list" => {
            let count = list_item_count(node)
            (sampled_list_items_width(node, count) + 3, prop_or(node, "rows", max(1, min(count, 1000))))
        },
        "table" => {
            let columns = prop_or(node, "columns", [])
            let sample = sampled_table_rows(node)
            let gap = prop_or(node, "gap", 1)
            let mut total_width = 0
            for (i, column) in enumerate(columns) { total_width = total_width + column_natural_width(column, i, sample) + gap }
            (total_width + 2, prop_or(node, "rows_shown", (if prop(node, "header") == false => max(1, min(table_row_count(node), 1000)) else => max(2, min(table_row_count(node) + 1, 1000)))))
        },
        "tree" => {
            let rows = tree_rows(prop_or(node, "roots", []), prop_or(node, "state", #{}))
            (fold(take(rows, 200), 0, (widest, row) => max(widest, text_width(show(row.label)) + 2 * row.depth + 4)), max(1, min(len(rows), 1000)))
        },
        "input" => {
            let lines = input_node_lines(node)
            let line_width = fold(lines, 0, (widest, line) => max(widest, text_width(line)))
            let placeholder_width = text_width(show(prop_or(node, "placeholder", "")))
            let height = if prop(node, "multiline") == true => prop_or(node, "rows", max(3, len(lines))) else => 1
            (max(max(line_width, placeholder_width) + 1, 10), height)
        },
        "button" => (text_width(sanitize(show(label), false)) + 4, 1),
        "checkbox" => (text_width(sanitize(show(label), false)) + 6, 1),
        "radio" => (text_width(sanitize(show(label), false)) + 6, 1),
        "select" => {
            let options = prop_or(node, "options", [])
            let option_width = fold(options, 0, (widest, option) => max(widest, text_width(sanitize(show(option), false))))
            let label_width = if label == () => 0 else => text_width(show(label)) + 2
            if prop(node, "expanded") == true => (option_width + 6, max(1, len(options))) else => (label_width + option_width + 6, 1)
        },
        "log" => {
            let lines = prop_or(node, "lines", [])
            let count = log_count(lines)
            let mut widest = 0
            for i in max(0, count - 100)..count { widest = max(widest, text_width(sanitize(show(log_line(lines, i)), false))) }
            (widest, max(1, min(count, 1000)))
        },
        "progressbar" => {
            let label_width = if label == () || prop(node, "hide_label") == true => 0 else => text_width(show(label)) + 1
            if prop(node, "spinner") == true => (if label_width == 0 => 1 else => label_width + 2, 1) else => (label_width + 16, 1)
        },
        _ => (0, 0)
    }
}

/// The default size of a leaf along a parent's main axis: `"fill"` for
/// the scrolling roles, `"fit"` for the rest; one-line roles fill a row.
share fn leaf_default_main_size_spec(node, direction) = {
    let role = role_of(node)
    if contains(["list", "table", "tree", "log", "region"], role) => "fill"
    else if role == "input" => if direction == "row" => "fill" else => "fit"
    else if role == "status" || role == "progressbar" => if direction == "row" && prop(node, "spinner") != true => "fill" else => "fit"
    else => "fit"
}

// ── text ─────────────────────────────────────────────────────────────

fn aligned_line_start_x(x, w, line_width, align) = {
    if align == "center" => x + max(0, (w - line_width) / 2)
    else if align == "right" => x + max(0, w - line_width)
    else => x
}

fn line_with_ellipsis(line, w, ellipsis) = {
    if w <= 0 => return []
    let line_width = spans_width(line)
    let last_style = if len(line) > 0 => line[len(line) - 1][1] else => ()
    if line_width + 1 <= w => line + [(ellipsis, last_style)] else => truncate_spans(line + [(" ", last_style)], w, "end", ellipsis)
}

fn draw_text_leaf(node, x, y, w, h, environment) = {
    let content = prop(node, "content")
    let wrap = prop(node, "wrap") == true
    let truncation = prop(node, "truncate")
    let align = prop_or(node, "align", "left")
    let ellipsis = environment_glyph(environment, "ell")
    let base = prop(node, "style")
    if w <= 0 || h <= 0 => return new_leaf_layout_out([], no_room_problems(node, environment, w, h, content), #{}, ())
    let lines = wrapped_content_lines(content, (), if wrap => w else => UNWRAPPED_WIDTH)
    let clip = leaf_clip_rect(environment, x, y, w, h)
    let mut ops = []
    let mut problems = []
    let line_count = len(lines)
    let shown = min(line_count, h)
    for i in 0..shown {
        let mut line = lines[i]
        if i == shown - 1 && line_count > h && wrap && truncation != () => { line = line_with_ellipsis(truncate_spans(line, w - 1, "end", ellipsis), w, ellipsis) }
        else if truncation != () => { line = truncate_spans(line, w, truncation, ellipsis) }
        // a cut line, drawn from the left, is never measured again
        let line_width = if truncation != () && align == "left" => 0 else => spans_width(line)
        if line_width > w && truncation == () && !is_leaf_clipping_allowed(environment, node) => { problems = problems + [new_node_problem("clipped", node, "line " + to_string(i + 1) + " is " + to_string(line_width) + " cells in " + to_string(w))] }
        ops = ops + [new_text_draw_op(aligned_line_start_x(x, w, line_width, align), y + i, line, base, clip)]
    }
    if line_count > h && !(wrap && truncation != ()) && !is_leaf_clipping_allowed(environment, node) => {
        problems = problems + [new_node_problem("clipped", node, to_string(line_count) + " lines in " + to_string(h) + " rows")]
    }
    // the terminal's cursor at a column of the first line (`caret`: an
    // editor of the program's own says where its caret is)
    let caret = prop(node, "caret")
    let cursor = if typeof(caret) == "Int" && caret >= 0 && caret < w && align == "left" => (x + caret, y) else => ()
    new_leaf_layout_out(ops, problems, #{}, cursor)
}

fn draw_status_leaf(node, x, y, w, h, environment) = {
    let content = prop(node, "content")
    if w <= 0 || h <= 0 => return new_leaf_layout_out([], no_room_problems(node, environment, w, h, content), #{}, ())
    let base = prop(node, "style")
    let line = truncate_spans(content_to_one_line_spans(content, ()), w, "end", environment_glyph(environment, "ell"))
    let clip = leaf_clip_rect(environment, x, y, w, h)
    let fill = if base != () && typeof(base) != "String" && base.bg != () => [new_fill_draw_op(x, y, w, 1, base, clip)] else => []
    new_leaf_layout_out(fill + [new_text_draw_op(x, y, line, base, clip)], [], #{}, ())
}

// ── scrolling rows ───────────────────────────────────────────────────

// The first row shown so that `at` is visible, moving as little as it
// can from `top`, and never past the end.
fn scroll_top_showing_row(top, at, rows, count) = {
    let mut new_top = top
    if at >= 0 && at < new_top => { new_top = at }
    if at >= new_top + rows => { new_top = at - rows + 1 }
    let max_top = max(0, count - rows)
    clamp(new_top, 0, max_top)
}

// A scrollbar in column `x`, rows `y..y+h`, for `count` rows from `top`.
fn scrollbar_draw_ops(x, y, h, top, count, environment, clip) = {
    if h <= 0 || count <= h => return []
    let thumb = max(1, h * h / count)
    let span = max(1, count - h)
    let thumb_top = if count <= h => 0 else => (top * (h - thumb) + span / 2) / span
    let mut ops = []
    let track = environment_glyph(environment, "track")
    let thumb_glyph = environment_glyph(environment, "thumb")
    for i in 0..h {
        let glyph = if i >= thumb_top && i < thumb_top + thumb => thumb_glyph else => track
        ops = ops + [new_text_draw_op(x, y + i, [(glyph, if glyph == thumb_glyph => () else => "muted")], (), clip)]
    }
    ops
}

// Whether a node's scroll bar is drawn on the border at its right:
// `scrollbar: "border"`, and the node stands against a box's right
// border (lib/layout.ol says so in the environment's `edge`).
fn is_scrollbar_on_border(node, environment) = prop(node, "scrollbar") == "border" && environment.edge != ()

// A scroll bar drawn as a box's right border (`edge`: `#{ x, clip,
// vertical, style }` from lib/layout.ol): the border's own line where
// the thumb is not, the thumb in the text's colour, rows `y..y+h`.
fn border_scrollbar_draw_ops(edge, y, h, top, count, environment) = {
    if h <= 0 || count <= h => return []
    let thumb = max(1, h * h / count)
    let span = max(1, count - h)
    let thumb_top = (top * (h - thumb) + span / 2) / span
    let thumb_glyph = environment_glyph(environment, "thumb")
    let mut ops = []
    for i in 0..h {
        let is_thumb = i >= thumb_top && i < thumb_top + thumb
        ops = ops + [new_text_draw_op(edge.x, y + i, [(if is_thumb => thumb_glyph else => edge.vertical, if is_thumb => () else => edge.style)], (), edge.clip)]
    }
    ops
}

fn marked_row_line_spans(marker, spans, w, selected, environment) = {
    let ellipsis = environment_glyph(environment, "ell")
    let body = truncate_spans([(marker, ())] + spans, w, "end", ellipsis)
    let pad = w - spans_width(body)
    if pad > 0 => body + [(str.repeat(" ", pad), ())] else => body
}

fn selection_row_style(focused) = if focused => { bg: "selection", bold: true } else => { bg: "selection" }

fn draw_list_leaf(node, x, y, w, h, environment) = {
    let key = key_of(node)
    let count = list_item_count(node)
    let focused = is_leaf_focused(environment, node)
    if w <= 0 || h <= 0 => return new_leaf_layout_out([], if count > 0 => no_room_problems(node, environment, w, h, "x") else => [], #{}, ())
    let clip = leaf_clip_rect(environment, x, y, w, h)
    if count == 0 => {
        let empty_content = prop_or(node, "empty", "")
        return new_leaf_layout_out([new_text_draw_op(x, y, truncate_spans(content_to_one_line_spans(empty_content, "muted"), w, "end", environment_glyph(environment, "ell")), (), clip)], [], #{}, ())
    }
    let at = clamp(prop_or(node, "at", 0), 0, count - 1)
    let top = scroll_top_showing_row(leaf_node_memory(environment, key).top ?? 0, at, h, count)
    let bar = count > h && w > 2 && prop(node, "scrollbar") != false
    let on_edge = bar && is_scrollbar_on_border(node, environment)
    let row_width = if bar && !on_edge => w - 1 else => w
    let marker = environment_glyph(environment, "marker")
    let rows = list_rows_kept(node, leaf_node_memory(environment, key), row_width, marker)
    let mut lines = #{}
    let mut ops = []
    let last_row = min(count, top + h)
    for i in top..last_row {
        let selected = i == at
        let index = to_string(i)
        let row = map_get(rows.lines, index) ?? list_row_lines(node, i, row_width, marker, environment)
        lines = map_set(lines, index, row)
        let line = if selected => marked_row_line_spans(marker + " ", row.spans, row_width, true, environment) else => row.plain
        ops = ops + [new_text_draw_op(x, y + i - top, line, if selected => selection_row_style(focused) else => (), clip)]
    }
    let scrollbar_ops = if on_edge => border_scrollbar_draw_ops(environment.edge, y, h, top, count, environment) else if bar => scrollbar_draw_ops(x + w - 1, y, h, top, count, environment, clip) else => []
    let memory = if rows.same == () => { top: top } else => { top: top, same: rows.same, lines: lines }
    new_leaf_layout_out(ops + scrollbar_ops, [], #{ to_string(key): memory }, ())
}

// A row of a list: its item's spans, read once, and its line unselected.
fn list_row_lines(node, index, row_width, marker, environment) = {
    let spans = content_to_one_line_spans(item_content(list_item_at(node, index)), ())
    { spans: spans, plain: marked_row_line_spans("  ", spans, row_width, false, environment) }
}

// The rows a list drew last frame, when they are still its rows: the
// same `items` (or the same `rows_key` for a list read by `row(i)`) at
// the same width. A selection that moves then draws no row again.
fn list_rows_kept(node, memory, row_width, marker) = {
    let items = prop(node, "items")
    let source = if items != () => items else => prop(node, "rows_key")
    if source == () => return { same: (), lines: #{} }
    let same = (source, row_width, marker)
    if memory.same == same => { same: same, lines: memory.lines ?? #{} } else => { same: same, lines: #{} }
}

// ── tables ───────────────────────────────────────────────────────────
// A table reads its rows from `rows` (a list) or, for data not in
// memory, from `count` and `row(i)`, like a list. A cell is text, a
// number (right-aligned in its column unless the column says), `()`
// (blank), a span list `[(text, style)]`, or `#{ text | spans, style,
// label }`. Columns are wider than the table scroll sideways: `hoff`
// (a model field, or the runtime's when absent) is the first column
// shown, `col` the current column, kept on screen and marked.

/// The number of rows a table node holds: `len(rows)`, or its `count`.
share fn table_row_count(node) = {
    let rows = prop(node, "rows")
    if rows != () => len(rows) else => prop_or(node, "count", 0)
}

/// Row `index` of a table node: `rows[index]`, or `row(index)` for a source.
share fn table_row_at(node, index) = {
    let rows = prop(node, "rows")
    if rows != () => rows[index] else => (prop(node, "row"))(index)
}

/// The raw value of cell `index` of `row` under `column` (a row is a list,
/// or a map read by the column's `field`, else its `title`).
share fn table_cell_value(row, column, index) = {
    if typeof(row) == "List" || typeof(row) == "Tuple" => (if index < len(row) => row[index] else => ())
    else if row == () => ()
    else => map_get(row, column.field ?? (column.title ?? ""))
}

fn sanitize_cell_to_one_line(cell_text) = sanitize(expand_tabs(cell_text), false)

fn is_number_cell(value) = typeof(value) == "Int" || typeof(value) == "Float"

/// A cell as spans on one line, `style` under the cell's own styles.
share fn cell_spans(value, style = ()) = {
    let type_name = typeof(value)
    if value == () => []
    else if type_name == "String" => [(sanitize_cell_to_one_line(value), style)]
    else if type_name == "Int" || type_name == "Float" => [(show(value), style)]
    else if type_name == "List" => map(value, (span) => span_on_one_line(span, style))
    else if type_name == "Map" || type_name == "Object" => {
        let cell_style = value.style ?? style
        if value.spans != () => map(value.spans, (span) => span_on_one_line(span, cell_style))
        else => [(sanitize_cell_to_one_line(show(value.text ?? "")), cell_style)]
    }
    else => [(sanitize_cell_to_one_line(show(value)), style)]
}

/// A cell as a reader hears it: its `label`, else its text.
share fn cell_words(value) = {
    if (typeof(value) == "Map" || typeof(value) == "Object") && value.label != () => sanitize(show(value.label), false)
    else => spans_text(cell_spans(value))
}

fn table_cell_width(value) = spans_width(cell_spans(value))

// The rows a table samples for `fit` widths and number alignment: the
// first hundred of a list, the first fifty of a source.
fn sampled_table_rows(node) = {
    let count = table_row_count(node)
    let rows = prop(node, "rows")
    if rows != () => take(rows, 100) else => map(range(0, min(count, 50)), (i) => table_row_at(node, i))
}

fn column_natural_width(column, index, rows) = {
    let mut widest = text_width(show(column.title ?? "")) + 2
    for row in rows { widest = max(widest, table_cell_width(table_cell_value(row, column, index))) }
    widest
}

// How column `index` aligns: its `align`, else right when every sampled
// value is a number (and at least one is).
fn column_alignment(column, index, rows) = {
    let alignment = column.align
    if alignment != () && alignment != "auto" => alignment else => {
        let mut numbers = 0
        let mut others = 0
        for row in rows {
            let value = table_cell_value(row, column, index)
            if is_number_cell(value) => { numbers = numbers + 1 } else if value != () && value != "" => { others = others + 1 }
        }
        if numbers > 0 && others == 0 => "right" else => "left"
    }
}

fn column_min_width(column) = map_get_or(column, "min", min(8, max(3, text_width(show(column.title ?? "")))))

/// Column widths for `columns` sharing `available` cells with `gap` cells
/// between them: a number, a percentage of the whole, `"fit"` (the widest
/// of the title and the sampled `rows`), and `"fill"` (or `"fill:2"`, a
/// weight) sharing the rest; each within its column's `min` and `max`.
/// When the fixed and fitted columns leave a fill no room it takes its
/// `min` and the table scrolls sideways.
share fn table_widths(columns, rows, available, gap = 1) = {
    let count = len(columns)
    if count == 0 => return []
    let room = max(0, available - gap * (count - 1))
    let mut widths = []
    let mut weights = []
    let mut fixed = 0
    let mut total_weight = 0
    for (i, column) in enumerate(columns) {
        let spec = column.width ?? "fill"
        let sized = if typeof(spec) == "Int" => spec
            else if typeof(spec) == "String" && ends_with(spec, "%") => room * unwrap_or(str.parse_int(str.substring(spec, 0, str.length(spec) - 1)), 0) / 100
            else if spec == "fit" => column_natural_width(column, i, rows)
            else => -1
        let weight = if sized >= 0 => 0 else if typeof(spec) == "String" && starts_with(spec, "fill:") => max(1, unwrap_or(str.parse_int(str.substring(spec, 5, str.length(spec))), 1)) else => 1
        let width = if sized < 0 => -1 else => clamp(sized, column.min ?? 0, max(column.min ?? 0, column.max ?? 1000000))
        if width < 0 => { total_weight = total_weight + weight } else => { fixed = fixed + width }
        widths = widths + [width]
        weights = weights + [weight]
    }
    let rest = max(0, room - fixed)
    let mut out = []
    let mut given = 0
    let mut seen = 0
    for (i, width) in enumerate(widths) {
        if width < 0 => {
            seen = seen + weights[i]
            let share_ = (rest * seen) / total_weight - given
            given = given + share_
            let column = columns[i]
            out = out + [clamp(share_, if rest == 0 => column_min_width(column) else => column.min ?? 0, max(column.min ?? 0, column.max ?? 1000000))]
        } else => { out = out + [width] }
    }
    out
}

// The columns shown from `horizontal_offset` in `available` cells: `[(i, width)]`, the last
// cut to what is left.
fn visible_table_columns(widths, horizontal_offset, available, gap) = {
    let mut out = []
    let mut used = 0
    let count = len(widths)
    let mut i = clamp(horizontal_offset, 0, max(0, count - 1))
    let mut going = true
    while going && i < count {
        let gap_before = if len(out) > 0 => gap else => 0
        let room = available - used - gap_before
        if room <= 0 => { going = false } else => {
            let width = min(widths[i], room)
            out = out + [(i, width)]
            used = used + gap_before + width
            i = i + 1
        }
    }
    out
}

/// The first column to show so that column `current_column` is on screen in
/// `available` cells with `gap` between columns, moving as little as it can
/// from `horizontal_offset`.
share fn table_hscroll(widths, horizontal_offset, current_column, available, gap = 1) = {
    let count = len(widths)
    if count == 0 => return 0
    let clamped_current = clamp(current_column, 0, count - 1)
    let clamped_offset = clamp(horizontal_offset, 0, count - 1)
    if clamped_current < clamped_offset => return clamped_current
    let mut used = 0
    for i in clamped_offset..(clamped_current + 1) { used = used + widths[i] + (if i > clamped_offset => gap else => 0) }
    if used <= available => return clamped_offset
    let mut start = clamped_current
    let mut span_width = widths[clamped_current]
    while start > 0 && span_width + gap + widths[start - 1] <= available {
        start = start - 1
        span_width = span_width + gap + widths[start]
    }
    start
}

// Spans fitted to exactly `w` cells: cut with an ellipsis when wider,
// padded on the side `align` leaves.
fn spans_fitted_to_cell(spans, w, align, ellipsis) = {
    let natural_width = spans_width(spans)
    let body = if natural_width > w => truncate_spans(spans, w, "end", ellipsis) else => spans
    let pad = w - spans_width(body)
    if pad <= 0 => body
    else if align == "right" => [(str.repeat(" ", pad), ())] + body
    else if align == "center" => [(str.repeat(" ", pad / 2), ())] + body + [(str.repeat(" ", pad - pad / 2), ())]
    else => body + [(str.repeat(" ", pad), ())]
}

fn spans_with_style(spans, style) = map(spans, (span) => (span[0], style))

fn table_row_line_spans(row, columns, visible_columns, alignments, gap, ellipsis, current_column, current_style) = {
    let mut out = []
    for (position, index_and_width) in enumerate(visible_columns) {
        let (column_index, width) = index_and_width
        if position > 0 => { out = out + [(str.repeat(" ", gap), ())] }
        let column = columns[column_index]
        let fitted = spans_fitted_to_cell(cell_spans(table_cell_value(row, column, column_index), column.style), width, alignments[column_index], ellipsis)
        out = out + (if column_index == current_column && current_style != () => spans_with_style(fitted, current_style) else => fitted)
    }
    out
}

fn draw_table_leaf(node, x, y, w, h, environment) = {
    let key = key_of(node)
    let columns = prop_or(node, "columns", [])
    let count = table_row_count(node)
    let focused = is_leaf_focused(environment, node)
    if w <= 0 || h <= 0 => return new_leaf_layout_out([], no_room_problems(node, environment, w, h, "x"), #{}, ())
    let clip = leaf_clip_rect(environment, x, y, w, h)
    let ellipsis = environment_glyph(environment, "ell")
    let gap = prop_or(node, "gap", 1)
    // `header: false` leaves out the titles' row: columns alone
    let header_rows = if prop(node, "header") == false => 0 else => 1
    let body_height = h - header_rows
    let bar = count > body_height && w > 4 && prop(node, "scrollbar") != false
    let on_edge = bar && is_scrollbar_on_border(node, environment)
    let row_width = if bar && !on_edge => w - 1 else => w
    let available = max(0, row_width - 2)
    let sample = sampled_table_rows(node)
    let given_widths = prop_or(node, "widths", [])
    let base_widths = table_widths(columns, sample, available, gap)
    let widths = map(enumerate(base_widths), (index_and_width) => if index_and_width[0] < len(given_widths) && typeof(given_widths[index_and_width[0]]) == "Int" => max(0, given_widths[index_and_width[0]]) else => index_and_width[1])
    let alignments = map(enumerate(columns), (index_and_column) => column_alignment(index_and_column[1], index_and_column[0], sample))
    let current_column = prop(node, "col")
    let memory = leaf_node_memory(environment, key)
    let requested_offset = if prop(node, "hoff") != () => prop(node, "hoff") else => memory.hoff ?? 0
    let horizontal_offset = if current_column == () => clamp(requested_offset, 0, max(0, len(columns) - 1)) else => table_hscroll(widths, requested_offset, current_column, available, gap)
    let visible_columns = visible_table_columns(widths, horizontal_offset, available, gap)
    let last_visible = if len(visible_columns) == 0 => () else => visible_columns[len(visible_columns) - 1]
    let more_right = last_visible != () && (last_visible[0] < len(columns) - 1 || last_visible[1] < widths[last_visible[0]])
    let sort = prop(node, "sort")
    let header_style = { fg: "muted", bold: true }
    let current_header_style = if focused => { fg: "focus", bold: true, underline: true } else => { fg: "muted", bold: true, underline: true }
    // the header: the titles in the same widths, the sort, the current
    // column, and ‹ › where columns are off screen
    let mut header_spans = [(if horizontal_offset > 0 => "‹ " else => "  ", if horizontal_offset > 0 => "muted" else => header_style)]
    for (position, index_and_width) in enumerate(visible_columns) {
        let (column_index, column_width) = index_and_width
        if position > 0 => { header_spans = header_spans + [(str.repeat(" ", gap), header_style)] }
        let column = columns[column_index]
        let title = sanitize_cell_to_one_line(show(column.title ?? ""))
        let mark = if sort != () && sort[0] == column_index => " " + (if sort[1] == "desc" => environment_glyph(environment, "down") else => environment_glyph(environment, "up")) else => ""
        let title_style = if current_column == column_index => current_header_style else => header_style
        header_spans = header_spans + spans_with_style(spans_fitted_to_cell([(title + mark, ())], column_width, alignments[column_index], ellipsis), title_style)
    }
    let header_line_cut = truncate_spans(header_spans, if more_right => max(0, row_width - 1) else => row_width, "end", ellipsis)
    let header_pad = (if more_right => row_width - 1 else => row_width) - spans_width(header_line_cut)
    let header_line = header_line_cut + (if header_pad > 0 => [(str.repeat(" ", header_pad), header_style)] else => []) + (if more_right && row_width > 0 => [("›", "muted")] else => [])
    let mut ops = if header_rows == 0 => [] else => [new_text_draw_op(x, y, header_line, (), clip)]
    let new_memory = { hoff: horizontal_offset }
    if count == 0 => {
        let empty_content = prop_or(node, "empty", "")
        return new_leaf_layout_out(ops + [new_text_draw_op(x, y + header_rows, truncate_spans(content_to_one_line_spans(empty_content, "muted"), w, "end", ellipsis), (), clip)], [], #{ to_string(key): new_memory }, ())
    }
    let at = clamp(prop_or(node, "at", 0), 0, count - 1)
    let top = scroll_top_showing_row(memory.top ?? 0, at, body_height, count)
    let marker = environment_glyph(environment, "marker")
    let current_style = if current_column == () => () else if focused => { fg: "focus", bold: true, underline: true } else => { underline: true }
    for i in top..min(count, top + body_height) {
        let row = table_row_at(node, i)
        let selected = i == at
        let cells = table_row_line_spans(row, columns, visible_columns, alignments, gap, ellipsis, if selected => current_column else => (), current_style)
        let line = marked_row_line_spans(if selected => marker + " " else => "  ", cells, row_width, selected, environment)
        ops = ops + [new_text_draw_op(x, y + header_rows + i - top, line, if selected => selection_row_style(focused) else => (), clip)]
    }
    let scrollbar_ops = if on_edge => border_scrollbar_draw_ops(environment.edge, y + header_rows, body_height, top, count, environment) else if bar => scrollbar_draw_ops(x + w - 1, y + header_rows, body_height, top, count, environment, clip) else => []
    new_leaf_layout_out(ops + scrollbar_ops, [], #{ to_string(key): map_set(new_memory, "top", top) }, ())
}

// ── trees ────────────────────────────────────────────────────────────

fn draw_tree_leaf(node, x, y, w, h, environment) = {
    let key = key_of(node)
    let state = prop_or(node, "state", #{})
    let rows = tree_rows(prop_or(node, "roots", []), state)
    let count = len(rows)
    let focused = is_leaf_focused(environment, node)
    if w <= 0 || h <= 0 => return new_leaf_layout_out([], if count > 0 => no_room_problems(node, environment, w, h, "x") else => [], #{}, ())
    let clip = leaf_clip_rect(environment, x, y, w, h)
    if count == 0 => return new_leaf_layout_out([new_text_draw_op(x, y, truncate_spans(content_to_one_line_spans(prop_or(node, "empty", ""), "muted"), w, "end", environment_glyph(environment, "ell")), (), clip)], [], #{}, ())
    let at = clamp(state.at ?? 0, 0, count - 1)
    let top = scroll_top_showing_row(leaf_node_memory(environment, key).top ?? 0, at, h, count)
    let bar = count > h && w > 2 && prop(node, "scrollbar") != false
    let on_edge = bar && is_scrollbar_on_border(node, environment)
    let row_width = if bar && !on_edge => w - 1 else => w
    let marker = environment_glyph(environment, "marker")
    let mut ops = []
    for i in top..min(count, top + h) {
        let row = rows[i]
        let selected = i == at
        let twist = if row.branch => (if row.open => environment_glyph(environment, "open") else => environment_glyph(environment, "closed")) + " " else => "  "
        let lead = (if selected => marker + " " else => "  ") + str.repeat("  ", row.depth) + twist
        let line = marked_row_line_spans(lead, content_to_one_line_spans(row.label, ()), row_width, selected, environment)
        ops = ops + [new_text_draw_op(x, y + i - top, line, if selected => selection_row_style(focused) else => (), clip)]
    }
    let scrollbar_ops = if on_edge => border_scrollbar_draw_ops(environment.edge, y, h, top, count, environment) else if bar => scrollbar_draw_ops(x + w - 1, y, h, top, count, environment, clip) else => []
    new_leaf_layout_out(ops + scrollbar_ops, [], #{ to_string(key): { top: top } }, ())
}

// ── inputs ───────────────────────────────────────────────────────────

fn masked_input_text(value, mask) = if mask == () => value else => str.repeat(show(mask), len(str.graphemes(value)))

// The column of glyph `index` in a line of widths `widths`.
fn glyph_display_column(widths, index) = {
    let mut display_column = 0
    for k in 0..min(index, len(widths)) { display_column = display_column + widths[k] }
    display_column
}

// (line index, glyph index in that line) of absolute glyph `cursor`.
fn cursor_line_and_glyph(lines_glyphs, cursor) = {
    let mut rest = cursor
    for (line_index, glyphs) in enumerate(lines_glyphs) {
        if rest <= len(glyphs) => return (line_index, rest)
        rest = rest - len(glyphs) - 1
    }
    let line_count = len(lines_glyphs)
    if line_count == 0 => (0, 0) else => (line_count - 1, len(lines_glyphs[line_count - 1]))
}

fn draw_input_leaf(node, x, y, w, h, environment) = {
    let key = key_of(node)
    let state = prop_or(node, "state", #{})
    let value = state.value ?? ""
    let focused = is_leaf_focused(environment, node)
    if w <= 0 || h <= 0 => return new_leaf_layout_out([], if focused => [new_node_problem("clipped", node, "input has no room")] else => [], #{}, ())
    let clip = leaf_clip_rect(environment, x, y, w, h)
    let multiline = prop(node, "multiline") == true
    let mask = prop(node, "mask")
    let shown = sanitize(masked_input_text(value, mask), multiline)
    let lines = if multiline => str.split(shown, "\n") else => [shown]
    let lines_glyphs = map(lines, (line) => str.graphemes(line))
    let cursor = clamp(state.cursor ?? 0, 0, len(str.graphemes(value)))
    let (cursor_line, cursor_glyph) = cursor_line_and_glyph(lines_glyphs, cursor)
    let memory = leaf_node_memory(environment, key)
    let cursor_line_widths = map(lines_glyphs[cursor_line], (glyph) => text_width(glyph))
    let cursor_column = glyph_display_column(cursor_line_widths, cursor_glyph)
    let mut horizontal_scroll = memory.hscroll ?? 0
    if cursor_column < horizontal_scroll => { horizontal_scroll = cursor_column }
    if cursor_column >= horizontal_scroll + w => { horizontal_scroll = cursor_column - w + 1 }
    let mut top_line = memory.top ?? 0
    if cursor_line < top_line => { top_line = cursor_line }
    if cursor_line >= top_line + h => { top_line = cursor_line - h + 1 }
    let base = if focused => { underline: false } else => ()
    let mut ops = []
    if value == "" => {
        let placeholder = prop(node, "placeholder")
        if placeholder != () => { ops = ops + [new_text_draw_op(x, y, truncate_spans(content_to_one_line_spans(placeholder, "muted"), w, "end", environment_glyph(environment, "ell")), (), clip)] }
    } else => {
        let anchor = state.anchor
        let has_selection = anchor != () && anchor != cursor
        let selection_start = if has_selection => min(anchor, cursor) else => -1
        let selection_end = if has_selection => max(anchor, cursor) else => -1
        let mut offset = 0
        for (line_index, glyphs) in enumerate(lines_glyphs) {
            if line_index >= top_line && line_index < top_line + h => {
                let mut spans = []
                for (glyph_index, glyph) in enumerate(glyphs) {
                    let absolute_index = offset + glyph_index
                    spans = spans + [(glyph, if absolute_index >= selection_start && absolute_index < selection_end => "selection" else => ())]
                }
                let line_text = join(glyphs, "")
                let visible = slice_cols(line_text, horizontal_scroll, w)
                let styled = if has_selection => spans_sliced_to_columns(merge_spans(spans), horizontal_scroll, w) else => [(visible, ())]
                ops = ops + [new_text_draw_op(x, y + line_index - top_line, styled, base, clip)]
            }
            offset = offset + len(glyphs) + 1
        }
    }
    let cursor_position = if focused => (x + cursor_column - horizontal_scroll, y + cursor_line - top_line) else => ()
    new_leaf_layout_out(ops, [], #{ to_string(key): { hscroll: horizontal_scroll, top: top_line } }, cursor_position)
}

// Spans cut to columns [from, from + w), wide glyphs at an edge blanked.
fn spans_sliced_to_columns(spans, from, w) = {
    let mut out = []
    let mut column = 0
    for span in spans {
        let span_width = text_width(span[0])
        let cut_start = max(column, from)
        let cut_end = min(column + span_width, from + w)
        if cut_end > cut_start => { out = out + [(slice_cols(span[0], cut_start - column, cut_end - cut_start), span[1])] }
        column = column + span_width
    }
    out
}

// ── controls ─────────────────────────────────────────────────────────

fn draw_control_leaf(node, x, y, w, h, environment) = {
    let role = role_of(node)
    let focused = is_leaf_focused(environment, node)
    let label = sanitize(show(prop_or(node, "label", "")), false)
    if w <= 0 || h <= 0 => return new_leaf_layout_out([], no_room_problems(node, environment, w, h, "x"), #{}, ())
    let clip = leaf_clip_rect(environment, x, y, w, h)
    let ellipsis = environment_glyph(environment, "ell")
    let marker = if focused => environment_glyph(environment, "marker") + " " else => "  "
    let disabled = prop(node, "disabled") == true
    let focus_style = if disabled => "muted" else => if focused => { fg: "focus", bold: true } else => ()
    if role == "button" => {
        let button_text = "[ " + label + " ]"
        let button_style = if disabled => "muted" else => if focused => { fg: "focus", bold: true, reverse: true } else => ()
        return new_leaf_layout_out([new_text_draw_op(x, y, [(truncate(button_text, w, "end", ellipsis), ())], button_style, clip)], [], #{}, ())
    }
    if role == "checkbox" || role == "radio" => {
        let on = prop(node, "checked") == true
        let glyph = if role == "checkbox" => (if on => environment_glyph(environment, "check_on") else => environment_glyph(environment, "check_off")) else => (if on => environment_glyph(environment, "radio_on") else => environment_glyph(environment, "radio_off"))
        return new_leaf_layout_out([new_text_draw_op(x, y, truncate_spans([(marker + glyph + " ", ()), (label, focus_style)], w, "end", ellipsis), (), clip)], [], #{}, ())
    }
    // select
    let options = prop_or(node, "options", [])
    let at = prop_or(node, "at", 0)
    if prop(node, "expanded") == true => {
        let mut ops = []
        for (i, option) in enumerate(take(options, h)) {
            let on = i == at
            let glyph = if on => environment_glyph(environment, "radio_on") else => environment_glyph(environment, "radio_off")
            let option_marker = if focused && on => environment_glyph(environment, "marker") + " " else => "  "
            ops = ops + [new_text_draw_op(x, y + i, truncate_spans([(option_marker + glyph + " " + sanitize(show(option), false), if on => focus_style else => ())], w, "end", ellipsis), (), clip)]
        }
        let problems = if len(options) > h && !is_leaf_clipping_allowed(environment, node) => [new_node_problem("clipped", node, to_string(len(options)) + " options in " + to_string(h) + " rows")] else => []
        return new_leaf_layout_out(ops, problems, #{}, ())
    }
    let current_option = if at >= 0 && at < len(options) => sanitize(show(options[at]), false) else => ""
    let lead = if prop(node, "label") == () => "" else => label + ": "
    new_leaf_layout_out([new_text_draw_op(x, y, truncate_spans([(marker + lead, ()), ("[" + current_option + " " + environment_glyph(environment, "drop") + "]", focus_style)], w, "end", ellipsis), (), clip)], [], #{}, ())
}

// ── logs ─────────────────────────────────────────────────────────────

fn draw_log_leaf(node, x, y, w, h, environment) = {
    let key = key_of(node)
    let lines = prop_or(node, "lines", [])
    let count = log_count(lines)
    if w <= 0 || h <= 0 => return new_leaf_layout_out([], no_room_problems(node, environment, w, h, if count > 0 => "x" else => ""), #{}, ())
    let clip = leaf_clip_rect(environment, x, y, w, h)
    let memory = leaf_node_memory(environment, key)
    let follow = memory.follow ?? true
    let max_top = max(0, count - h)
    let top = if follow => max_top else => clamp(memory.top ?? max_top, 0, max_top)
    let bar = count > h && w > 2 && prop(node, "scrollbar") != false
    let on_edge = bar && is_scrollbar_on_border(node, environment)
    let row_width = if bar && !on_edge => w - 1 else => w
    let ellipsis = environment_glyph(environment, "ell")
    let mut ops = []
    for i in top..min(count, top + h) {
        let line = log_line(lines, i)
        let spans = if typeof(line) == "Tuple" => content_to_one_line_spans([line], ()) else => content_to_one_line_spans(line, ())
        ops = ops + [new_text_draw_op(x, y + i - top, truncate_spans(spans, row_width, "end", ellipsis), (), clip)]
    }
    let scrollbar_ops = if on_edge => border_scrollbar_draw_ops(environment.edge, y, h, top, count, environment) else if bar => scrollbar_draw_ops(x + w - 1, y, h, top, count, environment, clip) else => []
    new_leaf_layout_out(ops + scrollbar_ops, [], #{ to_string(key): { top: top, follow: top >= max_top } }, ())
}

// ── progress and spinners ────────────────────────────────────────────

fn draw_progress_leaf(node, x, y, w, h, environment) = {
    let label = prop(node, "label")
    if w <= 0 || h <= 0 => return new_leaf_layout_out([], no_room_problems(node, environment, w, h, "x"), #{}, ())
    let clip = leaf_clip_rect(environment, x, y, w, h)
    let ellipsis = environment_glyph(environment, "ell")
    let now = layout_context_of_environment(environment).now ?? 0
    let shown_label = if prop(node, "hide_label") == true => () else => label
    let lead = if shown_label == () => "" else => sanitize(show(shown_label), false) + " "
    if prop(node, "spinner") == true => {
        let frames = environment_glyph(environment, "spin")
        // held on its first frame for a person who asked for less motion
        let frame = if layout_context_of_environment(environment).still == true => frames[0] else => frames[(now / 80) % len(frames)]
        let spans = if lead == "" => [(frame, "accent")] else => [(frame, "accent"), (" " + str.trim_end(lead), ())]
        return new_leaf_layout_out([new_text_draw_op(x, y, truncate_spans(spans, w, "end", ellipsis), (), clip)], [], #{}, ())
    }
    let value = prop(node, "value")
    let full = environment_glyph(environment, "bar_full")
    let empty = environment_glyph(environment, "bar_empty")
    let label_width = min(text_width(lead), max(0, w / 2))
    let lead_shown = truncate(lead, label_width, "end", ellipsis)
    if value == () => {
        let bar_width = max(1, w - label_width)
        let block_width = min(3, bar_width)
        let period = max(1, (bar_width - block_width) * 2)
        let phase = (now / 60) % period
        let pos = if phase > bar_width - block_width => period - phase else => phase
        let bar = str.repeat(empty, pos) + str.repeat(full, block_width) + str.repeat(empty, max(0, bar_width - block_width - pos))
        return new_leaf_layout_out([new_text_draw_op(x, y, [(lead_shown, ()), (bar, "accent")], (), clip)], [], #{}, ())
    }
    let fraction = clamp(to_float(value), 0.0, 1.0)
    let percent = to_string(to_int(fraction * 100.0)) + "%"
    let percent_shown = str.repeat(" ", 5 - str.length(percent)) + percent
    let bar_width = max(0, w - label_width - 5)
    let filled = to_int(fraction * to_float(bar_width))
    let bar = str.repeat(full, filled) + str.repeat(empty, bar_width - filled)
    new_leaf_layout_out([new_text_draw_op(x, y, [(lead_shown, ()), (bar, "accent"), (percent_shown, ())], (), clip)], [], #{}, ())
}

/// Draw a leaf in `(x, y, w, h)`: an out with its ops, the problems
/// found, the scroll memory it keeps, and the cursor if it holds focus.
share fn draw_leaf(node, x, y, w, h, environment) = match role_of(node) {
    "text" => draw_text_leaf(node, x, y, w, h, environment),
    "status" => draw_status_leaf(node, x, y, w, h, environment),
    "list" => draw_list_leaf(node, x, y, w, h, environment),
    "table" => draw_table_leaf(node, x, y, w, h, environment),
    "tree" => draw_tree_leaf(node, x, y, w, h, environment),
    "input" => draw_input_leaf(node, x, y, w, h, environment),
    "button" => draw_control_leaf(node, x, y, w, h, environment),
    "checkbox" => draw_control_leaf(node, x, y, w, h, environment),
    "radio" => draw_control_leaf(node, x, y, w, h, environment),
    "select" => draw_control_leaf(node, x, y, w, h, environment),
    "log" => draw_log_leaf(node, x, y, w, h, environment),
    "progressbar" => draw_progress_leaf(node, x, y, w, h, environment),
    _ => new_empty_layout_out()
}
