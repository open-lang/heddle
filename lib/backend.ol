//! backend — the seam between the runtime and a terminal.
//!
//! The runtime talks to a terminal only through a *backend*: a map of
//! functions. A real TTY backend (built on olang's `tty` module, milestone
//! H0) plugs in here; so do the line backend (plain and accessible
//! output on stdout) and the headless backend (a scripted terminal in
//! memory, for running the real loop in a test).
//!
//!   name        a word for messages: "tty", "line", "headless"
//!   is_tty      is the output a terminal?
//!   size()      `(cols, rows)`
//!   write(s)    write `s` unbuffered, all of it, now
//!   enter(o)    take the terminal: `o` is `#{ raw, alt_screen, mouse,
//!               paste, focus_events, kitty }`, each a Bool. `Ok(())` or
//!               `Err(text)`. Must arrange that a later `leave` (and the
//!               process ending, and a panic) restores everything it changed
//!   leave()     give the terminal back; idempotent, never raises
//!   listen(c)   start delivering decoded input to channel `c`, each as
//!               `#{ "src": "input", "event": ev }`, from a task of the
//!               backend's own (the runtime's effect answers arrive on the
//!               same channel)
//!   query(s, ms) write a query `s` and answer `Ok(reply)` within `ms`,
//!               or `Err("timeout")` / `Err("unsupported")`
//!   now()       monotonic milliseconds
//!   env(name)   an environment variable, or `()`
//!   suspend()   optional: stop the process for the shell (`ctrl+z`) with
//!               the terminal restored, and take it back on `fg`
//!   foreground(argv) optional: run a child attached to the terminal (the
//!               `$EDITOR` hand-off), `Ok(exit code)` or `Err(text)`
//!
//! Input events, as a backend decodes them:
//!
//!   #{ type: "key", key: chord }            chord in `parse_chord`'s spelling
//!                                           (`chord_of(key, mods)` makes one):
//!                                           "j", "G", "ctrl+d", "alt+enter",
//!                                           "shift+tab", "f5", "space", "中"
//!   #{ type: "paste", text }                one bracketed paste, whole
//!   #{ type: "mouse", action, button, x, y } action "press" | "release" |
//!                                           "drag" | "wheel" | "move" (no
//!                                           button down, button `()`);
//!                                           button "left" | "middle" |
//!                                           "right" | "up" | "down" |
//!                                           "back" | "forward";
//!                                           x, y zero-based cells
//!   #{ type: "resize", cols, rows }
//!   #{ type: "focus", focused }             the terminal window gained or lost focus
//!   #{ type: "signal", name }               "term", "hup", "int", "tstp",
//!                                           "cont", "eof"
//!
//! Capabilities are detected, never assumed (`detect_caps`), and the mode
//! is chosen per run (`choose_mode`).

use lib.theme { background_of_osc11 }
use lib.keys { parse_chord }

// What `detect_caps` asks the terminal: DEC 2026 (synchronized output),
// OSC 11 (the background colour), the kitty keyboard protocol; and how
// long it waits for each answer.
let SYNC_OUTPUT_QUERY = "\u{1b}[?2026$p"
let BACKGROUND_QUERY = "\u{1b}]11;?\u{1b}\\"
let KITTY_KEYS_QUERY = "\u{1b}[?u"
// Primary device attributes: every terminal answers it, and answers it
// after the queries before it, so its reply says the others are in.
let DEVICE_ATTRIBUTES_QUERY = "\u{1b}[c"
let QUERY_TIMEOUT_MS = 100

// The background colours in `COLORFGBG` that mean a light terminal.
let COLORFGBG_WHITE = 7
let COLORFGBG_BRIGHT_WHITE = 15

// The side buttons as olang's tty names them (xterm's 8 and 9) and as
// Heddle does: a press of either is the chord of its name.
let MOUSE_SIDE_BUTTONS = { b8: "back", b9: "forward" }

// The values of `TERM_PROGRAM` whose terminals take an OSC 52 copy.
let OSC52_TERMINAL_PROGRAMS = ["iTerm.app", "WezTerm", "vscode"]

