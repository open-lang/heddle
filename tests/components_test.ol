//! The components' pure helpers: lists, tables, trees, inputs and
//! textareas, selects, logs, toasts, progress, viewports, forms, the
//! palette, and the help.
use lib.components.list { list_move, list_page, list_follow, list_filter, list_selected }
use lib.components.table { table_sort, table_sort_next, table_move }
use lib.components.tree { tree_state, tree_rows, tree_move, tree_toggle, tree_expand, tree_collapse, tree_selected }
use lib.components.input { input_state, input_edit, textarea_edit, edit, edit_op_of, selected_text, input_value }
use lib.components.select { select_move, select_value }
use lib.components.log { log_append, log_feed, log_state, log_push, log_count, log_line, log_lines, log_tail }
use lib.components.toast { toast_add, toast_expire, toast_nodes }
use lib.components.progress { fraction, eta_ms, duration_text }
use lib.components.viewport { viewport_scroll, viewport_page }
use lib.components.spinner { spinner_frame, SPINNER_FRAMES }
use lib.components.form { form_state, form_values, form_errors, form_update, form_submit, form_view }
use lib.components.palette { palette_state, palette_matches, palette_edit, palette_move, palette_choice, palette_view }
use lib.components.help { help_view }
use lib.components.dialog { confirm_dialog, alert_dialog }
use lib.keys { key, help_sections, palette_entries }
use lib.message { msg }
use lib.layout { layout }
use lib.render_cells { paint_frame_to_grid, grid_text }
use lib.theme { DEFAULT_THEME, theme_context }

fn apply_input_edits(state, operations) = fold(operations, state, (edited_state, operation) => input_edit(edited_state, if typeof(operation) == "String" => edit(operation) else => operation))

test "list_move clamps, jumps, and pages" {
    assert_eq(list_move(0, 10, 1), 1)
    assert_eq(list_move(9, 10, 1), 9)
    assert_eq(list_move(0, 10, -1), 0)
    assert_eq(list_move(3, 10, "bottom"), 9)
    assert_eq(list_move(3, 10, "top"), 0)
    assert_eq(list_move(3, 10, "2"), 5)
    assert_eq(list_move(5, 0, 1), 0)
    assert_eq(list_page(0, 100, 10, 1), 9)
    assert_eq(list_page(50, 100, 10, -1), 41)
}

test "list_follow keeps the reader's place across a re-sort" {
    let before = ["c", "a", "b"]
    let after = sort(before)
    assert_eq(list_follow(before, 0, after, (x) => x), 2)
    assert_eq(list_follow(before, 0, ["a", "b"], (x) => x), 0)
    assert_eq(list_selected(after, 1), "b")
    assert_eq(list_selected(after, 5), ())
    assert_eq(list_filter(["main", "feature/x", "fix"], "fx"), ["feature/x", "fix"])
}

test "table_sort orders numbers as numbers, text without case, blanks last" {
    let rows = [["b", 10], ["A", 2], ["c", ()], ["a", 33]]
    assert_eq(map(table_sort(rows, 1, "asc"), (r) => r[0]), ["A", "b", "a", "c"])
    assert_eq(map(table_sort(rows, 1, "desc"), (r) => r[0]), ["a", "b", "A", "c"])
    assert_eq(map(table_sort(rows, 0, "asc"), (r) => r[0]), ["A", "a", "b", "c"])
    let record_rows = [{ n: "x", s: 3 }, { n: "y", s: 1 }]
    assert_eq(map(table_sort(record_rows, 0, "asc", "s"), (r) => r.n), ["y", "x"])
    assert_eq(table_sort_next((), 2), (2, "asc"))
    assert_eq(table_sort_next((2, "asc"), 2), (2, "desc"))
    assert_eq(table_sort_next((2, "desc"), 2), (2, "asc"))
    assert_eq(table_sort_next((2, "desc"), 1), (1, "asc"))
    assert_eq(table_move(0, 3, 5), 2)
}

let ROOTS = [
    { id: "src", label: "src", children: [{ id: "lib", label: "lib", children: [{ id: "a", label: "a.ol" }] }, { id: "main", label: "main.ol" }] },
    { id: "readme", label: "README.md" }]

