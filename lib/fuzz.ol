//! fuzz — random sessions from the program's own vocabulary, shrunk.
//!
//! `fuzz(program, #{ rounds, steps, seed, size, effects })` drives the
//! program through `rounds` random sessions of `steps` actions each,
//! drawn from what the program itself declares and what a terminal can
//! throw at it:
//!
//! - every chord in its key table, the runtime's keys, and typing;
//! - resizes, from 1×1 to 240×70;
//! - pastes of hostile text: wide characters, emoji sequences, combining
//!   marks, control and escape sequences, bidi overrides, 10,000
//!   characters at once;
//! - clicks and wheel turns anywhere;
//! - clock advances, which fire timers and intervals;
//! - answers to whatever effect is in flight, of every shape its kind can
//!   take — text of every sort, errors, timeouts.
//!
//! After each step it checks the frame's invariants (lib/invariants.ol)
//! and that the terminal shows what was painted; the first session's
//! input also runs through the real loop (lib/run.ol) against a headless
//! backend, with no effect performed, to check the terminal is taken and
//! given back exactly once whatever happened (`restore_problem`). A raise or a broken
//! invariant fails the run: the session is *shrunk* to the fewest steps
//! that still fail the same way, and the failure is reported with those
//! steps written as a test to paste. The sessions are generated from the
//! seed alone, so a failure reproduces exactly.

use lib.test { drive, press, paste, resize, advance, click, wheel, answer, runtime_of, driver_of }
use lib.run { run }
use lib.backend { headless_backend, headless_log }
use lib.keys { chord_vocabulary }
use lib.invariants { frame_invariants }
use lib.message { refuse }

// The generator: a linear congruential step. A pick reads the bits above
// the low sixteen, which repeat soonest.
let RANDOM_MULTIPLIER = 1103515245
let RANDOM_INCREMENT = 12345
let RANDOM_MODULUS = 2147483648
let RANDOM_LOW_BITS = 65536

// What an action does (its `do` field).
let DO_PRESS = "press"
let DO_PASTE = "paste"
let DO_RESIZE = "resize"
let DO_ADVANCE = "advance"
let DO_ANSWER = "answer"
let DO_CLICK = "click"
let DO_WHEEL = "wheel"

// An action is chosen by a draw below ACTION_DRAWS: a press below
// PRESS_BOUND, else a paste below PASTE_BOUND, and so on down the list;
// a wheel turn takes what is left.
let ACTION_DRAWS = 100
let PRESS_BOUND = 55
let PASTE_BOUND = 62
let RESIZE_BOUND = 70
let ADVANCE_BOUND = 78
let ANSWER_BOUND = 92
let CLICK_BOUND = 97

// The largest terminal a resize, a click or a wheel turn reaches.
let MAX_COLUMNS = 240
let MAX_ROWS = 70

// One paste in LONG_PASTE_ODDS is the long one.
let LONG_PASTE_ODDS = 12
let LONG_PASTE_PHRASE = "long paste 中文 "
let LONG_PASTE_REPEATS = 700

// The clock advances a session may make, and how many there are.
let CLOCK_ADVANCES_MS = [16, 80, 500, 1000, 5000]
let CLOCK_ADVANCE_CHOICES = 5

// An answer picks one of the effects in flight by a number below
// ANSWER_PICKS, and its shape is a draw below ANSWER_SHAPES: the shapes
// below FIRST_ANSWERING_SHAPE fail, TIMEOUT_SHAPE times out,
// SERVER_ERROR_SHAPE is an http 500 and LONG_ANSWER_SHAPE the long text
// (or nothing, from a task).
let ANSWER_PICKS = 7
let ANSWER_SHAPES = 10
let FIRST_ANSWERING_SHAPE = 2
let TIMEOUT_SHAPE = 2
let SERVER_ERROR_SHAPE = 3
let LONG_ANSWER_SHAPE = 9

