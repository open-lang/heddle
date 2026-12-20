//! keys — one table: bindings, help, the palette, remapping, the boot check.
//!
//! `key(keys, description, message, opts)` declares a binding. `keys` is
//! a chord (`"j"`, `"ctrl+d"`, `"alt+enter"`, `"shift+tab"`, `"f5"`) or a
//! list of them, and a chord may be a sequence (`"g g"`). `opts.when`
//! names the context the key applies in — a named context (`"list"`,
//! `"dialog"`, `"input"`, a box's `context` prop) or a function of the
//! model — and `opts.hidden` leaves it out of the help. `opts.id` names
//! the action for remapping (default: the message's text, `"move:1"`).
//!
//! From the one table come:
//!
//! - the **bindings**: `compile_keys` and `dispatch_chord`, which tries the
//!   focused node's contexts innermost first, then predicates, then
//!   global, and waits on the prefix of a sequence;
//! - the **help** (`help_sections`), grouped by context;
//! - the **palette** (`palette_entries`, `fuzzy_score`, `fuzzy_filter`);
//! - the **fuzzer's vocabulary** (`chord_vocabulary`);
//! - **remapping** from a `keys.toml` (`remap`), validated against the table;
//! - the **boot check** (`check_keys`): a chord bound twice in one
//!   context, a chord that is also the start of a sequence there, a
//!   chord that does not parse, a key without a description, and a
//!   message no arm handles — each named.

use lib.message { message_of, message_text, message_spec_tag }

let NAMED_KEYS = ["enter", "esc", "tab", "backspace", "delete", "insert", "space", "up", "down", "left", "right",
    "home", "end", "pgup", "pgdown", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12",
    "back", "forward"]

let KEY_NAME_ALIASES = #{ "escape": "esc", "return": "enter", "ret": "enter", "cr": "enter", "del": "delete", "ins": "insert",
    "bs": "backspace", "pageup": "pgup", "pagedown": "pgdown", "pgdn": "pgdown", "arrowup": "up", "arrowdown": "down",
    "arrowleft": "left", "arrowright": "right", " ": "space", "spacebar": "space" }

let KEY_MODIFIERS = ["ctrl", "alt", "shift", "super"]
let KEY_MODIFIER_ALIASES = { control: "ctrl", ctl: "ctrl", c: "ctrl", meta: "alt", m: "alt", option: "alt", opt: "alt", a: "alt", s: "shift", cmd: "super", win: "super" }

let SHIFT = "shift"
let CTRL = "ctrl"
let ALT = "alt"

// How a chord is written: modifiers joined to their key by "+", the
// chords of a sequence apart by a space. The plus key and the space bar
// are written "+" and "space".
let MODIFIER_JOINER = "+"
let SEQUENCE_SEPARATOR = " "
let PLUS_KEY = "+"
let SPACE_CHARACTER = " "
let SPACE_KEY = "space"

let EMPTY_CHORD_MESSAGE = "an empty chord"

// A binding's context when it has no `when`, and the start of the name
// of a predicate's context (`"when#3"` for the fourth binding's).
let GLOBAL_CONTEXT = "global"
let PREDICATE_CONTEXT_PREFIX = "when#"

// Between a context and a chord in the lookup tables' keys: a character
// neither can hold.
let LOOKUP_KEY_SEPARATOR = "\u{1f}"

// The help section the global bindings are listed in, shown first.
let GENERAL_SECTION_TITLE = "General"

// The runtime's own actions the palette leaves out: they act on a focused
// control, or on the palette itself.
let BUILTIN_TAGS_NOT_IN_PALETTE = ["heddle.activate", "heddle.choose", "heddle.scroll", "heddle.palette_move", "heddle.palette_run", "heddle.close", "heddle.palette"]

// The fuzzy score: points for each letter matched, more when it follows
// the letter before or starts a word, less the letters skipped before
// the first match (up to MOST_SKIPPED_COUNTED).
let MATCH_POINTS = 10
let CONSECUTIVE_POINTS = 15
let WORD_START_POINTS = 20
let MOST_SKIPPED_COUNTED = 10

// `fuzzy_filter` sorts one number an item: its score negated, times
// RANK_SPAN, plus its index (so there are fewer items than RANK_SPAN).
let RANK_SPAN = 10000000