test "trees flatten what is open and move within it" {
    let closed_tree = tree_state()
    assert_eq(map(tree_rows(ROOTS, closed_tree), (r) => r.id), ["src", "readme"])
    let with_src_open = tree_toggle(closed_tree, ROOTS)
    assert_eq(map(tree_rows(ROOTS, with_src_open), (r) => r.id), ["src", "lib", "main", "readme"])
    let with_lib_open = tree_expand(tree_move(with_src_open, ROOTS, 1), ROOTS)
    assert_eq(map(tree_rows(ROOTS, with_lib_open), (r) => r.depth), [0, 1, 2, 1, 0])
    // collapse on a leaf goes to its parent
    let collapsed_to_lib = tree_collapse(tree_move(with_lib_open, ROOTS, 1), ROOTS)
    assert_eq(tree_selected(collapsed_to_lib, ROOTS).id, "lib")
    let with_lib_closed = tree_collapse(collapsed_to_lib, ROOTS)
    assert_eq(len(tree_rows(ROOTS, with_lib_closed)), 4)
    assert_eq(tree_move(with_lib_closed, ROOTS, 100).at, 3)
}

test "an input inserts, moves, and deletes by grapheme" {
    let edited = apply_input_edits(input_state(""), [edit("insert", "héllo"), "left", "left", edit("insert", "X")])
    assert_eq(input_value(edited), "hélXlo")
    assert_eq(edited.cursor, 4)
    let family = apply_input_edits(input_state("a👨‍👩‍👧b"), ["left", "backspace"])
    assert_eq(input_value(family), "ab")
    let flag = apply_input_edits(input_state("🇺🇸🇫🇷"), ["home", "delete"])
    assert_eq(input_value(flag), "🇫🇷")
    let accented = apply_input_edits(input_state("cafe\u{301}"), ["backspace"])
    assert_eq(input_value(accented), "caf")
    assert_eq(apply_input_edits(input_state("ab"), ["home", "backspace"]).cursor, 0)
    assert_eq(input_value(apply_input_edits(input_state("ab"), ["end", "delete"])), "ab")
}

test "a combining mark typed after a letter joins it" {
    let joined = input_edit(input_state("e"), edit("insert", "\u{301}"))
    assert_eq(input_value(joined), "e\u{301}")
    assert_eq(joined.cursor, 1)
}

test "words, lines, and kills" {
    let sentence = input_state("the quick brown fox")
    assert_eq(apply_input_edits(sentence, ["word_left"]).cursor, 16)
    assert_eq(apply_input_edits(sentence, ["word_left", "word_left"]).cursor, 10)
    assert_eq(apply_input_edits(sentence, ["home", "word_right"]).cursor, 3)
    assert_eq(input_value(apply_input_edits(sentence, ["kill_word"])), "the quick brown ")
    assert_eq(input_value(apply_input_edits(sentence, ["word_left", "kill_start"])), "fox")
    assert_eq(input_value(apply_input_edits(sentence, ["home", "kill_end"])), "")
    assert_eq(input_value(apply_input_edits(sentence, ["home", "kill_word_right"])), " quick brown fox")
}

test "a selection is replaced by what is typed or pasted" {
    let selection = apply_input_edits(input_state("hello world"), ["select_left", "select_left", "select_left", "select_left", "select_left"])
    assert_eq(selected_text(selection), "world")
    assert_eq(input_value(input_edit(selection, edit("insert", "there"))), "hello there")
    assert_eq(input_value(input_edit(selection, edit("backspace"))), "hello ")
    let whole_selection = input_edit(selection, edit("select_all"))
    assert_eq(selected_text(whole_selection), "hello world")
    assert_eq(input_value(input_edit(whole_selection, edit("paste", "x"))), "x")
    // moving collapses the selection to its edge
    assert_eq(input_edit(selection, edit("left")).cursor, 6)
}

test "a paste is one edit; newlines and controls are cleaned for a single line" {
    let pasted = input_edit(input_state(""), edit("paste", "one\ntwo\tthree\u{1b}[31m"))
    assert_eq(input_value(pasted), "one two three[31m")
    let large_paste = input_edit(input_state(""), edit("paste", str.repeat("x", 10000)))
    assert_eq(len(str.graphemes(input_value(large_paste))), 10000)
    let capped = input_edit(input_state("ab"), edit("paste", "cdef"), false, 4)
    assert_eq(input_value(capped), "abcd")
}

