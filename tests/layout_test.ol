//! The flex subset, the leaves, the layers, and the paint, natively.
use lib.view { box, row, column, text, rich, list_view, table_view, tree_view, input, textarea, button, checkbox, radio, select, dialog, toast, status_line, log_view, progress, spinner, viewport, memo, spacer }
use lib.layout { layout, layout_context, distribute_children, measure, focus_order, placement, topmost_placement_at_cell }
use lib.render_cells { paint_frame_to_grid, grid_text, grid_row_text, grid_cell_at }
use lib.theme { DEFAULT_THEME, theme_context }
use lib.leaf { GLYPHS_ASCII, GLYPHS_UNICODE, table_widths, table_hscroll }
use lib.components.tree { tree_state }

let MONOCHROME_DARK = theme_context(DEFAULT_THEME, "dark", "none")

fn painted_screen_text(node, width, height, context = #{}) = grid_text(paint_frame_to_grid(layout(node, width, height, context), MONOCHROME_DARK, context.glyphs ?? GLYPHS_UNICODE))
fn frame_of_node(node, width, height, context = #{}) = layout(node, width, height, context)
fn placement_rectangle(frame, key) = {
    let placed = placement(frame, key)
    (placed.x, placed.y, placed.w, placed.h)
}

test "a column stacks, a row lines up, with gaps" {
    let stacked = column([text("a", "one"), text("b", "two")], { gap: 1 })
    assert_eq(painted_screen_text(stacked, 10, 4), "one\n\ntwo\n")
    let lined_up = row([text("a", "one"), text("b", "two")], { gap: 2 })
    assert_eq(painted_screen_text(lined_up, 12, 1), "one  two")
}

test "fixed, percentage, fill, and weighted fill sizes" {
    let sized_row = row([box({ key: "a", width: 4 }, []), box({ key: "b", width: "50%" }, []), box({ key: "c", width: "fill" }, []), box({ key: "d", width: "fill:2" }, [])])
    let frame = frame_of_node(sized_row, 40, 3)
    assert_eq(placement_rectangle(frame, "a"), (0, 0, 4, 3))
    assert_eq(placement_rectangle(frame, "b"), (4, 0, 20, 3))
    assert_eq(placement_rectangle(frame, "c"), (24, 0, 5, 3))
    assert_eq(placement_rectangle(frame, "d"), (29, 0, 11, 3))
}

test "min and max clamp a size" {
    let clamped_row = row([box({ key: "a", width: "fill", max: 5 }, []), box({ key: "b", width: 3, min: 6 }, [])])
    let frame = frame_of_node(clamped_row, 30, 1)
    assert_eq(placement_rectangle(frame, "a"), (0, 0, 5, 1))
    assert_eq(placement_rectangle(frame, "b"), (5, 0, 6, 1))
}

test "justify places fixed children, align places them across" {
    let children = [box({ key: "a", width: 2, height: 1 }, []), box({ key: "b", width: 2, height: 1 }, [])]
    assert_eq(placement_rectangle(frame_of_node(row(children, { justify: "end" }), 10, 3), "a"), (6, 0, 2, 1))
    assert_eq(placement_rectangle(frame_of_node(row(children, { justify: "center" }), 10, 3), "a"), (3, 0, 2, 1))
    assert_eq(placement_rectangle(frame_of_node(row(children, { justify: "between" }), 10, 3), "b"), (8, 0, 2, 1))
    assert_eq(placement_rectangle(frame_of_node(row(children, { align: "center" }), 10, 3), "a"), (0, 1, 2, 1))
    assert_eq(placement_rectangle(frame_of_node(row(children, { align: "end" }), 10, 3), "b"), (2, 2, 2, 1))
    let stretch = row([box({ key: "s", width: 2 }, [])])
    assert_eq(placement_rectangle(frame_of_node(stretch, 10, 3), "s"), (0, 0, 2, 3))
}

test "padding takes one to four values" {
    let one = box({ pad: 1, key: "o" }, [box({ key: "i", height: "fill" }, [])])
    assert_eq(placement_rectangle(frame_of_node(one, 10, 5), "i"), (1, 1, 8, 3))
    let two = box({ pad: [1, 2] }, [box({ key: "i", height: "fill" }, [])])
    assert_eq(placement_rectangle(frame_of_node(two, 10, 5), "i"), (2, 1, 6, 3))
    let four = box({ pad: [0, 1, 2, 3] }, [box({ key: "i", height: "fill" }, [])])
    assert_eq(placement_rectangle(frame_of_node(four, 10, 5), "i"), (3, 0, 6, 3))
}

test "borders draw with box drawing and fall back to ASCII" {
    let titled_box = box({ border: true, title: "Files" }, [text("t", "hi")])
    assert_eq(painted_screen_text(titled_box, 12, 3), "┌─ Files ──┐\n│hi        │\n└──────────┘")
    assert_eq(painted_screen_text(titled_box, 12, 3, { glyphs: GLYPHS_ASCII }), "+- Files --+\n|hi        |\n+----------+")
    let round_box = box({ border: "round" }, [])
    assert_eq(painted_screen_text(round_box, 4, 2), "╭──╮\n╰──╯")
}

test "text wraps, truncates, and aligns" {
    assert_eq(painted_screen_text(text("t", "the quick brown fox", { wrap: true }), 10, 3), "the quick\nbrown fox\n")
    assert_eq(painted_screen_text(text("t", "the quick brown fox", { truncate: "end" }), 10, 1), "the quick…")
    assert_eq(painted_screen_text(text("t", "the quick brown fox", { truncate: "middle" }), 10, 1), "the q… fox")
    assert_eq(painted_screen_text(text("t", "hi", { align: "right" }), 6, 1), "    hi")
    assert_eq(painted_screen_text(text("t", "hi", { align: "center" }), 6, 1), "  hi")
    let frame = frame_of_node(text("t", "one two three four five six", { wrap: true, truncate: "end" }), 9, 2)
    assert_eq(len(frame.problems), 0)
    assert_eq(painted_screen_text(text("t", "one two three four five six", { wrap: true, truncate: "end" }), 9, 2), "one two\nthree…")
}

test "content cut without a rule is a problem, with a rule it is not" {
    let cut = frame_of_node(text("t", "much too long for this"), 8, 1)
    assert_eq(len(cut.problems), 1)
    assert_eq(cut.problems[0].key, "t")
    let tall = frame_of_node(text("t", "a\nb\nc"), 5, 2)
    assert_eq(len(tall.problems), 1)
    let truncated = frame_of_node(text("t", "much too long for this", { truncate: "end" }), 8, 1)
    assert_eq(truncated.problems, [])
    let clipped = frame_of_node(box({ overflow: "clip" }, [text("t", "much too long for this")]), 8, 1)
    assert_eq(clipped.problems, [])
    // a child squeezed out of a column reports it had no room
    let squeezed = frame_of_node(column([text("a", "one"), text("b", "two"), status_line("s", "status")]), 10, 2)
    assert_eq(map(squeezed.problems, (p) => p.key), ["s"])
}

test "wide characters never split at a clip edge or a border" {
    let bordered = box({ border: true }, [text("t", "中文字中文字", { truncate: "end" })])
    let painted = painted_screen_text(bordered, 8, 3)
    assert_eq(grid_row_text(paint_frame_to_grid(layout(bordered, 8, 3), MONOCHROME_DARK), 1), "│中文 …│")
    let clipped = box({ overflow: "clip", width: 5 }, [text("t", "中文字")])
    let grid = paint_frame_to_grid(layout(row([clipped, text("r", "|")]), 7, 1), MONOCHROME_DARK)
    assert_eq(grid_row_text(grid, 0), "中文 | ")
}

test "a list shows only its visible rows, keeping the selection in view" {
    let items = map(range(0, 100), (i) => "item " + to_string(i))
    let frame = frame_of_node(list_view("l", items, 50, #{}), 12, 5, { focus: "l" })
    let painted = grid_text(paint_frame_to_grid(frame, MONOCHROME_DARK))
    assert(str.contains(painted, "› item 50"))
    assert_eq(len(filter(frame.ops, (o) => o.op == "text" && o.x == 0)), 5)
    // scroll memory: moving one row down from the bottom scrolls one row
    let first_top = frame.mem.l.top
    let frame_after_down = frame_of_node(list_view("l", items, 51, #{}), 12, 5, { mem: frame.mem })
    assert_eq(frame_after_down.mem.l.top, first_top + 1)
    // moving up inside the window does not scroll
    let frame_after_up = frame_of_node(list_view("l", items, 49, #{}), 12, 5, { mem: frame_after_down.mem })
    assert_eq(frame_after_up.mem.l.top, first_top + 1)
}

test "a million-row list costs what a screenful does" {
    let items = map(range(0, 1000000), (i) => i)
    let started_ms = time.monotonic_ms()
    let frame = frame_of_node(list_view("l", items, 999999, #{}), 40, 20)
    let elapsed_ms = time.monotonic_ms() - started_ms
    assert(str.contains(grid_text(paint_frame_to_grid(frame, MONOCHROME_DARK)), "999999"))
    assert(elapsed_ms < 200, "a million-row frame took " + to_string(elapsed_ms) + "ms")
}

test "a list from a row function needs no items in memory" {
    let virtual_list = list_view("l", (), 3, { count: 1000000000, row: (i) => "row " + to_string(i) })
    let painted = painted_screen_text(virtual_list, 20, 3)
    assert(str.contains(painted, "› row 3"))
}

test "a table sizes columns, shows the sort, and marks the selection" {
    let columns = [{ title: "name", width: "fit" }, { title: "size", width: 6, align: "right" }, { title: "note" }]
    let rows = [["a.txt", 10, "first"], ["b.txt", 2000, "second"]]
    let painted = painted_screen_text(table_view("t", columns, rows, 1, { sort: (1, "desc") }), 30, 4)
    assert_eq(painted, "  name   size ▼ note\n  a.txt      10 first\n› b.txt    2000 second\n")
    assert_eq(table_widths([{ width: 5 }, { width: "fill" }, { width: "fill" }], [], 20), [5, 6, 7])
}

test "a tree shows open branches indented" {
    let roots = [{ id: "src", label: "src", children: [{ id: "main", label: "main.ol" }] }, { id: "doc", label: "README" }]
    assert_eq(painted_screen_text(tree_view("tr", roots, tree_state(), #{}), 20, 3), "› ▸ src\n    README\n")
    assert_eq(painted_screen_text(tree_view("tr", roots, tree_state(["src"]), #{}), 20, 3), "› ▾ src\n      main.ol\n    README")
}

test "an input shows its value, scrolls to its cursor, and places the cursor" {
    let field_state = { value: "hello world", cursor: 11, anchor: () }
    let frame = frame_of_node(input("q", field_state, #{}), 8, 1, { focus: "q" })
    assert_eq(grid_text(paint_frame_to_grid(frame, MONOCHROME_DARK)), "o world")
    assert_eq(frame.cursor, (7, 0))
    let frame_at_start = frame_of_node(input("q", map_set(field_state, "cursor", 0), #{}), 8, 1, { focus: "q", mem: frame.mem })
    assert_eq(grid_text(paint_frame_to_grid(frame_at_start, MONOCHROME_DARK)), "hello wo")
    assert_eq(frame_at_start.cursor, (0, 0))
    let unfocused = frame_of_node(input("q", field_state, #{}), 8, 1)
    assert_eq(unfocused.cursor, ())
    assert_eq(painted_screen_text(input("q", { value: "", cursor: 0 }, { placeholder: "search" }), 10, 1), "search")
    assert_eq(painted_screen_text(input("q", { value: "secret", cursor: 6 }, { mask: "•" }), 10, 1), "••••••")
    let wide = frame_of_node(input("q", { value: "中文字", cursor: 2 }, #{}), 10, 1, { focus: "q" })
    assert_eq(wide.cursor, (4, 0))
}

test "a textarea places its cursor on the right line" {
    let field_state = { value: "one\ntwo\nthree", cursor: 6, anchor: () }
    let frame = frame_of_node(textarea("ta", field_state, #{}), 10, 3, { focus: "ta" })
    assert_eq(grid_text(paint_frame_to_grid(frame, MONOCHROME_DARK)), "one\ntwo\nthree")
    assert_eq(frame.cursor, (2, 1))
}

test "controls: buttons, checkboxes, radios, selects" {
    assert_eq(painted_screen_text(button("ok", "OK", "save"), 10, 1), "[ OK ]")
    assert_eq(painted_screen_text(checkbox("c", "Verbose", true, "toggle"), 16, 1), "  [x] Verbose")
    assert_eq(painted_screen_text(checkbox("c", "Verbose", false, "toggle"), 16, 1, { focus: "c" }), "› [ ] Verbose")
    assert_eq(painted_screen_text(radio("r", "Fast", true, "speed:fast"), 12, 1), "  (•) Fast")
    assert_eq(painted_screen_text(select("s", ["low", "high"], 1, { label: "Level" }), 20, 1), "  Level: [high ▾]")
}

test "a log follows its tail" {
    let lines = map(range(0, 50), (i) => "line " + to_string(i))
    let painted = painted_screen_text(log_view("log", lines), 12, 3)
    assert(str.contains(painted, "line 49"))
    assert(str.contains(painted, "line 47"))
    assert(!str.contains(painted, "line 46"))
    // scrolled back, it stays where it was
    let frame = frame_of_node(log_view("log", lines), 12, 3, { mem: { log: { follow: false, top: 10 } } })
    assert(str.contains(grid_text(paint_frame_to_grid(frame, MONOCHROME_DARK)), "line 10"))
}

test "progress, spinners, and status lines" {
    assert_eq(painted_screen_text(progress("p", 0.5, { label: "copy" }), 20, 1), "copy █████░░░░░  50%")
    let painted = painted_screen_text(spinner("s", { label: "loading" }), 20, 1)
    assert(str.contains(painted, "loading"))
    assert_eq(painted_screen_text(status_line("st", "ready"), 10, 1), "ready")
}

test "a viewport scrolls a child taller than itself" {
    let body = column(map(range(0, 20), (i) => text("t" + to_string(i), "row " + to_string(i))))
    let painted = painted_screen_text(viewport("vp", body, 5), 10, 3)
    assert(str.starts_with(painted, "row 5"))
    assert_eq(frame_of_node(viewport("vp", body, 5), 10, 3).problems, [])
}

test "a dialog is a layer that covers the page and traps focus" {
    let page = column([list_view("l", ["a", "b"], 0, #{}), dialog("Delete?", "This cannot be undone.", [("Delete", "del"), ("Cancel", "cancel")])])
    let frame = frame_of_node(page, 40, 12)
    let order = map(focus_order(frame), (n) => n.key)
    assert_eq(order, ["dialog:action:0", "dialog:action:1"])
    let painted = grid_text(paint_frame_to_grid(frame, MONOCHROME_DARK))
    assert(str.contains(painted, "Delete?"))
    assert(str.contains(painted, "This cannot be undone."))
    assert_eq(len(frame.layers), 1)
    // the page's text does not show through inside the dialog's rectangle
    let layer = frame.layers[0]
    let grid = paint_frame_to_grid(frame, MONOCHROME_DARK)
    for y in layer.y..(layer.y + layer.h) {
        for x in layer.x..(layer.x + layer.w) {
            assert_eq(grid.ly[y][x], 1)
        }
    }
}

test "toasts stack at the bottom right above everything" {
    let page = column([text("t", "page"), toast("Saved"), toast("Copied")])
    let frame = frame_of_node(page, 30, 5)
    let painted = grid_text(paint_frame_to_grid(frame, MONOCHROME_DARK))
    let lines = str.split(painted, "\n")
    assert(str.contains(lines[4], "Copied"))
    assert(str.contains(lines[3], "Saved"))
}

test "memo builds its subtree" {
    let memoized = memo("m", [1, 2], () => text("t", "built"))
    assert_eq(painted_screen_text(memoized, 10, 1), "built")
}

test "hit finds the topmost placement under a cell" {
    let buttons = row([button("a", "A", "a"), button("b", "B", "b")], { gap: 1 })
    let frame = frame_of_node(buttons, 20, 1)
    let hit = topmost_placement_at_cell(frame, 7, 0, (p) => p.focusable)
    assert_eq(hit.key, "b")
    assert_eq(topmost_placement_at_cell(frame, 19, 0, (p) => p.focusable), ())
}

test "measure: the natural size of boxes and text" {
    let context = layout_context()
    assert_eq(measure(text("t", "hello"), 80, context), (5, 1))
    assert_eq(measure(column([text("a", "hello"), text("b", "hi")], { gap: 1 }), 80, context), (5, 3))
    assert_eq(measure(row([text("a", "hello"), text("b", "hi")], { gap: 1, border: true }), 80, context), (10, 3))
    assert_eq(measure(text("t", "one two three", { wrap: true }), 7, context), (7, 2))
}

test "a dialog's width and height read as a box's: cells, a percentage, a fraction, fill" {
    fn dialog_size(props, width, height) = {
        let frame = layout(column([text("p", "page"), dialog("T", "body", [("OK", "ok")], props)]), width, height)
        let layer = frame.layers[0]
        (layer.w, layer.h)
    }
    assert_eq(dialog_size({ width: 30 }, 100, 30)[0], 30)
    assert_eq(dialog_size({ width: "90%" }, 100, 30)[0], 90)
    assert_eq(dialog_size({ width: 0.5 }, 100, 30)[0], 50)
    assert_eq(dialog_size({ width: "fill" }, 100, 30)[0], 98)
    assert_eq(dialog_size({ width: "50%", height: "50%" }, 100, 30), (50, 15))
    // never wider than the terminal less its margin
    assert_eq(dialog_size({ width: "100%" }, 60, 20)[0], 58)
    assert_eq(dialog_size(#{}, 100, 30)[0], 40)
}

test "a table reads its rows from a source, like a list: a million rows, none in memory" {
    let columns = [{ title: "id", width: 8 }, { title: "name", width: "fill" }]
    let virtual_table = table_view("t", columns, (), 500000, { count: 1000000, row: (i) => [i, "row " + to_string(i)] })
    let painted = painted_screen_text(virtual_table, 30, 4)
    assert(str.contains(painted, "› " + str.repeat(" ", 2) + "500000 row 500000"), painted)
}

test "table cells keep their styles; numbers align right; nulls are blank" {
    let columns = [{ title: "n", width: 6 }, { title: "v", width: 10 }]
    let rows = [[7, [("NULL", "muted")]], [12, { text: "x", style: "danger" }], [(), "plain"]]
    let frame = layout(table_view("t", columns, rows, 2), 24, 4)
    let grid = paint_frame_to_grid(frame, MONOCHROME_DARK)
    assert_eq(grid_text(grid), "       n v\n       7 NULL\n      12 x\n›        plain")
    let styles = grid.st
    assert(styles[1][9] != 0 && styles[1][9] != styles[2][9])
    assert_eq(styles[3][9], styles[3][12])
}

test "a wide table scrolls sideways to keep its current column on screen, and says columns are off screen" {
    let columns = map(range(0, 6), (i) => { title: "col" + to_string(i), width: 8 })
    let rows = [map(range(0, 6), (i) => "v" + to_string(i))]
    // 30 columns show three of six: › says more follow
    let at_first_column = painted_screen_text(table_view("t", columns, rows, 0, { col: 0 }), 30, 3)
    assert(str.starts_with(at_first_column, "  col0     col1     col2"), at_first_column)
    assert(str.contains(str.split(at_first_column, "\n")[0], "›"))
    // the current column at 5: the table scrolls so it shows, and ‹ says more are before
    let at_last_column = painted_screen_text(table_view("t", columns, rows, 0, { col: 5 }), 30, 3)
    let head = str.split(at_last_column, "\n")[0]
    assert(str.starts_with(head, "‹ ") && str.contains(head, "col5") && !str.contains(head, "col2"), at_last_column)
    assert(str.contains(at_last_column, "v5"))
    // a given hoff shows from there
    assert(str.contains(painted_screen_text(table_view("t", columns, rows, 0, { hoff: 2 }), 30, 3), "col2"))
    assert_eq(table_hscroll([8, 8, 8, 8, 8, 8], 0, 5, 28), 3)
    assert_eq(table_hscroll([8, 8, 8, 8, 8, 8], 4, 1, 28), 1)
}

test "column widths: fixed, percent, fit, fill with weights, min and max; the model's widths win" {
    let rows = [["a long cell value", "x"]]
    assert_eq(table_widths([{ width: "fit", max: 10 }, { width: "fill" }], rows, 30), [10, 19])
    assert_eq(table_widths([{ width: "fill:2" }, { width: "fill" }], [], 31), [20, 10])
    assert_eq(table_widths([{ width: 20 }, { width: "fill", min: 6 }], [], 20), [20, 6])
    let painted = painted_screen_text(table_view("t", [{ title: "a" }, { title: "b" }], [["xxxxxxxx", "y"]], 0, { widths: [3, 4] }), 30, 2)
    assert(str.contains(painted, "xx… y"), painted)
}

test "a text the program gave a width, unwrapped, is that wide and as tall as its lines" {
    let context = layout_context()
    let contents = ["hello", "", "a\nb\nc", "tail\n", [("cpu ", "muted"), ("12%", "accent")], [("one\ntwo", ()), "three\n"], "\t\u{7}bell", 42]
    for content in contents {
        let (natural_w, natural_h) = measure(text("t", content), 80, context)
        assert_eq(measure(text("t", content, { width: 7 }), 80, context), (7, natural_h), show(content))
    }
}

// A node as the engine hands a memo's to the layout: marked with its
// memo's key and inputs.
fn memo_marked(node, key, inputs) = map_set(node, "memo", { key: key, inputs: inputs })

test "a memo's layout is kept while its inputs, its place, its focus and its memory are" {
    let context = layout_context()
    fn page(content, inputs, panel_width = 20) = row([memo_marked(box({ key: "p", width: panel_width }, [text("t", content)]), "panel", inputs), text("other", "x")])
    let first = layout(page("first", [1]), 30, 3, context)
    assert(map_has_key(first.memos, "panel"))
    let kept_context = layout_context({ memos: first.memos })
    // the same inputs: what was laid out is drawn again, whatever the node says now
    assert(str.contains(grid_text(paint_frame_to_grid(layout(page("second", [1]), 30, 3, kept_context), MONOCHROME_DARK, GLYPHS_UNICODE)), "first"))
    // new inputs, or a new place, lay it out again
    assert(str.contains(grid_text(paint_frame_to_grid(layout(page("second", [2]), 30, 3, kept_context), MONOCHROME_DARK, GLYPHS_UNICODE)), "second"))
    assert(str.contains(grid_text(paint_frame_to_grid(layout(page("second", [1], 18), 30, 3, kept_context), MONOCHROME_DARK, GLYPHS_UNICODE)), "second"))
    // the focus coming to one of its nodes, or their memory changing, too
    fn listed(items) = memo_marked(list_view("l", items, 0), "list", [1])
    let listed_first = layout(listed(["a", "b"]), 20, 4, context)
    let moved_focus = layout(listed(["c", "d"]), 20, 4, layout_context({ memos: listed_first.memos, focus: "l" }))
    assert(str.contains(grid_text(paint_frame_to_grid(moved_focus, MONOCHROME_DARK, GLYPHS_UNICODE)), "c"))
    // allow: rule_record_as_map — the memory is by node key
    let scrolled = layout(listed(["e", "f"]), 20, 4, layout_context({ memos: listed_first.memos, mem: #{ "l": { top: 1 } } }))
    assert(str.contains(grid_text(paint_frame_to_grid(scrolled, MONOCHROME_DARK, GLYPHS_UNICODE)), "f"))
    // a spinner moves with the clock: never kept
    let spinning = layout(memo_marked(spinner("s", { label: "wait" }), "spin", [1]), 20, 2, context)
    assert(!map_has_key(spinning.memos, "spin"))
}