// How many action ids a remapping problem lists.
let ACTIONS_LISTED_IN_PROBLEM = 12

fn is_lowercase_letter_key(name) = str.length(name) == 1 && name >= "a" && name <= "z"
fn is_uppercase_letter_key(name) = str.length(name) == 1 && name >= "A" && name <= "Z"

fn parse_single_chord(chord_text) = {
    // one chord of a sequence: "ctrl+shift+x"
    if chord_text == "" => return Err(EMPTY_CHORD_MESSAGE)
    let raw = if chord_text == PLUS_KEY => [PLUS_KEY] else if ends_with(chord_text, "++") => str.split(str.substring(chord_text, 0, str.length(chord_text) - 2), MODIFIER_JOINER) + [PLUS_KEY] else => str.split(chord_text, MODIFIER_JOINER)
    let part_count = len(raw)
    let mut modifiers = []
    for i in 0..(part_count - 1) {
        let written = str.to_lower(raw[i])
        let modifier = map_get_or(KEY_MODIFIER_ALIASES, written, written)
        if !contains(KEY_MODIFIERS, modifier) => return Err("\"" + raw[i] + "\" is not a modifier in \"" + chord_text + "\"")
        if !contains(modifiers, modifier) => { modifiers = modifiers + [modifier] }
    }
    let key_text = raw[part_count - 1]
    let lowered = str.to_lower(key_text)
    let named = map_get_or(KEY_NAME_ALIASES, lowered, lowered)
    let mut key = ""
    if contains(NAMED_KEYS, named) => { key = named }
    else if len(str.graphemes(key_text)) == 1 => { key = key_text }
    else => return Err("\"" + key_text + "\" is not a key name in \"" + chord_text + "\"")
    // shift+letter is the capital; a capital with ctrl or alt is shift+letter
    if contains(modifiers, SHIFT) && is_lowercase_letter_key(key) && !contains(modifiers, CTRL) && !contains(modifiers, ALT) => {
        key = str.to_upper(key)
        modifiers = filter(modifiers, (modifier) => modifier != SHIFT)
    }
    // "Ctrl+D" is written for ctrl+d; ctrl+shift+d says shift itself
    if is_uppercase_letter_key(key) && (contains(modifiers, CTRL) || contains(modifiers, ALT)) => { key = str.to_lower(key) }
    let mut ordered = []
    for modifier in KEY_MODIFIERS { if contains(modifiers, modifier) => { ordered = ordered + [modifier] } }
    Ok(join(ordered + [key], MODIFIER_JOINER))
}

/// A chord in its one spelling (`"Ctrl+D"` → `"ctrl+d"`, `"shift+a"` →
/// `"A"`, `"escape"` → `"esc"`), sequences space-separated: `Ok(text)`,
/// or `Err` naming what does not parse.
share fn parse_chord(written) = {
    if typeof(written) != "String" => return Err("a chord must be text, got " + typeof(written))
    // the common case, already in its spelling: one character or a named key
    if len(str.graphemes(written)) == 1 && written != SPACE_CHARACTER => return Ok(written)
    if contains(NAMED_KEYS, written) => return Ok(written)
    if written == SPACE_CHARACTER => return Ok(SPACE_KEY)
    let trimmed = str.trim(written)
    let mut chords = []
    for part in str.split(trimmed, SEQUENCE_SEPARATOR) {
        if part == "" => continue
        match parse_single_chord(part) {
            Ok(chord) => { chords = chords + [chord] },
            Err(error) => return Err(error)
        }
    }
    if len(chords) == 0 => Err(EMPTY_CHORD_MESSAGE) else => Ok(join(chords, SEQUENCE_SEPARATOR))
}

/// The chord a decoded key event names: `key` (`"a"`, `"A"`, `"enter"`,
/// `"f5"`, `"中"`) with `mods` (any of `"ctrl"`, `"alt"`, `"shift"`,
/// `"super"`), in `parse_chord`'s spelling — what a TTY backend puts in a
/// key event. `()` for a key name it cannot read.
share fn chord_of(key_name, mods = []) = {
    let name = if key_name == SPACE_CHARACTER => SPACE_KEY else => key_name
    let joined = join(mods + [name], MODIFIER_JOINER)
    match parse_chord(if len(mods) == 0 => name else => joined) {
        Ok(chord) => chord,
        Err(error) => ()
    }
}