test "a textarea edits across lines, keeping the column" {
    let three_lines = input_state("first line\nsecond\nthird line")
    let at_end = input_edit(three_lines, edit("end"), true)
    let one_line_up = textarea_edit(at_end, edit("up"))
    assert_eq(one_line_up.cursor, 17)
    let two_lines_up = textarea_edit(one_line_up, edit("up"))
    assert_eq(two_lines_up.cursor, 6)
    let with_newline = textarea_edit(two_lines_up, edit("newline"))
    assert_eq(input_value(with_newline), "first \nline\nsecond\nthird line")
    let at_line_start = textarea_edit(with_newline, edit("home"))
    assert_eq(at_line_start.cursor, 7)
    assert_eq(input_value(textarea_edit(input_state(""), edit("paste", "a\r\nb\tc"))), "a\nb    c")
}

test "keys become edits only where an input owns them" {
    assert_eq(edit_op_of("a"), edit("insert", "a"))
    assert_eq(edit_op_of("space"), edit("insert", " "))
    assert_eq(edit_op_of("中"), edit("insert", "中"))
    assert_eq(edit_op_of("ctrl+w"), edit("kill_word"))
    assert_eq(edit_op_of("enter"), ())
    assert_eq(edit_op_of("enter", true), edit("newline"))
    assert_eq(edit_op_of("up"), ())
    assert_eq(edit_op_of("tab"), ())
    assert_eq(edit_op_of("ctrl+c"), ())
}

test "select wraps, logs cap, toasts expire" {
    assert_eq(select_move(2, 3, 1), 0)
    assert_eq(select_move(0, 3, -1), 2)
    assert_eq(select_value(["a", "b"], 1), "b")
    assert_eq(log_append(["a", "b"], ["c", "d"], 4), ["a", "b", "c", "d"])
    assert_eq(log_append(["a", "b", "c", "d"], ["e", "f"], 4), ["c", "d", "e", "f"])
    let fed_log = log_feed(log_feed(log_state(), "one\ntw"), "o\nthree")
    assert_eq(log_lines(fed_log), ["one", "two"])
    assert_eq(fed_log.partial, "three")
    let toasts = toast_add(toast_add([], "Saved", 0, 1000), "Copied", 500, 1000)
    assert_eq(len(toast_expire(toasts, 1200)), 1)
    assert_eq(len(toast_nodes(toasts)), 2)
}

test "progress, estimates, spinners, and viewports" {
    assert_eq(fraction(25, 100), 0.25)
    assert_eq(fraction(5, 0), ())
    assert_eq(fraction(150, 100), 1.0)
    assert_eq(eta_ms(0, 1000, 25, 100), 3000)
    assert_eq(eta_ms(0, 1000, 0, 100), ())
    assert_eq(duration_text(45000), "45s")
    assert_eq(duration_text(200000), "3m 20s")
    assert_eq(duration_text(3900000), "1h 5m")
    assert_eq(spinner_frame(0), SPINNER_FRAMES[0])
    assert_eq(spinner_frame(80), SPINNER_FRAMES[1])
    assert_eq(viewport_scroll(0, 5, 20, 10), 5)
    assert_eq(viewport_scroll(8, 5, 20, 10), 10)
    assert_eq(viewport_page(0, 1, 100, 10), 9)
}

let FORM = [
    { name: "name", label: "Name", required: true },
    { name: "email", label: "Email", validate: (v) => if str.contains(v, "@") || v == "" => () else => "Email needs an @" },
    { name: "plan", label: "Plan", kind: "select", options: ["free", "pro"] },
    { name: "news", label: "Newsletter", kind: "checkbox" }]

