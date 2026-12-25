//! The runtime: messages, effects and their owners, timers, subscriptions,
//! focus by key, arms, memo, overlays, the mouse, paste, the modes, and
//! the real loop's restore guarantee.
use lib.view { box, column, row, text, list_view, table_view, input, textarea, button, checkbox, select, dialog, log_view, spinner, viewport, memo, status_line, toast }
use lib.keys { key }
use lib.effects { cmd, after, quit, focus, announce, task, every, stream, cancel, send as send_fx, clipboard, read_file, suspend, editor, emit, write_stream }
use lib.engine { arms, new_runtime, boot_runtime, run_runtime_turn, auto_mode }
use lib.message { msg }
use lib.components.input { input_state, input_edit }
use lib.components.list { list_move }
use lib.test { drive, press, type, paste, click, right_click, hover, drag, wheel, resize, advance, settle, send, answer, screen_text, focused, node, model, lines, performed, emitted, runtime_of, exit_code, cursor, boot_check, finish, cells,
    stream_line, stream_end, stream_running, stream_writes }
use lib.run { run, keys_path }
use lib.backend { headless_backend, headless_log, tty_event }
use lib.test { driver_of as lib_driver, bytes_written as lib_written }
use lib.view { progress as progress_view }
use lib.vt as emulator { new_terminal_emulator, feed_terminal_emulator, emulator_screen_grid }
use lib.render_cells { grid_text }
use lib.theme { theme }

fn progress_node(value) = progress_view("pr", value, { label: "copy" })

// A list of branches that loads with a command and shows a detail.
let BRANCH_KEYS = [
    key(["j", "down"], "Next", "move:1", { when: "list" }),
    key(["k", "up"], "Previous", "move:-1", { when: "list" }),
    key(["enter"], "Open", "open", { when: "list" }),
    key(["q"], "Quit", "quit")]

fn init_branches(args) = ({ items: [], at: 0, detail: "" }, [cmd("load", ["git", "branch"])])
fn update_branches(app_model, message) = match message.tag {
    "load" => (map_set(app_model, "items", filter(str.split(message.result ?? "", "\n"), (l) => l != "")), []),
    "move" => (map_set(app_model, "at", list_move(app_model.at, len(app_model.items), message.arg)), []),
    "open" => (app_model, [cmd("detail", ["git", "log", "-1", app_model.items[app_model.at]], { owner: "branches" })]),
    "detail" => (map_set(app_model, "detail", message.result ?? "error: " + show(message.error)), []),
    "quit" => (app_model, [quit()]),
    _ => (app_model, [])
}
fn view_branches(app_model) = row([
    list_view("branches", app_model.items, app_model.at, { width: "40%", on_select: "pick" }),
    text("detail", app_model.detail, { wrap: true })], { gap: 1 })
let BRANCHES = { init: init_branches, update: update_branches, view: view_branches, keys: BRANCH_KEYS, handles: ["load", "move", "open", "detail", "quit", "pick"] }
let STUBS = { load: Ok("main\nfeature\nfix\n"), detail: Ok("abc123 fix the parser") }

test "the spec's example: enter on a branch shows its last commit" {
    let session = drive(BRANCHES, { size: (80, 24), effects: STUBS })
    let opened = session |> press("j") |> press("enter") |> settle()
    assert_eq(opened.focused(), "branches")
    assert(str.contains(opened.text(), "abc123 fix the parser"))
    assert(str.contains(opened.text(), "› feature"))
}

