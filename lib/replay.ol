//! replay — record a session and play it back exactly.
//!
//! With `HEDDLE_RECORD=session.hdl` the loop (lib/run.ol) writes every
//! turn's batch — input events, resizes, effect answers, clock readings —
//! to a file, one JSON object a line:
//!
//!   {"heddle":1, "program":…, "size":[w,h], "mode":…, "caps":{…}, "args":[…], "clock":t0}
//!   {"t": ms, "batch": [item, …]}          one per turn
//!   {"end": code, "screen": text, "error": text | null}
//!
//! An effect answer's value is kept as olang source (`meta.lit`), so a
//! task's list, map, or Result comes back as it was. The engine is
//! deterministic given its batches, so `replay_file` — which feeds the
//! same batches to the same engine, headless — reaches the same model and
//! the same screen. `replay_test_source` turns a recording into a test
//! file: it fails while the recorded session still raises, and pins the
//! final screen otherwise.

use lib.engine { new_runtime, boot_runtime, run_runtime_turn, drain_runtime_output }
use lib.test { drive, screen_text, driver_of }
use lib.vt as emulator { feed_terminal_emulator, resize_terminal_emulator }
use lib.message { refuse }

// The number a recording's header carries under `heddle`.
let RECORDING_FORMAT_VERSION = 1

// The size replayed at when a recording's header names none.
let DEFAULT_TERMINAL_SIZE = (80, 24)

fn value_to_plain_data(value) = {
    let type_name = typeof(value)
    if type_name == "Object" || type_name == "JsonObject" || type_name == "Map" => {
        let mut plain = #{}
        for (key, item) in entries(value) { plain = map_set(plain, key, value_to_plain_data(item)) }
        plain
    } else if type_name == "List" => map(value, (item) => value_to_plain_data(item))
    else if type_name == "Tuple" => value
    else if type_name == "Function" => "<function>"
    else => value
}

fn value_to_source_text(value) = match attempt(() => meta.lit(value_to_plain_data(value))) { Ok(source) => source, Err(reason) => meta.lit(show(value)) }

fn value_from_source_text(source) = match meta.eval(source) { Ok(value) => value, Err(reason) => source }

// A batch item as JSON-able data: an answer's value as source text.
fn batch_item_to_recorded(item) = {
    if item.src != "fx" => value_to_plain_data(item) else => {
        let answer = item.answer
        let answer_with_source = if map_has_key(answer, "value") => map_set(map_remove(answer, "value"), "value_lit", value_to_source_text(answer.value)) else => answer
        { src: "fx", answer: value_to_plain_data(answer_with_source) }
    }
}

fn batch_item_from_recorded(recorded) = {
    let item = value_to_plain_data(recorded)
    if item.src != "fx" => recorded_event_as_read(item) else => {
        let answer = item.answer
        let answer_with_value = if answer.value_lit != () => map_set(map_remove(answer, "value_lit"), "value", value_from_source_text(answer.value_lit)) else => answer
        { src: "fx", answer: answer_with_value }
    }
}

// JSON has no tuples: a resize's numbers come back as numbers already.
fn recorded_event_as_read(item) = item

fn recording_json_line(value) = match json.stringify(value) { Ok(json_text) => json_text + "\n", Err(reason) => "" }

/// Start a recording at `path`: the header line. Answers the path, or
/// `()` when the file cannot be written (a recording never stops a run).
share fn open_recording(path, header) = {
    match fs.write_file(path, recording_json_line(value_to_plain_data(map_set(header, "heddle", RECORDING_FORMAT_VERSION)))) {
        Ok(written) => path,
        Err(reason) => ()
    }
}

/// Append one turn's batch, read at clock `clock_reading`.
share fn append_recording_batch(recording_path, clock_reading, items) = {
    if recording_path == () || len(items) == 0 => return ()
    let _ = fs.append_file(recording_path, recording_json_line({ t: clock_reading, batch: map(items, (item) => batch_item_to_recorded(item)) }))
    ()
}

/// Close a recording: the exit code, the last screen, the error if any.
share fn close_recording(recording_path, code, screen, error_text) = {
    if recording_path == () => return ()
    let _ = fs.append_file(recording_path, recording_json_line({ end: code, screen: screen, error: error_text }))
    ()
}