test "a form edits, validates after a submit, and reads its values out" {
    let blank_form = form_state(FORM, { plan: "pro" })
    assert_eq(form_values(FORM, blank_form), { name: "", email: "", plan: "pro", news: false })
    let (submitted_form, is_valid) = form_submit(FORM, blank_form)
    assert(!is_valid)
    assert_eq(submitted_form.errors.name, "Name is required")
    let typed = form_update(FORM, submitted_form, #{ ...msg("form", edit("insert", "Ada")), "key": "form.name", "arg": edit("insert", "Ada") })
    assert_eq(typed.errors.name, ())
    let with_bad_email = form_update(FORM, typed, map_set(msg("form", edit("insert", "nope")), "key", "form.email"))
    assert_eq(with_bad_email.errors.email, "Email needs an @")
    let ticked = form_update(FORM, with_bad_email, map_set(msg("form", "toggle"), "key", "form.news"))
    let chose = form_update(FORM, ticked, map_set(msg("form", 0), "key", "form.plan"))
    assert_eq(form_values(FORM, chose), { name: "Ada", email: "nope", plan: "free", news: true })
    let screen = grid_text(paint_frame_to_grid(layout(form_view("form", FORM, with_bad_email), 40, 16), theme_context(DEFAULT_THEME, "dark", "none")))
    assert(str.contains(screen, "Name *"))
    assert(str.contains(screen, "! Email needs an @"))
    assert(str.contains(screen, "[ Submit ]"))
}

test "the palette filters the table's actions and chooses one" {
    let table = [key("q", "Quit", "quit"), key("r", "Reload", "reload"), key("ctrl+s", "Save file", "save")]
    let action_entries = palette_entries(table, false)
    let typed_query = palette_edit(palette_state(), edit("insert", "sa"))
    assert_eq(map(palette_matches(typed_query, action_entries), (e) => e.label), ["Save file"])
    let moved_selection = palette_move(palette_edit(palette_state(), edit("insert", "")), 3, 1)
    assert_eq(palette_choice(moved_selection, action_entries).label, "Reload")
    let screen = grid_text(paint_frame_to_grid(layout(palette_view(typed_query, action_entries), 60, 12), theme_context(DEFAULT_THEME, "dark", "none")))
    assert(str.contains(screen, "Commands"))
    assert(str.contains(screen, "Save file  ctrl+s"))
}

test "the help lists each section's keys aligned" {
    let table = [key(["j", "down"], "Next", "move:1", { when: "list" }), key("q", "Quit", "quit")]
    let screen = grid_text(paint_frame_to_grid(layout(help_view(help_sections(table, false)), 40, 12), theme_context(DEFAULT_THEME, "dark", "none")))
    assert(str.contains(screen, "General"))
    assert(str.contains(screen, "q        Quit"))
    assert(str.contains(screen, "j, down  Next"))
}

test "ready-made dialogs" {
    let confirm_screen = grid_text(paint_frame_to_grid(layout(confirm_dialog("Delete?", "Gone for good.", "yes", "no", ("Delete", "Keep")), 40, 10), theme_context(DEFAULT_THEME, "dark", "none")))
    assert(str.contains(confirm_screen, "Delete?") && str.contains(confirm_screen, "[ Keep ]"))
    let alert_screen = grid_text(paint_frame_to_grid(layout(alert_dialog("Done", "All copied.", "ok"), 40, 10), theme_context(DEFAULT_THEME, "dark", "none")))
    assert(str.contains(alert_screen, "All copied.") && str.contains(alert_screen, "[ OK ]"))
}

test "a log state appends by chunk and keeps at least its cap" {
    let mut filled_log = log_state()
    for i in 0..1000 { filled_log = log_push(filled_log, ["line " + to_string(i)], 300) }
    assert(log_count(filled_log) >= 300 && log_count(filled_log) < 300 + 256)
    assert_eq(log_line(filled_log, log_count(filled_log) - 1), "line 999")
    assert_eq(log_tail(filled_log, 2), ["line 998", "line 999"])
    let first_line = log_line(filled_log, 0)
    assert_eq(first_line, "line " + to_string(1000 - log_count(filled_log)))
    let large_log = log_push(log_state(), map(range(0, 600), (i) => to_string(i)), 10000)
    assert_eq(log_count(large_log), 600)
    assert_eq(log_line(large_log, 257), "257")
    assert_eq(log_lines(large_log), map(range(0, 600), (i) => to_string(i)))
}

test "a long list of chords wraps in the help's key column, which stays narrow" {
    let table = [key(["f5", "ctrl+r", "alt+enter", "ctrl+enter"], "Run the query", "run"), key("q", "Quit", "quit")]
    let screen = grid_text(paint_frame_to_grid(layout(help_view(help_sections(table, false)), 60, 14), theme_context(DEFAULT_THEME, "dark", "none")))
    assert(str.contains(screen, "f5, ctrl+r," + str.repeat(" ", 9) + "Run the query"), screen)
    assert(str.contains(screen, "alt+enter,"), screen)
    assert(str.contains(screen, "ctrl+enter"), screen)
    assert(str.contains(screen, "q" + str.repeat(" ", 19) + "Quit"), screen)
}
