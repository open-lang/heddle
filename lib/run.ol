//! run — the real loop: a backend, the engine, the performers, restore.
//!
//! `run(program, opts)` chooses the mode, takes the terminal through the
//! backend, and loops: wait on the inbox (input and effect answers share
//! it) until the next timer, drain everything that arrived, run one turn,
//! write the frame, perform what the turn asked. It waits without a
//! timeout above one second, so an idle program wakes at most once a
//! second and writes nothing.
//!
//! **Restore is guaranteed.** The loop runs inside `attempt`, and the
//! backend's `leave` is called on every way out: a quit, `ctrl+c`, a
//! signal, a raise in `update` or `view`. The terminal is restored
//! first; then the error is printed. Below olang — a panic, a signal,
//! an exit from anywhere — olang's `tty` guard restores the terminal.
//!
//! `opts`: `backend` (default: the terminal, `tty_backend`, when stdin
//! and stdout are one; the line backend otherwise, which renders plain),
//! `args` (default `os.args()` without the script), `exit` (default
//! true: `os.exit` with the program's code; false answers the code),
//! `quiet` (do not print an error report), `perform_effect_request` (a stand-in for
//! lib/perform.ol's `perform_effect_request(req, inbox, handles) → handles`, so a test
//! can run the real loop without starting a process).

use lib.engine { new_runtime, boot_runtime, run_runtime_turn, drain_all_runtime_output, finish_runtime, next_runtime_due_time, auto_mode }
use lib.backend { line_backend, default_backend, detect_caps, choose_mode, program_args }
use lib.perform { perform_effect_request, cancel_request, run_editor, write_to_stream_input }
use lib.keys { remap_file }
use lib.replay { open_recording, append_recording_batch, close_recording }
use lib.render_cells { grid_text }

// The line backend's name: it draws no cells and takes no raw input.
let LINE_BACKEND_NAME = "line"

// The loop waits on the inbox no longer than this, so an idle program
// wakes once a second.
let LONGEST_WAIT_MS = 1000

// The most inbox items one turn takes; the rest wait for the next turn.
let INBOX_DRAIN_LIMIT = 5000

// The exit code of a program that refused to start, and of one that
// stopped with an error.
let REFUSED_EXIT_CODE = 2
let ERROR_EXIT_CODE = 70

fn backend_env_value(backend, name) = {
    let read_env = backend.env
    if read_env == () => () else => read_env(name)
}

/// Where a program's `keys.toml` lives: `HEDDLE_KEYS`, else
/// `$XDG_CONFIG_HOME/<name>/keys.toml`, else `~/.config/<name>/keys.toml`.
share fn keys_path(name, env) = {
    let explicit = env("HEDDLE_KEYS")
    if explicit != () && explicit != "" => return explicit
    let xdg = env("XDG_CONFIG_HOME")
    let base = if xdg != () && xdg != "" => xdg else => {
        let home = env("HOME")
        if home == () => "." else => fs.join([home, ".config"])
    }
    fs.join([base, name, "keys.toml"])
}

fn terminal_enter_options(mode, caps) = {
    raw: mode == "fullscreen" || mode == "inline" || mode == "a11y",
    alt_screen: mode == "fullscreen",
    mouse: mode == "fullscreen" && caps.mouse == true,
    paste: mode != "plain",
    focus_events: mode == "fullscreen",
    kitty: caps.kitty == true
}

fn write_lines_to_backend(backend, lines, raw) = {
    if len(lines) == 0 => return ()
    let line_end = if raw => "\r\n" else => "\n"
    (backend.write)(join(lines, line_end) + line_end)
}

fn text_with_raw_line_ends(output_text, raw) = if raw => str.replace(str.replace(output_text, "\r\n", "\n"), "\n", "\r\n") else => output_text

