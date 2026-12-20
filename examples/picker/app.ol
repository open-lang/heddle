//! picker — an inline fuzzy picker: type to filter, arrows to move,
//! enter to choose. It draws under the prompt and leaves its last frame
//! in the scrollback; the choice goes to stdout for a script to read.
//! In a pipe there is no key to press, so it takes `--pick NAME`
//! instead, and says so when that is missing.
//!
//!   olang examples/picker/main.ol apple banana cherry
//!   choice=$(olang examples/picker/main.ol --pick banana apple banana cherry | tail -1)
use lib.view { column, row, text, input, list_view, status_line }
use lib.keys { key, fuzzy_filter }
use lib.effects { quit }
use lib.components.input { input_state, input_edit, input_value }
use lib.components.list { list_move }

share let FRUIT = ["apple", "apricot", "banana", "blackberry", "blueberry", "cherry", "clementine", "cranberry", "date", "dragonfruit", "elderberry", "fig", "grape", "grapefruit", "kiwi", "lemon", "lime", "mango", "nectarine", "orange", "papaya", "peach", "pear", "pineapple", "plum", "raspberry", "strawberry", "tangerine", "watermelon"]

share let KEYS = [
    key(["down", "ctrl+n"], "Next match", "move:1"),
    key(["up", "ctrl+p"], "Previous match", "move:-1"),
    key(["enter"], "Choose", "choose"),
    key(["esc"], "Cancel", "cancel")]

fn flag_value(args, name) = {
    let mut v = ()
    for (i, a) in enumerate(args) { if a == name && i + 1 < len(args) => { v = args[i + 1] } }
    v
}

fn items_of(args) = {
    let mut out = []
    let mut skip_next = false
    for a in args {
        if skip_next => { skip_next = false }
        else if a == "--pick" => { skip_next = true }
        else => { out = out + [a] }
    }
    if len(out) == 0 => FRUIT else => out
}

/// The matches for the model's query.
share fn matches(m) = fuzzy_filter(m.items, input_value(m.q), (s) => s)

fn init(args) = {
    let items = items_of(args)
    let pick = flag_value(args, "--pick")
    let m = { items: items, q: input_state(""), at: 0, chosen: () }
    if pick == () => (m, [])
    else if contains(items, pick) => (map_set(m, "chosen", pick), [quit(0)])
    else => (map_set(m, "error", "\"" + pick + "\" is not one of the choices"), [quit(2)])
}

fn update(m, msg) = match msg.tag {
    "edit" => (#{ ...m, "q": input_edit(m.q, msg.arg), "at": 0 }, []),
    "move" => (map_set(m, "at", list_move(m.at, len(matches(m)), msg.arg)), []),
    "pick_at" => (map_set(m, "at", msg.arg), []),
    "choose" => {
        let ms = matches(m)
        if len(ms) == 0 => (m, []) else => (map_set(m, "chosen", ms[clamp(m.at, 0, len(ms) - 1)]), [quit(0)])
    },
    "cancel" => (m, [quit(1)]),
    _ => (m, [])
}

fn view(m) = {
    let ms = matches(m)
    if m.chosen != () => text("done", "Picked " + m.chosen, { style: "ok", truncate: "end" })
    else if m.error != () => text("error", m.error, { style: "danger", wrap: true })
    else => column([
        row([text("prompt", "› ", { style: "accent", width: 2 }), input("q", m.q, { placeholder: "type to filter", label: "Filter" })]),
        list_view("choices", ms, m.at, { rows: min(8, max(1, len(ms))), max: 8, focusable: false, on_select: "pick_at", empty: "no match", label: "Choices" }),
        status_line("count", to_string(len(ms)) + " of " + to_string(len(m.items)) + " · enter to choose · esc to cancel", { style: "muted", truncate: "end" })
    ])
}

share let PROGRAM = { name: "picker", module: "examples.picker.app:PROGRAM", mode: "inline", init: init, update: update, view: view, keys: KEYS,
    handles: ["edit", "move", "pick_at", "choose", "cancel"], result: (m) => m.chosen,
    needs_input: "pass the choice with --pick NAME" }
