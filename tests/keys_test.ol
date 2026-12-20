//! The key table: chords, dispatch by context, sequences, help, the
//! palette, remapping, and the boot check.
use lib.keys { key, parse_chord, chord_of, is_printable_chord, compile_keys, active_contexts, dispatch_chord, help_sections, palette_entries, fuzzy_score, fuzzy_filter, chord_vocabulary, remap, check_keys, BUILTIN_KEYS }

let TABLE = [
    key(["j", "down"], "Next item", "move:1", { when: "list" }),
    key(["k", "up"], "Previous item", "move:-1", { when: "list" }),
    key("g g", "First item", "top", { when: "list" }),
    key("G", "Last item", "bottom", { when: "list" }),
    key(["enter"], "Open", "open"),
    key(["q", "ctrl+c"], "Quit", "quit"),
    key("ctrl+r", "Reload", "reload", { hidden: true })]

fn dispatch_tag_and_pending(compiled, pending, chord, contexts) = {
    let dispatch = dispatch_chord(compiled, pending, chord, contexts)
    let binding = dispatch.binding
    (binding.msg.tag, dispatch.pending)
}

test "chords have one spelling" {
    assert_eq(parse_chord("j"), Ok("j"))
    assert_eq(unwrap(parse_chord("Ctrl+D")), "ctrl+d")
    assert_eq(unwrap(parse_chord("shift+a")), "A")
    assert_eq(unwrap(parse_chord("ctrl+A")), "ctrl+a")
    assert_eq(unwrap(parse_chord("ctrl+shift+a")), "ctrl+shift+a")
    assert_eq(unwrap(parse_chord("alt+shift+ctrl+x")), "ctrl+alt+shift+x")
    assert_eq(unwrap(parse_chord("escape")), "esc")
    assert_eq(unwrap(parse_chord("Return")), "enter")
    assert_eq(unwrap(parse_chord("PageDown")), "pgdown")
    assert_eq(unwrap(parse_chord("shift+tab")), "shift+tab")
    assert_eq(unwrap(parse_chord("F5")), "f5")
    assert_eq(unwrap(parse_chord("g  g")), "g g")
    assert_eq(unwrap(parse_chord("ctrl++")), "ctrl++")
    assert_eq(unwrap(parse_chord(" ")), "space")
    assert_eq(unwrap(parse_chord("中")), "中")
    assert(is_err(parse_chord("ctrl+enterr")))
    assert(is_err(parse_chord("hyper+x")))
    assert(is_err(parse_chord("")))
    assert(is_printable_chord("a") && is_printable_chord("中") && is_printable_chord("space") && is_printable_chord("A"))
    assert(!is_printable_chord("ctrl+a") && !is_printable_chord("enter") && !is_printable_chord("f1"))
}

