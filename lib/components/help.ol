//! help — the keys overlay, built from the key table.

use lib.view { dialog, column, row, text, rich, viewport, made_with }
use lib.text { text_width, pad_right }

/// The widest the keys column grows: a longer list of chords wraps onto
/// more lines at its commas, so the descriptions keep their room.
share let HELP_KEYS_MAX_WIDTH = 18

// A section's row is `(keys, description)`.
let ROW_KEYS = 0
let ROW_DESCRIPTION = 1

// A keys label (`"f5, ctrl+r, alt+enter"`) as lines of at most `width`
// columns, broken after a comma; a single chord wider than `width` keeps a
// line of its own.
fn wrap_help_keys_label(label, width) = {
    let parts = str.split(label, ", ")
    let mut lines = []
    let mut line = ""
    for (index, part) in enumerate(parts) {
        let piece = if index < len(parts) - 1 => part + "," else => part
        let candidate = if line == "" => piece else => line + " " + piece
        if line != "" && text_width(candidate) > width => {
            lines = lines + [line]
            line = piece
        } else => { line = candidate }
    }
    if line != "" => lines + [line] else => lines
}

/// The help overlay for `sections` (from `help_sections`): each section's
/// title, then its keys and what they do, the keys in one aligned column
/// no wider than `HELP_KEYS_MAX_WIDTH` (a longer list wraps under itself).
share fn help_view(sections, key = "heddle:help") = {
    let widest = fold(sections, 0, (widest_so_far, section) => fold(section.rows, widest_so_far, (widest_yet, key_row) => max(widest_yet, text_width(key_row[ROW_KEYS]))))
    let keys_width = min(widest, HELP_KEYS_MAX_WIDTH)
    let mut children = []
    for (section_index, section) in enumerate(sections) {
        children = children + [text(key + ":title:" + to_string(section_index), section.title, { style: "bold" })]
        for (row_index, key_row) in enumerate(section.rows) {
            let row_key = key + ":row:" + to_string(section_index) + ":" + to_string(row_index)
            for (line_index, keys_line) in enumerate(wrap_help_keys_label(key_row[ROW_KEYS], keys_width)) {
                let line_key = if line_index == 0 => row_key else => row_key + ":" + to_string(line_index)
                children = children + [rich([(pad_right(keys_line, keys_width) + "  ", "accent"), (if line_index == 0 => key_row[ROW_DESCRIPTION] else => "", ())], { key: line_key, truncate: "end" })]
            }
        }
    }
    // olang's signature, after a blank line, at the foot of the keys
    let signed = children + [text(key + ":gap", ""), made_with(key + ":made")]
    dialog("Keys", viewport(key + ":body", column(signed), (), { label: "Keys" }), [("Close", "heddle.close")], { key: key })
}
