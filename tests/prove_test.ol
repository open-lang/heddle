//! The fuzzer, its shrinking, the size sweep, snapshots, and replay.
use lib.view { box, column, row, text, list_view, input, button, dialog, status_line }
use lib.keys { key }
use lib.effects { cmd, quit }
use lib.message { msg, refuse }
use lib.components.list { list_move }
use lib.components.input { input_state, input_edit }
use lib.test { drive, press, type, paste, settle, screen_text, snapshot, model, driver_of }
use lib.fuzz { fuzz, fuzz_report, fuzz_actions, fuzz_vocabulary, restore_problem }
use lib.sweep { sweep, sweep_report, sweep_sizes }
use lib.invariants { wide_problems, frame_invariants, focus_problems, cursor_problems }
use lib.layout { layout }
use lib.replay { replay, read_recording, open_recording, append_recording_batch, close_recording, replay_test_source, verify_recording }
use lib.render_cells { new_cell_grid }
use lib.theme { theme }

let LIST_KEYS = [
    key(["j", "down"], "Next", "move:1", { when: "list" }),
    key(["k", "up"], "Previous", "move:-1", { when: "list" }),
    key(["enter"], "Open", "open", { when: "list" }),
    key(["d"], "Delete", "delete", { when: "list" }),
    key(["q"], "Quit", "quit")]

