//! test — drive a program headless, stub its effects, snapshot, fuzz, sweep.
//!
//! `drive(program, opts)` runs the real runtime (lib/engine.ol) against
//! a headless terminal: the bytes of every frame are fed to an emulator
//! (lib/vt.ol), and what the emulator shows must be what was painted, so
//! a test reads the screen a person would see. The clock is controlled:
//! it moves only when a test says `advance(ms)`.
//!
//!   drive(P, #{ size: (80, 24), effects: #{ tag: answer }, clock: 0,
//!               mode: "fullscreen", caps: #{…}, args: […] })
//!
//! Inputs (each answers the next state; pipe them):
//! `press(driver, chord)`, `type(driver, text)`, `paste(driver, text)`,
//! `click(driver, target)`, `right_click(driver, target)`,
//! `hover(driver, target)`, `drag(driver, from, to)`,
//! `wheel(driver, target, dir)`,
//! `resize(driver, width, height)`, `advance(driver, ms)`,
//! `settle(driver)`, `send(driver, msg)`. Reading back:
//! `screen_text(driver)` (or `driver.text()`), `cells(driver)`,
//! `find(driver, text)`, `focused(driver)` (or `driver.focused()`),
//! `node(driver, key)`, `model(driver)`, `lines(driver)`,
//! `performed(driver)`, `emitted(driver)`.
//!
//! **Effects are stubbed by tag.** `effects` maps a tag to its answer:
//! `Ok(v)` or `Err(e)`; a list of answers, used in turn; a function of
//! the effect answering one; `"pending"` (never answers — for testing a
//! spinner or a cancel); or `#{ after: ms, answer }` (answers when the
//! clock reaches it). A `cmd` with `stream: true` takes `Ok([lines])`.
//! Answers are delivered by `settle()`, which runs until nothing is
//! pending; an effect no stub answers fails the test there, by name. No
//! test starts a process or touches the network.

use lib.engine { new_runtime, boot_runtime, run_runtime_turn, drain_all_runtime_output, finish_runtime, boot_problems }
use lib.render_cells { grid_text, grid_style_text, grid_row_text }
use lib.vt as emulator { new_terminal_emulator, feed_terminal_emulator, emulator_screen_grid, resize_terminal_emulator }
use lib.view { find_key, prop, role_of, key_of }
use lib.layout { placement, focus_order }
use lib.message { refuse, message_of, is_record_value }
use lib.keys { is_printable_chord }
use lib.text { text_width as lib_text_width }
use lib.theme { painted_colors, style_with_painted_colors, style_attrs, style_bg }

// The terminal a driver starts with when `opts` names no size or caps.
let DEFAULT_TERMINAL_SIZE = (80, 24)
let DEFAULT_CAPS = { depth: "256", unicode: true, sync: false, bg: "dark", osc52: true }

// A stub that never answers, and what the stubs answer for one.
let PENDING = "pending"

// `settle` gives up after this many rounds of answers and timers.
let SETTLE_ROUND_LIMIT = 10000

// ── the driver's state ───────────────────────────────────────────────

fn driver_with_readers(state) = {
    { state: state,
      text: () => driver_screen_text(state),
      focused: () => state.rt.focus,
      node: (key) => find_key(state.rt.tree, key),
      model: () => state.rt.model,
      find: (wanted_text) => find_text_on_screen(state, wanted_text),
      lines: () => state.lines }
}

/// A driver's state from its plain data (what `replay` builds).
share fn driver_of(state) = driver_with_readers(state)

/// Whether `value` is a driver (`drive`'s record: its state and its readers)
/// rather than a model, which may be a record too.
share fn is_test_driver(value) = typeof(value) == "Object" && typeof(value.text) == "Function" && value.state != ()

fn driver_state_of(driver_or_state) = if is_test_driver(driver_or_state) => driver_or_state.state else => driver_or_state