// The renderer's lines with the program's own output between them, in
// the order they were made: `emits` are `[(at, text)]`, each before
// `lines[at]` (or after the last).
fn write_lines_and_emits(backend, lines, emits, raw) = {
    if len(emits) == 0 => return write_lines_to_backend(backend, lines, raw)
    let write = backend.write
    let mut from = 0
    for emit in emits {
        let (at, emitted_text) = emit
        let upto = clamp(at, from, len(lines))
        write_lines_to_backend(backend, col.slice(lines, from, upto), raw)
        from = upto
        if emitted_text != "" => { write(text_with_raw_line_ends(emitted_text, raw)) }
    }
    write_lines_to_backend(backend, skip(lines, from), raw)
}

// Write what a turn produced and start what it asked for (`performer`
// is lib/perform.ol's `perform_effect_request`, or a test's stand-in).
fn flush_turn_to_backend(runtime_before, backend, inbox, handles_before, raw, performer) = {
    let drained = drain_all_runtime_output(runtime_before)
    let drained_runtime = drained.rt
    let out_bytes = drained.bytes
    let requests = drained.requests
    let cancels = drained.cancels
    if out_bytes != "" => { (backend.write)(out_bytes) }
    write_lines_and_emits(backend, drained.lines, drained.emits, raw)
    let mut handles = handles_before
    for id in cancels { handles = cancel_request(id, handles) }
    let mut runtime = drained_runtime
    for request in requests {
        let effect = request.fx
        let kind = effect.fx
        if kind == "editor" => {
            // the editor takes the terminal: leave, run, enter, repaint
            (backend.leave)()
            let edited = run_editor(show(effect.text), effect.opts ?? #{}, backend.foreground)
            let _e = (backend.enter)(runtime.enter_opts)
            let answer = match edited { Ok(edited_text) => { id: request.id, kind: "done", ok: true, value: edited_text }, Err(reason) => { id: request.id, kind: "done", ok: false, error: reason } }
            let _ = chan.send(inbox, { src: "fx", answer: answer })
        } else if kind == "suspend" => {
            let suspend_backend = backend.suspend
            (backend.leave)()
            if suspend_backend != () => { suspend_backend() } else => { let _k = os.exec(["kill", "-TSTP", to_string(os.pid())]) }
            let _e = (backend.enter)(runtime.enter_opts)
            let _ = chan.send(inbox, { src: "fx", answer: { id: 0, kind: "resumed" } })
        } else if kind == "write_stream" => { write_to_stream_input(handles, request) }
        else => { handles = performer(request, inbox, handles) }
    }
    (runtime, handles)
}

fn drain_inbox_items(inbox, first_item) = {
    let mut items = [first_item]
    let mut going = true
    while going && len(items) < INBOX_DRAIN_LIMIT {
        match chan.try_recv(inbox) {
            Ok(()) => { going = false },
            Ok(item) => { items = items + [item] },
            Err(reason) => { going = false }
        }
    }
    items
}

fn run_event_loop(runtime_before, backend, inbox, recording, raw, performer) = {
    let start_time = (backend.now)()
    let mut runtime = boot_runtime(map_set(runtime_before, "now", start_time))
    if runtime.refused != () => return (runtime, REFUSED_EXIT_CODE)
    let mut handles = #{}
    let (booted_runtime, booted_handles) = flush_turn_to_backend(runtime, backend, inbox, handles, raw, performer)
    runtime = booted_runtime
    handles = booted_handles
    loop {
        if runtime.quit != () => break
        let now = (backend.now)()
        let due = next_runtime_due_time(runtime)
        let wait_ms = if due == () => LONGEST_WAIT_MS else => clamp(due - now, 0, LONGEST_WAIT_MS)
        let received = chan.recv_timeout(inbox, { timeout_ms: wait_ms })
        let mut items = match received { Ok(item) => drain_inbox_items(inbox, item), Err(reason) => [] }
        let turn_time = (backend.now)()
        let (cols, rows) = (backend.size)()
        if (cols, rows) != runtime.size => { items = items + [{ src: "input", event: { type: "resize", cols: cols, rows: rows } }] }
        items = items + [{ src: "tick", now: turn_time }]
        append_recording_batch(recording, turn_time, items)
        runtime = run_runtime_turn(runtime, items)
        let (turned_runtime, turned_handles) = flush_turn_to_backend(runtime, backend, inbox, handles, raw, performer)
        runtime = turned_runtime
        handles = turned_handles
    }
    // the program is ending: stop what is still running
    for (request_id, handle) in entries(handles) { handles = cancel_request(request_id, handles) }
    (runtime, runtime.quit)
}

/// Run `program` in the terminal (see the module notes). Answers the
/// exit code when `opts.exit` is false; otherwise exits with it.
share fn run(program, opts = #{}) = {
    let backend = opts.backend ?? default_backend()
    let env_value = (name) => backend_env_value(backend, name)
    let args = opts.args ?? skip(os.args(), 1)
    let is_tty = backend.is_tty == true
    let wanted = choose_mode(program.mode, env_value, args, is_tty)
    // the line backend draws no cells: full-screen and inline need a TTY backend
    let cells_ok = backend.name != LINE_BACKEND_NAME
    let mode_before_auto = if !cells_ok && (wanted == "fullscreen" || wanted == "inline" || wanted == "auto") => "plain" else => wanted
    let mode = if mode_before_auto == "auto" => auto_mode(program, (backend.size)(), program_args(args)) else => mode_before_auto
    let final_backend = if mode == "a11y" && backend.name == LINE_BACKEND_NAME => line_backend(true) else => backend
    let basic_caps = detect_caps(env_value, is_tty && cells_ok, ())
    let name = program.name ?? "heddle-app"
    let keys_file = keys_path(name, env_value)
    let base_keys = program.keys ?? []
    let (keys, keys_problems) = match remap_file(base_keys, keys_file) { Ok(remapped) => (remapped, []), Err(problems) => (base_keys, problems) }
    let enter_opts = terminal_enter_options(mode, basic_caps)
    let entered = (final_backend.enter)(enter_opts)
    let raw = enter_opts.raw == true && final_backend.name != LINE_BACKEND_NAME
    let terminal_caps = if cells_ok && is_tty => detect_caps(env_value, true, final_backend.query) else => basic_caps
    let size = (final_backend.size)()
    let runtime_before_boot = map_set(new_runtime(program, { size: size, mode: mode, caps: terminal_caps, args: program_args(args), keys: keys, keys_problems: keys_problems }), "enter_opts", enter_opts)
    let recording_path = env_value("HEDDLE_RECORD")
    let recording = if recording_path == () || recording_path == "" => () else => open_recording(recording_path, { program: name, module: program.module, size: [size[0], size[1]], mode: mode, caps: terminal_caps, args: program_args(args), clock: (final_backend.now)() })
    let inbox = chan.new()
    (final_backend.listen)(inbox)
    let performer = opts.perform ?? perform_effect_request
    let result = attempt(() => run_event_loop(runtime_before_boot, final_backend, inbox, recording, raw, performer))
    // restore first, whatever happened
    let mut code = 0
    let mut report = ()
    match result {
        Ok(pair) => {
            let (ended_runtime, quit_code) = pair
            let (finished_runtime, bytes, final_lines) = finish_runtime(ended_runtime)
            if bytes != "" => { (final_backend.write)(bytes) }
            write_lines_to_backend(final_backend, final_lines, raw)
            (final_backend.leave)()
            for emitted_text in finished_runtime.emit_after ?? [] { print(emitted_text) }
            if len(finished_runtime.emit_after ?? []) > 0 => { os.flush() }
            for line in finished_runtime.result_lines ?? [] { println(line) }
            if ended_runtime.refused != () => { report = "heddle: " + name + " refused to start:\n  - " + join(ended_runtime.refused, "\n  - ") }
            code = quit_code ?? 0
            close_recording(recording, code, if finished_runtime.grid == () => "" else => grid_text(finished_runtime.grid), ())
        },
        Err(reason) => {
            (final_backend.leave)()
            report = "heddle: " + name + " stopped with an error:\n" + reason
            code = ERROR_EXIT_CODE
            close_recording(recording, code, "", reason)
        }
    }
    if entered != () && is_err(entered) && report == () => { report = "heddle: could not take the terminal: " + show(entered) }
    if report != () && opts.quiet != true => { println(report) }
    if opts.exit == false => code else => os.exit(code)
}