/// A chord's sequence as a list of single chords.
share fn chord_sequence(chord) = str.split(chord, SEQUENCE_SEPARATOR)

/// Is `chord` a printable character a text input owns (no ctrl or alt)?
share fn is_printable_chord(chord) = chord == SPACE_KEY || (!str.contains(chord, MODIFIER_JOINER) && len(str.graphemes(chord)) == 1 && !contains(NAMED_KEYS, chord)) || chord == PLUS_KEY

/// A binding: `keys` (a chord or a list), a `description` for the help
/// and the palette, the `message` it sends (`"tag:arg"`, a map, or a
/// `msg`), and `opts` (`when`, `hidden`, `id`, `group`).
share fn key(keys, description, message, opts = #{}) = {
    let chords = if typeof(keys) == "List" => keys else => [keys]
    let parsed_message = message_of(message)
    { keys: chords, desc: description, msg: parsed_message, when: opts.when, hidden: opts.hidden == true,
       id: opts.id ?? message_text(parsed_message), group: opts.group }
}

/// The runtime's own bindings. A program binding of the same chord in
/// the same context replaces one of these.
share let BUILTIN_KEYS = [
    key(["tab"], "Next control", "heddle.focus:1", { group: "Moving" }),
    key(["shift+tab"], "Previous control", "heddle.focus:-1", { group: "Moving" }),
    key(["?"], "Show the keys", "heddle.help", { group: "Help" }),
    key(["ctrl+p", ":"], "Command palette", "heddle.palette", { group: "Help" }),
    key(["esc"], "Close", "heddle.close", { when: "overlay" }),
    key(["ctrl+c"], "Quit", "heddle.quit", { hidden: true }),
    key(["enter", "space"], "Activate", "heddle.activate", { when: "button", hidden: true }),
    key(["enter", "space"], "Toggle", "heddle.activate", { when: "checkbox", hidden: true }),
    key(["enter", "space"], "Choose", "heddle.activate", { when: "radio", hidden: true }),
    key(["down", "right", "space"], "Next option", "heddle.choose:1", { when: "select", hidden: true }),
    key(["up", "left"], "Previous option", "heddle.choose:-1", { when: "select", hidden: true }),
    key(["up"], "Scroll up", "heddle.scroll:-1", { when: "log", hidden: true }),
    key(["down"], "Scroll down", "heddle.scroll:1", { when: "log", hidden: true }),
    key(["pgup"], "Page up", "heddle.scroll:page-", { when: "log", hidden: true }),
    key(["pgdown"], "Page down", "heddle.scroll:page+", { when: "log", hidden: true }),
    key(["home"], "To the start", "heddle.scroll:start", { when: "log", hidden: true }),
    key(["end"], "Follow the end", "heddle.scroll:end", { when: "log", hidden: true }),
    key(["up"], "Scroll up", "heddle.scroll:-1", { when: "region", hidden: true }),
    key(["down"], "Scroll down", "heddle.scroll:1", { when: "region", hidden: true }),
    key(["pgup"], "Page up", "heddle.scroll:page-", { when: "region", hidden: true }),
    key(["pgdown"], "Page down", "heddle.scroll:page+", { when: "region", hidden: true }),
    key(["home"], "To the start", "heddle.scroll:start", { when: "region", hidden: true }),
    key(["end"], "To the end", "heddle.scroll:end", { when: "region", hidden: true }),
    key(["up"], "Previous", "heddle.palette_move:-1", { when: "palette", hidden: true }),
    key(["down"], "Next", "heddle.palette_move:1", { when: "palette", hidden: true }),
    key(["enter"], "Run", "heddle.palette_run", { when: "palette", hidden: true })
]

fn context_name_of_when(when, index) = {
    if when == () => GLOBAL_CONTEXT
    else if typeof(when) == "String" => when
    else => PREDICATE_CONTEXT_PREFIX + to_string(index)
}

/// A binding's context name: `"global"`, the named context, or
/// `"when#index"` for a predicate (the binding's index in the table).
share fn binding_context_name(binding, index) = context_name_of_when(binding.when, index)