// A size is `(width, height)`.
let SIZE_WIDTH = 0
let SIZE_HEIGHT = 1
let DEFAULT_SIZE = (80, 24)

// What `fuzz_report` runs when its options do not say.
let DEFAULT_ROUNDS = 20
let DEFAULT_STEPS = 30
let DEFAULT_SEED = 1
let DEFAULT_SHRINK_BUDGET = 150
// Each round's seed is the run's seed times this prime, plus the round.
let SEED_STRIDE = 7919

// The kind of a failure that was a raise.
let KIND_RAISE = "raise"

// A paste longer than this is written in the test to paste by its length.
let LONGEST_PASTE_WRITTEN_OUT = 200

// The runtime's keys and some typing, pressed in every program.
let ALWAYS_PRESSED_CHORDS = ["tab", "shift+tab", "enter", "esc", "space", "backspace", "delete", "left", "right", "up", "down", "home", "end", "pgup", "pgdown", "a", "Z", "中", "é", "👨‍👩‍👧"]

// ── a deterministic generator ────────────────────────────────────────

fn next_fuzz_random(state) = (state * RANDOM_MULTIPLIER + RANDOM_INCREMENT) % RANDOM_MODULUS
fn pick_fuzz_index(state, choices) = if choices <= 0 => 0 else => (state / RANDOM_LOW_BITS) % choices

let FUZZ_HOSTILE_TEXTS = [
    "中文字符宽度测试", "👨‍👩‍👧‍👦 🇺🇸 👍🏽 1️⃣", "e\u{301}\u{302}\u{303} Z\u{335}\u{321}a", "\u{1b}[2J\u{1b}[H\u{1b}]0;pwned\u{7}", "\u{202e}desrever\u{202c}",
    "tab\there\r\nnewline", "\u{0}\u{7}\u{8}\u{7f}\u{9b}", "", " ", "a", "ｆｕｌｌｗｉｄｔｈ", "🙂" ]

fn long_fuzz_paste_text(seed) = str.repeat(LONG_PASTE_PHRASE, LONG_PASTE_REPEATS)

// The text answers a text-producing effect may give.
let FUZZ_ANSWER_TEXTS = ["", "one line", "two\nlines\n", "中文\n👨‍👩‍👧\n", "\u{1b}[31mred\u{1b}[0m\n", "trailing   \n\n\n"]

