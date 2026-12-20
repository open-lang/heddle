//! layout — the flexbox subset, in cells, as a pure function.
//!
//! `layout(node, width, height, given_context)` places a view tree in a
//! `width × height` grid of cells and answers a *frame*:
//!
//!   w, h      the size laid out
//!   ops       draw ops in paint order: the page, then dialogs, then toasts
//!   nodes     every node's placement: `#{ key, role, node, x, y, w, h,
//!             vis, layer, focusable, ctxs }` — `vis` is the part on
//!             screen, `ctxs` the key contexts from the root down
//!   problems  content cut without an overflow rule (the size sweep's
//!             first invariant)
//!   mem       the scroll memory the leaves keep, by key
//!   cursor    `(x, y)` of the focused input's cursor, or `()`
//!   layers    the dialog and toast rectangles, each `#{ layer, key, x, y, w, h }`
//!
//! A box lays its children along `dir` (`row` or `column`) with `gap`
//! cells between them, inside `pad` (1 to 4 numbers, CSS order) and an
//! optional border. Each child's size along that axis is a number of
//! cells, a percentage (`"30%"` of the room after gaps), `"fill"` (or
//! `"fill:2"`, a weight), or `"fit"` (its content), clamped by `min`
//! and `max`. Across the axis a child stretches (`align: "stretch"`, the
//! default) or takes its content size at `start`, `center`, or `end`.
//! `justify` (`start`, `center`, `end`, `between`) places the children
//! when nothing fills.
//!
//! Nothing overflows silently: when children do not fit, the later ones
//! get what is left, and a leaf that cannot show its content records a
//! problem unless its text truncates or wraps, it scrolls, or a box
//! around it says `overflow: "clip"`.
//!
//! Dialogs and toasts are not in the page's flow: wherever they appear in
//! the tree they are lifted into their layers, a dialog centred, toasts
//! stacked at the bottom right. A layer clears its rectangle first, so it
//! never shares a cell with the one below.

use lib.view { role_of, key_of, prop, prop_or, children_of, is_focusable, label_of }
use lib.leaf { measure_leaf, draw_leaf, leaf_default_main_size_spec, new_empty_layout_out, merge_layout_outs, new_fill_draw_op, new_border_draw_op, new_text_draw_op, rect_intersection, new_node_problem, GLYPHS_UNICODE, GLYPHS_ASCII }
use lib.text { truncate, text_width, spans_width }