// The flags Heddle reads from the command line, and the modes one names.
let ACCESSIBLE_FLAG = "--heddle-a11y"
let MODE_FLAG = "--heddle-mode"
let HEDDLE_FLAG_PREFIX = "--heddle-"
let MODES = ["fullscreen", "inline", "plain", "a11y", "auto"]

// The size taken when `COLUMNS` and `LINES` say none.
let DEFAULT_COLUMNS = 80
let DEFAULT_ROWS = 24

// The words a typed line may be that are a key and not pasted text.
let LINE_KEY_NAMES = ["enter", "esc", "tab", "backspace", "delete", "up", "down", "left", "right", "home", "end", "pgup", "pgdown", "space", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12", "shift+tab"]

// What a backend's `query` answers when it cannot ask, or heard nothing.
let QUERY_UNSUPPORTED = "unsupported"
let QUERY_TIMED_OUT = "timeout"

// ── capabilities ─────────────────────────────────────────────────────

fn environment_value_or_empty(env, name) = {
    let found = env(name)
    found ?? ""
}

fn lowercase_text(original) = str.to_lower(original)

// Terminals whose `TERM` names them and not their depth. Over ssh the
// name is all that arrives (`COLORTERM` and `TERM_PROGRAM` stay behind).
let TRUECOLOR_TERMINAL_NAMES = ["kitty", "wezterm", "ghostty", "alacritty", "foot", "contour"]

/// The colour depth the environment allows: `"truecolor"`, `"256"`,
/// `"16"`, or `"none"`. `NO_COLOR` wins; `CLICOLOR_FORCE` guarantees at
/// least 16 even off a terminal; `COLORTERM` and `TERM` say the rest.
share fn color_depth(env, is_tty) = {
    let no_color = environment_value_or_empty(env, "NO_COLOR")
    if no_color != "" => return "none"
    let force = environment_value_or_empty(env, "CLICOLOR_FORCE")
    let forced = force != "" && force != "0"
    let term = lowercase_text(environment_value_or_empty(env, "TERM"))
    if !is_tty && !forced => return "none"
    if term == "dumb" && !forced => return "none"
    let colorterm = lowercase_text(environment_value_or_empty(env, "COLORTERM"))
    if colorterm == "truecolor" || colorterm == "24bit" => "truecolor"
    else if str.contains(term, "direct") || any(TRUECOLOR_TERMINAL_NAMES, (name) => str.contains(term, name)) => "truecolor"
    else if str.contains(term, "256") => "256"
    else if environment_value_or_empty(env, "WT_SESSION") != "" => "truecolor"
    else if environment_value_or_empty(env, "TERM_PROGRAM") == "iTerm.app" || environment_value_or_empty(env, "TERM_PROGRAM") == "WezTerm" || environment_value_or_empty(env, "TERM_PROGRAM") == "vscode" => "truecolor"
    else if environment_value_or_empty(env, "TERM_PROGRAM") == "Apple_Terminal" => "256"
    else => "16"
}

/// Can the terminal and locale show box drawing and the other Unicode
/// glyphs? `HEDDLE_ASCII=1` says no; a UTF-8 locale or a modern terminal
/// says yes; the Linux console and an unknown locale say no.
share fn unicode_ok(env) = {
    if environment_value_or_empty(env, "HEDDLE_ASCII") == "1" => return false
    if lowercase_text(environment_value_or_empty(env, "TERM")) == "linux" => return false
    let locale = lowercase_text(environment_value_or_empty(env, "LC_ALL") + " " + environment_value_or_empty(env, "LC_CTYPE") + " " + environment_value_or_empty(env, "LANG"))
    if str.contains(locale, "utf-8") || str.contains(locale, "utf8") => return true
    environment_value_or_empty(env, "WT_SESSION") != "" || environment_value_or_empty(env, "TERM_PROGRAM") != "" || str.contains(lowercase_text(environment_value_or_empty(env, "TERM")), "kitty")
}

fn terminal_query_reply(query, sequence, timeout_ms) = match attempt(() => query(sequence, timeout_ms)) {
    Ok(reply) => match reply { Ok(reply_text) => reply_text, Err(failure) => () },
    Err(failure) => ()
}

// The start of a device attributes reply (`ESC [ ? 6 2 ; … c`).
let DEVICE_ATTRIBUTES_REPLY_START = "\u{1b}[?"

// Whether `replies` holds the device attributes reply: `ESC [ ?`, digits
// and `;`, then `c` (a kitty keyboard reply ends in `u`, a mode report
// in `$y`).
fn has_device_attributes_reply(replies) = {
    let mut rest = replies
    let mut at = str.index_of(rest, DEVICE_ATTRIBUTES_REPLY_START)
    while at != () {
        let after = str.substring(rest, at + str.length(DEVICE_ATTRIBUTES_REPLY_START), str.length(rest))
        let mut index = 0
        let chars = str.chars(after)
        while index < len(chars) && (str.index_of("0123456789;", chars[index]) != ()) { index = index + 1 }
        if index < len(chars) && chars[index] == "c" => return true
        rest = after
        at = str.index_of(rest, DEVICE_ATTRIBUTES_REPLY_START)
    }
    false
}

// The terminal's replies to every capability query, asked at once: the
// queries and the device attributes behind them are written together,
// and replies are read until the device attributes' comes or
// QUERY_TIMEOUT_MS passes. A terminal that answers nothing costs one
// wait, not one a query; one that answers costs no wait at all.
fn capability_query_replies(query) = {
    let asked = SYNC_OUTPUT_QUERY + BACKGROUND_QUERY + KITTY_KEYS_QUERY + DEVICE_ATTRIBUTES_QUERY
    let started = time.monotonic_ms()
    let mut replies = terminal_query_reply(query, asked, QUERY_TIMEOUT_MS) ?? ""
    while replies != "" && !has_device_attributes_reply(replies) {
        let left = QUERY_TIMEOUT_MS - (time.monotonic_ms() - started)
        if left <= 0 => break
        let more = terminal_query_reply(query, "", left)
        if more == () => break
        replies = replies + more
    }
    replies
}

/// The terminal's capabilities: `#{ depth, unicode, sync, bg, paste,
/// mouse, focus_events, kitty, osc52, reduced_motion }` (the last from
/// `HEDDLE_REDUCED_MOTION=1`). `env` reads the environment and
/// `query(seq, ms)` asks the terminal (or is `()` off a terminal): DEC
/// 2026 for synchronized output, OSC 11 for the background (then
/// `COLORFGBG`, then `"dark"`), the kitty keyboard protocol's `CSI ? u`,
/// all at once behind a device attributes query, waiting at most 100 ms.
share fn detect_caps(env, is_tty, query = ()) = {
    let depth = color_depth(env, is_tty)
    let can_ask = is_tty && query != ()
    let replies = if can_ask => capability_query_replies(query) else => ""
    let sync = str.contains(replies, "2026;1$y") || str.contains(replies, "2026;2$y")
    let bg_reply = if str.contains(replies, "]11;") => replies else => ()
    let fgbg = environment_value_or_empty(env, "COLORFGBG")
    let bg_from_env = if fgbg == "" => () else => {
        let parts = str.split(fgbg, ";")
        let background_colour = unwrap_or(str.parse_int(parts[len(parts) - 1]), 0)
        if background_colour == COLORFGBG_WHITE || background_colour == COLORFGBG_BRIGHT_WHITE => "light" else => "dark"
    }
    let bg_from_terminal = if bg_reply == () => () else => background_of_osc11(bg_reply)
    let bg = bg_from_terminal ?? (bg_from_env ?? "dark")
    let kitty = has_kitty_keyboard_reply(replies)
    let terminal_program = environment_value_or_empty(env, "TERM_PROGRAM")
    let osc52 = environment_value_or_empty(env, "HEDDLE_OSC52") == "1" || contains(OSC52_TERMINAL_PROGRAMS, terminal_program) || str.contains(lowercase_text(environment_value_or_empty(env, "TERM")), "kitty") || environment_value_or_empty(env, "WT_SESSION") != "" || str.contains(lowercase_text(environment_value_or_empty(env, "TERM")), "foot")
    { depth: depth, unicode: unicode_ok(env), sync: sync, bg: bg, paste: is_tty, mouse: is_tty,
       focus_events: is_tty, kitty: kitty, osc52: osc52 && environment_value_or_empty(env, "HEDDLE_OSC52") != "0",
       reduced_motion: is_reduced_motion_asked(env) }
}

// Whether the person asked for less motion: `HEDDLE_REDUCED_MOTION=1`
// (no terminal says so itself).
fn is_reduced_motion_asked(env) = contains(["1", "true", "yes"], lowercase_text(environment_value_or_empty(env, "HEDDLE_REDUCED_MOTION")))

// Whether `replies` holds the kitty keyboard protocol's reply,
// `ESC [ ? flags u`.
fn has_kitty_keyboard_reply(replies) = {
    let mut rest = replies
    let mut at = str.index_of(rest, DEVICE_ATTRIBUTES_REPLY_START)
    while at != () {
        let after = str.substring(rest, at + str.length(DEVICE_ATTRIBUTES_REPLY_START), str.length(rest))
        let chars = str.chars(after)
        let mut index = 0
        while index < len(chars) && str.index_of("0123456789", chars[index]) != () { index = index + 1 }
        if index < len(chars) && chars[index] == "u" => return true
        rest = after
        at = str.index_of(rest, DEVICE_ATTRIBUTES_REPLY_START)
    }
    false
}

// ── the mode ─────────────────────────────────────────────────────────

fn command_line_flag_value(args, name) = {
    for (i, argument) in enumerate(args) {
        if argument == name && i + 1 < len(args) => return args[i + 1]
        if starts_with(argument, name + "=") => return str.substring(argument, str.length(name) + 1, str.length(argument))
    }
    ()
}

/// The mode this run renders in: `"fullscreen"`, `"inline"`, `"plain"`,
/// `"a11y"`, or `"auto"` (decided by the first frame's height).
/// `--heddle-a11y` or `HEDDLE_A11Y=1` asks for accessible output, which
/// wins; otherwise stdout that is not a terminal, or `TERM=dumb`, is
/// plain whatever was asked;
/// `--heddle-mode` and then `HEDDLE_MODE` override the program's `mode`.
share fn choose_mode(program_mode, env, args, is_tty) = {
    let term = lowercase_text(environment_value_or_empty(env, "TERM"))
    // asked for, the accessible stream wins: it is lines, safe anywhere
    let a11y = contains(args, ACCESSIBLE_FLAG) || environment_value_or_empty(env, "HEDDLE_A11Y") == "1"
    if a11y => return "a11y"
    if !is_tty || term == "dumb" => return "plain"
    let flag = command_line_flag_value(args, MODE_FLAG)
    let mode_from_environment = environment_value_or_empty(env, "HEDDLE_MODE")
    let asked = flag ?? (if mode_from_environment != "" => mode_from_environment else => program_mode ?? "auto")
    if contains(MODES, asked) => asked else => "auto"
}

/// The program's own arguments: `args` without the `--heddle-…` flags.
share fn program_args(args) = {
    let mut kept = []
    let mut skip_next = false
    for argument in args {
        if skip_next => { skip_next = false; continue }
        if argument == MODE_FLAG => { skip_next = true; continue }
        if starts_with(argument, HEDDLE_FLAG_PREFIX) => continue
        kept = kept + [argument]
    }
    kept
}

// ── the line backend ─────────────────────────────────────────────────

fn terminal_size_from_environment(env) = {
    let columns = unwrap_or(str.parse_int(environment_value_or_empty(env, "COLUMNS")), DEFAULT_COLUMNS)
    let rows = unwrap_or(str.parse_int(environment_value_or_empty(env, "LINES")), DEFAULT_ROWS)
    (if columns > 0 => columns else => DEFAULT_COLUMNS, if rows > 0 => rows else => DEFAULT_ROWS)
}

fn read_os_environment_variable(name) = match os.get_env(name) { Ok(found) => found, Err(failure) => () }

/// The event a typed line stands for, for line input: a key name or a
/// single character is that key, an empty line is `enter`, anything else
/// is pasted.
share fn line_event(line) = {
    if line == "" => return { type: "key", key: "enter" }
    let trimmed = str.trim(line)
    match parse_chord(trimmed) {
        Ok(chord) => if !str.contains(chord, " ") && (len(str.graphemes(trimmed)) == 1 || str.length(trimmed) > 1) && (str.contains(chord, "+") || len(str.graphemes(chord)) == 1 || contains(LINE_KEY_NAMES, chord)) => { type: "key", key: chord } else => { type: "paste", text: line },
        Err(failure) => { type: "paste", text: line }
    }
}

fn send_stdin_lines_to_inbox(inbox) = {
    let mut going = true
    while going {
        match os.read_line() {
            Ok(line) => { chan.send(inbox, { src: "input", event: line_event(line) }) },
            Err(failure) => {
                let _ = chan.send(inbox, { src: "input", event: { type: "signal", name: "eof" } })
                going = false
            }
        }
    }
    ()
}

/// The line backend: output to stdout as lines (`print` and `os.flush`),
/// no raw mode, no escape sequences of its own. With `interactive`, input
/// is read a line at a time from stdin (a key name or text per line) —
/// what the accessible mode uses where there is no TTY module yet.
share fn line_backend(interactive = false) = {
    name: "line",
    is_tty: os.is_tty(),
    size: () => terminal_size_from_environment(read_os_environment_variable),
    write: (output) => { print(output); os.flush() },
    enter: (options) => Ok(()),
    leave: () => (),
    listen: (inbox) => if interactive => { let reader_task = spawn send_stdin_lines_to_inbox(inbox); () } else => (),
    query: (sequence, timeout_ms) => Err(QUERY_UNSUPPORTED),
    now: () => time.monotonic_ms(),
    env: read_os_environment_variable
}

// ── the tty backend ──────────────────────────────────────────────────

/// A `tty` event as the runtime reads one (see the module notes), or `()`
/// for what Heddle has no use for (a sideways wheel). The key keeps the `chord` olang spells in Heddle's
/// own spelling, normalised through `parse_chord`.
share fn tty_event(event) = {
    let kind = event.kind
    if kind == "key" => {
        let chord = event.chord
        let key = match parse_chord(chord ?? "") { Ok(parsed) => parsed, Err(failure) => chord }
        if key == () || key == "" => () else => { type: "key", key: key }
    }
    else if kind == "paste" => { type: "paste", text: event.text }
    else if kind == "mouse" => {
        let action = event.action
        let button = map_get_or(MOUSE_SIDE_BUTTONS, event.button, event.button)
        let ours = if action == "down" => "press" else if action == "up" => "release" else if action == "drag" => "drag" else if action == "wheel" => "wheel" else if action == "move" => "move" else => ()
        if ours == () || (ours == "wheel" && button != "up" && button != "down") => ()
        else => { type: "mouse", action: ours, button: if ours == "move" => () else => button, x: event.x, y: event.y }
    }
    else if kind == "resize" => { type: "resize", cols: event.cols, rows: event.rows }
    else if kind == "focus" => { type: "focus", focused: event.on == true }
    else if kind == "signal" => { type: "signal", name: event.name }
    else => ()
}

// The relay from one entered session's events to the runtime's inbox: it
// ends when `leave` closes the session's channel (a re-enter starts
// another). It holds only channels, so it may run on a task.
fn relay_terminal_events_to_inbox(events, inbox) = {
    let mut going = true
    while going {
        match chan.recv(events) {
            Ok(terminal_event) => { let event = tty_event(terminal_event); if event != () => { let _ = chan.send(inbox, { src: "input", event: event }) } else => () },
            Err(why) => { going = false }
        }
    }
    ()
}

fn start_terminal_event_relay(handle, inbox) = {
    let events = tty.events(handle)
    let relay_task = spawn relay_terminal_events_to_inbox(events, inbox)
    ()
}

/// The terminal itself, on olang's `tty` module: raw mode, the alternate
/// screen, the reporting modes, decoded input, unbuffered writes, and
/// queries. olang's guard restores the terminal on every way out of the
/// process (an exit, an uncaught raise, a panic, SIGTERM/SIGHUP/SIGINT);
/// `leave` is the orderly way. Leaving and entering again (the editor,
/// suspend) starts a fresh relay into the same inbox. Off a terminal,
/// `enter` refuses and `run` falls back to the line backend.
share fn tty_backend() = {
    let state = cell({ handle: (), inbox: () })
    {
        name: "tty",
        is_tty: tty.is_tty(),
        size: () => match tty.size() { Ok(terminal_size) => terminal_size, Err(failure) => terminal_size_from_environment(read_os_environment_variable) },
        write: (output) => {
            let handle = cell.get(state).handle
            if handle == () => { print(output); os.flush() } else => { let _ = tty.write(handle, output); () }
        },
        enter: (options) => {
            let current = cell.get(state)
            if current.handle != () => Ok(())
            else => match tty.enter({ raw: options.raw == true, alt_screen: options.alt_screen == true, mouse: options.mouse == true,
                    paste: options.paste == true, focus: options.focus_events == true, kitty_keys: options.kitty == true,
                    hide_cursor: options.alt_screen == true }) {
                Ok(handle) => {
                    cell.set(state, map_set(current, "handle", handle))
                    if current.inbox != () => { start_terminal_event_relay(handle, current.inbox) } else => ()
                    Ok(())
                },
                Err(failure) => Err(if typeof(failure) == "String" => failure else => show(failure))
            }
        },
        leave: () => {
            let current = cell.get(state)
            let handle = current.handle
            if handle == () => () else => { tty.leave(handle); cell.set(state, map_set(current, "handle", ())) }
        },
        listen: (inbox) => {
            let current = cell.get(state)
            cell.set(state, map_set(current, "inbox", inbox))
            if current.handle != () => { start_terminal_event_relay(current.handle, inbox) } else => ()
        },
        query: (sequence, timeout_ms) => {
            let handle = cell.get(state).handle
            if handle == () => Err(QUERY_UNSUPPORTED) else => match tty.query(handle, sequence, { timeout_ms: timeout_ms }) { Ok(reply) => Ok(reply), Err(failure) => Err(QUERY_TIMED_OUT) }
        },
        now: () => time.monotonic_ms(),
        env: read_os_environment_variable
    }
}

/// The backend for this process: the terminal when stdin and stdout are
/// one, else the line backend.
share fn default_backend() = if tty.is_tty() => tty_backend() else => line_backend(false)

// ── the headless backend ─────────────────────────────────────────────

// A headless terminal's answer to `sequence`: the scripted replies of
// the queries it holds, in the order it asks them (capability queries
// are asked together), or a time-out when it holds none.
fn headless_query_reply(replies, sequence) = {
    let exact = map_get(replies, sequence)
    if exact != () => return Ok(exact)
    if sequence == "" => return Err(QUERY_TIMED_OUT)
    let held = filter(map_keys(replies), (asked) => asked != "" && str.contains(sequence, asked))
    let ordered = col.sort_by(held, (asked) => str.index_of(sequence, asked))
    if len(ordered) == 0 => Err(QUERY_TIMED_OUT) else => Ok(join(map(ordered, (asked) => map_get(replies, asked)), ""))
}

/// A headless backend for running the real loop in a test: a terminal of
/// `cols × rows` in memory that delivers the scripted `events` when
/// listened to, records every write, every `enter`, and every `leave`
/// (read them with `headless_log`), answers queries from `replies` (a map
/// of query → reply), and reads `env` (a map) as its environment. Its
/// clock is the real monotonic one.
share fn headless_backend(cols, rows, events = [], env = #{}, replies = #{}) = {
    let log = cell({ writes: [], entered: 0, left: 0, opts: () })
    {
        name: "headless",
        is_tty: true,
        log: log,
        size: () => (cols, rows),
        write: (output) => { cell.update(log, (seen) => map_set(seen, "writes", seen.writes + [output])); () },
        enter: (options) => { cell.update(log, (seen) => #{ ...seen, "entered": seen.entered + 1, "opts": options }); Ok(()) },
        leave: () => { cell.update(log, (seen) => map_set(seen, "left", seen.left + 1)); () },
        listen: (inbox) => { for event in events { chan.send(inbox, { src: "input", event: event }) }; () },
        query: (sequence, timeout_ms) => headless_query_reply(replies, sequence),
        now: () => time.monotonic_ms(),
        env: (name) => map_get(env, name)
    }
}

/// What a headless backend saw: `#{ writes, entered, left, opts }`.
share fn headless_log(backend) = cell.get(backend.log)