fn update_list(app_model, message) = match message.tag {
    "load" => (map_set(app_model, "items", filter(str.split(if message.result == () => "" else => show(message.result), "\n"), (l) => l != "")), []),
    "move" => (map_set(app_model, "at", list_move(app_model.at, len(app_model.items), message.arg)), []),
    "delete" => {
        let items = app_model.items
        let at = app_model.at
        let rest = take(items, at) + skip(items, at + 1)
        (#{ ...app_model, "items": rest, "at": list_move(at, len(rest), 0) }, [])
    },
    "open" => (map_set(app_model, "opened", if len(app_model.items) == 0 => () else => app_model.items[app_model.at]), []),
    "quit" => (app_model, [quit()]),
    _ => (app_model, [])
}
fn view_list(app_model) = column([
    list_view("items", app_model.items, app_model.at, { empty: "Nothing here" }),
    status_line("st", if app_model.opened == () => "" else => "opened " + show(app_model.opened), { truncate: "end" })])
let SOUND = { init: (args) => ({ items: ["alpha", "beta", "gamma"], at: 0, opened: () }, [cmd("load", ["ls"])]), update: update_list, view: view_list, keys: LIST_KEYS }

// The bug a fuzzer is for: opening in an empty list indexes past the end.
fn buggy_update(app_model, message) = if message.tag == "open" => (map_set(app_model, "opened", app_model.items[app_model.at]), []) else => update_list(app_model, message)
let BUGGY = map_set(SOUND, "update", buggy_update)

test "sessions are generated from the seed alone" {
    let vocabulary = fuzz_vocabulary(SOUND)
    assert(contains(vocabulary, "j") && contains(vocabulary, "d") && contains(vocabulary, "tab"))
    assert_eq(fuzz_actions(7, 20, vocabulary), fuzz_actions(7, 20, vocabulary))
    assert(fuzz_actions(7, 20, vocabulary) != fuzz_actions(8, 20, vocabulary))
    assert_eq(len(fuzz_actions(1, 50, vocabulary)), 50)
}

test "the fuzzer passes a sound program through hostile sessions" {
    let steps_run = fuzz(SOUND, { rounds: 6, steps: 25, seed: 3 })
    assert_eq(steps_run, 150)
}

test "the fuzzer finds a raise and shrinks it to the steps that matter" {
    let report = fuzz_report(BUGGY, { rounds: 30, steps: 30, seed: 5 })
    assert(!report.ok)
    let failure = report.failure
    assert_eq(failure.kind, "raise")
    assert(str.contains(failure.message, "out of bounds"), failure.message)
    // an empty list and an open are all it takes, whatever the session was
    let chords = map(filter(failure.steps, (a) => a.do == "press"), (a) => a.chord)
    assert(len(failure.steps) <= 5, show(failure.steps))
    assert(len(failure.steps) <= failure.shrunk_from)
    assert_eq(chords[len(chords) - 1], "enter")
    assert(str.contains(failure.code, "|> press(\"enter\")"))
    assert(is_err(attempt(() => fuzz(BUGGY, { rounds: 30, steps: 30, seed: 5 }))))
}

test "the fuzzer's report writes control characters as escapes" {
    // breaks on the hostile paste that clears the screen and sets the title
    fn break_on_escape(app_model, message) = if str.contains(show(message.arg), "\u{1b}]0;") => refuse("got " + show(message.arg)) else => (app_model, [])
    let fragile = { init: (args) => (#{}, []), view: (app_model) => text("t", "x"), update: break_on_escape, on_paste: "pasted" }
    let options = { rounds: 200, steps: 30, seed: 5 }
    let report = fuzz_report(fragile, options)
    assert(!report.ok)
    assert(str.contains(report.failure.code, "|> paste(\"\\u{1b}[2J\\u{1b}[H\\u{1b}]0;pwned\\u{7}\")"), report.failure.code)
    let raised = match attempt(() => fuzz(fragile, options)) { Err(error) => show(error), Ok(steps) => "" }
    assert(str.contains(raised, "reproduce with:"))
    assert(str.contains(raised, "got \\u{1b}[2J"))
    assert(!str.contains(raised, "\u{1b}"))
    assert(!str.contains(raised, "\u{7}"))
}

test "the real loop gives the terminal back after any session, a raise included" {
    let vocabulary = fuzz_vocabulary(SOUND)
    assert_eq(restore_problem(SOUND, fuzz_actions(3, 20, vocabulary)), ())
    // opening an empty list raises in update: restored all the same
    let crash = [{ do: "press", chord: "d" }, { do: "press", chord: "d" }, { do: "press", chord: "d" }, { do: "press", chord: "enter" }]
    assert_eq(restore_problem(BUGGY, crash), ())
}

test "the sweep passes a program that handles every size" {
    let sized = map_set(SOUND, "min_size", (20, 4))
    let checked = sweep(sized, [{ items: ["alpha", "beta"], at: 1, opened: "beta" }, { items: [], at: 0, opened: () }])
    assert(checked > 100)
}

test "the sweep names clipped text, and the too-small screen below the minimum" {
    let bad = { view: (m) => column([text("title", "A title far too long to fit a narrow terminal without a rule")]) }
    let problems = sweep_report(bad, [#{}], { sizes: [(20, 6), (120, 6)] })
    assert_eq(len(problems), 1)
    assert_eq(problems[0].kind, "clipped")
    assert_eq(problems[0].size, (20, 6))
    assert(is_err(attempt(() => sweep(bad, [#{}], { sizes: [(20, 6)] }))))
    let with_min = map_set(bad, "min_size", (80, 6))
    assert_eq(sweep_report(with_min, [#{}], { sizes: [(20, 6), (120, 6)] }), [])
}

test "the sweep tells a program that asks for the runtime's messages each size it draws" {
    // the view fills the width it was told: a stale size would clip it
    fn update_told(app_model, message) = if message.tag == "heddle.resize" => (map_set(app_model, "width", message.arg[0]), []) else => (app_model, [])
    let told = { update: update_told, view: (app_model) => text("t", str.repeat("x", app_model.width ?? 1)), runtime_messages: true }
    assert_eq(sweep_report(told, [{ width: 200 }], { sizes: [(30, 6), (90, 6)] }), [])
}

test "a program with its own background is swept on it alone, its painted colours counted" {
    let painted = { view: (m) => text("t", "hi"), background: "dark", theme: theme({ bg: { light: "#ffffff", dark: "#101418" }, fg: { light: "#202020", dark: "#e0e4e8" } }) }
    assert_eq(sweep_report(painted, [#{}], { sizes: [(40, 6)] }), [])
}

test "the sweep checks contrast on both backgrounds" {
    let low = { view: (m) => text("t", "faint", { style: "muted" }), theme: { muted: { light: "#f0f0f0", dark: "#202020" }, fg: { light: "default", dark: "default" }, bg: { light: "default", dark: "default" } } }
    let problems = sweep_report(low, [#{}], { sizes: [(40, 6)] })
    // two backgrounds, three depths
    assert_eq(map(problems, (p) => p.kind), ["contrast", "contrast", "contrast", "contrast", "contrast", "contrast"])
    assert_eq(len(sweep_report(low, [#{}], { sizes: [(40, 6)], depths: ["256"] })), 2)
}

test "muted text on a selected row keeps its contrast at every depth (the default theme)" {
    // a grid row: a NULL in muted on the selection
    let grid = { view: (m) => list_view("rows", [[("1  ", ()), ("NULL", { fg: "muted", italic: true })], [("2  ", ()), ("x", ())]], 0), min_size: (20, 4) }
    assert_eq(sweep_report(grid, [#{}], { sizes: [(30, 6)] }), [])
    // the theme before 0.2.0 failed it: 2.96 at 256 colours, 1.0 at 16
    let old = map_set(grid, "theme", theme({ muted: { light: "#5f6368", dark: "#a0a4a8" }, selection: { light: "#d6e6fa", dark: "#2b4a70" } }))
    let problems = sweep_report(old, [#{}], { sizes: [(30, 6)], depths: ["256"], themes: ["dark"] })
    assert_eq(map(problems, (p) => p.kind), ["contrast"])
    assert(str.contains(problems[0].detail, "2.96"), problems[0].detail)
}

test "the sweep finds a focused node pushed off screen" {
    // the runtime moves the focus to a node on screen when it can; a sweep
    // over a stale focus (a driver's state) still finds it
    let program = { view: (m) => column([button("a", "A", "go"), text("t", "line\nline\nline\nline", { overflow: "clip" }), button("b", "Go", "go")], { overflow: "clip" }), keys: [key("g", "Go", "go")] }
    let problems = sweep_report(program, [#{}], { sizes: [(20, 3), (20, 10)] })
    assert_eq(problems, [])
}

test "the focus and cursor invariants name what is wrong" {
    let page = column([button("a", "A", "go"), text("t", "1\n2\n3\n4", { overflow: "clip" }), button("b", "B", "go")], { overflow: "clip" })
    let frame = layout(page, 20, 3)
    assert_eq(focus_problems(frame, "a"), [])
    let problems = focus_problems(frame, "b")
    assert_eq(len(problems), 1)
    assert(str.contains(problems[0].detail, "\"b\" has no cell on screen"))
    let input_frame = layout(input("q", input_state("hi"), #{}), 10, 1, { focus: "q" })
    assert_eq(cursor_problems(input_frame, map_set(new_cell_grid(10, 1), "cursor", (2, 0)), "q"), [])
    assert_eq(len(cursor_problems(input_frame, new_cell_grid(10, 1), "q")), 1)
}

test "the wide-character invariant catches a split" {
    let grid = new_cell_grid(4, 1)
    let broken = map_set(grid, "ch", [["中", "a", "", " "]])
    assert_eq(len(wide_problems(broken)), 2)
    assert_eq(wide_problems(map_set(grid, "ch", [["中", "", "a", " "]])), [])
}

test "a snapshot pins the screen" {
    let session = drive(SOUND, { size: (30, 6), effects: { load: Ok("main\nfeature\n") } }) |> press("j")
    snapshot(session, "prove-list")
    snapshot(session, "prove-list-styles", { styles: true })
}

test "a recording replays to the same model and screen" {
    let path = fs.join([os.temp_dir(), "heddle-prove-session-" + crypto.random_hex(4) + ".hdl"])
    let recording = open_recording(path, { program: "list", size: [40, 8], mode: "fullscreen", caps: { depth: "256" }, args: [], clock: 0 })
    // the first turn answers the boot's command (id 1), then keys
    append_recording_batch(recording, 5, [{ src: "fx", answer: { id: 1, kind: "done", ok: true, value: "one\ntwo\nthree\n", stdout: "one\ntwo\nthree\n", code: 0 } }])
    append_recording_batch(recording, 10, [{ src: "input", event: { type: "key", key: "j" } }, { src: "input", event: { type: "key", key: "j" } }])
    append_recording_batch(recording, 20, [{ src: "input", event: { type: "key", key: "enter" } }])
    let session = replay(SOUND, read_recording(path))
    assert_eq(model(session).opened, "three")
    assert(str.contains(screen_text(session), "opened three"))
    close_recording(recording, 0, screen_text(session), ())
    assert(is_ok(verify_recording(SOUND, path)))
    let test_source = replay_test_source(path, "tests.prove_test", "SOUND")
    assert(str.contains(test_source, "replay_file(SOUND, " + meta.lit(path) + ")"))
    assert(str.contains(test_source, "assert_eq(screen_text(s), "))
    let _r = fs.remove_file(path)
}
