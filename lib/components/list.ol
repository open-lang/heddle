//! list — the pure helpers that move a `list_view`'s selection.
//!
//! The selection is an index in the program's model. These helpers keep
//! it in range; `list_follow` keeps the reader's place when the items are
//! re-sorted or filtered by an update.

use lib.keys { fuzzy_filter }

/// `at` moved by `delta` within `count` items, clamped. `delta` is a
/// number of rows, or `"top"`/`"start"`, `"bottom"`/`"end"`.
share fn list_move(at, count, delta) = {
    if count <= 0 => return 0
    let step = if typeof(delta) == "String" => match str.parse_int(delta) { Ok(rows) => rows, Err(parse_error) => delta } else => delta
    if step == "top" || step == "start" => 0
    else if step == "bottom" || step == "end" => count - 1
    else if typeof(step) == "Int" => clamp(at + step, 0, count - 1)
    else => clamp(at, 0, count - 1)
}

/// `at` moved a page (`rows` rows) forward (`dir` 1) or back (-1).
share fn list_page(at, count, rows, dir) = list_move(at, count, max(1, rows - 1) * dir)

/// The index in `new_items` of the item that was at `at` in `old_items`,
/// matched by `id_of`; the nearest index when it is gone.
share fn list_follow(old_items, at, new_items, id_of) = {
    if len(new_items) == 0 => return 0
    if at < 0 || at >= len(old_items) => return clamp(at, 0, len(new_items) - 1)
    let id = id_of(old_items[at])
    for (i, item) in enumerate(new_items) { if id_of(item) == id => return i }
    clamp(at, 0, len(new_items) - 1)
}

/// The items matching `query` (fuzzy, best first), read through `text_of`.
share fn list_filter(items, query, text_of = (x) => show(x)) = fuzzy_filter(items, query, text_of)

/// The selected item, or `()`.
share fn list_selected(items, at) = if at >= 0 && at < len(items) => items[at] else => ()
