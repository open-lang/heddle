//! palette — the command palette: every described action, fuzzy-searched.
//!
//! The runtime opens it (`ctrl+p`), keeps its state, and runs the chosen
//! action's message; a program can also show one of its own with
//! `palette_view`. The state is `#{ query, at }`: an input state and the
//! selected row among the matches.

use lib.view { dialog, column, input, list_view, text }
use lib.keys { fuzzy_filter }
use lib.components.input { input_state, input_edit }
use lib.components.list { list_move }

// The most matches the palette shows at once.
let PALETTE_MAX_ROWS = 12

/// A fresh palette state.
share fn palette_state() = { query: input_state(""), at: 0 }

/// The entries (from `palette_entries`) matching the state's query.
share fn palette_matches(state, entries) = fuzzy_filter(entries, state.query.value, (entry) => entry.label + " " + entry.keys)

/// The state after an edit to its query (the selection returns to the top).
share fn palette_edit(state, edit_to_apply) = { query: input_edit(state.query, edit_to_apply), at: 0 }

/// The state with the selection moved by `delta` among `match_count` matches.
share fn palette_move(state, match_count, delta) = map_set(state, "at", list_move(state.at, match_count, delta))

/// The chosen entry, or `()`.
share fn palette_choice(state, entries) = {
    let matches = palette_matches(state, entries)
    let at = state.at
    if at >= 0 && at < len(matches) => matches[at] else => ()
}

/// The palette as a dialog: a query input over the matching actions,
/// each with its keys.
share fn palette_view(state, entries, key = "heddle:palette") = {
    let matches = palette_matches(state, entries)
    let rows = map(matches, (entry) => [(entry.label, ()), ("  " + entry.keys, "muted")])
    dialog("Commands", column([
        input(key + ":query", state.query, { placeholder: "Type to search commands", label: "Command" }),
        list_view(key + ":list", rows, state.at, { label: "Commands", empty: "No command matches", rows: min(PALETTE_MAX_ROWS, max(1, len(rows))), focusable: false })
    ], { gap: 1, context: "palette" }), [], { key: key, width: 60 })
}
