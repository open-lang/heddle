//! The diff against the headless terminal: whatever the diff writes, the
//! emulator must end up showing exactly the painted grid.
use lib.view { box, column, row, text, list_view, table_view, input }
use lib.layout { layout }
use lib.render_cells { paint_frame_to_grid, new_cell_grid, grid_text, grid_change_bytes, style_change_sequence, inline_exit_bytes }
use lib.vt as emulator { new_terminal_emulator, feed_terminal_emulator, emulator_screen_grid, resize_terminal_emulator }
use lib.theme { DEFAULT_THEME, theme, theme_context, painted_colors, style_bg, pack_style, BOLD, UNDERLINE, REVERSE_VIDEO }

let TRUECOLOR_DARK = theme_context(DEFAULT_THEME, "dark", "truecolor")
let COLOR_256_LIGHT = theme_context(DEFAULT_THEME, "light", "256")
let COLOR_16_DARK = theme_context(DEFAULT_THEME, "dark", "16")

fn draw_node(node, width, height, colors) = paint_frame_to_grid(layout(node, width, height, { focus: "q" }), colors)

fn is_same_grid(first_grid, second_grid) = first_grid.ch == second_grid.ch && first_grid.st == second_grid.st

// Run frames through diff and the emulator; answer the emulator.
fn feed_frames_through_emulator(frames, width, height, options) = {
    let mut emulator = new_terminal_emulator(width, height)
    let mut previous_grid = ()
    let mut terminal_state = #{ "x": -1, "y": -1 }
    for grid in frames {
        let (bytes, next_terminal_state) = grid_change_bytes(previous_grid, grid, terminal_state, options)
        emulator = feed_terminal_emulator(emulator, bytes)
        terminal_state = next_terminal_state
        previous_grid = grid
        assert(is_same_grid(emulator_screen_grid(emulator), grid), "the emulator disagrees with the painted grid:\n" + grid_text(emulator_screen_grid(emulator)) + "\n--- painted ---\n" + grid_text(grid))
        if grid.cursor != () => { assert_eq(emulator_screen_grid(emulator).cursor, grid.cursor) }
    }
    emulator
}

test "SGR transitions set only what changed, and reset to turn off" {
    assert_eq(style_change_sequence(0, 0), "")
    assert_eq(style_change_sequence(0, BOLD), "\u{1b}[1m")
    assert_eq(style_change_sequence(BOLD, BOLD + UNDERLINE), "\u{1b}[4m")
    assert_eq(style_change_sequence(BOLD + UNDERLINE, BOLD), "\u{1b}[0;1m")
    assert_eq(style_change_sequence(BOLD, 0), "\u{1b}[0m")
    assert_eq(style_change_sequence(0, pack_style(0, 2, 0)), "\u{1b}[31m")
    assert_eq(style_change_sequence(0, pack_style(0, 10, 0)), "\u{1b}[91m")
    assert_eq(style_change_sequence(0, pack_style(0, 197, 0)), "\u{1b}[38;5;196m")
    assert_eq(style_change_sequence(0, pack_style(0, 0, 16777216 + 0x102030)), "\u{1b}[48;2;16;32;48m")
    assert_eq(style_change_sequence(pack_style(0, 2, 0), pack_style(0, 0, 0)), "\u{1b}[0m")
    assert_eq(style_change_sequence(pack_style(0, 2, 5), pack_style(0, 0, 5)), "\u{1b}[39m")
}