fn fuzz_effect_answer(shape, kind) = {
    let draw = pick_fuzz_index(next_fuzz_random(shape), ANSWER_SHAPES)
    if draw < FIRST_ANSWERING_SHAPE => Err("boom")
    else if draw == TIMEOUT_SHAPE => Err("timed out after 1000ms")
    else if kind == "http" => Ok({ status: if draw == SERVER_ERROR_SHAPE => 500 else => 200, body: FUZZ_ANSWER_TEXTS[draw % len(FUZZ_ANSWER_TEXTS)], headers: #{} })
    else if kind == "write_file" => Ok(true)
    else if kind == "task" && draw == LONG_ANSWER_SHAPE => Ok(())
    else if draw == LONG_ANSWER_SHAPE => Ok(long_fuzz_paste_text(shape))
    else => Ok(FUZZ_ANSWER_TEXTS[draw % len(FUZZ_ANSWER_TEXTS)])
}

/// One random session of `step_count` actions from generator state `seed`,
/// drawn from the chords `vocabulary`.
share fn fuzz_actions(seed, step_count, vocabulary) = {
    let mut state = next_fuzz_random(seed + 1)
    let mut actions = []
    for i in 0..step_count {
        state = next_fuzz_random(state)
        let draw = pick_fuzz_index(state, ACTION_DRAWS)
        state = next_fuzz_random(state)
        let action = if draw < PRESS_BOUND => { do: DO_PRESS, chord: vocabulary[pick_fuzz_index(state, len(vocabulary))] }
            else if draw < PASTE_BOUND => { do: DO_PASTE, text: if pick_fuzz_index(state, LONG_PASTE_ODDS) == 0 => long_fuzz_paste_text(state) else => FUZZ_HOSTILE_TEXTS[pick_fuzz_index(state, len(FUZZ_HOSTILE_TEXTS))] }
            else if draw < RESIZE_BOUND => { do: DO_RESIZE, w: 1 + pick_fuzz_index(state, MAX_COLUMNS), h: 1 + pick_fuzz_index(next_fuzz_random(state), MAX_ROWS) }
            else if draw < ADVANCE_BOUND => { do: DO_ADVANCE, ms: CLOCK_ADVANCES_MS[pick_fuzz_index(state, CLOCK_ADVANCE_CHOICES)] }
            else if draw < ANSWER_BOUND => { do: DO_ANSWER, pick: pick_fuzz_index(state, ANSWER_PICKS), shape: state }
            else if draw < CLICK_BOUND => { do: DO_CLICK, x: pick_fuzz_index(state, MAX_COLUMNS), y: pick_fuzz_index(next_fuzz_random(state), MAX_ROWS) }
            else => { do: DO_WHEEL, x: pick_fuzz_index(state, MAX_COLUMNS), y: pick_fuzz_index(next_fuzz_random(state), MAX_ROWS), dir: if pick_fuzz_index(state, 2) == 0 => "up" else => "down" }
        actions = actions + [action]
    }
    actions
}

// ── applying a session ───────────────────────────────────────────────

fn fuzz_point_inside_screen(session, x, y) = {
    let (width, height) = runtime_of(session).size
    (min(x, max(0, width - 1)), min(y, max(0, height - 1)))
}

fn apply_fuzz_action(session, action) = {
    let kind = action.do
    if kind == DO_PRESS => press(session, action.chord)
    else if kind == DO_PASTE => paste(session, action.text)
    else if kind == DO_RESIZE => resize(session, action.w, action.h)
    else if kind == DO_ADVANCE => advance(session, action.ms)
    else if kind == DO_CLICK => click(session, fuzz_point_inside_screen(session, action.x, action.y))
    else if kind == DO_WHEEL => wheel(session, fuzz_point_inside_screen(session, action.x, action.y), action.dir)
    else if kind == DO_ANSWER => {
        let inflight = map_values(runtime_of(session).inflight)
        if len(inflight) == 0 => session else => {
            let ids = sort(map(inflight, (request) => request.id))
            let id = ids[action.pick % len(ids)]
            let request = filter(inflight, (q) => q.id == id)[0]
            answer(session, request.tag, fuzz_effect_answer(action.shape, request.fx.fx))
        }
    }
    else => session
}

fn fuzz_invariant_problems(session) = {
    let runtime = runtime_of(session)
    if runtime.quit != () || runtime.frame == () || runtime.grid == () => return []
    filter(frame_invariants(runtime.frame, runtime.grid, runtime.focus), (problem) => problem.kind != "clipped")
}

// Run a session: `()` when it holds, else `#{ at, kind, message }`.
fn run_fuzz_session(program, options, actions) = {
    let started = attempt(() => drive(program, map_merge(options, { default_effect: "pending" })))
    let started_session = match started { Ok(session) => session, Err(error) => return { at: 0, kind: KIND_RAISE, message: error } }
    let mut session = started_session
    for (index, action) in enumerate(actions) {
        let outcome = attempt(() => apply_fuzz_action(session, action))
        match outcome {
            Err(error) => return { at: index + 1, kind: KIND_RAISE, message: error },
            Ok(next_session) => { session = next_session }
        }
        if runtime_of(session).quit != () => return ()
        let problems = fuzz_invariant_problems(session)
        if len(problems) > 0 => return { at: index + 1, kind: problems[0].kind, message: problems[0].detail }
    }
    ()
}

// The input events of a session, for the real loop: keys, pastes,
// resizes, and the mouse; then a SIGTERM, so the loop always ends.
fn fuzz_actions_to_input_events(actions, size) = {
    let mut events = []
    for action in actions {
        let kind = action.do
        if kind == DO_PRESS => { for single_chord in str.split(action.chord, " ") { events = events + [{ type: "key", key: single_chord }] } }
        else if kind == DO_PASTE => { events = events + [{ type: "paste", text: action.text }] }
        else if kind == DO_RESIZE => { events = events + [{ type: "resize", cols: action.w, rows: action.h }] }
        else if kind == DO_CLICK => { events = events + [{ type: "mouse", action: "press", button: "left", x: min(action.x, size[SIZE_WIDTH] - 1), y: min(action.y, size[SIZE_HEIGHT] - 1) }] }
        else if kind == DO_WHEEL => { events = events + [{ type: "mouse", action: "wheel", button: action.dir, x: min(action.x, size[SIZE_WIDTH] - 1), y: min(action.y, size[SIZE_HEIGHT] - 1) }] }
    }
    events + [{ type: "signal", name: "term" }]
}

/// Run a session's input through the real loop (lib/run.ol) with a
/// headless backend and no effect performed: `()` when the terminal was
/// taken once and given back once, else what went wrong. The restore
/// guarantee, checked on whatever the session did.
share fn restore_problem(program, actions, size = DEFAULT_SIZE) = {
    let backend = headless_backend(size[SIZE_WIDTH], size[SIZE_HEIGHT], fuzz_actions_to_input_events(actions, size), #{ "TERM": "xterm-256color", "LANG": "C.UTF-8" })
    let program_with_mode = map_set(program, "mode", if program.mode == "inline" => "inline" else => "fullscreen")
    let outcome = attempt(() => run(program_with_mode, { backend: backend, exit: false, quiet: true, args: [], perform: (request, inbox, handles) => handles }))
    let log = headless_log(backend)
    if is_err(outcome) => "the loop itself raised: " + show(outcome)
    else if log.entered != 1 || log.left != 1 => "the terminal was taken " + to_string(log.entered) + " time(s) and given back " + to_string(log.left) + " time(s)"
    else => ()
}

// The shortest prefix-and-subset of `actions` still failing as `kind`.
fn shrink_failing_fuzz_actions(program, options, actions, kind, budget) = {
    let mut current = actions
    let mut tries = 0
    let mut chunk = max(1, len(current) / 2)
    while chunk >= 1 && tries < budget {
        let mut position = 0
        let mut removed = false
        while position < len(current) && tries < budget {
            let candidate = take(current, position) + skip(current, position + chunk)
            tries = tries + 1
            let failure = run_fuzz_session(program, options, candidate)
            if failure != () && failure.kind == kind => {
                current = take(candidate, failure.at)
                removed = true
            } else => { position = position + chunk }
        }
        if !removed => { chunk = chunk / 2 }
    }
    current
}

// What a terminal would act on if a report printed it raw: the C0 and C1
// controls (line breaks and tabs aside), DEL, and the bidi marks and overrides.
fn is_terminal_control(code) = (code < 0x20 && code != 0x09 && code != 0x0A) || (code >= 0x7F && code <= 0x9F) || code == 0x061C || code == 0x200E || code == 0x200F || (code >= 0x202A && code <= 0x202E) || (code >= 0x2066 && code <= 0x2069)

let HEX_DIGITS = "0123456789abcdef"

fn hex_of(number) = if number < 16 => HEX_DIGITS[number] else => hex_of(number / 16) + HEX_DIGITS[number % 16]

// `source` with each control character written as its `\u{…}` escape:
// inside a string literal it is the same text, and printing it does
// nothing to the terminal (`meta.lit` escapes only line breaks and tabs).
fn escape_terminal_controls(source) = join(map(str.chars(source), (character) => {
    let code = str.char_code(character)
    if is_terminal_control(code) => "\\u{" + hex_of(code) + "}" else => character
}), "")

fn fuzz_action_to_test_code(action) = {
    let kind = action.do
    if kind == DO_PRESS => "press(" + meta.lit(action.chord) + ")"
    else if kind == DO_PASTE => "paste(" + meta.lit(if str.length(action.text) > LONGEST_PASTE_WRITTEN_OUT => "…" + to_string(str.length(action.text)) + " characters…" else => action.text) + ")"
    else if kind == DO_RESIZE => "resize(" + to_string(action.w) + ", " + to_string(action.h) + ")"
    else if kind == DO_ADVANCE => "advance(" + to_string(action.ms) + ")"
    else if kind == DO_CLICK => "click((" + to_string(action.x) + ", " + to_string(action.y) + "))"
    else if kind == DO_WHEEL => "wheel((" + to_string(action.x) + ", " + to_string(action.y) + "), " + meta.lit(action.dir) + ")"
    else => "/* answer the effect in flight, shape " + to_string(action.shape % ANSWER_SHAPES) + " */"
}

/// The vocabulary the fuzzer presses for `program`: its key table's
/// chords, the runtime's keys, and some typing.
share fn fuzz_vocabulary(program) = chord_vocabulary(program.keys ?? [], program.builtin_keys != false) + ALWAYS_PRESSED_CHORDS

/// Fuzz `program` without raising: `#{ ok, rounds, steps, failure }`
/// where a failure is `#{ round, kind, message, steps, shrunk_from, code }`.
share fn fuzz_report(program, opts = #{}) = {
    let rounds = opts.rounds ?? DEFAULT_ROUNDS
    let steps = opts.steps ?? DEFAULT_STEPS
    let seed = opts.seed ?? DEFAULT_SEED
    let drive_options = { size: opts.size ?? DEFAULT_SIZE, effects: opts.effects ?? #{} }
    let vocabulary = fuzz_vocabulary(program)
    for round_index in 0..rounds {
        let actions = fuzz_actions(seed * SEED_STRIDE + round_index, steps, vocabulary)
        let session_failure = run_fuzz_session(program, drive_options, actions)
        // the first round's input also goes through the real loop
        let restore_failure = if session_failure == () && round_index == 0 && opts.restore != false => restore_problem(program, actions, drive_options.size) else => ()
        let failure = if session_failure == () && restore_failure != () => { at: len(actions), kind: "restore", message: restore_failure } else => session_failure
        if failure != () => {
            let failing = take(actions, failure.at)
            let small = shrink_failing_fuzz_actions(program, drive_options, failing, failure.kind, opts.shrink_budget ?? DEFAULT_SHRINK_BUDGET)
            let shrunk_failure = run_fuzz_session(program, drive_options, small)
            let reported = shrunk_failure ?? failure
            let code = escape_terminal_controls("drive(P, " + meta.lit({ size: drive_options.size }) + ")" + join(map(small, (action) => "\n    |> " + fuzz_action_to_test_code(action)), ""))
            return { ok: false, rounds: round_index + 1, steps: steps, failure: { round: round_index, seed: seed, kind: reported.kind, message: reported.message, steps: small, shrunk_from: len(failing), code: code } }
        }
    }
    { ok: true, rounds: rounds, steps: steps, failure: () }
}

/// Fuzz `program` (see the module notes) and fail with the shrunk session
/// when anything breaks. Answers the number of steps run otherwise.
share fn fuzz(program, opts = #{}) = {
    let report = fuzz_report(program, opts)
    if report.ok => return report.rounds * report.steps
    let failure = report.failure
    refuse("heddle.fuzz: " + failure.kind + " after " + to_string(len(failure.steps)) + " steps (shrunk from " + to_string(failure.shrunk_from) + ", round " + to_string(failure.round) + ", seed " + to_string(failure.seed) + "):\n  " + escape_terminal_controls(failure.message) + "\nreproduce with:\n  " + failure.code)
    0
}