test "an effect no stub answers fails settle, by name" {
    let attempted = attempt(() => drive(BRANCHES, { effects: #{} }))
    assert(is_err(attempted))
    let error_text = match attempted { Err(x) => x, Ok(v) => "" }
    assert(str.contains(error_text, "unanswered effect \"load\" (cmd git branch)"), error_text)
}

test "effects are data: the command asked for is in performed()" {
    let session = drive(BRANCHES, { effects: STUBS }) |> press("enter") |> settle()
    let effects_asked = performed(session)
    assert_eq(map(effects_asked, (f) => f.tag), ["load", "detail"])
    assert_eq(effects_asked[1].argv, ["git", "log", "-1", "main"])
}

test "a newer effect under the same key supersedes the older, whose late answer is dropped" {
    let session = drive(BRANCHES, { effects: { load: Ok("a\nb\n"), detail: [{ after: 100, answer: Ok("first") }, { after: 10, answer: Ok("second") }] } })
    let both_opened = session |> press("enter") |> press("j") |> press("enter") |> settle()
    assert_eq(map_len(runtime_of(both_opened).inflight), 1)
    let after_late_answer = both_opened |> advance(200)
    assert_eq(model(after_late_answer).detail, "second")
    assert_eq(runtime_of(after_late_answer).dropped, 1)
}

test "an effect whose owner leaves the view is cancelled" {
    fn view_or_gone(app_model) = if app_model.hide == true => text("t", "gone") else => list_view("branches", app_model.items, app_model.at, #{})
    fn update_or_hide(app_model, message) = if message.tag == "hide" => (map_set(app_model, "hide", true), []) else => update_branches(app_model, message)
    let program = #{ ...BRANCHES, "view": view_or_gone, "update": update_or_hide }
    let session = drive(program, { effects: { load: Ok("a\n"), detail: "pending" } }) |> press("enter")
    assert_eq(map_len(runtime_of(session).inflight), 1)
    let hidden = session |> send("hide")
    assert_eq(map_len(runtime_of(hidden).inflight), 0)
}

test "a command's timeout ends it with an error message" {
    fn init_slow(args) = ({ r: "" }, [cmd("slow", ["sleep", "10"], { timeout_ms: 500 })])
    fn update_slow(app_model, message) = if message.tag == "slow" => (map_set(app_model, "r", message.error ?? "ok"), []) else => (app_model, [])
    let session = drive({ init: init_slow, update: update_slow, view: (app_model) => text("t", app_model.r) }, { effects: { slow: "pending" } })
    let before_timeout = session |> advance(499)
    assert_eq(model(before_timeout).r, "")
    let at_timeout = before_timeout |> advance(1)
    assert_eq(model(at_timeout).r, "timed out after 500ms")
}

test "after sends its message when the clock reaches it; a newer after replaces it" {
    fn init_tick(args) = ({ n: 0 }, [after(1000, "tick")])
    fn update_tick(app_model, message) = match message.tag {
        "tick" => (map_set(app_model, "n", app_model.n + 1), []),
        "again" => (app_model, [after(500, "tick")]),
        _ => (app_model, [])
    }
    let program = { init: init_tick, update: update_tick, view: (app_model) => text("t", to_string(app_model.n)) }
    let session = drive(program) |> advance(999)
    assert_eq(model(session).n, 0)
    assert_eq(model(session |> advance(1)).n, 1)
    // replaced: only the newer fires
    let replaced = drive(program) |> send("again") |> advance(2000)
    assert_eq(model(replaced).n, 1)
}

test "subscriptions start and stop as the model changes" {
    fn tick_subscriptions(app_model) = if app_model.on => [every(100, "tick")] else => []
    fn update_toggle(app_model, message) = match message.tag {
        "tick" => (map_set(app_model, "n", app_model.n + 1), []),
        "toggle" => (map_set(app_model, "on", !app_model.on), []),
        _ => (app_model, [])
    }
    let program = { init: (args) => ({ n: 0, on: true }, []), update: update_toggle, view: (app_model) => text("t", to_string(app_model.n)), subscriptions: tick_subscriptions }
    let session = drive(program) |> advance(350)
    assert_eq(model(session).n, 3)
    let toggled_off = session |> send("toggle") |> advance(1000)
    assert_eq(model(toggled_off).n, 3)
    let toggled_on = toggled_off |> send("toggle") |> advance(100)
    assert_eq(model(toggled_on).n, 4)
}

test "a stream subscription delivers lines, then done" {
    fn tail_subscriptions(app_model) = [stream("tail", ["tail", "-f", "x.log"])]
    fn update_tail(app_model, message) = match message.tag {
        "tail" => (map_set(app_model, "lines", app_model.lines + [message.arg]), []),
        "tail.done" => (map_set(app_model, "done", true), []),
        _ => (app_model, [])
    }
    let program = { init: (args) => ({ lines: [], done: false }, []), update: update_tail, view: (app_model) => log_view("log", app_model.lines), subscriptions: tail_subscriptions }
    let session = drive(program, { effects: { tail: Ok(["one", "two", "three"]) } })
    assert_eq(model(session).lines, ["one", "two", "three"])
    assert(model(session).done)
    assert(str.contains(screen_text(session), "three"))
}

test "focus stays on its key when the view re-orders around it" {
    fn view_ordered_buttons(app_model) = column(map(app_model.order, (k) => button(k, k, "noop")))
    fn update_flip(app_model, message) = if message.tag == "flip" => (map_set(app_model, "order", reverse(app_model.order)), []) else => (app_model, [])
    let program = { init: (args) => ({ order: ["a", "b", "c"] }, []), update: update_flip, view: view_ordered_buttons, keys: [key("f", "Flip", "flip")] }
    let session = drive(program) |> press("tab")
    assert_eq(focused(session), "b")
    let flipped = session |> press("f")
    assert_eq(focused(flipped), "b")
    assert_eq(focused(flipped |> press("tab")), "a")
    assert_eq(focused(flipped |> press("shift+tab")), "c")
}

test "when the focused node goes, focus takes the one now in its place" {
    fn view_key_buttons(app_model) = column(map(app_model.keys, (k) => button(k, k, "noop")))
    fn update_drop(app_model, message) = if message.tag == "drop" => (map_set(app_model, "keys", filter(app_model.keys, (k) => k != "b")), []) else => (app_model, [])
    let program = { init: (args) => ({ keys: ["a", "b", "c"] }, []), update: update_drop, view: view_key_buttons, keys: [key("d", "Drop b", "drop")] }
    let session = drive(program) |> press("tab") |> press("d")
    assert_eq(focused(session), "c")
}

test "the focus effect moves focus to a key" {
    let program = { init: (args) => (#{}, [focus("two")]), view: (app_model) => column([button("one", "1", "x"), button("two", "2", "x")]) }
    assert_eq(focused(drive(program)), "two")
}

test "a focused input owns printable keys, which arrive as edits" {
    fn update_query(app_model, message) = match message.tag {
        "edit" => (map_set(app_model, "q", input_edit(app_model.q, message.arg)), []),
        "quit" => (app_model, [quit()]),
        _ => (app_model, [])
    }
    let program = { init: (args) => ({ q: input_state("") }, []), update: update_query, view: (app_model) => input("q", app_model.q, #{}), keys: [key("q", "Quit", "quit")] }
    let session = drive(program) |> type("quiet 中文 👨‍👩‍👧")
    assert_eq(model(session).q.value, "quiet 中文 👨‍👩‍👧")
    assert_eq(exit_code(session), ())
    // grapheme-correct: one backspace removes the whole family
    let after_backspace = session |> press("backspace")
    assert_eq(model(after_backspace).q.value, "quiet 中文 ")
    // a paste is one edit
    let after_paste = after_backspace |> paste("pasted\ntext")
    assert_eq(model(after_paste).q.value, "quiet 中文 pasted text")
    assert(cursor(after_paste) != ())
}

test "arms merge, and a tag two tables claim refuses to start" {
    let nav = { up: (app_model, message) => (map_set(app_model, "n", app_model.n + 1), []) }
    let files = { open: (app_model, message) => (map_set(app_model, "opened", true), []) }
    let program = { init: (args) => ({ n: 0 }, []), update: arms(nav, files), view: (app_model) => text("t", to_string(app_model.n)), keys: [key("u", "Up", "up"), key("o", "Open", "open")] }
    let session = drive(program) |> press("u") |> press("u") |> press("o")
    assert_eq(model(session).n, 2)
    assert(model(session).opened)
    let duplicate_program = map_set(program, "update", arms(nav, { up: (app_model, message) => (app_model, []) }))
    let problems = boot_check(duplicate_program)
    assert(str.contains(join(problems, "\n"), "\"up\" is claimed by two tables"))
    assert(is_err(attempt(() => drive(duplicate_program))))
}

test "the boot check refuses a key whose message no arm handles, and a mouse-only action" {
    let program = { update: arms({ a: (app_model, message) => (app_model, []) }), view: (app_model) => text("t", "x"), keys: [key("a", "A", "a"), key("b", "B", "b")] }
    let problems = boot_check(program)
    assert(str.contains(join(problems, "\n"), "no arm handles \"b\""))
    let mouse = { view: (app_model) => box({ on_click: "secret" }, [text("t", "click me")]) }
    let mouse_problems = boot_check(mouse)
    assert(str.contains(join(mouse_problems, "\n"), "only the mouse reaches \"secret\""))
    let bound = map_set(mouse, "keys", [key("s", "Secret", "secret")])
    assert_eq(boot_check(bound), [])
}

test "memo skips a build whose inputs did not change" {
    let builds = cell(0)
    fn view_memo(app_model) = column([text("n", to_string(app_model.n)), memo("heavy", [app_model.k], () => { cell.update(builds, (b) => b + 1); text("h", "built for " + to_string(app_model.k)) })])
    fn update_memo_inputs(app_model, message) = match message.tag { "n" => (map_set(app_model, "n", app_model.n + 1), []), "k" => (map_set(app_model, "k", app_model.k + 1), []), _ => (app_model, []) }
    let program = { init: (args) => ({ n: 0, k: 0 }, []), update: update_memo_inputs, view: view_memo, keys: [key("n", "N", "n"), key("k", "K", "k")] }
    let session = drive(program)
    let builds_before = cell.get(builds)
    let after_n = session |> press("n") |> press("n") |> press("n")
    assert_eq(cell.get(builds), builds_before)
    assert(str.contains(screen_text(after_n), "built for 0"))
    let after_k = after_n |> press("k")
    assert_eq(cell.get(builds), builds_before + 1)
    assert(str.contains(screen_text(after_k), "built for 1"))
}

test "messages that arrive together make one frame" {
    let program = { init: (args) => ({ n: 0 }, []), update: (app_model, message) => (map_set(app_model, "n", app_model.n + 1), []), view: (app_model) => text("t", to_string(app_model.n)), keys: [key("a", "Add", "add")] }
    let runtime_state = boot_runtime(new_runtime(program))
    let frames_before = runtime_state.frames
    let key_event = { src: "input", event: { type: "key", key: "a" } }
    let after_turn = run_runtime_turn(runtime_state, [key_event, key_event, key_event])
    assert_eq(after_turn.model, { n: 3 })
    assert_eq(after_turn.frames, frames_before + 1)
}

test "? shows the keys from the table; esc closes; ctrl+p runs an action from the palette" {
    let session = drive(BRANCHES, { effects: STUBS, size: (60, 20) }) |> press("?")
    assert(str.contains(screen_text(session), "Keys"))
    assert(str.contains(screen_text(session), "Quit"))
    let help_closed = session |> press("esc")
    assert(!str.contains(screen_text(help_closed), "Keys"))
    let palette_open = help_closed |> press("ctrl+p") |> type("qui")
    assert(str.contains(screen_text(palette_open), "Commands"))
    assert(str.contains(screen_text(palette_open), "Quit"))
    let chosen = palette_open |> press("enter")
    assert_eq(exit_code(chosen), 0)
}

test "the palette's query is typed, filtered, and moved through" {
    let session = drive(BRANCHES, { effects: STUBS, size: (70, 20) }) |> press("ctrl+p") |> type("prev") |> press("enter")
    // "Previous" moves the list up from 0: stays 0; then "Next"
    let moved_next = session |> press("ctrl+p") |> type("next") |> press("enter")
    assert_eq(model(moved_next).at, 1)
}

test "buttons, checkboxes, and selects activate by key and by click" {
    fn view_controls(app_model) = column([button("save", "Save", "save"), checkbox("v", "Verbose", app_model.v, "toggle"), select("lvl", ["low", "mid", "high"], app_model.lvl, { on_change: "level" })])
    fn update_controls(app_model, message) = match message.tag {
        "save" => (map_set(app_model, "saved", app_model.saved + 1), []),
        "toggle" => (map_set(app_model, "v", !app_model.v), []),
        "level" => (map_set(app_model, "lvl", message.arg), []),
        _ => (app_model, [])
    }
    let program = { init: (args) => ({ saved: 0, v: false, lvl: 0 }, []), update: update_controls, view: view_controls }
    let session = drive(program) |> press("enter") |> press("space")
    assert_eq(model(session).saved, 2)
    let ticked = session |> press("tab") |> press("space")
    assert(model(ticked).v)
    let level_chosen = ticked |> press("tab") |> press("down") |> press("down")
    assert_eq(model(level_chosen).lvl, 2)
    let clicked_checkbox = level_chosen |> click("Verbose")
    assert_eq(focused(clicked_checkbox), "v")
    assert(!model(clicked_checkbox).v)
    let clicked_save = clicked_checkbox |> click("save")
    assert_eq(model(clicked_save).saved, 3)
}

test "a click on a list row selects it; the wheel moves the selection" {
    let session = drive(map_set(BRANCHES, "update", (app_model, message) => if message.tag == "pick" => (map_set(app_model, "at", message.arg), []) else => update_branches(app_model, message)), { effects: STUBS })
    let clicked = session |> click("fix")
    assert_eq(model(clicked).at, 2)
    let wheeled = clicked |> wheel("branches", "up")
    assert_eq(model(wheeled).at, 0)
}

test "a log scrolls back by key, and follows the tail again at the end" {
    let hundred_lines = map(range(0, 100), (i) => "line " + to_string(i))
    let program = { init: (args) => ({ n: 100 }, []), update: (app_model, message) => (map_set(app_model, "n", app_model.n + 1), []), view: (app_model) => log_view("log", map(range(0, app_model.n), (i) => "line " + to_string(i))), keys: [key("a", "Add", "add")] }
    let session = drive(program, { size: (30, 5) })
    assert(str.contains(screen_text(session), "line 99"))
    let scrolled_back = session |> press("pgup")
    assert(!str.contains(screen_text(scrolled_back), "line 99"))
    let added_while_back = scrolled_back |> press("a")
    assert(!str.contains(screen_text(added_while_back), "line 100"))
    let following_again = added_while_back |> press("end") |> press("a")
    assert(str.contains(screen_text(following_again), "line 101"))
}

test "a spinner animates on the clock, and an idle program writes nothing" {
    let program = { init: (args) => (#{}, []), view: (app_model) => spinner("sp", { label: "loading" }) }
    let session = drive(program)
    let first_frame_text = screen_text(session)
    let later = session |> advance(80)
    assert(screen_text(later) != first_frame_text)
    let still_program = { view: (app_model) => text("t", "still") }
    let still_session = drive(still_program)
    let written_before = lib_written(still_session)
    let still_later = still_session |> advance(5000)
    assert_eq(lib_written(still_later), written_before)
    assert_eq(runtime_of(still_later).frames, runtime_of(still_session).frames)
}


test "a resize lays out again at the new size" {
    let session = drive(BRANCHES, { effects: STUBS, size: (80, 10) }) |> resize(30, 5)
    assert_eq(runtime_of(session).size, (30, 5))
    assert(str.contains(screen_text(session), "main"))
}

test "below the declared minimum the terminal-too-small screen shows" {
    let program = map_set(BRANCHES, "min_size", (40, 10))
    let session = drive(program, { effects: STUBS, size: (30, 8) })
    assert(str.contains(screen_text(session), "Terminal too small"))
    let enlarged = session |> resize(50, 12)
    assert(!str.contains(screen_text(enlarged), "Terminal too small"))
}

test "ctrl+c quits with 130 unless the program binds it" {
    let session = drive({ view: (app_model) => text("t", "x") }) |> press("ctrl+c")
    assert_eq(exit_code(session), 130)
}

test "clipboard writes OSC 52 when the terminal allows it" {
    let program = { init: (args) => (#{}, [clipboard("copied")]), view: (app_model) => text("t", "x") }
    let session = drive(program)
    let osc = session.state.vt.osc
    assert_eq(osc, ["52;c;" + base64.encode("copied")])
}

test "plain mode prints lines, never an escape" {
    fn init_plain(args) = ({ p: 0.0, log: [] }, [])
    fn update_plain(app_model, message) = match message.tag {
        "step" => (#{ ...app_model, "p": app_model.p + 0.25, "log": app_model.log + ["did " + to_string(len(app_model.log))] }, []),
        "done" => (app_model, [quit()]),
        _ => (app_model, [])
    }
    fn view_plain(app_model) = column([status_line("st", "working \u{1b}[31m"), progress_node(app_model.p), log_view("log", app_model.log)])
    let program = { init: init_plain, update: update_plain, view: view_plain }
    let session = drive(program, { mode: "plain" }) |> send("step") |> send("step") |> send("step") |> finish()
    let output = join(lines(session), "\n")
    assert(!str.contains(output, "\u{1b}"), output)
    assert(str.contains(output, "working ^[[31m"))
    assert(str.contains(output, "copy: 25%") && str.contains(output, "copy: 75%"))
    assert(str.contains(output, "did 2"))
    // each log line once
    assert_eq(len(filter(lines(session), (l) => l == "did 0")), 1)
}


test "accessible mode announces focus, position, statuses, and dialogs" {
    let session = drive(BRANCHES, { effects: STUBS, mode: "a11y" })
    let output = join(lines(session), "\n")
    assert(str.contains(output, "list, branches"), output)
    assert(str.contains(output, "1 of 3, main"), output)
    let moved = session |> press("j")
    assert_eq(lines(moved)[len(lines(moved)) - 1], "2 of 3, feature")
    let dialog_program = { view: (app_model) => column([text("t", "page"), dialog("Delete?", "It cannot be undone.", [("Delete", "del"), ("Cancel", "cancel")])]) }
    let dialog_session = drive(dialog_program, { mode: "a11y" })
    let dialog_output = join(lines(dialog_session), "\n")
    assert(str.contains(dialog_output, "dialog, Delete?. It cannot be undone. Buttons: Delete, Cancel."), dialog_output)
    assert(str.contains(dialog_output, "button, Delete"))
}

test "announce says its text in accessible mode" {
    let program = { init: (args) => (#{}, [announce("Saved 3 files")]), view: (app_model) => text("t", "x") }
    assert(contains(lines(drive(program, { mode: "a11y" })), "Saved 3 files"))
}

test "suspend answers resumed, and repaints" {
    fn update_suspend(app_model, message) = match message.tag { "z" => (app_model, [suspend()]), "resumed" => (map_set(app_model, "back", true), []), _ => (app_model, []) }
    let program = { init: (args) => ({ back: false }, []), update: update_suspend, view: (app_model) => text("t", "x"), keys: [key("ctrl+z", "Suspend", "z")] }
    let session = drive(program) |> press("ctrl+z") |> settle()
    assert(model(session).back)
}

test "the real loop restores the terminal on quit and on a raise" {
    fn update_real_loop(app_model, message) = match message.tag {
        "inc" => (map_set(app_model, "n", app_model.n + 1), []),
        "boom" => (app_model.nope[5], []),
        "quit" => (app_model, [quit(3)]),
        _ => (app_model, [])
    }
    let program = { init: (args) => ({ n: 0 }, []), update: update_real_loop, view: (app_model) => text("t", "n=" + to_string(app_model.n)),
        keys: [key("+", "Inc", "inc"), key("x", "Boom", "boom"), key("q", "Quit", "quit")], mode: "fullscreen" }
    let backend = headless_backend(40, 10, [{ type: "key", key: "+" }, { type: "key", key: "q" }], #{ "TERM": "xterm-256color", "LANG": "en_US.UTF-8" })
    let code = run(program, { backend: backend, exit: false, args: [] })
    assert_eq(code, 3)
    let backend_log = headless_log(backend)
    assert_eq(backend_log.entered, 1)
    assert_eq(backend_log.left, 1)
    assert(backend_log.opts.alt_screen)
    let screen = grid_text(emulator_screen_grid(feed_terminal_emulator(new_terminal_emulator(40, 10), join(backend_log.writes, ""))))
    assert(str.starts_with(screen, "n=1"), screen)
    let raising_backend = headless_backend(40, 10, [{ type: "key", key: "x" }], #{ "TERM": "xterm" })
    let raise_code = run(program, { backend: raising_backend, exit: false, args: [], quiet: true })
    assert_eq(raise_code, 70)
    assert_eq(headless_log(raising_backend).left, 1)
}

test "the real loop runs a command and a task for real" {
    fn init_command_and_task(args) = ({ out: "", t: () }, [cmd("echo", ["sh", "-c", "echo hello"]), task("sum", () => 40 + 2)])
    fn update_command_and_task(app_model, message) = match message.tag {
        "echo" => (map_set(app_model, "out", str.trim(message.result)), []),
        "sum" => (map_set(app_model, "t", message.result), [quit(if app_model.out == "hello" || true => 0 else => 1)]),
        _ => (app_model, [])
    }
    let seen = cell("")
    let program = { init: init_command_and_task, update: update_command_and_task, view: (app_model) => text("t", app_model.out + " " + show(app_model.t)), mode: "fullscreen" }
    let backend = headless_backend(40, 5, [], #{ "TERM": "xterm" })
    let code = run(program, { backend: backend, exit: false, args: [] })
    assert_eq(code, 0)
    let all_writes = join(headless_log(backend).writes, "")
    assert(str.contains(all_writes, "42"), all_writes)
}

test "keys.toml lives in the program's config directory" {
    let xdg_environment = (name) => match name { "XDG_CONFIG_HOME" => "/cfg", _ => () }
    assert_eq(keys_path("branches", xdg_environment), "/cfg/branches/keys.toml")
    let home_environment = (name) => match name { "HOME" => "/home/ann", _ => () }
    assert_eq(keys_path("branches", home_environment), "/home/ann/.config/branches/keys.toml")
}

test "auto mode is inline for a short view, full-screen for a tall one" {
    let short = { view: (app_model) => text("t", "one line") }
    let tall = { view: (app_model) => list_view("l", map(range(0, 100), (i) => to_string(i)), 0, #{}) }
    assert_eq(auto_mode(short, (80, 24)), "inline")
    assert_eq(auto_mode(tall, (80, 24)), "fullscreen")
    assert_eq(auto_mode(BRANCHES, (80, 24)), "inline")
}

use lib.replay { verify_recording, read_recording, replay_file }
use examples.counter.app { PROGRAM as COUNTER }

test "the real loop records a session that replays to the same screen" {
    let path = fs.join([os.temp_dir(), "heddle-engine-counter-" + crypto.random_hex(4) + ".hdl"])
    let events = [{ type: "key", key: "+" }, { type: "key", key: "+" }, { type: "paste", text: "ignored" }, { type: "resize", cols: 50, rows: 12 }, { type: "key", key: "-" }, { type: "key", key: "+" }, { type: "key", key: "q" }]
    let backend = headless_backend(40, 10, events, #{ "TERM": "xterm-256color", "HEDDLE_RECORD": path, "LANG": "C.UTF-8" })
    let code = run(map_set(COUNTER, "mode", "fullscreen"), { backend: backend, exit: false, args: [] })
    assert_eq(code, 0)
    let recording = read_recording(path)
    assert(len(recording.turns) >= 1)
    assert_eq(recording.end.end, 0)
    let session = replay_file(COUNTER, path)
    assert(str.contains(screen_text(session), "Count: 2"), screen_text(session))
    assert(is_ok(verify_recording(COUNTER, path)))
    let _r = fs.remove_file(path)
}

test "an effect list may hold () for nothing" {
    let program = { init: (args) => (#{}, [(), quit(4), ()]), view: (app_model) => text("t", "x") }
    assert_eq(exit_code(drive(program)), 4)
}

test "an after owned by a node is cancelled when the node leaves" {
    fn update_owned_timer(app_model, message) = match message.tag {
        "arm" => (app_model, [after(1000, "fire", { owner: "panel" })]),
        "hide" => (map_set(app_model, "shown", false), []),
        "fire" => (map_set(app_model, "fired", true), []),
        _ => (app_model, [])
    }
    let program = { init: (args) => ({ shown: true, fired: false }, []), update: update_owned_timer,
        view: (app_model) => if app_model.shown => list_view("panel", ["x"], 0, #{}) else => text("t", "gone") }
    let session = drive(program) |> send("arm") |> send("hide") |> advance(2000)
    assert(!model(session).fired)
    let left_armed = drive(program) |> send("arm") |> advance(2000)
    assert(model(left_armed).fired)
}

test "a spinner does not wake a plain run" {
    let program = { view: (app_model) => spinner("sp", { label: "working" }), subscriptions: (app_model) => [every(100000, "never")] }
    let session = drive(program, { mode: "plain" })
    assert_eq(runtime_of(session).anim_due, ())
}

test "view runs once a frame, even when the focus settles again" {
    let calls = cell(0)
    fn view_counting_calls(app_model) = {
        cell.update(calls, (c) => c + 1)
        column([button("a", "A", "x"), button("b", "B", "x")])
    }
    let program = { view: view_counting_calls, keys: [key("n", "Nothing", "noop")] }
    let session = drive(program)
    let calls_before = cell.get(calls)
    // `n` leaves the model as it was and draws nothing; tab draws once
    let after_keys = session |> press("n") |> press("tab") |> press("n")
    assert_eq(cell.get(calls) - calls_before, 1)
}

test "heddle.focused reports every move of the focus: a focus effect, the node leaving, tab" {
    fn update_focus_log(app_model, message) = match message.tag {
        "heddle.focused" => (map_set(app_model, "seen", app_model.seen + [(message.arg, message.key)]), []),
        "to_b" => (app_model, [focus("b")]),
        "drop_b" => (map_set(app_model, "gone", true), []),
        _ => (app_model, [])
    }
    fn view_three_lists(app_model) = column([list_view("a", ["x"], 0), if app_model.gone == true => () else => list_view("b", ["y"], 0), list_view("c", ["z"], 0)])
    let program = { init: (a) => ({ seen: [], gone: false }, []), update: update_focus_log, view: view_three_lists, runtime_messages: true,
               keys: [key("f", "To b", "to_b"), key("d", "Drop b", "drop_b")] }
    let session = drive(program)
    assert_eq(model(session).seen, [((), "a")])
    let focused_b = session |> press("f")
    assert_eq(focused(focused_b), "b")
    assert_eq(model(focused_b).seen, [((), "a"), ("a", "b")])
    let dropped_b = focused_b |> press("d")
    assert_eq(focused(dropped_b), "c")
    assert_eq(skip(model(dropped_b).seen, 2), [("b", "c")])
    let tabbed = dropped_b |> press("tab")
    assert_eq(skip(model(tabbed).seen, 3), [("c", "a")])
}

test "a program that asks for the runtime's messages hears the terminal's size at boot" {
    fn update_sizes(app_model, message) = if message.tag == "heddle.resize" => (map_set(app_model, "sizes", app_model.sizes + [message.arg]), []) else => (app_model, [])
    let program = { init: (a) => ({ sizes: [] }, []), update: update_sizes, view: (app_model) => text("t", show(app_model.sizes)), runtime_messages: true }
    let session = drive(program, { size: (100, 30) })
    assert_eq(model(session).sizes, [(100, 30)])
    assert(str.contains(screen_text(session), "(100, 30)"))
    assert_eq(model(resize(session, 90, 20)).sizes, [(100, 30), (90, 20)])
    // without runtime_messages nothing is sent
    assert_eq(model(drive(map_set(program, "runtime_messages", false))).sizes, [])
}

test "a view that takes the size is handed it, at boot and after a resize" {
    let program = { init: (a) => ({}, []), view: (app_model, size) => text("t", if size[0] < 60 => "narrow " + show(size) else => "wide " + show(size)), view_takes_size: true }
    let session = drive(program, { size: (80, 10) })
    assert(str.contains(screen_text(session), "wide (80, 10)"))
    assert(str.contains(screen_text(resize(session, 40, 10)), "narrow (40, 10)"))
}

test "a program's background and depth win over the terminal's, but no colour stays none" {
    let program = { init: (a) => ({}, []), view: (app_model) => text("t", "hi"), background: "light", depth: "truecolor" }
    let context = runtime_of(drive(program, { caps: { bg: "dark", depth: "256" } })).tctx
    assert_eq((context.bg, context.depth), ("light", "truecolor"))
    let colourless = runtime_of(drive(program, { caps: { depth: "none" } })).tctx
    assert_eq(colourless.depth, "none")
    let terminal_side = runtime_of(drive(map_set(program, "background", ()), { caps: { bg: "dark" } })).tctx
    assert_eq(terminal_side.bg, "dark")
}

test "a program that asks for the runtime's messages hears the help open and close, and whether to move" {
    fn update_heard(app_model, message) = if starts_with(show(message.tag), "heddle.") && message.tag != "heddle.resize" && message.tag != "heddle.focused" => (map_set(app_model, "heard", app_model.heard + [(message.tag, message.arg)]), []) else => (app_model, [])
    let program = { init: (a) => ({ heard: [] }, []), update: update_heard, view: (app_model) => text("t", "hi"), runtime_messages: true }
    let session = drive(program)
    assert_eq(model(session).heard, [("heddle.motion", "full")])
    let opened = session |> press("?")
    assert_eq(skip(model(opened).heard, 1), [("heddle.overlay", "help")])
    let closed = opened |> press("esc")
    assert_eq(skip(model(closed).heard, 1), [("heddle.overlay", "help"), ("heddle.overlay", ())])
    let reduced = drive(program, { caps: { reduced_motion: true } })
    assert_eq(model(reduced).heard, [("heddle.motion", "reduced")])
}

test "less motion holds a spinner still and asks for no animation frames" {
    let program = { init: (a) => ({}, []), view: (app_model) => progress_view("p", (), { spinner: true, label: "loading" }) }
    let moving = drive(program)
    assert(runtime_of(moving).anim_due != ())
    let still = drive(program, { caps: { reduced_motion: true } })
    assert_eq(runtime_of(still).anim_due, ())
    assert_eq(screen_text(still |> advance(400)), screen_text(still))
}

test "the mouse's side buttons are the back and forward keys" {
    let keys = [key(["h", "back"], "Back", "went:back"), key(["l", "forward"], "Forward", "went:forward")]
    fn update_went(app_model, message) = if message.tag == "went" => (map_set(app_model, "went", app_model.went + [message.arg]), []) else => (app_model, [])
    let program = { init: (a) => ({ went: [] }, []), update: update_went, view: (app_model) => text("t", "hi"), keys: keys }
    let runtime = boot_runtime(new_runtime(program, { size: (40, 10) }))
    let side = (button) => { src: "input", event: { type: "mouse", action: "press", button: button, x: 1, y: 1 } }
    let pressed = run_runtime_turn(runtime, [side("back"), side("forward"), side("back")])
    assert_eq(pressed.model.went, ["back", "forward", "back"])
    // olang's tty says them b8 and b9
    assert_eq(tty_event({ kind: "mouse", action: "down", button: "b8", x: 1, y: 1 }).button, "back")
    assert_eq(tty_event({ kind: "mouse", action: "down", button: "b9", x: 1, y: 1 }).button, "forward")
}

// A filter: each chunk a task reads is emitted, then the next is asked for.
fn update_emitter(app_model, message) = match message.tag {
    "chunk" => if message.result == () => (app_model, [quit(0)]) else => (map_set(app_model, "n", app_model.n + 1), [emit(message.result), task("chunk", () => ())]),
    _ => (app_model, [])
}
let EMITTER = { init: (a) => ({ n: 0 }, [emit("id,name\r\n"), task("chunk", () => "1,\u{1b}[31mred\u{1b}[0m\n")]), update: update_emitter,
    view: (app_model) => status_line("st", "rows " + to_string(app_model.n)), mode: "plain" }

test "emit writes the program's own output: raw in plain mode, in order with the lines" {
    let session = drive(EMITTER, { mode: "plain", effects: { chunk: [Ok("1,\u{1b}[31mred\u{1b}[0m\n"), Ok(())] } })
    // written as it is: the escape and the CR survive in plain mode
    assert_eq(emitted(session), "id,name\r\n1,\u{1b}[31mred\u{1b}[0m\n")
    assert_eq(exit_code(session), 0)
    // the accessible stream sanitises it; full-screen holds it for after the restore
    let accessible = drive(EMITTER, { mode: "a11y", effects: { chunk: [Ok("x\u{1b}]0;t\u{7}\n"), Ok(())] } })
    assert_eq(emitted(accessible), "id,name^M\nx^[]0;t^G\n")
    let fullscreen = drive(map_set(EMITTER, "mode", "fullscreen"), { effects: { chunk: [Ok("2,b\n"), Ok(())] } })
    assert_eq(emitted(fullscreen), "")
    assert_eq(emitted(finish(fullscreen)), "id,name^M\n2,b\n")
}

test "the real loop writes emitted text between the plain lines, in order" {
    fn update_emit_order(app_model, message) = match message.tag {
        "go" => (map_set(app_model, "st", "two"), [emit("<data>")]),
        "end" => (app_model, [quit(0)]),
        _ => (app_model, [])
    }
    let program = { init: (a) => ({ st: "one" }, [emit("<first>"), send_fx("go"), after(1, "end")]), update: update_emit_order,
               view: (app_model) => status_line("st", app_model.st), mode: "plain" }
    let backend = headless_backend(40, 10)
    let code = run(program, { backend: backend, exit: false, quiet: true, args: [] })
    assert_eq(code, 0)
    let output = join(headless_log(backend).writes, "")
    assert_eq(output, "<first><data>two\n")
}

test "performed lists every effect the program asked for, the synchronous ones too, in order" {
    fn update_many_effects(app_model, message) = if message.tag == "go" => (app_model, [focus("l"), clipboard("x"), announce("hi"), emit("e"), after(10, "tick"), cancel("t"), cmd("c", ["true"])]) else => (app_model, [])
    let program = { init: (a) => (#{}, [task("t", () => 1)]), update: update_many_effects, view: (app_model) => list_view("l", ["a"], 0), keys: [key("g", "Go", "go")] }
    let session = drive(program, { effects: { t: "pending", c: Ok("") } }) |> press("g") |> settle()
    assert_eq(map(performed(session), (f) => f.fx), ["task", "focus", "clipboard", "announce", "emit", "after", "cancel", "cmd"])
}

test "clipboard answers how it copied: OSC 52 where the terminal takes it, else the platform's copier" {
    fn update_clipboard(app_model, message) = match message.tag {
        "y" => (app_model, [clipboard("cell", "copied")]),
        "copied" => (map_set(app_model, "how", if message.error == () => message.result else => "error: " + message.error), []),
        _ => (app_model, [])
    }
    let program = { init: (a) => ({ how: () }, []), update: update_clipboard, view: (app_model) => text("t", show(app_model.how)), keys: [key("y", "Copy", "y")] }
    let session = drive(program, { caps: { osc52: true } }) |> press("y") |> settle()
    assert_eq(model(session).how, "osc52")
    // no OSC 52: the copier is asked, off the UI thread, and answers
    let copied_by_tool = drive(program, { caps: { osc52: false }, effects: { copied: Ok("pbcopy") } }) |> press("y") |> settle()
    assert_eq(model(copied_by_tool).how, "pbcopy")
    assert_eq(map(filter(performed(copied_by_tool), (f) => f.fx == "clipboard"), (f) => f.text), ["cell"])
    let copy_refused = drive(program, { caps: { osc52: false }, effects: { copied: Err("unsupported: no copier") } }) |> press("y") |> settle()
    assert_eq(model(copy_refused).how, "error: unsupported: no copier")
    // without a tag nothing answers, and an unstubbed copy settles
    let untagged_program = map_set(program, "update", (app_model, message) => if message.tag == "y" => (app_model, [clipboard("x")]) else => (app_model, []))
    let untagged_copy = drive(untagged_program, { caps: { osc52: false } }) |> press("y") |> settle()
    assert_eq(map_len(runtime_of(untagged_copy).inflight), 0)
}

test "a grid row is announced as name: value; a list item may carry its own words" {
    let columns = [{ title: "id" }, { title: "title" }, { title: "year" }]
    fn view_grid(app_model) = table_view("albums", columns, (), app_model.at, { count: 3, row: (i) => [i + 1, ["Async", "Blue", "Cold"][i], if i == 1 => () else => 2017 + i], label: "Albums", col: app_model.col })
    let grid_keys = [key("j", "Next", "move", { when: "table" }), key("l", "Right", "right", { when: "table" })]
    fn update_grid(app_model, message) = match message.tag { "move" => (map_set(app_model, "at", app_model.at + 1), []), "right" => (map_set(app_model, "col", app_model.col + 1), []), _ => (app_model, []) }
    let program = { init: (a) => ({ at: 0, col: 0 }, []), update: update_grid, view: view_grid, keys: grid_keys }
    let session = drive(program, { mode: "a11y" }) |> press("j") |> press("l")
    let spoken_lines = lines(session)
    assert_eq(spoken_lines[0], "table, Albums, row 1 of 3, id: 1, title: Async, year: 2017, column 1 of 3, id")
    // the next row: a blank cell is left out
    assert_eq(spoken_lines[1], "row 2 of 3, id: 2, title: Blue, column 1 of 3, id")
    assert_eq(spoken_lines[2], "row 2 of 3, id: 2, title: Blue, column 2 of 3, title")
    // a virtual list row: painted as one line, heard as its cells
    let virtual_rows_program = { view: (app_model) => list_view("rows", (), 0, { count: 2, label: "Rows", row: (i) => { content: [("  " + to_string(i) + "  ", ()), ("NULL", "muted")], cells: [("id", i), ("note", ())] } }) }
    assert_eq(lines(drive(virtual_rows_program, { mode: "a11y" }))[0], "list, Rows, 1 of 2, id: 0")
    let virtual_session = drive(virtual_rows_program)
    assert(str.contains(screen_text(virtual_session), "›   0  NULL"), screen_text(virtual_session))
    let labelled_program = { view: (app_model) => list_view("rows", [{ content: "3 async 2017", label: "id 3, title async, year 2017" }], 0, { label: "Rows" }) }
    assert_eq(lines(drive(labelled_program, { mode: "a11y" }))[0], "list, Rows, 1 of 1, id 3, title async, year 2017")
    assert(str.contains(join(lines(finish(drive(labelled_program, { mode: "plain" }))), "\n"), "3 async 2017"))
}

test "a stream's input: written before its child starts it waits, then goes in order; its lines and its end are played" {
    fn server_subscriptions(app_model) = if app_model.on => [stream("srv", ["srv"], { stdin: "open", epoch: app_model.ep })] else => []
    fn update_server(app_model, message) = match message.tag {
        "start" => (map_set(app_model, "on", true), [write_stream("srv", "hello"), write_stream("srv", "again")]),
        "say" => (app_model, [write_stream("srv", message.arg)]),
        "srv" => (map_set(app_model, "heard", app_model.heard + [message.arg]), []),
        "srv.done" => (map_set(app_model, "ended", true), []),
        "restart" => (map_set(app_model, "ep", app_model.ep + 1), []),
        _ => (app_model, [])
    }
    let program = { init: (args) => ({ on: false, ep: 0, heard: [], ended: false }, []), update: update_server, view: (app_model) => text("t", show(app_model.heard)),
               subscriptions: server_subscriptions, keys: [key("s", "Start", "start"), key("r", "Restart", "restart")], handles: ["start", "say", "srv", "srv.done", "restart"] }
    let session = drive(program, { effects: { srv: "pending" } })
    assert(!stream_running(session, "srv"))
    let started = session |> press("s")
    assert(stream_running(started, "srv"))
    assert_eq(stream_writes(started, "srv"), ["hello", "again"])
    // the requests the loop writes carry the stream's own request id
    let said_third = send(started, msg("say", "third"))
    assert_eq(stream_writes(said_third, "srv"), ["hello", "again", "third"])
    let heard_two = stream_line(said_third, "srv", "one") |> stream_line("srv", "two")
    assert_eq(model(heard_two).heard, ["one", "two"])
    // a new epoch is a new child: the old one ended, the new one runs
    let restarted = heard_two |> press("r")
    assert(stream_running(restarted, "srv"))
    let ended = stream_end(restarted, "srv", 1)
    assert(model(ended).ended)
    assert(!stream_running(ended, "srv"))
}

test "a box that takes text: printable keys and a paste arrive as its text, the rest through the table; the pointer's cell and the wheel" {
    fn view_editor_box(app_model) = column([
        box({ key: "ed", focusable: true, context: "ed", on_text: "typed", on_click: "at", on_drag: "drag", on_wheel: "rows", height: 4 }, [
            text("ed:l", app_model.text, { caret: str.length(app_model.text) })]),
        text("other", "below")])
    fn update_editor_box(app_model, message) = match message.tag {
        "typed" => (map_set(app_model, "text", app_model.text + message.arg), []),
        "back" => (map_set(app_model, "text", str.substring(app_model.text, 0, max(0, str.length(app_model.text) - 1))), []),
        "at" => (map_set(app_model, "at", message.at), []),
        "drag" => (map_set(app_model, "drag", message.at), []),
        "rows" => (map_set(app_model, "rows", app_model.rows + message.arg), []),
        _ => (app_model, [])
    }
    let program = { init: (args) => ({ text: "", at: (), drag: (), rows: 0 }, []), update: update_editor_box, view: view_editor_box,
               keys: [key("backspace", "Delete back", "back", { when: "ed" })], handles: ["typed", "back", "at", "drag", "rows"] }
    let session = drive(program, { size: (40, 8) })
    assert_eq(focused(session), "ed")
    // ? and : would open the help and the palette anywhere else
    let typed = session |> type("a?:b") |> press("space") |> press("backspace")
    assert_eq(model(typed).text, "a?:b")
    let pasted = paste(typed, "ü 中")
    assert_eq(model(pasted).text, "a?:bü 中")
    // the terminal's cursor where the text says its caret is
    assert_eq(cursor(pasted), (7, 0))
    let clicked = click(pasted, (5, 2))
    assert_eq(model(clicked).at, (5, 2))
    let wheeled = wheel(clicked, (1, 1), "down") |> wheel((1, 1), "up") |> wheel((1, 1), "down")
    assert_eq(model(wheeled).rows, 3)
}

test "keys typed ahead: a key after one that moves the focus goes where the focus went" {
    fn view_typeahead(app_model) = column([text("t", app_model.ed), if app_model.open => input("q", app_model.q, { on_edit: "qe" }) else => button("b", "B", "noop")])
    fn update_typeahead(app_model, message) = match message.tag {
        "open" => (map_set(app_model, "open", true), [focus("q")]),
        "qe" => (map_set(app_model, "q", input_edit(app_model.q, message.arg)), []),
        _ => (app_model, [])
    }
    let program = { init: (args) => ({ open: false, q: input_state(""), ed: "" }, []), update: update_typeahead, view: view_typeahead,
               keys: [key("ctrl+o", "Open", "open"), key("x", "An x", "noop")], handles: ["open", "qe", "noop"] }
    let session = drive(program)
    // ctrl+o and the keys after it arrive in one batch, as typeahead does
    let runtime_state = run_runtime_turn(runtime_of(session), [{ src: "input", event: { type: "key", key: "ctrl+o" } }, { src: "input", event: { type: "key", key: "x" } },
                                     { src: "input", event: { type: "key", key: "y" } }])
    assert_eq(runtime_state.model.q.value, "xy")
}

test "a painted theme's frames pass the driver's screen check as they change" {
    let program = {
        init: (a) => ({ n: 0 }, []),
        update: (app_model, message) => (map_set(app_model, "n", app_model.n + 1), []),
        view: (app_model) => column([text("a", "count " + to_string(app_model.n)), text("b", if app_model.n % 2 == 0 => "even row" else => "odd")]),
        background: "dark",
        theme: theme({ bg: { light: "#ffffff", dark: "#101418" }, fg: { light: "#202020", dark: "#e0e4e8" } }),
        keys: [key("a", "Add", "add")]
    }
    let mut driver = drive(program, { size: (20, 4) })
    driver = press(driver, "a")
    driver = press(driver, "a")
    assert(str.contains(screen_text(driver), "count 2"))
}

test "a message that leaves the model as it was draws no frame" {
    fn update_counter(app_model, message) = if message.tag == "add" => (map_set(app_model, "n", app_model.n + 1), []) else => (app_model, [])
    let program = { init: (a) => ({ n: 0 }, []), update: update_counter, view: (app_model) => text("t", "count " + to_string(app_model.n)),
        keys: [key("a", "Add", "add"), key("x", "Nothing", "same")] }
    let session = drive(program, { size: (20, 4) })
    let frames = runtime_of(session).frames
    let written = lib_written(session)
    let unchanged = session |> press("x") |> send("same") |> send("same")
    assert_eq(runtime_of(unchanged).frames, frames)
    assert_eq(lib_written(unchanged), written)
    let added = press(unchanged, "a")
    assert_eq(runtime_of(added).frames, frames + 1)
    assert(str.contains(screen_text(added), "count 1"))
    // the plain step still runs on every message: a program there ends
    let plain = drive(map_set(program, "mode", "plain"), { mode: "plain" })
    assert_eq(exit_code(plain), 0)
}

test "a right press reaches the node that offers a menu there, and a key sends the same" {
    fn update_menu(app_model, message) = if message.tag == "menu" => (map_set(app_model, "menus", app_model.menus + [message.at]), []) else => (app_model, [])
    fn view_menu(app_model) = column([text("top", "title"), box({ key: "panel", on_right_click: "menu", height: 2 }, [text("p", "panel")])])
    let program = { init: (a) => ({ menus: [] }, []), update: update_menu, view: view_menu, keys: [key("m", "Menu", "menu")] }
    let session = drive(program, { size: (20, 4) })
    let pressed = right_click(session, (3, 2))
    assert_eq(model(pressed).menus, [(3, 1)])
    // a left press there and a right press elsewhere say nothing
    let elsewhere = pressed |> click((3, 2)) |> right_click((3, 0))
    assert_eq(model(elsewhere).menus, [(3, 1)])
    // only the mouse reaching it refuses the program at boot
    let unbound = map_set(program, "keys", [])
    assert(str.contains(join(boot_check(unbound), "\n"), "with on_right_click"))
}

test "the pointer moving over a node says over with its cell, and leave once as it goes" {
    fn update_hover(app_model, message) = if message.tag == "hov" => (map_set(app_model, "said", app_model.said + [(message.key, message.arg, message.at)]), []) else => (app_model, [])
    fn view_hover(app_model) = column([
        box({ key: "a", on_hover: "hov", height: 1 }, [text("a:t", "first")]),
        box({ key: "b", on_hover: "hov", height: 1 }, [text("b:t", "second")]),
        text("c", "plain")])
    let program = { init: (a) => ({ said: [] }, []), update: update_hover, view: view_hover }
    let session = drive(program, { size: (20, 4) })
    let moved = session |> hover((1, 0)) |> hover((2, 0)) |> hover((4, 1)) |> hover((1, 2)) |> hover((1, 3))
    assert_eq(model(moved).said, [("a", "over", (1, 0)), ("a", "over", (2, 0)), ("a", "leave", ()), ("b", "over", (4, 0)), ("b", "leave", ())])
}

test "the model chooses the theme as the program runs, and a new choice repaints" {
    let ink = theme({ bg: { light: "#101418", dark: "#101418" }, fg: { light: "#e0e4e8", dark: "#e0e4e8" } })
    let paper = theme({ bg: { light: "#fbf8f1", dark: "#fbf8f1" }, fg: { light: "#202020", dark: "#202020" } })
    fn update_theme(app_model, message) = match message.tag {
        "paper" => (map_set(app_model, "look", "paper"), []),
        "same" => (app_model, []),
        _ => (app_model, [])
    }
    let program = { init: (a) => ({ look: "ink" }, []), update: update_theme, view: (app_model) => text("t", "look " + app_model.look),
        theme: ink, background: "dark", theme_of: (app_model) => if app_model.look == "paper" => { theme: paper, background: "light" } else => (),
        keys: [key("p", "Paper", "paper"), key("x", "Nothing", "same")] }
    let session = drive(program, { size: (20, 3) })
    let ink_context = runtime_of(session).tctx
    let switched = press(session, "p")
    let paper_context = runtime_of(switched).tctx
    assert(paper_context != ink_context)
    assert_eq(paper_context.bg, "light")
    assert(str.contains(screen_text(switched), "look paper"))
    // the whole screen again (the driver checks every cell's colours
    // against the frame), not only the row whose text changed
    assert(lib_written(switched) - lib_written(session) >= 20 * 3)
    // a message that changes nothing keeps the theme and writes nothing
    let unchanged = press(switched, "x")
    assert_eq(runtime_of(unchanged).tctx, paper_context)
    assert_eq(lib_written(unchanged), lib_written(switched))
}

test "a modal dialog holds the keys: only its own contexts and the runtime's fire" {
    fn update_modal(app_model, message) = match message.tag {
        "search" => (map_set(app_model, "said", app_model.said + ["search"]), []),
        "open" => (map_set(app_model, "open", true), []),
        "close" => (#{ ...app_model, "open": false, "said": app_model.said + ["close"] }, []),
        "pick" => (map_set(app_model, "said", app_model.said + ["pick"]), []),
        _ => (app_model, [])
    }
    fn view_modal(app_model) = column([text("page", "page"),
        if app_model.open => dialog("Themes", box({ key: "gallery", focusable: true, context: "themes" }, [text("g", "ink")]), [("Close", "close")], { modal: app_model.modal })
        else => ()])
    let keys = [key("/", "Search", "search"), key("o", "Open", "open"), key("p", "Pick", "pick", { when: "themes" }), key("esc", "Close", "close", { when: "dialog" }),
        key("s", "Search too", "search", { when: (app_model) => true })]
    let program = { init: (a) => ({ open: true, modal: true, said: [] }, []), update: update_modal, view: view_modal, keys: keys }
    let session = drive(program, { size: (50, 12) })
    let pressed = session |> press("/") |> press("s") |> press("p") |> press("esc")
    assert_eq(model(pressed).said, ["pick", "close"])
    // closed, the page's keys work again
    assert_eq(model(press(pressed, "/")).said, ["pick", "close", "search"])
    // a dialog that is not modal lets them through, as before
    let open = drive(map_set(program, "init", (a) => ({ open: true, modal: false, said: [] }, [])), { size: (50, 12) })
    assert_eq(model(press(open, "/")).said, ["search"])
}

test "drag presses, moves cell by cell and releases" {
    fn update_drag(app_model, message) = if message.tag == "drag" => (map_set(app_model, "seen", app_model.seen + [message.at]), []) else => (app_model, [])
    let program = { init: (a) => ({ seen: [] }, []), update: update_drag,
        view: (app_model) => box({ key: "gutter", focusable: true, on_drag: "drag", on_click: "drag", height: 5 }, [text("g", "gutter")]),
        handles: ["drag"] }
    let session = drive(program, { size: (20, 6) })
    let dragged = drag(session, (1, 1), (4, 1))
    assert_eq(model(dragged).seen, [(1, 1), (2, 1), (3, 1), (4, 1)])
}

test "a key in one memo's panel lays out that panel, and the screen stays the frame" {
    fn panel(name, at) = memo(name, [at], () => box({ key: name + ":box", border: true, title: name, width: "fill" }, [list_view(name, ["one", "two", "three"], at)]))
    fn update_panels(app_model, message) = if message.tag == "move" => (map_set(app_model, "at", (app_model.at + message.arg) % 3), []) else => (app_model, [])
    let program = { init: (a) => ({ at: 0 }, []), update: update_panels,
        view: (app_model) => row([panel("left", app_model.at), panel("right", 0), box({ width: 12 }, [spinner("busy", { label: "load" })])]),
        keys: [key("j", "Next", "move:1"), key("k", "Previous", "move:-1")] }
    let session = drive(program, { size: (50, 7) })
    let moved = session |> press("j") |> press("j") |> press("k")
    assert_eq(model(moved).at, 1)
    // the right panel was laid out once and kept; the left each time
    assert(map_has_key(runtime_of(moved).memos, "right"))
    assert_eq(runtime_of(moved).memos.right.out, runtime_of(session).memos.right.out)
    // the spinner beside them still turns: the driver checks the screen against every frame
    let later = advance(moved, 400)
    assert(runtime_of(later).frames > runtime_of(moved).frames)
}

test "a list whose rows stay keeps them: a moved selection reads no row again" {
    let reads = cell(0)
    fn read_row(i) = {
        cell.update(reads, (n) => n + 1)
        "row " + to_string(i)
    }
    fn update_rows(app_model, message) = match message.tag {
        "move" => (map_set(app_model, "at", app_model.at + message.arg), []),
        "more" => (map_set(app_model, "rev", app_model.rev + 1), []),
        _ => (app_model, [])
    }
    let program = { init: (a) => ({ at: 0, rev: 0 }, []), update: update_rows,
        view: (app_model) => list_view("l", (), app_model.at, { count: 20, row: (i) => read_row(i) + (if app_model.rev > 0 && i == 0 => " new" else => ""), rows_key: app_model.rev }),
        keys: [key("j", "Next", "move:1"), key("k", "Previous", "move:-1"), key("r", "Reload", "more")] }
    let session = drive(program, { size: (30, 5) })
    let read_at_start = cell.get(reads)
    let moved = session |> press("j") |> press("j") |> press("k")
    assert_eq(model(moved).at, 1)
    assert_eq(cell.get(reads), read_at_start)
    assert(str.contains(screen_text(moved), "row 1"))
    // the rows say they changed: read again
    let reloaded = press(moved, "r")
    assert(cell.get(reads) > read_at_start)
    assert(str.contains(screen_text(reloaded), "row 0 new"))
    // scrolled past what was shown, only the new row is read
    let before_scroll = cell.get(reads)
    let scrolled = reloaded |> press("j") |> press("j") |> press("j") |> press("j") |> press("j")
    assert_eq(cell.get(reads) - before_scroll, 2)
    assert(str.contains(screen_text(scrolled), "row 6"))
}
