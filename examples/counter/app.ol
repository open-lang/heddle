//! counter — the smallest Heddle program: a number, keys to change it,
//! a button, and a status line.
use lib.view { box, column, row, text, button, status_line }
use lib.keys { key }
use lib.effects { quit }

share let KEYS = [
    key(["+", "k", "up"], "Increment", "inc"),
    key(["-", "j", "down"], "Decrement", "dec"),
    key(["0"], "Reset", "reset"),
    key(["q"], "Quit", "quit")]

fn init(args) = ({ n: 0 }, [])

fn update(m, msg) = match msg.tag {
    "inc" => (map_set(m, "n", m.n + 1), []),
    "dec" => (map_set(m, "n", m.n - 1), []),
    "reset" => (map_set(m, "n", 0), []),
    "quit" => (m, [quit()]),
    _ => (m, [])
}

fn view(m) = column([
    box({ border: "round", title: "Counter", pad: [0, 1], height: 3 }, [
        text("count", "Count: " + to_string(m.n), { style: if m.n < 0 => "danger" else => "accent", live: true })]),
    row([button("inc", "+1", "inc"), button("dec", "-1", "dec"), button("reset", "Reset", "reset")], { gap: 1 }),
    status_line("status", "+/- to change · 0 to reset · q to quit", { style: "muted" })
], { gap: 1 })

share let PROGRAM = { name: "counter", module: "examples.counter.app:PROGRAM", init: init, update: update, view: view, keys: KEYS, handles: ["inc", "dec", "reset", "quit"], min_size: (24, 7) }