test "dispatch tries the focused context first, then outward" {
    let compiled = compile_keys(TABLE)
    let in_list = active_contexts(compiled, ["list"], #{})
    assert_eq(dispatch_tag_and_pending(compiled, [], "j", in_list), ("move", []))
    assert_eq(dispatch_tag_and_pending(compiled, [], "enter", in_list), ("open", []))
    // outside the list, j is not bound
    assert_eq(dispatch_tag_and_pending(compiled, [], "j", active_contexts(compiled, [], #{})), ((), []))
    assert_eq(dispatch_tag_and_pending(compiled, [], "q", active_contexts(compiled, [], #{})), ("quit", []))
}

test "a context-specific binding shadows a global one" {
    let table = [key("x", "Delete row", "del_row", { when: "table" }), key("x", "Close", "close")]
    let compiled = compile_keys(table)
    assert_eq(dispatch_tag_and_pending(compiled, [], "x", active_contexts(compiled, ["table"], #{})), ("del_row", []))
    assert_eq(dispatch_tag_and_pending(compiled, [], "x", active_contexts(compiled, [], #{})), ("close", []))
    assert_eq(check_keys(table), [])
}

test "a sequence waits on its prefix and fires on the last chord" {
    let compiled = compile_keys(TABLE)
    let contexts = active_contexts(compiled, ["list"], #{})
    assert_eq(dispatch_tag_and_pending(compiled, [], "g", contexts), ((), ["g"]))
    assert_eq(dispatch_tag_and_pending(compiled, ["g"], "g", contexts), ("top", []))
    // a prefix that leads nowhere is dropped and the chord tried alone
    assert_eq(dispatch_tag_and_pending(compiled, ["g"], "j", contexts), ("move", []))
    assert_eq(dispatch_tag_and_pending(compiled, [], "G", contexts), ("bottom", []))
}

test "a predicate context applies when it holds for the model" {
    let table = [key("d", "Delete", "delete", { when: (m) => m.editing == true })]
    let compiled = compile_keys(table)
    assert_eq(dispatch_tag_and_pending(compiled, [], "d", active_contexts(compiled, [], { editing: true })), ("delete", []))
    assert_eq(dispatch_tag_and_pending(compiled, [], "d", active_contexts(compiled, [], { editing: false })), ((), []))
}

test "the runtime's keys are in the table unless a program claims their chord" {
    let compiled = compile_keys(TABLE)
    assert_eq(dispatch_tag_and_pending(compiled, [], "tab", ["global"]), ("heddle.focus", []))
    assert_eq(dispatch_tag_and_pending(compiled, [], "?", ["global"]), ("heddle.help", []))
    // TABLE binds ctrl+c to quit, which replaces the built-in
    assert_eq(dispatch_tag_and_pending(compiled, [], "ctrl+c", ["global"]), ("quit", []))
    let bare = compile_keys([])
    assert_eq(dispatch_tag_and_pending(bare, [], "ctrl+c", ["global"]), ("heddle.quit", []))
    assert_eq(dispatch_tag_and_pending(compile_keys(TABLE, false), [], "tab", ["global"]), ((), []))
}

test "the help groups by context and leaves hidden keys out" {
    let sections = help_sections(TABLE, false)
    assert_eq(map(sections, (s) => s.title), ["General", "List"])
    let general = sections[0].rows
    assert_eq(general, [("enter", "Open"), ("q, ctrl+c", "Quit")])
    let list_rows = sections[1].rows
    assert_eq(list_rows[0], ("j, down", "Next item"))
    assert(!contains(map(general, (r) => r[1]), "Reload"))
}

test "the palette lists every described action, hidden ones too" {
    let action_entries = palette_entries(TABLE, false)
    assert_eq(len(action_entries), 7)
    assert(contains(map(action_entries, (e) => e.label), "Reload"))
    let with_builtins = palette_entries(TABLE)
    assert(contains(map(with_builtins, (e) => e.label), "Show the keys"))
}

test "fuzzy search ranks word starts and runs" {
    assert_eq(fuzzy_score("", "anything"), 0)
    assert_eq(fuzzy_score("xyz", "Open"), ())
    assert(fuzzy_score("op", "Open") > fuzzy_score("op", "Stop the process"))
    assert(fuzzy_score("ni", "Next item") > fuzzy_score("ni", "Uninstall"))
    let names = ["Quit", "Next item", "Previous item", "Open", "Reload"]
    assert_eq(fuzzy_filter(names, "it", (s) => s), ["Next item", "Previous item", "Quit"])
    assert_eq(fuzzy_filter(names, "", (s) => s), names)
}

test "the fuzzer's vocabulary is every chord in the table" {
    let vocabulary = chord_vocabulary(TABLE, false)
    assert(contains(vocabulary, "g g") && contains(vocabulary, "ctrl+c") && contains(vocabulary, "down") && contains(vocabulary, "G"))
    assert_eq(len(vocabulary), 10)
}

test "remapping rebinds an action and refuses an unknown one" {
    let remapped_table = unwrap(remap(TABLE, { keys: #{ "move:1": ["n", "down"], "quit": "x" } }))
    let compiled = compile_keys(remapped_table, false)
    let contexts = active_contexts(compiled, ["list"], #{})
    assert_eq(dispatch_tag_and_pending(compiled, [], "n", contexts), ("move", []))
    assert_eq(dispatch_tag_and_pending(compiled, [], "j", contexts), ((), []))
    assert_eq(dispatch_tag_and_pending(compiled, [], "x", contexts), ("quit", []))
    let bad = remap(TABLE, { launch: "l", quit: "ctrl+nope" })
    assert(is_err(bad))
    let remap_problems = match bad { Err(problems) => problems, Ok(table) => [] }
    assert_eq(len(remap_problems), 2)
    assert(str.contains(remap_problems[0], "\"launch\"") || str.contains(remap_problems[1], "\"launch\""))
    // from TOML text, as a keys.toml holds it
    let doc = unwrap(toml.parse("[keys]\n\"move:-1\" = [\"p\"]\n"))
    let table_from_toml = unwrap(remap(TABLE, doc))
    assert_eq(dispatch_tag_and_pending(compile_keys(table_from_toml, false), [], "p", contexts), ("move", []))
}

test "the boot check refuses conflicts, bad chords, and unhandled messages, naming each" {
    assert_eq(check_keys(TABLE), [])
    let table = TABLE + [key("j", "Jump", "jump", { when: "list" }), key("g", "Go", "go", { when: "list" }), key("ctrl+oops", "Broken", "b"), key("z", "", "z")]
    let problems = check_keys(table, ["move", "top", "bottom", "open", "quit", "reload", "jump", "go"])
    assert(len(problems) >= 5)
    let all_problems = join(problems, "\n")
    assert(str.contains(all_problems, "conflict: \"j\" is bound twice in context list: \"Next item\" (move:1) and \"Jump\" (jump)"))
    assert(str.contains(all_problems, "conflict: \"g\" in context list is also the start of \"g g\""))
    assert(str.contains(all_problems, "ctrl+oops"))
    assert(str.contains(all_problems, "has no description"))
    assert(str.contains(all_problems, "no arm handles \"b\""))
    assert_eq(len(BUILTIN_KEYS) > 5, true)
}

test "a decoded key event's chord, for a TTY backend" {
    assert_eq(chord_of("a"), "a")
    assert_eq(chord_of("a", ["ctrl"]), "ctrl+a")
    assert_eq(chord_of("a", ["shift"]), "A")
    assert_eq(chord_of("tab", ["shift"]), "shift+tab")
    assert_eq(chord_of("Enter", ["alt"]), "alt+enter")
    assert_eq(chord_of(" "), "space")
    assert_eq(chord_of("x", ["shift", "ctrl"]), "ctrl+shift+x")
    assert_eq(chord_of("nonsense-key"), ())
}