/// A recording read back: `#{ header, turns: [#{ t, batch }], end }`.
share fn read_recording(path) = {
    let text_ = match fs.read_file(path) { Ok(contents) => contents, Err(reason) => { refuse("heddle: cannot read the recording " + path + ": " + show(reason)); "" } }
    let rows = filter(str.split(text_, "\n"), (line) => str.trim(line) != "")
    if len(rows) == 0 => { refuse("heddle: " + path + " is empty, not a recording"); return () }
    let header = value_to_plain_data(unwrap(json.parse(rows[0])))
    if header.heddle == () => { refuse("heddle: " + path + " is not a Heddle recording"); return () }
    let mut turns = []
    let mut end_ = ()
    for row in skip(rows, 1) {
        let entry = value_to_plain_data(unwrap(json.parse(row)))
        if map_has_key(entry, "batch") => { turns = turns + [{ t: entry.t, batch: map(entry.batch, (item) => batch_item_from_recorded(item)) }] }
        else if map_has_key(entry, "end") => { end_ = entry }
    }
    { header: header, turns: turns, end: end_ }
}

fn recorded_terminal_size(header) = {
    let size = header.size
    if size == () => DEFAULT_TERMINAL_SIZE else => (size[0], size[1])
}

/// Replay a recording of `program` headless: the driver's state after the
/// last recorded turn (read it with lib/test.ol's readers). The same
/// engine gets the same batches, so it reaches the same model and screen.
share fn replay(program, recording) = {
    let header = recording.header
    let driver = drive(program, { size: recorded_terminal_size(header), mode: header.mode ?? "fullscreen", caps: header.caps ?? #{}, args: header.args ?? [], clock: header.clock ?? 0, settle: false })
    let mut state = driver.state
    for turn in recording.turns {
        let items = turn.batch
        // the terminal the session ran in was resized with it
        for item in items {
            let event = item.event
            if item.src == "input" && event.type == "resize" => {
                state = map_set(state, "vt", resize_terminal_emulator(state.vt, event.cols, event.rows))
            }
        }
        let runtime = run_runtime_turn(state.rt, items)
        let (runtime_drained, bytes, requests, cancels, lines) = drain_runtime_output(runtime)
        state = map_set(state, "rt", runtime_drained)
        if bytes != "" => { state = map_set(state, "vt", feed_terminal_emulator(state.vt, bytes)) }
        if len(lines) > 0 => { state = map_set(state, "lines", state.lines + lines) }
        state = map_set(state, "clock", turn.t ?? state.clock)
    }
    driver_of(state)
}


/// `replay` from a file.
share fn replay_file(program, path) = replay(program, read_recording(path))

/// Does replaying `path` reach the screen it recorded? `Ok(screen)` or
/// `Err(why)`: the first difference, or the raise the replay met.
share fn verify_recording(program, path) = {
    let recording = read_recording(path)
    let recorded_end = recording.end
    match attempt(() => screen_text(replay(program, recording))) {
        Err(reason) => Err("the replay raised: " + reason),
        Ok(screen) => {
            if recorded_end.screen == () => Ok(screen)
            else if recorded_end.screen == screen => Ok(screen)
            else => Err("the replay's screen differs from the recorded one:\n── recorded ──\n" + recorded_end.screen + "\n── replayed ──\n" + screen)
        }
    }
}

/// An olang test file for a recording: `module` is the `use` path of the
/// module sharing the program as `name` (e.g. `"examples.counter.app"`,
/// `"PROGRAM"`). When the session ended in a raise, the test fails until
/// the replay no longer raises; otherwise it pins the final screen.
share fn replay_test_source(path, module, name = "PROGRAM", heddle = "lib") = {
    let recording = read_recording(path)
    let recorded_end = recording.end
    let recorded_error = recorded_end.error
    let file_name = fs.basename(path)
    let test_header = "// A test made by `heddle replay --test " + path + "`.\nuse " + module + " { " + name + " }\nuse " + heddle + ".replay { replay_file }\nuse " + heddle + ".test { screen_text }\n\n"
    if recorded_error != () => test_header + "test \"the session " + file_name + " replays without the error it recorded\" {\n    // recorded: " + str.replace(show(recorded_error), "\n", " ") + "\n    let r = attempt(() => screen_text(replay_file(" + name + ", " + meta.lit(path) + ")))\n    assert(is_ok(r), \"the recorded failure still happens: \" + show(r))\n}\n"
    else => test_header + "test \"the session " + file_name + " replays to the screen it recorded\" {\n    let s = replay_file(" + name + ", " + meta.lit(path) + ")\n    // the screen when it was recorded; change it to what should show\n    assert_eq(screen_text(s), " + meta.lit(if recorded_end == () => "" else => recorded_end.screen ?? "") + ")\n}\n"
}