fn context_chord_lookup_key(context, sequence) = context + LOOKUP_KEY_SEPARATOR + sequence

/// The table ready to dispatch: `#{ bindings, exact, prefixes, preds }`,
/// with the built-in keys a program binding does not replace (unless
/// `builtins` is false). Chords that do not parse are left out here;
/// `check_keys` names them.
share fn compile_keys(table, builtins = true) = {
    let mut exact = #{}
    let mut claimed = #{}
    let mut bindings = []
    let mut predicates = []
    for (index, binding) in enumerate(table) {
        let context = binding_context_name(binding, index)
        for written in binding.keys {
            match parse_chord(written) {
                Ok(chord) => { claimed = map_set(claimed, context_chord_lookup_key(context, chord), true) },
                Err(error) => ()
            }
        }
    }
    let all_bindings = if builtins => {
        let kept = filter(map(BUILTIN_KEYS, (binding) => map_set(binding, "keys", filter(binding.keys, (written) => {
            let chord = unwrap_or(parse_chord(written), written)
            !map_has_key(claimed, context_chord_lookup_key(context_name_of_when(binding.when, 0), chord))
        }))), (binding) => len(binding.keys) > 0)
        table + map(kept, (binding) => map_set(binding, "builtin", true))
    } else => table
    let mut prefixes = #{}
    for (index, binding) in enumerate(all_bindings) {
        let context = binding_context_name(binding, index)
        if typeof(binding.when) == "Function" => { predicates = predicates + [(context, binding.when)] }
        for written in binding.keys {
            match parse_chord(written) {
                Ok(chord) => {
                    let lookup_key = context_chord_lookup_key(context, chord)
                    if !map_has_key(exact, lookup_key) => { exact = map_set(exact, lookup_key, index) }
                    let sequence = chord_sequence(chord)
                    for length in 1..len(sequence) { prefixes = map_set(prefixes, context_chord_lookup_key(context, join(take(sequence, length), SEQUENCE_SEPARATOR)), true) }
                },
                Err(error) => ()
            }
        }
        bindings = bindings + [map_set(binding, "ctx", context)]
    }
    { bindings: bindings, exact: exact, prefixes: prefixes, preds: predicates }
}

/// The contexts a key is tried in, in order: the focused node's contexts
/// innermost first, then each predicate that holds for `model`, then
/// `"global"`.
share fn active_contexts(compiled, focus_contexts, model) = {
    let mut contexts = reverse(focus_contexts)
    for (name, predicate) in compiled.preds {
        let holds = match attempt(() => predicate(model)) { Ok(answer) => answer == true, Err(error) => false }
        if holds => { contexts = contexts + [name] }
    }
    contexts + [GLOBAL_CONTEXT]
}

/// Look up `chord` after the `pending` prefix (a list of chords) in the
/// active contexts: `#{ binding, pending }` — the binding that fires
/// (or `()`) and the prefix to wait on next. A prefix that leads nowhere
/// is dropped and the chord tried alone.
share fn dispatch_chord(compiled, pending, chord, contexts) = {
    let exact = compiled.exact
    let prefixes = compiled.prefixes
    let sequence = join(pending + [chord], SEQUENCE_SEPARATOR)
    for context in contexts {
        let binding_index = map_get(exact, context_chord_lookup_key(context, sequence))
        if binding_index != () => return { binding: compiled.bindings[binding_index], pending: [] }
    }
    for context in contexts {
        if map_has_key(prefixes, context_chord_lookup_key(context, sequence)) => return { binding: (), pending: pending + [chord] }
    }
    if len(pending) > 0 => dispatch_chord(compiled, [], chord, contexts) else => { binding: (), pending: [] }
}

// ── help and the palette ─────────────────────────────────────────────

fn chords_label(written_chords) = join(map(written_chords, (written) => unwrap_or(parse_chord(written), written)), ", ")

fn help_section_title(context) = {
    if context == GLOBAL_CONTEXT => GENERAL_SECTION_TITLE
    else if starts_with(context, PREDICATE_CONTEXT_PREFIX) => "In context"
    else => str.capitalize(context)
}