test "a first frame through the emulator shows the painted grid, at every depth" {
    let page = column([box({ border: true, title: "Title" }, [text("t", "hello 中文 👨‍👩‍👧 world", { style: "accent" })]), list_view("l", ["one", "two", "three"], 1, #{})])
    for colors in [TRUECOLOR_DARK, COLOR_256_LIGHT, COLOR_16_DARK] {
        feed_frames_through_emulator([draw_node(page, 30, 8, colors)], 30, 8, #{})
    }
}

test "an unchanged frame writes no cells" {
    let grid = draw_node(text("t", "steady"), 20, 3, TRUECOLOR_DARK)
    let (bytes, terminal_state) = grid_change_bytes(grid, grid, { x: 0, y: 0 }, #{})
    assert_eq(bytes, "")
    // nor does one whose cursor stays where it shows
    let with_cursor = map_set(grid, "cursor", (3, 1))
    let (show_bytes, shown_state) = grid_change_bytes(grid, with_cursor, { x: 0, y: 0 }, #{})
    assert_eq(show_bytes, "\u{1b}[2;4H\u{1b}[?25h")
    let (steady_bytes, steady_state) = grid_change_bytes(with_cursor, with_cursor, shown_state, #{})
    assert_eq(steady_bytes, "")
    // and a cursor no longer wanted is hidden, once
    let (hide_bytes, hidden_state) = grid_change_bytes(with_cursor, grid, steady_state, #{})
    assert_eq(hide_bytes, "\u{1b}[?25l")
    assert_eq(grid_change_bytes(grid, grid, hidden_state, #{})[0], "")
}

test "a one-cell change writes one cell and one move" {
    let before = draw_node(text("t", "counter: 41"), 20, 3, TRUECOLOR_DARK)
    let after = draw_node(text("t", "counter: 42"), 20, 3, TRUECOLOR_DARK)
    let (bytes, terminal_state) = grid_change_bytes(before, after, { x: 0, y: 0 }, #{})
    assert_eq(bytes, "\u{1b}[10C2")
    feed_frames_through_emulator([before, after], 20, 3, #{})
}

test "moves pick the shortest form" {
    let before = draw_node(column([text("a", "aaaa"), text("b", "bbbb"), text("c", "cccc")]), 10, 3, TRUECOLOR_DARK)
    let after = draw_node(column([text("a", "aaaa"), text("b", "bbbX"), text("c", "Xccc")]), 10, 3, TRUECOLOR_DARK)
    let (bytes, terminal_state) = grid_change_bytes(before, after, { x: 0, y: 0 }, #{})
    // down a row and across, then CR LF to the next row's start
    assert_eq(bytes, "\u{1b}[2;4HX\r\nX")
    feed_frames_through_emulator([before, after], 10, 3, #{})
}

test "synchronized output wraps the frame when the terminal has it" {
    let frame_grid = draw_node(text("t", "x"), 5, 1, TRUECOLOR_DARK)
    let (bytes, terminal_state) = grid_change_bytes((), frame_grid, #{}, { sync: true })
    assert(str.starts_with(bytes, "\u{1b}[?2026h"))
    assert(str.ends_with(bytes, "\u{1b}[?2026l"))
    let emulator = feed_terminal_emulator(new_terminal_emulator(5, 1), bytes)
    assert_eq(emulator.syncs, 1)
}

test "a sequence of frames with wide characters replacing narrow ones and back" {
    let frames = [
        draw_node(text("t", "abcdef"), 8, 1, TRUECOLOR_DARK),
        draw_node(text("t", "a中cdef"), 8, 1, TRUECOLOR_DARK),
        draw_node(text("t", "ab文def"), 8, 1, TRUECOLOR_DARK),
        draw_node(text("t", "中文字中"), 8, 1, TRUECOLOR_DARK),
        draw_node(text("t", "x"), 8, 1, TRUECOLOR_DARK),
        draw_node(text("t", " 中文字"), 8, 1, TRUECOLOR_DARK)]
    feed_frames_through_emulator(frames, 8, 1, #{})
}

test "styles change mid-run and the cursor lands on the input" {
    let muted_frame = draw_node(column([text("a", "plain", { style: "muted" }), input("q", { value: "abc", cursor: 1 }, #{})]), 12, 2, COLOR_256_LIGHT)
    let danger_frame = draw_node(column([text("a", "plain", { style: "danger" }), input("q", { value: "abcd", cursor: 4 }, #{})]), 12, 2, COLOR_256_LIGHT)
    let emulator = feed_frames_through_emulator([muted_frame, danger_frame], 12, 2, #{})
    assert_eq(emulator_screen_grid(emulator).cursor, (4, 1))
}

test "inline: the region grows, shrinks, and leaves its last frame in the scrollback" {
    let one = draw_node(text("t", "one"), 10, 1, TRUECOLOR_DARK)
    let three = draw_node(column([text("a", "one"), text("b", "two"), text("c", "three")]), 10, 3, TRUECOLOR_DARK)
    let two = draw_node(column([text("a", "uno"), text("b", "dos")]), 10, 2, TRUECOLOR_DARK)
    let mut emulator = new_terminal_emulator(10, 6)
    let mut terminal_state = #{ "x": 0, "y": 0 }
    let mut previous_grid = ()
    for grid in [one, three, two] {
        let (bytes, next_terminal_state) = grid_change_bytes(previous_grid, grid, terminal_state, { inline: true })
        assert(!str.contains(bytes, "H"), "inline moves are relative: " + bytes)
        emulator = feed_terminal_emulator(emulator, bytes)
        terminal_state = next_terminal_state
        previous_grid = grid
    }
    assert_eq(grid_text(emulator_screen_grid(emulator)), "uno\ndos\n\n\n\n")
    emulator = feed_terminal_emulator(emulator, inline_exit_bytes(two, terminal_state))
    assert_eq(emulator.y, 2)
}

test "inline at the bottom of the screen scrolls to make room" {
    let three = draw_node(column([text("a", "one"), text("b", "two"), text("c", "three")]), 10, 3, TRUECOLOR_DARK)
    // the prompt is on the last row of a 4-row terminal
    let mut emulator = feed_terminal_emulator(new_terminal_emulator(10, 4), "$ cmd\r\n\r\n\r\n")
    let (bytes, terminal_state) = grid_change_bytes((), three, { x: 0, y: 0 }, { inline: true })
    emulator = feed_terminal_emulator(emulator, bytes)
    assert_eq(grid_text(emulator_screen_grid(emulator)), "\none\ntwo\nthree")
}

test "a terminal made shorter starts a new screen" {
    let tall_grid = draw_node(column([text("a", "one"), text("b", "two"), text("c", "three")]), 12, 3, TRUECOLOR_DARK)
    let short_grid = draw_node(column([text("a", "four"), text("b", "five")]), 12, 2, TRUECOLOR_DARK)
    let (tall_bytes, tall_state) = grid_change_bytes((), tall_grid, #{}, #{})
    let mut emulator = feed_terminal_emulator(new_terminal_emulator(12, 3), tall_bytes)
    emulator = resize_terminal_emulator(emulator, 12, 2)
    let (short_bytes, _) = grid_change_bytes(tall_grid, short_grid, tall_state, #{})
    assert(str.contains(short_bytes, "\u{1b}[2J"))
    emulator = feed_terminal_emulator(emulator, short_bytes)
    assert(is_same_grid(emulator_screen_grid(emulator), short_grid))
}

test "a resize redraws the whole grid" {
    let wide_grid = draw_node(text("t", "wide frame here"), 20, 2, TRUECOLOR_DARK)
    let narrow_grid = draw_node(text("t", "narrow"), 10, 2, TRUECOLOR_DARK)
    let (wide_bytes, wide_state) = grid_change_bytes((), wide_grid, #{}, #{})
    let mut emulator = feed_terminal_emulator(new_terminal_emulator(20, 2), wide_bytes)
    emulator = resize_terminal_emulator(emulator, 10, 2)
    let (narrow_bytes, narrow_state) = grid_change_bytes(wide_grid, narrow_grid, wide_state, #{})
    emulator = feed_terminal_emulator(emulator, narrow_bytes)
    assert(is_same_grid(emulator_screen_grid(emulator), narrow_grid))
}

test "the emulator reads OSC strings and ignores them on screen" {
    let emulator = feed_terminal_emulator(new_terminal_emulator(10, 1), "a\u{1b}]52;c;aGk=\u{7}b")
    assert_eq(grid_text(emulator_screen_grid(emulator)), "ab")
    assert_eq(emulator.osc, ["52;c;aGk="])
}

test "a row of many styled spans paints each cell its own style, in one run" {
    let spans = [("  12", ()), ("  ", ()), ("name", "accent"), ("  ", ()), ("NULL", { fg: "muted", italic: true }), ("  ", ()), ("中", "ok"), ("tail", "danger")]
    let grid = draw_node(text("t", spans), 24, 1, TRUECOLOR_DARK)
    assert_eq(grid_text(grid), "  12  name  NULL  中tail")
    let styles = grid.st[0]
    assert_eq(styles[0], 0)
    assert(styles[6] != 0 && styles[6] == styles[9] && styles[10] == 0)
    assert(styles[12] != styles[6] && styles[12] == styles[15])
    assert(styles[18] != 0 && styles[18] == styles[19] && styles[20] != styles[18] && styles[20] == styles[23])
    // and the diff of a page of such rows reaches the terminal exactly
    let rows_from = (first_number) => column(map(range(0, 6), (i) => text("r" + to_string(i), [(to_string(i + first_number), ()), ("  ", ()), ("row", "accent"), (" … ", "muted"), ("end", "ok")])))
    let emulator = feed_frames_through_emulator([draw_node(rows_from(0), 30, 6, TRUECOLOR_DARK), draw_node(rows_from(100), 30, 6, TRUECOLOR_DARK), draw_node(rows_from(7), 30, 6, COLOR_256_LIGHT)], 30, 6, #{})
}

test "a theme's own background fills every cell, the erased ones too" {
    let context = theme_context(theme({ bg: "#101418", fg: "#d0d4d8" }), "dark", "truecolor")
    let paint = painted_colors(context)
    let grid = draw_node(text("t", "hi"), 6, 2, context)
    let (bytes, terminal_state) = grid_change_bytes((), grid, { x: -1, y: -1 }, { paint: paint })
    assert(str.contains(bytes, "48;2;16;20;24"), bytes)
    let shown = emulator_screen_grid(feed_terminal_emulator(new_terminal_emulator(6, 2), bytes))
    for style_row in shown.st { for style in style_row { assert_eq(style_bg(style), paint[1]) } }
    // without a paint the terminal's own background shows, as before
    let (plain_bytes, plain_state) = grid_change_bytes((), draw_node(text("t", "hi"), 6, 2, TRUECOLOR_DARK), { x: -1, y: -1 })
    assert(!str.contains(plain_bytes, "48;"))
}

test "a border says its title at the left and title_end at the right, the end kept whole while the title is cut" {
    let wide = grid_text(draw_node(box({ key: "b", border: "single", title: "Feeds", title_end: "3 new" }, [text("t", "x")]), 30, 3, TRUECOLOR_DARK))
    let top = str.split(wide, "\n")[0]
    assert(str.starts_with(top, "┌─ Feeds ─"), top)
    assert(str.ends_with(top, "─ 3 new ─┐"), top)
    let narrow = str.split(grid_text(draw_node(box({ key: "b", border: "single", title: "A very long title", title_end: "12:04" }, [text("t", "x")]), 22, 3, TRUECOLOR_DARK)), "\n")[0]
    assert(str.contains(narrow, " 12:04 "), narrow)
    assert(str.contains(narrow, "…"), narrow)
    assert_eq(str.width(narrow), 22)
    let spans = str.split(grid_text(draw_node(box({ key: "b", border: "single", title: [("HN", "accent"), (" top", ())] }, [text("t", "x")]), 20, 3, TRUECOLOR_DARK)), "\n")[0]
    assert(str.starts_with(spans, "┌─ HN top ─"), spans)
}

fn numbered_items(count) = map(0..count, (i) => "item " + to_string(i))

test "a list's scroll bar can be turned off, or drawn on its box's right border" {
    let shown = grid_text(draw_node(list_view("l", numbered_items(20), 0), 12, 4, TRUECOLOR_DARK))
    assert(str.contains(shown, "┃"), shown)
    let off = grid_text(draw_node(list_view("l", numbered_items(20), 0, { scrollbar: false }), 12, 4, TRUECOLOR_DARK))
    assert(!str.contains(off, "┃") && !str.contains(off, "│"), off)
    let boxed = { key: "b", border: "single" }
    let inside = grid_text(draw_node(box(boxed, [list_view("l", numbered_items(20), 0)]), 14, 6, TRUECOLOR_DARK))
    let on_border = grid_text(draw_node(box(boxed, [list_view("l", numbered_items(20), 0, { scrollbar: "border" })]), 14, 6, TRUECOLOR_DARK))
    let inside_rows = str.split(inside, "\n")
    let border_rows = str.split(on_border, "\n")
    // inside, the bar takes the list's last column; on the border, the
    // border's own line carries the thumb and the list keeps the column
    assert(str.ends_with(inside_rows[1], "┃│"), inside)
    assert(str.ends_with(border_rows[1], "┃"), on_border)
    assert(str.ends_with(border_rows[4], "│"), on_border)
    assert_eq(str.width(border_rows[1]), 14)
}

test "a table without its header shows rows from its first line" {
    let columns = [{ title: "Name" }, { title: "Price" }]
    let rows = [["AAPL", "190"], ["MSFT", "410"]]
    let with_header = str.split(grid_text(draw_node(table_view("t", columns, rows, 0), 20, 3, TRUECOLOR_DARK)), "\n")
    assert(str.contains(with_header[0], "Name"))
    let headerless = str.split(grid_text(draw_node(table_view("t", columns, rows, 0, { header: false }), 20, 3, TRUECOLOR_DARK)), "\n")
    assert(str.contains(headerless[0], "AAPL"), headerless[0])
    assert(str.contains(headerless[1], "MSFT"), headerless[1])
}
