//! The tty backend's translation from olang's `tty` events to the
//! runtime's, and the choice of backend off a terminal.
use lib.backend { tty_event, default_backend, color_depth, detect_caps, headless_backend }

test "a tty key keeps olang's chord in Heddle's spelling" {
    assert_eq(tty_event({ kind: "key", key: "d", ctrl: true, chord: "ctrl+d" }), { type: "key", key: "ctrl+d" })
    assert_eq(tty_event({ kind: "key", key: "G", chord: "G" }), { type: "key", key: "G" })
    assert_eq(tty_event({ kind: "key", key: "pgup", chord: "pgup" }), { type: "key", key: "pgup" })
    assert_eq(tty_event({ kind: "key", key: "中", chord: "中" }), { type: "key", key: "中" })
    assert_eq(tty_event({ kind: "key", key: "", chord: "" }), ())
}

test "paste, resize, focus, and signals carry over; the names are Heddle's" {
    assert_eq(tty_event({ kind: "paste", text: "a\nb" }), { type: "paste", text: "a\nb" })
    assert_eq(tty_event({ kind: "resize", cols: 120, rows: 40 }), { type: "resize", cols: 120, rows: 40 })
    assert_eq(tty_event({ kind: "focus", on: false }), { type: "focus", focused: false })
    assert_eq(tty_event({ kind: "signal", name: "cont" }), { type: "signal", name: "cont" })
}

test "the mouse: down and up are press and release; a bare move and a sideways wheel are dropped" {
    assert_eq(tty_event({ kind: "mouse", action: "down", button: "left", x: 3, y: 4 }), { type: "mouse", action: "press", button: "left", x: 3, y: 4 })
    assert_eq(tty_event({ kind: "mouse", action: "up", button: "left", x: 3, y: 4 }).action, "release")
    assert_eq(tty_event({ kind: "mouse", action: "wheel", button: "down", x: 0, y: 0 }).button, "down")
    assert_eq(tty_event({ kind: "mouse", action: "move", button: "none", x: 1, y: 1 }), { type: "mouse", action: "move", button: (), x: 1, y: 1 })
    assert_eq(tty_event({ kind: "mouse", action: "wheel", button: "left", x: 1, y: 1 }), ())
}

test "off a terminal the default backend is the line backend" {
    // the test runner's stdin is not a terminal
    assert_eq(default_backend().name, "line")
}

test "the depth over ssh, where only TERM arrives: a terminal named for itself is truecolor" {
    let environment_with_term = (term) => (name) => if name == "TERM" => term else => ""
    assert_eq(color_depth(environment_with_term("xterm-ghostty"), true), "truecolor")
    assert_eq(color_depth(environment_with_term("alacritty"), true), "truecolor")
    assert_eq(color_depth(environment_with_term("xterm-256color"), true), "256")
    assert_eq(color_depth(environment_with_term("xterm"), true), "16")
}

// What a terminal answers to each capability query.
let TERMINAL_REPLIES = #{
    "\u{1b}[?2026$p": "\u{1b}[?2026;2$y",
    "\u{1b}]11;?\u{1b}\\": "\u{1b}]11;rgb:ffff/fefe/fdfd\u{1b}\\",
    "\u{1b}[?u": "\u{1b}[?1u",
    "\u{1b}[c": "\u{1b}[?62;22c"
}

test "the capability queries are asked together, and every reply is read" {
    let backend = headless_backend(40, 10, [], #{ "TERM": "xterm-256color" }, TERMINAL_REPLIES)
    let caps = detect_caps((name) => (backend.env)(name), true, backend.query)
    assert(caps.sync)
    assert_eq(caps.bg, "light")
    assert(caps.kitty)
    // a terminal that answers only the device attributes has none of them
    let quiet = headless_backend(40, 10, [], #{ "TERM": "xterm-256color" }, #{ "\u{1b}[c": "\u{1b}[?62;22c" })
    let quiet_caps = detect_caps((name) => (quiet.env)(name), true, quiet.query)
    assert(!quiet_caps.sync && !quiet_caps.kitty)
    assert_eq(quiet_caps.bg, "dark")
}