/// The help overlay's content: `[#{ title, rows: [(keys, description)] }]`,
/// one section per context (a binding's `group` overrides), general
/// first, hidden keys left out.
share fn help_sections(table, builtins = true) = {
    let compiled = compile_keys(table, builtins)
    let mut order = []
    let mut rows = #{}
    for binding in compiled.bindings {
        if binding.hidden => continue
        let title = binding.group ?? help_section_title(binding.ctx)
        if !contains(order, title) => { order = order + [title] }
        rows = map_set(rows, title, map_get_or(rows, title, []) + [(chords_label(binding.keys), binding.desc)])
    }
    let firsts = filter(order, (title) => title == GENERAL_SECTION_TITLE)
    map(firsts + filter(order, (title) => title != GENERAL_SECTION_TITLE), (title) => { title: title, rows: map_get(rows, title) })
}

/// Every described action, for the command palette: `[#{ label, keys,
/// msg, id, ctx }]` (runtime built-ins that only make sense on a focused
/// control are left out).
share fn palette_entries(table, builtins = true) = {
    let compiled = compile_keys(table, builtins)
    let mut palette = []
    for binding in compiled.bindings {
        let description = binding.desc
        if description == () || description == "" => continue
        let tag = binding.msg.tag
        if binding.builtin == true && contains(BUILTIN_TAGS_NOT_IN_PALETTE, tag) => continue
        palette = palette + [{ label: description, keys: chords_label(binding.keys), msg: binding.msg, id: binding.id, ctx: binding.ctx }]
    }
    palette
}

fn is_word_start_after(previous) = previous == "" || previous == " " || previous == "-" || previous == "_" || previous == ":" || previous == "." || previous == "/"

// The greedy score of `query_glyphs` in `text_glyphs` from `start`.
fn fuzzy_score_from_start(query_glyphs, text_glyphs, start) = {
    let mut matched = 0
    let mut score = 0
    let mut last_match = -2
    let mut index = start
    while index < len(text_glyphs) && matched < len(query_glyphs) {
        if text_glyphs[index] == query_glyphs[matched] => {
            score = score + MATCH_POINTS
            if last_match == index - 1 => { score = score + CONSECUTIVE_POINTS }
            let previous = if index == 0 => "" else => text_glyphs[index - 1]
            if is_word_start_after(previous) => { score = score + WORD_START_POINTS }
            last_match = index
            matched = matched + 1
        }
        index = index + 1
    }
    if matched < len(query_glyphs) => () else => score - min(start, MOST_SKIPPED_COUNTED)
}

/// How well `query` matches `text` as a subsequence, ignoring case:
/// higher is better, `()` for no match. Consecutive letters and letters
/// at a word's start score more; letters skipped before the first match
/// cost a little. Every place the first letter occurs is tried.
share fn fuzzy_score(query, text) = {
    let query_glyphs = str.graphemes(str.to_lower(query))
    if len(query_glyphs) == 0 => return 0
    let text_glyphs = str.graphemes(str.to_lower(text))
    let mut best = ()
    for (start, glyph) in enumerate(text_glyphs) {
        if glyph == query_glyphs[0] => {
            let score = fuzzy_score_from_start(query_glyphs, text_glyphs, start)
            if score != () && (best == () || score > best) => { best = score }
        }
    }
    best
}

/// The items whose `text_of(item)` matches `query`, best first (ties in
/// their original order). An empty query keeps every item.
share fn fuzzy_filter(items, query, text_of) = {
    if query == "" => return items
    let mut ranks = []
    for (index, item) in enumerate(items) {
        let score = fuzzy_score(query, text_of(item))
        if score != () => { ranks = ranks + [(0 - score) * RANK_SPAN + index] }
    }
    map(sort(ranks), (rank) => items[((rank % RANK_SPAN) + RANK_SPAN) % RANK_SPAN])
}

/// Every chord in the table (and the built-ins), for the fuzzer.
share fn chord_vocabulary(table, builtins = true) = {
    let compiled = compile_keys(table, builtins)
    let mut chords = []
    for binding in compiled.bindings {
        for written in binding.keys {
            match parse_chord(written) {
                Ok(chord) => { if !contains(chords, chord) => { chords = chords + [chord] } },
                Err(error) => ()
            }
        }
    }
    chords
}

// ── remapping ────────────────────────────────────────────────────────