fn driver_screen_grid(state) = emulator_screen_grid(state.vt)

fn driver_screen_text(state) = {
    let mode = state.rt.mode
    if mode == "plain" || mode == "a11y" => join(state.lines, "\n") else => grid_text(driver_screen_grid(state))
}

fn find_text_on_screen(state, wanted_text) = {
    let grid = driver_screen_grid(state)
    for y in 0..grid.h {
        let line = grid_row_text(grid, y)
        let at = str.index_of(line, wanted_text)
        if at != () => {
            // a column is a display column: measure the text before it
            let before = str.substring(line, 0, at)
            let mut x = 0
            for grapheme in str.graphemes(before) { x = x + (if grapheme == "" => 0 else => lib_text_width(grapheme)) }
            return (x, y)
        }
    }
    ()
}


// Compare the emulated screen with the painted grid, row by row.
fn verify_screen_matches_frame(state) = {
    let runtime = state.rt
    let mode = runtime.mode
    if mode != "fullscreen" && mode != "inline" => return ()
    // an inline region starts at the emulator's top row until it scrolls
    if mode == "inline" && state.vt.scrolled > 0 => return ()
    let painted = runtime.grid
    if painted == () => return ()
    let shown = driver_screen_grid(state)
    let shown_glyph_rows = shown.ch
    let shown_style_rows = shown.st
    let paint = painted_colors(runtime.tctx)
    for y in 0..min(painted.h, shown.h) {
        let styles_agree = painted.st[y] == shown_style_rows[y] || (paint != () && is_painted_row_shown(painted.ch[y], painted.st[y], shown_style_rows[y], paint))
        if painted.ch[y] != shown_glyph_rows[y] || !styles_agree => {
            refuse("heddle.test: the terminal shows something other than the frame at row " + to_string(y) + " (a diff bug):\n  painted:  " + grid_row_text(painted, y) + "\n  terminal: " + grid_row_text(shown, y))
        }
    }
    ()
}

// With a theme that paints its colours, a cell the grid leaves at the
// terminal's own shows them; a plain blank an erase made shows the
// painted background, and its foreground draws nothing.
fn is_painted_row_shown(glyphs, styles, shown_styles, paint) = {
    for x in 0..len(styles) {
        let expected = style_with_painted_colors(styles[x], paint)
        let shown_style = shown_styles[x]
        let is_plain_blank = glyphs[x] == " " && style_attrs(expected) == 0
        if shown_style != expected && !(is_plain_blank && style_attrs(shown_style) == 0 && style_bg(shown_style) == style_bg(expected)) => return false
    }
    true
}

// ── stubs ────────────────────────────────────────────────────────────

fn stub_result_to_answer(effect, result) = {
    let kind = effect.fx
    match result {
        Ok(value) => if kind == "cmd" => { kind: "done", ok: true, value: value, stdout: if typeof(value) == "String" => value else => show(value), stderr: "", code: 0 } else => { kind: "done", ok: true, value: value },
        Err(reason) => if kind == "cmd" => { kind: "done", ok: false, error: show(reason), stdout: "", stderr: show(reason), code: 1 } else => { kind: "done", ok: false, error: show(reason) }
    }
}

fn is_result_value(value) = typeof(value) == "Result"