/// A layout context with the defaults filled in: `glyphs` (Unicode),
/// `mem` (no scroll memory), `focus` (none), `now` (0), `memo` (none).
share fn layout_context(overrides = #{}) = map_merge({ glyphs: GLYPHS_UNICODE, mem: #{}, focus: (), now: 0, still: false, memos: #{} }, overrides)

// ── sizes ────────────────────────────────────────────────────────────

fn padding_four_sides(pad) = {
    if pad == () => (0, 0, 0, 0)
    else if typeof(pad) == "Int" => (pad, pad, pad, pad)
    else if typeof(pad) == "List" || typeof(pad) == "Tuple" => {
        let side_count = len(pad)
        if side_count == 1 => (pad[0], pad[0], pad[0], pad[0])
        else if side_count == 2 => (pad[0], pad[1], pad[0], pad[1])
        else if side_count == 3 => (pad[0], pad[1], pad[2], pad[1])
        else if side_count >= 4 => (pad[0], pad[1], pad[2], pad[3])
        else => (0, 0, 0, 0)
    } else => (0, 0, 0, 0)
}

fn box_border_kind(node) = {
    let border = prop(node, "border")
    if border == () || border == false => ()
    else if border == true => "single"
    else => border
}

// The inner rectangle of a box: `(x, y, w, h)` inside border and pad.
fn box_inner_rect(node, x, y, w, h) = {
    let border_width = if box_border_kind(node) == () => 0 else => 1
    let (pad_top, pad_right, pad_bottom, pad_left) = padding_four_sides(prop(node, "pad"))
    (x + border_width + pad_left, y + border_width + pad_top, max(0, w - 2 * border_width - pad_left - pad_right), max(0, h - 2 * border_width - pad_top - pad_bottom))
}

fn box_border_and_padding_size(node) = {
    let border_width = if box_border_kind(node) == () => 0 else => 1
    let (pad_top, pad_right, pad_bottom, pad_left) = padding_four_sides(prop(node, "pad"))
    (2 * border_width + pad_left + pad_right, 2 * border_width + pad_top + pad_bottom)
}

fn is_lifted_node(node) = {
    let role = role_of(node)
    role == "dialog" || (role == "status" && prop(node, "layer") == "toast")
}

fn flow_children_of(node) = filter(children_of(node), (child) => child != () && !is_lifted_node(child))

fn layout_memo_expanded(node) = {
    if role_of(node) != "memo" => node else => {
        let build = prop(node, "build")
        let built = build()
        if built == () => { role: "group", key: (), props: #{}, children: [] } else => layout_memo_expanded(built)
    }
}

fn box_direction(node) = if prop(node, "dir") == "row" => "row" else => "column"

/// The natural size `(w, h)` of `node` given `avail_w` columns.
share fn measure(given_node, avail_w, context) = {
    let node = layout_memo_expanded(given_node)
    let role = role_of(node)
    if role == "group" || role == "dialog" => {
        let (extra_w, extra_h) = box_border_and_padding_size(node)
        let inner_w = max(0, avail_w - extra_w)
        let children = flow_children_of(node)
        let gap = prop_or(node, "gap", 0)
        let dir = box_direction(node)
        let mut w = 0
        let mut h = 0
        for child in children {
            let width_prop = prop(child, "width")
            let height_prop = prop(child, "height")
            let (child_w, child_h) = measure(child, if typeof(width_prop) == "Int" => width_prop else => inner_w, context)
            let used_w = if typeof(width_prop) == "Int" => width_prop else => child_w
            let used_h = if typeof(height_prop) == "Int" => height_prop else => child_h
            if dir == "row" => { w = w + used_w; h = max(h, used_h) } else => { w = max(w, used_w); h = h + used_h }
        }
        let gaps = if len(children) > 1 => gap * (len(children) - 1) else => 0
        if dir == "row" => { w = w + gaps } else => { h = h + gaps }
        let title_w = if box_border_kind(node) == () => 0 else => border_label_width(prop(node, "title")) + border_label_width(prop(node, "title_end"))
        (max(w + extra_w, title_w), h + extra_h)
    } else if role == "region" => {
        let children = children_of(node)
        if len(children) == 0 => (0, 0) else => {
            let (child_w, child_h) = measure(children[0], max(0, avail_w - 1), context)
            (child_w + 1, child_h)
        }
    } else => measure_leaf(node, avail_w, context)
}

// A size spec along one axis: ("fixed", n) | ("fill", weight) | ("fit", 0).
fn parse_size_spec(given, room) = {
    if given == () => ("auto", 0)
    else if typeof(given) == "Int" => ("fixed", max(0, given))
    else if typeof(given) == "Float" => ("fixed", max(0, to_int(given)))
    else if typeof(given) == "String" => {
        if ends_with(given, "%") => ("fixed", max(0, room * unwrap_or(str.parse_int(str.substring(given, 0, str.length(given) - 1)), 0) / 100))
        else if given == "fill" => ("fill", 1)
        else if starts_with(given, "fill:") => ("fill", max(1, unwrap_or(str.parse_int(str.substring(given, 5, str.length(given))), 1)))
        else if given == "fit" => ("fit", 0)
        else => ("auto", 0)
    } else => ("auto", 0)
}

fn main_axis_size_prop(dir) = if dir == "row" => "width" else => "height"
fn cross_axis_size_prop(dir) = if dir == "row" => "height" else => "width"

fn node_size_bounds(node, dir, main) = {
    let axis = if main => main_axis_size_prop(dir) else => cross_axis_size_prop(dir)
    let smallest = if main && prop(node, "min") != () => prop(node, "min") else => prop_or(node, "min_" + axis, 0)
    let largest = if main && prop(node, "max") != () => prop(node, "max") else => prop_or(node, "max_" + axis, 1000000000)
    (smallest, largest)
}

fn default_main_size_spec(node, dir) = {
    let role = role_of(node)
    if role == "group" => if prop(node, "spacer") == true => "fill" else => "fit"
    else => leaf_default_main_size_spec(node, dir)
}

/// The sizes of `children` along `dir` in `main` cells with `gap` between:
/// `(sizes, offsets)` — each child's size and where it starts.
share fn distribute_children(children, dir, main, cross, gap, justify, context) = {
    let child_count = len(children)
    if child_count == 0 => return ([], [])
    let room = max(0, main - gap * (child_count - 1))
    let mut sizes = []
    let mut weights = []
    let mut fixed = 0
    let mut total_weight = 0
    for child in children {
        let size_prop = prop(child, main_axis_size_prop(dir))
        let own_spec = parse_size_spec(size_prop, room)
        let spec = if own_spec[0] == "auto" => parse_size_spec(default_main_size_spec(child, dir), room) else => own_spec
        let (smallest, largest) = node_size_bounds(child, dir, true)
        if spec[0] == "fill" => {
            sizes = sizes + [-1]
            weights = weights + [spec[1]]
            total_weight = total_weight + spec[1]
            fixed = fixed + smallest
        } else => {
            let natural = if spec[0] == "fixed" => spec[1] else => {
                let (measured_w, measured_h) = measure(child, if dir == "row" => room else => cross, context)
                if dir == "row" => measured_w else => measured_h
            }
            let clamped = clamp(natural, smallest, max(smallest, largest))
            sizes = sizes + [clamped]
            weights = weights + [0]
            fixed = fixed + clamped
        }
    }
    let rest = room - fixed
    let mut filled = []
    let mut given = 0
    let mut seen_weight = 0
    for (i, size) in enumerate(sizes) {
        if size >= 0 => { filled = filled + [size] }
        else => {
            let (smallest, largest) = node_size_bounds(children[i], dir, true)
            seen_weight = seen_weight + weights[i]
            let portion = if rest <= 0 => 0 else => (rest * seen_weight) / total_weight - given
            given = given + portion
            filled = filled + [clamp(smallest + portion, smallest, max(smallest, largest))]
        }
    }
    // children past the end get what is left
    let mut position = 0
    let mut clipped = []
    for (i, size) in enumerate(filled) {
        let remaining = max(0, room - position)
        let fitted = min(size, remaining)
        clipped = clipped + [fitted]
        position = position + fitted
    }
    let used = fold(clipped, 0, (a, b) => a + b)
    let free = max(0, room - used)
    let has_fill = total_weight > 0 && rest > 0
    let mut offsets = []
    let mut at = if has_fill || free == 0 => 0
        else if justify == "end" => free
        else if justify == "center" => free / 2
        else => 0
    let between = if justify == "between" && child_count > 1 && !has_fill => free / (child_count - 1) else => 0
    let extra = if justify == "between" && child_count > 1 && !has_fill => free % (child_count - 1) else => 0
    for (i, size) in enumerate(clipped) {
        offsets = offsets + [at]
        at = at + size + gap + between + (if i < extra => 1 else => 0)
    }
    (clipped, offsets)
}

// The cross size and offset of a child in `cross` cells.
fn child_cross_size_and_offset(child, dir, cross, align, context) = {
    let size_prop = prop(child, cross_axis_size_prop(dir))
    let spec = parse_size_spec(size_prop, cross)
    let (smallest, largest) = node_size_bounds(child, dir, false)
    let self_align = prop_or(child, "align_self", align)
    let size = if spec[0] == "fixed" => spec[1]
        else if spec[0] == "fill" => cross
        else if spec[0] == "fit" || (self_align != () && self_align != "stretch") => {
            let (measured_w, measured_h) = measure(child, cross, context)
            if dir == "row" => measured_h else => measured_w
        } else => cross
    let fitted = min(clamp(size, smallest, max(smallest, largest)), cross)
    let offset = if self_align == "center" => (cross - fitted) / 2 else if self_align == "end" => cross - fitted else => 0
    (fitted, offset)
}

// ── placing ──────────────────────────────────────────────────────────

fn node_key_context_name(node) = {
    let declared = prop(node, "context")
    if declared != () => declared
    else => {
        let role = role_of(node)
        if role == "group" || role == "text" => () else => role
    }
}

fn new_node_placement(node, x, y, w, h, env) = {
    let vis = rect_intersection(env.clip, (x, y, w, h))
    let context_name = node_key_context_name(node)
    let contexts = if context_name == () => env.ctxs else => env.ctxs + [context_name]
    { key: key_of(node), role: role_of(node), node: node, x: x, y: y, w: w, h: h, vis: vis,
       layer: env.layer, focusable: is_focusable(node), ctxs: contexts }
}

fn layout_environment_inside(env, node, clip) = {
    let context_name = node_key_context_name(node)
    let clipped_env = map_set(env, "clip", clip)
    let inside_env = if context_name == () => clipped_env else => map_set(clipped_env, "ctxs", env.ctxs + [context_name])
    if prop(node, "overflow") == "clip" => map_set(inside_env, "clip_ok", true) else => inside_env
}

fn layout_out_with_placement(out, placed) = map_set(out, "nodes", [placed] + out.nodes)

/// Place `node` in `(x, y, w, h)` under environment `env` (the clip, the
/// layer, the key contexts, the layout context): an out.
share fn place_node(given_node, x, y, w, h, env) = {
    let node = layout_memo_expanded(given_node)
    if is_lifted_node(node) => return map_set(new_empty_layout_out(), "lifted", [(node, env.ctxs)])
    let memo = node.memo ?? ()
    if memo != () => place_memo_node(node, memo, x, y, w, h, env) else => place_node_now(node, x, y, w, h, env)
}

// What a memo's layout depends on besides its inputs: where it is and
// what its environment says. The focus and the nodes' memory are
// checked by the nodes it placed (`is_memo_layout_current`).
fn memo_layout_shape(memo, x, y, w, h, env) = {
    let context = env.ctx
    (memo.inputs, (x, y, w, h), env.clip, env.clip_ok, env.ctxs, env.layer, env.edge ?? (), context.glyphs, context.still)
}

// A memo (`memo(key, inputs, build)`, expanded by the engine) is laid
// out again only when its inputs, its place, the focus among its nodes
// or their memory changed: a key in one panel lays out that panel. A
// subtree with a spinner moves with the clock, so it is never kept.
fn place_memo_node(node, memo, x, y, w, h, env) = {
    let context = env.ctx
    let shape = memo_layout_shape(memo, x, y, w, h, env)
    let kept = map_get(context.memos ?? #{}, memo.key)
    if kept != () && kept.shape == shape && is_memo_layout_current(kept, context) => return out_with_memo_layout(kept.out, memo.key, kept)
    let out = place_node_now(node, x, y, w, h, env)
    if has_spinner(out.nodes) => return out
    let keys = map(filter(out.nodes, (placed) => placed.key != ()), (placed) => to_string(placed.key))
    let memory = context.mem ?? #{}
    let kept_now = { shape: shape, focus: context.focus, keys: keys, seen: map(keys, (key) => map_get(memory, key)), out: out }
    out_with_memo_layout(out, memo.key, kept_now)
}

fn is_memo_layout_current(kept, context) = {
    let focus = context.focus
    if focus != kept.focus && (contains(kept.keys, to_string(focus)) || contains(kept.keys, to_string(kept.focus))) => return false
    let memory = context.mem ?? #{}
    for (i, key) in enumerate(kept.keys) { if map_get(memory, key) != kept.seen[i] => return false }
    true
}

fn has_spinner(placements) = {
    for placed in placements { if placed.role == "progressbar" && prop(placed.node, "value") == () => return true }
    false
}

fn out_with_memo_layout(out, key, kept) = map_set(out, "memos", map_set(out.memos ?? #{}, key, kept))

fn place_node_now(node, x, y, w, h, env) = {
    let role = role_of(node)
    let placed = new_node_placement(node, x, y, w, h, env)
    if role == "group" => layout_out_with_placement(place_box_node(node, x, y, w, h, env), placed)
    else if role == "region" => layout_out_with_placement(place_viewport_node(node, x, y, w, h, env), placed)
    else => layout_out_with_placement(draw_leaf(node, x, y, w, h, layout_environment_inside(env, node, env.clip)), placed)
}

// The cells a border's label asks of its top edge: its text and the
// line about it (`()` none; a string or a span list).
fn border_label_width(label) = if label == () => 0 else if typeof(label) == "List" => spans_width(label) + 4 else => text_width(show(label)) + 4

// The vertical line of a border of `kind` in the environment's glyphs.
fn box_border_vertical_glyph(env, kind) = {
    let glyphs = env.ctx.glyphs ?? GLYPHS_UNICODE
    let glyph_set = map_get(glyphs, kind) ?? glyphs.single
    glyph_set[5]
}

fn place_box_node(node, x, y, w, h, env) = {
    let clip = rect_intersection(env.clip, (x, y, w, h))
    let style = prop(node, "style")
    let mut out = new_empty_layout_out()
    let mut ops = []
    if style != () && typeof(style) != "String" && style.bg != () && w > 0 && h > 0 => { ops = ops + [new_fill_draw_op(x, y, w, h, style, clip)] }
    let border_kind = box_border_kind(node)
    let border_style = if prop(node, "border_style") != () => prop(node, "border_style") else => "border"
    if border_kind != () && w >= 2 && h >= 2 => {
        ops = ops + [map_set(new_border_draw_op(x, y, w, h, border_kind, prop(node, "title"), border_style, clip), "title_end", prop(node, "title_end"))]
    }
    // the right border, for a child against it whose scroll bar is drawn
    // there (`scrollbar: "border"`)
    let edge = if border_kind == () || w < 2 || h < 2 => () else => { x: x + w - 1, clip: clip, vertical: box_border_vertical_glyph(env, border_kind), style: border_style }
    out = map_set(out, "ops", ops)
    let (inner_x, inner_y, inner_w, inner_h) = box_inner_rect(node, x, y, w, h)
    let inner_clip = rect_intersection(clip, (inner_x, inner_y, inner_w, inner_h))
    let children = children_of(node)
    let flow = flow_children_of(node)
    let lifted = filter(children, (child) => child != () && is_lifted_node(child))
    let contexts = env.ctxs
    if len(lifted) > 0 => { out = map_set(out, "lifted", map(lifted, (child) => (child, contexts))) }
    let dir = box_direction(node)
    let main = if dir == "row" => inner_w else => inner_h
    let cross = if dir == "row" => inner_h else => inner_w
    let context = env.ctx
    let (sizes, offsets) = distribute_children(flow, dir, main, cross, prop_or(node, "gap", 0), prop_or(node, "justify", "start"), context)
    let align = prop_or(node, "align", "stretch")
    let child_env = layout_environment_inside(env, node, inner_clip)
    // a child's content given no room is a problem only if it would show
    for (i, child) in enumerate(flow) {
        let (cross_size, cross_offset) = child_cross_size_and_offset(child, dir, cross, align, context)
        let (child_x, child_y, child_w, child_h) = if dir == "row" => (inner_x + offsets[i], inner_y + cross_offset, sizes[i], cross_size) else => (inner_x + cross_offset, inner_y + offsets[i], cross_size, sizes[i])
        let child_clip_env = #{ ...child_env, "clip": rect_intersection(inner_clip, (child_x, child_y, child_w, child_h)), "edge": if edge != () && child_x + child_w == edge.x => edge else => () }
        out = merge_layout_outs(out, place_node(child, child_x, child_y, child_w, child_h, child_clip_env))
    }
    out
}

fn draw_ops_shifted_up(ops, rows_up, clip) = map(ops, (op) => {
    let op_clip = op.clip
    #{ ...op, "y": op.y - rows_up, "clip": rect_intersection((op_clip[0], op_clip[1] - rows_up, op_clip[2], op_clip[3]), clip) }
})

fn placements_shifted_up(nodes, rows_up, clip) = map(nodes, (placed) => {
    let shifted_y = placed.y - rows_up
    let moved = map_set(placed, "y", shifted_y)
    map_set(moved, "vis", rect_intersection(clip, (placed.x, shifted_y, placed.w, placed.h)))
})

fn place_viewport_node(node, x, y, w, h, env) = {
    let children = children_of(node)
    let key = key_of(node)
    if len(children) == 0 || w <= 0 || h <= 0 => return new_empty_layout_out()
    let child = children[0]
    let context = env.ctx
    let (full_w, full_h) = measure(child, w, context)
    let has_bar = full_h > h && w > 1
    let inner_w = if has_bar => w - 1 else => w
    let (child_w, child_h) = if has_bar => measure(child, inner_w, context) else => (full_w, full_h)
    let content_h = max(child_h, h)
    let clip = rect_intersection(env.clip, (x, y, inner_w, h))
    let child_env = layout_environment_inside(map_set(env, "clip_ok", true), node, (x, y, inner_w, content_h))
    let inner = place_node(child, x, y, inner_w, content_h, map_set(child_env, "clip", (x, y, inner_w, content_h)))
    let max_top = max(0, content_h - h)
    let given = prop(node, "scroll")
    let remembered = map_get_or(context.mem ?? #{}, to_string(key), #{})
    let mut top = given ?? (remembered.top ?? 0)
    // follow the focus inside, when the runtime keeps the scroll
    let focus = context.focus
    if given == () && focus != () => {
        for placed in inner.nodes {
            if placed.key == focus && placed.key != key => {
                let focus_y = placed.y - y
                let focus_h = placed.h
                if focus_y < top => { top = focus_y }
                if focus_y + focus_h > top + h => { top = focus_y + focus_h - h }
            }
        }
    }
    top = clamp(top, 0, max_top)
    let shifted = #{ ...inner, "ops": draw_ops_shifted_up(inner.ops, top, clip), "nodes": placements_shifted_up(inner.nodes, top, clip) }
    let cursor = inner.cursor
    let scrolled_cursor = if cursor == () => () else => (cursor[0], cursor[1] - top)
    let shown_cursor = if scrolled_cursor != () && (scrolled_cursor[1] < y || scrolled_cursor[1] >= y + h) => () else => scrolled_cursor
    let mut out = #{ ...shifted, "cursor": shown_cursor, "mem": map_set(inner.mem, to_string(key), { top: top }) }
    if has_bar => {
        let thumb = max(1, h * h / content_h)
        let thumb_top = if max_top == 0 => 0 else => top * (h - thumb) / max_top
        let glyphs = context.glyphs
        let mut bar_ops = []
        for i in 0..h {
            let on_thumb = i >= thumb_top && i < thumb_top + thumb
            bar_ops = bar_ops + [new_text_draw_op(x + w - 1, y + i, [(if on_thumb => glyphs.thumb else => glyphs.track, if on_thumb => () else => "muted")], (), rect_intersection(env.clip, (x, y, w, h)))]
        }
        out = map_set(out, "ops", out.ops + bar_ops)
    }
    out
}

// ── layers ───────────────────────────────────────────────────────────

// A dialog's size along one axis of `room` cells, or `()` to fit its
// content: a number of cells, `"90%"`, a fraction (`0.9`), or `"fill"`
// (the whole room less a margin), as a box's size reads.
fn dialog_size_along_axis(given, room) = {
    if typeof(given) == "Int" => max(0, given)
    else if typeof(given) == "Float" => (if given > 0.0 && given <= 1.0 => to_int(given * to_float(room)) else => max(0, to_int(given)))
    else if typeof(given) == "String" && ends_with(given, "%") => room * unwrap_or(str.parse_int(str.substring(given, 0, str.length(given) - 1)), 0) / 100
    else if given == "fill" || (typeof(given) == "String" && starts_with(given, "fill:")) => room - 2
    else => ()
}

fn dialog_rect_in_screen(node, screen_w, screen_h, context) = {
    let given_w = dialog_size_along_axis(prop(node, "width"), screen_w)
    let want_w = if given_w != () => given_w else => {
        let (measured_w, measured_h) = measure(dialog_as_box_node(node), max(10, screen_w - 4), context)
        max(measured_w, min(40, screen_w - 4))
    }
    let w = max(0, min(want_w, screen_w - 2))
    let given_h = dialog_size_along_axis(prop(node, "height"), screen_h)
    let (fitted_w, fitted_h) = measure(dialog_as_box_node(node), w, context)
    let want_h = given_h ?? fitted_h
    // with room, a margin above and below; without, the whole height
    let h = if want_h <= screen_h - 2 => want_h else => max(0, min(want_h, screen_h))
    ((screen_w - w) / 2, (screen_h - h) / 2, w, h)
}

// A dialog as the box it draws: a bordered column with the title, the
// body taking what the actions leave. Squeezed below five rows it drops
// its border and gaps, so the body and the actions still show.
fn dialog_as_box_node(node, compact = false) = {
    let children = children_of(node)
    let body = if len(children) > 0 && children[0] != () && prop(children[0], "height") == () => map_set(children[0], "props", map_set(children[0].props ?? #{}, "height", "fill")) else => if len(children) > 0 => children[0] else => ()
    { role: "group", key: key_of(node),
       props: { dir: "column", border: if compact => () else => prop_or(node, "border", "round"), title: prop(node, "title"), pad: if compact => [0, 0] else => [0, 1], gap: if compact => 0 else => 1, context: "dialog" },
       children: filter([body] + skip(children, 1), (child) => child != ()) }
}

fn place_layer_node(node, rect, layer, contexts, screen_w, screen_h, context) = {
    let (x, y, w, h) = rect
    let is_dialog = role_of(node) == "dialog"
    // a modal dialog holds the keys: none of the page's contexts reach in
    let own_contexts = if is_dialog && prop(node, "modal") == true => [] else => contexts
    let env = { clip: (x, y, w, h), clip_ok: false, layer: layer, ctxs: own_contexts, ctx: context }
    let fill = new_fill_draw_op(x, y, w, h, (), (0, 0, screen_w, screen_h))
    let body = if is_dialog => dialog_as_box_node(node, h < 5) else => node
    let inner = if is_dialog => place_node(body, x, y, w, h, env) else => place_toast_node(node, x, y, w, h, env)
    let placed = #{ ...new_node_placement(node, x, y, w, h, env), "layer": layer, "ctxs": (if is_dialog => own_contexts + ["dialog"] else => own_contexts) }
    let out = map_set(inner, "ops", map([fill] + inner.ops, (op) => map_set(op, "layer", layer)))
    if is_dialog => map_set(out, "nodes", [placed] + filter(out.nodes, (inner_placed) => inner_placed.role != "group" || inner_placed.key != key_of(node)))
    else => layout_out_with_placement(out, placed)
}

fn place_toast_node(node, x, y, w, h, env) = {
    let style = prop_or(node, "style", ())
    let base = if style == () || typeof(style) == "String" => { fg: style, reverse: true } else => map_set(style, "reverse", true)
    let content = " " + label_of(node) + " "
    let ellipsis = env.ctx.glyphs.ell
    { ops: [new_text_draw_op(x, y, [(truncate(content, w, "end", ellipsis), ())], base, (x, y, w, h))], nodes: [], problems: [], mem: #{}, cursor: (), lifted: [] }
}

/// Lay out `node` in a `width × height` grid under layout context `given_context`
/// (see `layout_context`): the frame. The page is placed first, then every
/// dialog found in the tree (layer 1, centred), then every toast (layer
/// 2, stacked from the bottom right).
share fn layout(node, width, height, given_context = ()) = {
    let context = if given_context == () => layout_context() else => layout_context(given_context)
    let env = { clip: (0, 0, width, height), clip_ok: false, layer: 0, ctxs: [], ctx: context }
    let page = if node == () => new_empty_layout_out() else => place_node(node, 0, 0, width, height, env)
    let mut ops = page.ops
    let mut nodes = page.nodes
    let mut problems = page.problems
    let mut mem = page.mem
    let mut cursor = page.cursor
    let mut layers = []
    let lifted = page.lifted
    let dialogs = filter(lifted, (node_and_contexts) => role_of(node_and_contexts[0]) == "dialog")
    let toasts = filter(lifted, (node_and_contexts) => role_of(node_and_contexts[0]) != "dialog")
    if len(dialogs) > 0 => { cursor = () }
    for (i, dialog) in enumerate(dialogs) {
        let rect = dialog_rect_in_screen(dialog[0], width, height, context)
        let layer_out = place_layer_node(dialog[0], rect, 1, dialog[1], width, height, context)
        ops = ops + layer_out.ops
        nodes = nodes + layer_out.nodes
        problems = problems + layer_out.problems
        mem = map_merge(mem, layer_out.mem)
        if layer_out.cursor != () => { cursor = layer_out.cursor }
        layers = layers + [{ layer: 1, key: key_of(dialog[0]), x: rect[0], y: rect[1], w: rect[2], h: rect[3] }]
    }
    let mut toast_y = height - 1
    for toast in reverse(toasts) {
        let toast_w = min(text_width(label_of(toast[0])) + 2, max(0, width - 2))
        let rect = (max(0, width - toast_w - 1), toast_y, toast_w, if toast_y >= 0 => 1 else => 0)
        if toast_y >= 0 && toast_w > 0 => {
            let layer_out = place_layer_node(toast[0], rect, 2, toast[1], width, height, context)
            ops = ops + layer_out.ops
            nodes = nodes + layer_out.nodes
            layers = layers + [{ layer: 2, key: key_of(toast[0]), x: rect[0], y: rect[1], w: rect[2], h: rect[3] }]
        }
        toast_y = toast_y - 1
    }
    { w: width, h: height, ops: ops, nodes: nodes, problems: problems, mem: mem, cursor: cursor, layers: layers, memos: page.memos ?? #{} }
}

/// The placements in a frame that take focus, in tab order: those of the
/// topmost dialog when one is open (a dialog traps focus), else the page's.
share fn focus_order(frame) = {
    let nodes = frame.nodes
    let top = fold(nodes, 0, (top_layer, placed) => if placed.layer == 1 => 1 else => top_layer)
    filter(nodes, (placed) => placed.focusable && placed.key != () && placed.layer == top)
}

/// The placement of `key` in a frame, or `()`.
share fn placement(frame, key) = {
    for placed in frame.nodes { if placed.key == key => return placed }
    ()
}

/// The topmost placement under cell `(x, y)` that `accepts` answers true for, or `()`.
share fn topmost_placement_at_cell(frame, x, y, accepts) = {
    let mut best = ()
    for placed in frame.nodes {
        let (vis_x, vis_y, vis_w, vis_h) = placed.vis
        if x >= vis_x && x < vis_x + vis_w && y >= vis_y && y < vis_y + vis_h && accepts(placed) => {
            if best == () || placed.layer >= best.layer => { best = placed }
        }
    }
    best
}