/// The table with actions rebound from a parsed `keys.toml` (a map of
/// action id → chord or chords, at the top level or under `[keys]`):
/// `Ok(table)`, or `Err(problems)` naming each unknown action and each
/// chord that does not parse.
share fn remap(table, document) = {
    if document == () => return Ok(table)
    let section = if document.keys != () && typeof(document.keys) != "String" && typeof(document.keys) != "List" => document.keys else => document
    let ids = map(table, (binding) => binding.id)
    let mut problems = []
    let mut remapped = table
    for (action, value) in entries(section) {
        if !contains(ids, action) => {
            problems = problems + ["keys.toml remaps \"" + action + "\", which is not an action (actions: " + join(take(ids, ACTIONS_LISTED_IN_PROBLEM), ", ") + ")"]
            continue
        }
        let chords = if typeof(value) == "List" => value else => [value]
        let mut all_parse = true
        for chord in chords {
            match parse_chord(if typeof(chord) == "String" => chord else => show(chord)) {
                Ok(parsed) => (),
                Err(error) => {
                    problems = problems + ["keys.toml: \"" + action + "\" = " + show(chord) + ": " + error]
                    all_parse = false
                }
            }
        }
        if all_parse => { remapped = map(remapped, (binding) => if binding.id == action => map_set(binding, "keys", map(chords, (chord) => show(chord))) else => binding) }
    }
    if len(problems) > 0 => Err(problems) else => Ok(remapped)
}

/// Read and apply a `keys.toml` from `path` if it exists: `Ok(table)`
/// (unchanged when there is no file), or `Err(problems)`.
share fn remap_file(table, path) = {
    if !fs.exists(path) => return Ok(table)
    match fs.read_file(path) {
        Err(error) => Err(["cannot read " + path + ": " + error]),
        Ok(text) => match toml.parse(text) {
            Err(error) => Err([path + " is not valid TOML: " + error]),
            Ok(document) => remap(table, document)
        }
    }
}

// ── the boot check ───────────────────────────────────────────────────

fn binding_description_text(binding) = {
    let description = binding.desc
    "\"" + (if description == () => "" else => show(description)) + "\" (" + binding.id + ")"
}

/// Every problem with a key table, as text naming the chord, the
/// context, and the bindings involved: a chord that does not parse, a
/// binding without a description, one chord bound twice in one context,
/// a chord that is also the start of a sequence in its context, and —
/// when `tags` (the message tags the program's arms handle) is given —
/// a message no arm handles. Empty when the table is sound.
share fn check_keys(table, tags = ()) = {
    let mut problems = []
    let mut seen = #{}
    let mut bound_chords = []
    for (index, binding) in enumerate(table) {
        let context = binding_context_name(binding, index)
        let description = binding.desc
        if description == () || description == "" => { problems = problems + ["key " + show(binding.keys) + " has no description"] }
        if tags != () => {
            let tag = binding.msg.tag
            if tag != () && !starts_with(show(tag), "heddle.") && !contains(tags, tag) => {
                problems = problems + ["no arm handles \"" + show(tag) + "\", which " + chords_label(binding.keys) + " sends (" + show(description) + ")"]
            }
        }
        for written in binding.keys {
            match parse_chord(written) {
                Err(error) => { problems = problems + ["key " + show(written) + " of " + binding_description_text(binding) + ": " + error] },
                Ok(chord) => {
                    let lookup_key = context_chord_lookup_key(context, chord)
                    let earlier = map_get(seen, lookup_key)
                    if earlier != () && earlier != index => {
                        problems = problems + ["conflict: \"" + chord + "\" is bound twice in context " + context + ": " + binding_description_text(table[earlier]) + " and " + binding_description_text(binding)]
                    } else if earlier == () => { seen = map_set(seen, lookup_key, index) }
                    bound_chords = bound_chords + [(context, chord, index)]
                }
            }
        }
    }
    for (context, chord, index) in bound_chords {
        for (other_context, longer_chord, other_index) in bound_chords {
            if context == other_context && chord != longer_chord && starts_with(longer_chord, chord + SEQUENCE_SEPARATOR) => {
                problems = problems + ["conflict: \"" + chord + "\" in context " + context + " is also the start of \"" + longer_chord + "\": " + binding_description_text(table[index]) + " and " + binding_description_text(table[other_index])]
            }
        }
    }
    problems
}