// The answers a stub gives an effect: a list of `#{ due, answer }`, or
// "pending", or () when no stub answers it.
fn stub_answers_for_effect(state, effect, id) = {
    let tag = effect.tag
    let stubs = state.stubs
    if tag == "heddle.watch" => return (PENDING, state)
    // a copy through the platform's copier: answered as done unless stubbed
    if effect.fx == "clipboard" && (tag == () || !map_has_key(stubs, tag)) => return ([{ due: state.clock, answer: { id: id, kind: "done", ok: true, value: "test" } }], state)
    if !map_has_key(stubs, tag) => return (if state.default_pending == true => PENDING else => (), state)
    let stub = map_get(stubs, tag)
    // a list is used in turn
    let (chosen, state_after) = if typeof(stub) == "List" => {
        if len(stub) == 0 => ((), state) else => (stub[0], map_set(state, "stubs", map_set(stubs, tag, skip(stub, 1))))
    } else => (stub, state)
    let given = if typeof(chosen) == "Function" => chosen(effect) else => chosen
    if given == () => return ((), state_after)
    if given == PENDING => return (PENDING, state_after)
    let now = state_after.clock
    let (due, result) = if is_record_value(given) && given.after != () => (now + given.after, given.answer) else => (now, given)
    let stream = effect.fx == "cmd" && (effect.opts ?? #{}).stream == true
    let answers = if stream => match result {
        Ok(lines) => {
            let stream_lines = if typeof(lines) == "List" => lines else => str.split(str.trim_end(show(lines)), "\n")
            map(stream_lines, (line) => { due: due, answer: { id: id, kind: "line", line: show(line) } }) + [{ due: due, answer: map_set(stub_result_to_answer(effect, Ok("")), "id", id) }]
        },
        Err(reason) => [{ due: due, answer: map_set(stub_result_to_answer(effect, Err(reason)), "id", id) }]
    } else => [{ due: due, answer: map_set(stub_result_to_answer(effect, if is_result_value(result) => result else => Ok(result)), "id", id) }]
    (answers, state_after)
}

fn answer_requests_from_stubs(state_before, requests) = {
    let mut state = state_before
    for request in requests {
        let effect = request.fx
        let id = request.id
        // text for a stream's input: nothing answers it (`stream_writes` reads it)
        if effect.fx == "write_stream" => continue
        if effect.fx == "suspend" => {
            state = map_set(state, "scheduled", state.scheduled + [{ due: state.clock, answer: { id: 0, kind: "resumed" } }])
            continue
        }
        let (answers, state_after) = stub_answers_for_effect(state, effect, id)
        state = state_after
        if answers == PENDING => { state = map_set(state, "pending_ok", state.pending_ok + [id]) }
        else if answers == () => { state = map_set(state, "unanswered", state.unanswered + [{ id: id, fx: effect }]) }
        else => { state = map_set(state, "scheduled", state.scheduled + answers) }
    }
    state
}

// Take what a turn produced: bytes to the emulator, requests to the stubs.
fn absorb_turn_output(state_before) = {
    let drained = drain_all_runtime_output(state_before.rt)
    let out_bytes = drained.bytes
    let requests = drained.requests
    let lines = drained.lines
    let mut state = #{ ...state_before, "rt": drained.rt, "performed": state_before.performed + drained.asked }
    let emits = drained.emits
    if len(emits) > 0 => { state = map_set(state, "emitted", state.emitted + join(map(emits, (emit) => emit[1]), "")) }
    if out_bytes != "" => {
        state = map_set(map_set(state, "vt", feed_terminal_emulator(state.vt, out_bytes)), "written", state.written + str.length(out_bytes))
    }
    if len(lines) > 0 => { state = map_set(state, "lines", state.lines + lines) }
    state = answer_requests_from_stubs(state, requests)
    verify_screen_matches_frame(state)
    state
}

fn run_driver_turn(state, items) = absorb_turn_output(map_set(state, "rt", run_runtime_turn(state.rt, items)))

// ── starting ─────────────────────────────────────────────────────────

/// The problems that stop `program` from starting (duplicate arms, key
/// conflicts, unhandled messages, mouse-only actions): empty when sound.
share fn boot_check(program, opts = #{}) = {
    let runtime = boot_runtime(new_runtime(program, { size: opts.size ?? DEFAULT_TERMINAL_SIZE, args: opts.args ?? [] }))
    let refused = runtime.refused
    refused ?? []
}

/// Run `program` headless (see the module notes for `opts`) and settle
/// its first effects: the driver's state.
share fn drive(program, opts = #{}) = {
    let (width, height) = opts.size ?? DEFAULT_TERMINAL_SIZE
    let clock = opts.clock ?? 0
    let mode = opts.mode ?? "fullscreen"
    let caps = map_merge(DEFAULT_CAPS, opts.caps ?? #{})
    let runtime = new_runtime(program, { size: (width, height), mode: mode, caps: caps, now: clock, args: opts.args ?? [], keys: opts.keys })
    let booted = boot_runtime(if opts.keys == () => map_set(runtime, "keys", runtime.keys) else => runtime)
    if booted.refused != () => { refuse("heddle: the program refused to start:\n  - " + join(booted.refused, "\n  - ")); return () }
    let state = { rt: booted, vt: new_terminal_emulator(width, height), stubs: opts.effects ?? #{}, clock: clock, scheduled: [],
        unanswered: [], pending_ok: [], performed: [], emitted: "", written: 0, lines: [], auto_settle: opts.auto_settle == true,
        default_pending: opts.default_effect == PENDING }
    let state_after_boot = absorb_turn_output(state)
    driver_with_readers(if opts.settle == false => state_after_boot else => settle_driver_state(state_after_boot))
}

// ── inputs ───────────────────────────────────────────────────────────

fn settle_after_input(state) = if state.auto_settle => settle_driver_state(state) else => state

fn send_input_event(driver, event) = driver_with_readers(settle_after_input(run_driver_turn(driver_state_of(driver), [{ src: "input", event: event }])))

/// Press a chord (`"j"`, `"ctrl+d"`, `"enter"`), or each chord of a
/// sequence (`"g g"`).
share fn press(driver, chord) = {
    let mut current = driver
    for one_chord in str.split(chord, " ") { if one_chord != "" => { current = send_input_event(current, { type: "key", key: one_chord }) } }
    current
}

/// Type `text` a key at a time (each grapheme a key; a space is `space`).
share fn type(driver, text_) = {
    let mut current = driver
    for grapheme in str.graphemes(text_) { current = send_input_event(current, { type: "key", key: if grapheme == " " => "space" else if grapheme == "\n" => "enter" else => grapheme }) }
    current
}

/// Paste `text` (one bracketed paste).
share fn paste(driver, text_) = send_input_event(driver, { type: "paste", text: text_ })

fn click_target_position(driver, target) = {
    let state = driver_state_of(driver)
    if typeof(target) == "Tuple" => target
    else => {
        let runtime = state.rt
        let placed = if runtime.frame == () => () else => placement(runtime.frame, target)
        if placed != () => {
            let (visible_x, visible_y, visible_width, visible_height) = placed.vis
            (visible_x + visible_width / 2, visible_y + visible_height / 2)
        } else => {
            let at = find_text_on_screen(state, show(target))
            if at == () => { refuse("heddle.test: nothing to click: no node \"" + show(target) + "\" and no such text on screen"); () } else => at
        }
    }
}

/// Click `target`: a node key, text on the screen, or `(x, y)`.
share fn click(driver, target) = {
    let (x, y) = click_target_position(driver, target)
    send_input_event(driver, { type: "mouse", action: "press", button: "left", x: x, y: y })
}

/// Right-click `target`: a node key, text on the screen, or `(x, y)`.
share fn right_click(driver, target) = {
    let (x, y) = click_target_position(driver, target)
    send_input_event(driver, { type: "mouse", action: "press", button: "right", x: x, y: y })
}

/// Move the pointer over `target`, no button down: a node key, text on
/// the screen, or `(x, y)`.
share fn hover(driver, target) = {
    let (x, y) = click_target_position(driver, target)
    send_input_event(driver, { type: "mouse", action: "move", button: (), x: x, y: y })
}

/// Drag with the left button from `from` to `to` (each a node key, text
/// on the screen, or `(x, y)`): pressed at `from`, moved through every
/// cell between in a straight line, released at `to`.
share fn drag(driver, from, to) = {
    let (from_x, from_y) = click_target_position(driver, from)
    let (to_x, to_y) = click_target_position(driver, to)
    let steps = max(abs(to_x - from_x), abs(to_y - from_y))
    let mut dragged = send_input_event(driver, { type: "mouse", action: "press", button: "left", x: from_x, y: from_y })
    for step in 1..(steps + 1) {
        let x = from_x + (to_x - from_x) * step / steps
        let y = from_y + (to_y - from_y) * step / steps
        dragged = send_input_event(dragged, { type: "mouse", action: "drag", button: "left", x: x, y: y })
    }
    send_input_event(dragged, { type: "mouse", action: "release", button: "left", x: to_x, y: to_y })
}

/// Turn the mouse wheel over `target`, `dir` `"up"` or `"down"`.
share fn wheel(driver, target, dir = "down") = {
    let (x, y) = click_target_position(driver, target)
    send_input_event(driver, { type: "mouse", action: "wheel", button: dir, x: x, y: y })
}

/// Resize the terminal to `width × height`.
share fn resize(driver, width, height) = {
    let state = driver_state_of(driver)
    let resized = map_set(state, "vt", resize_terminal_emulator(state.vt, width, height))
    driver_with_readers(settle_after_input(run_driver_turn(resized, [{ src: "input", event: { type: "resize", cols: width, rows: height } }])))
}

/// Deliver `msg` (`"tag:arg"`, a map, a `msg`) to `update` directly.
share fn send(driver, message_or_tag) = {
    let state = driver_state_of(driver)
    let runtime = state.rt
    let runtime_with_message = map_set(runtime, "queue", runtime.queue + [message_of(message_or_tag)])
    driver_with_readers(settle_after_input(run_driver_turn(map_set(state, "rt", runtime_with_message), [])))
}

// Deliver the answers due now, one a turn, as a real terminal's inbox
// would see a stream's lines arrive apart.
fn deliver_next_due_answer(state_before) = {
    let mut state = state_before
    let now = state.clock
    let scheduled = state.scheduled
    let ready = filter(scheduled, (scheduled_answer) => scheduled_answer.due <= now)
    if len(ready) == 0 => return (state, false)
    let next_answer = ready[0]
    let mut rest = []
    let mut taken = false
    for scheduled_answer in scheduled {
        if !taken && scheduled_answer == next_answer => { taken = true } else => { rest = rest + [scheduled_answer] }
    }
    state = map_set(state, "scheduled", rest)
    state = run_driver_turn(state, [{ src: "fx", answer: next_answer.answer }])
    (state, true)
}

fn settle_driver_state(state_before) = {
    let mut state = state_before
    let mut rounds = 0
    loop {
        let (state_after, delivered) = deliver_next_due_answer(state)
        state = state_after
        // timers due now fire without moving the clock
        let runtime = state.rt
        let due_now = len(filter(runtime.timers, (timer) => timer.due <= state.clock)) > 0
        if due_now => { state = run_driver_turn(state, [{ src: "tick", now: state.clock }]) }
        if !delivered && !due_now => break
        rounds = rounds + 1
        if rounds > SETTLE_ROUND_LIMIT => { refuse("heddle.test: settle did not settle after " + to_string(SETTLE_ROUND_LIMIT) + " rounds (an effect that answers by asking again?)"); break }
    }
    // an effect in flight that no stub answers fails the test, by name
    let inflight = map_values(state.rt.inflight)
    let waiting = filter(inflight, (in_flight) => contains(map(state.unanswered, (unanswered) => unanswered.id), in_flight.id))
    if len(waiting) > 0 => {
        let names = map(waiting, (in_flight) => {
            let effect = in_flight.fx
            "\"" + show(effect.tag) + "\" (" + effect.fx + (if effect.argv != () => " " + join(map(effect.argv, (argument) => show(argument)), " ") else => "") + ")"
        })
        refuse("heddle.test: unanswered effect " + join(names, ", ") + ": give drive an answer for it in effects, e.g. #{ \"" + show(first(waiting).fx.tag) + "\": Ok(\"…\") }, or \"pending\"")
    }
    state
}

/// Run until no message or answer is pending at the current clock:
/// stubbed answers delivered, timers due now fired. An effect no stub
/// answers fails here, by name.
share fn settle(driver) = driver_with_readers(settle_driver_state(driver_state_of(driver)))

/// Move the clock `ms` forward: timers, intervals, delayed answers, and
/// animation frames due by then happen, in order, then everything settles.
share fn advance(driver, ms) = {
    let mut state = driver_state_of(driver)
    let target = state.clock + ms
    loop {
        let runtime = state.rt
        let mut next = target
        for timer in runtime.timers { if timer.due < next => { next = timer.due } }
        for (id, sub) in entries(runtime.subs) { let sub_next = sub.next; if sub_next != () && sub_next < next => { next = sub_next } }
        let anim = runtime.anim_due
        if anim != () && anim < next => { next = anim }
        for scheduled_answer in state.scheduled { if scheduled_answer.due < next => { next = scheduled_answer.due } }
        let at = max(next, state.clock)
        state = map_set(state, "clock", at)
        state = run_driver_turn(state, [{ src: "tick", now: at }])
        state = settle_driver_state(state)
        if at >= target => break
    }
    driver_with_readers(state)
}

/// Answer the effect in flight under `tag` with `result` (`Ok`/`Err`) now.
share fn answer(driver, tag, result) = {
    let state = driver_state_of(driver)
    let found = filter(map_values(state.rt.inflight), (in_flight) => in_flight.tag == tag)
    if len(found) == 0 => { refuse("heddle.test: no effect \"" + tag + "\" is in flight to answer"); return driver }
    let in_flight = found[0]
    let effect_answer = map_set(stub_result_to_answer(in_flight.fx, result), "id", in_flight.id)
    driver_with_readers(run_driver_turn(state, [{ src: "fx", answer: effect_answer }]))
}

// ── streams ──────────────────────────────────────────────────────────
// A subscription's child (a `stream`), stubbed `"pending"`, is played by
// the test: its output lines sent one at a time, its end, and what the
// program wrote to its input read back.

fn running_stream_record(state, tag) = {
    let running = filter(map_values(state.rt.inflight), (in_flight) => show(in_flight.tag) == show(tag)
        && in_flight.fx.watch == () && (in_flight.fx.opts ?? #{}).stream == true)
    last(running)
}

/// The stream `tag` (a subscription's child) says `line`: the program
/// hears it as the child's output, then everything settles. A test plays
/// a recorded child this way (stub the stream's tag `"pending"`).
share fn stream_line(driver, tag, line) = {
    let state = driver_state_of(driver)
    let stream = running_stream_record(state, tag)
    if stream == () => { refuse("heddle.test: no stream \"" + show(tag) + "\" is running"); return driver }
    driver_with_readers(settle_driver_state(run_driver_turn(state, [{ src: "fx", answer: { id: stream.id, kind: "line", line: line } }])))
}

/// The stream `tag`'s child exits with `code` (a crash: not 0).
share fn stream_end(driver, tag, code = 0) = {
    let state = driver_state_of(driver)
    let stream = running_stream_record(state, tag)
    if stream == () => driver else => driver_with_readers(settle_driver_state(run_driver_turn(state, [{ src: "fx", answer: { id: stream.id, kind: "done", ok: code == 0, code: code, stdout: "", stderr: "",
        value: "", error: if code == 0 => () else => "exit " + to_string(code) } }])))
}

/// Whether the stream `tag` is running.
share fn stream_running(driver, tag) = running_stream_record(driver_state_of(driver), tag) != ()

/// Everything written to the stream `tag` so far (`write_stream`), in order.
share fn stream_writes(driver, tag) = map(filter(performed(driver), (effect) => effect.fx == "write_stream" && show(effect.tag) == show(tag)), (effect) => effect.text)

// ── reading back ─────────────────────────────────────────────────────

/// The screen as text (plain and accessible modes: the lines printed).
share fn screen_text(driver) = driver_screen_text(driver_state_of(driver))
/// The emulated screen as a grid: `#{ w, h, ch, st, cursor }`.
share fn cells(driver) = driver_screen_grid(driver_state_of(driver))
/// Where `text` first shows on screen, `(x, y)`, or `()`.
share fn find(driver, text_) = find_text_on_screen(driver_state_of(driver), text_)
/// The key of the focused node, or `()`.
share fn focused(driver) = driver_state_of(driver).rt.focus
/// The node with `key` in the current view, or `()`.
share fn node(driver, key) = find_key(driver_state_of(driver).rt.tree, key)
/// The program's model.
share fn model(driver) = driver_state_of(driver).rt.model
/// The lines printed by the plain or accessible renderer so far.
share fn lines(driver) = driver_state_of(driver).lines
/// Every effect the program asked for, in order: the asynchronous ones
/// and the rest (`focus`, `clipboard`, `emit`, `announce`, `quit`, …).
share fn performed(driver) = driver_state_of(driver).performed
/// What the program wrote to stdout with `emit`, as it reached it: raw in
/// plain mode, sanitised in the accessible stream, and in full-screen or
/// inline only after `finish` (held until the terminal is restored).
share fn emitted(driver) = driver_state_of(driver).emitted
/// The runtime's state (for what the readers above do not cover).
share fn runtime_of(driver) = driver_state_of(driver).rt
/// The exit code once the program quit, else `()`.
share fn exit_code(driver) = driver_state_of(driver).rt.quit
/// The cursor on screen, `(x, y)`, or `()` when hidden.
share fn cursor(driver) = driver_screen_grid(driver_state_of(driver)).cursor
/// What the program printed to stdout at exit (its `result`), after `finish`.
share fn result_lines(driver) = driver_state_of(driver).result ?? []
/// The clock, in ms.
share fn clock(driver) = driver_state_of(driver).clock
/// The number of bytes written to the terminal so far.
share fn bytes_written(driver) = driver_state_of(driver).written

/// The run ended the way the runtime ends it: the final lines of plain
/// output printed, an inline region left in the scrollback.
share fn finish(driver) = {
    let state = driver_state_of(driver)
    let (runtime, bytes, final_lines) = finish_runtime(state.rt)
    let finished = #{ ...state, "rt": runtime, "lines": state.lines + final_lines, "result": runtime.result_lines ?? [], "emitted": state.emitted + join(runtime.emit_after ?? [], "") }
    driver_with_readers(if bytes == "" => finished else => map_set(finished, "vt", feed_terminal_emulator(finished.vt, bytes)))
}

// ── snapshots ────────────────────────────────────────────────────────

/// Pin the screen's text (and with `#{ styles: true }` its styles) under
/// `__snapshots__/<name>.snap` beside the test file: the first run
/// writes it, later runs compare, and `HEDDLE_UPDATE_SNAPSHOTS=1`
/// accepts the new screen.
share fn snapshot(driver, name, opts = #{}) = {
    let state = driver_state_of(driver)
    let body = screen_text(driver)
    let styles = if opts.styles == true && state.rt.grid != () => "\n── styles ──\n" + grid_style_text(driver_screen_grid(state)) else => ""
    let update_wanted = match os.get_env("HEDDLE_UPDATE_SNAPSHOTS") { Ok(setting) => setting != "" && setting != "0", Err(reason) => false }
    if update_wanted => { os.set_env("OLANG_UPDATE_SNAPSHOTS", "1") }
    let outcome = testing.snapshot(name, body + styles)
    driver
}
