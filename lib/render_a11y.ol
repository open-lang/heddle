//! render_a11y — the linear, announcing stream for a screen reader.
//!
//! The accessible mode keeps the interactive program (the same key table
//! drives it) but writes lines instead of painting a screen, so a
//! terminal screen reader reads each as it arrives and the cursor is left
//! on the line announced:
//!
//! - when focus moves: the node's role, label, position, and value —
//!   `list, branches, 2 of 14, feature`; `table, Files, row 3 of 40,
//!   name: README.md, size: 2 kB, kind: file`; `checkbox, Verbose, checked`;
//!   `edit text, Search, blank`;
//! - when the focused node's position or value changes (a selection
//!   moved, a character typed): the part that changed — `3 of 14, main`;
//! - a status or a toast, politely, when its text changes: `status: …`;
//!   and any text marked `live: true`, as itself;
//! - a dialog when it opens: `dialog, Title. Body. Buttons: OK, Cancel`;
//! - each new line of a log, once; each `announce` effect.

use lib.view { role_of, key_of, prop, prop_or, children_of, walk, label_of, find_key }
use lib.text { sanitize }
use lib.leaf { table_row_count, table_row_at, table_cell_value, cell_words, item_words }
use lib.components.tree { tree_rows }
use lib.components.log { log_count, log_line }

/// A fresh accessible renderer state.
share fn new_accessible_renderer_state() = { focus: (), desc: (), statuses: #{}, dialogs: [], logs: #{} }

fn accessible_clean_text(value) = sanitize(show(value), false)

fn accessible_content_text(content) = {
    if content == () => ""
    else if typeof(content) == "String" => content
    else if typeof(content) == "List" => join(map(content, (span) => if typeof(span) == "String" => span else => show(span[0])), "")
    else => show(content)
}

fn accessible_node_name(node) = {
    let label = label_of(node)
    if label != "" => accessible_clean_text(label) else if key_of(node) != () => accessible_clean_text(key_of(node)) else => ""
}

fn accessible_list_count(node) = {
    let items = prop(node, "items")
    if items != () => len(items) else => prop_or(node, "count", 0)
}

fn accessible_list_item_words(node, index) = {
    let items = prop(node, "items")
    item_words(if items != () => items[index] else => (prop(node, "row"))(index))
}

// A table row's cells as one phrase, each after its column's title,
// empty cells left out — `name: README.md, size: 2 kB, kind: file`.
fn accessible_row_phrase(row, columns) = join(filter(map(enumerate(columns), (index_and_column) => accessible_cell_phrase(row, index_and_column[1], index_and_column[0])), (phrase) => phrase != ""), ", ")

fn accessible_cell_phrase(row, column, index) = {
    let words = cell_words(table_cell_value(row, column, index))
    let title = accessible_clean_text(column.title ?? "")
    if str.trim(words) == "" => "" else if title == "" => words else => title + ": " + words
}

// (role phrase, the changing part) for a focusable node.
fn accessible_role_and_value(node) = {
    let role = role_of(node)
    if role == "list" => {
        let count = accessible_list_count(node)
        let at = prop_or(node, "at", 0)
        ("list", if count == 0 => "empty" else => to_string(at + 1) + " of " + to_string(count) + ", " + accessible_list_item_words(node, clamp(at, 0, count - 1)))
    } else if role == "table" => {
        let count = table_row_count(node)
        let at = prop_or(node, "at", 0)
        let columns = prop_or(node, "columns", [])
        let current_column = prop(node, "col")
        let where_ = if current_column == () || current_column < 0 || current_column >= len(columns) => "" else => ", column " + to_string(current_column + 1) + " of " + to_string(len(columns)) + ", " + accessible_clean_text(columns[current_column].title ?? "")
        ("table", if count == 0 => "empty" else => "row " + to_string(at + 1) + " of " + to_string(count) + ", " + accessible_row_phrase(table_row_at(node, clamp(at, 0, count - 1)), columns) + where_)
    } else if role == "tree" => {
        let rows = tree_rows(prop_or(node, "roots", []), prop_or(node, "state", #{}))
        let at = prop_or(node, "state", #{}).at ?? 0
        if len(rows) == 0 => ("tree", "empty") else => {
            let row = rows[clamp(at, 0, len(rows) - 1)]
            let expansion = if row.branch => (if row.open => ", expanded" else => ", collapsed") else => ""
            ("tree", to_string(at + 1) + " of " + to_string(len(rows)) + ", " + accessible_clean_text(row.label) + expansion + ", level " + to_string(row.depth + 1))
        }
    } else if role == "input" => {
        let value = prop_or(node, "state", #{}).value ?? ""
        let secure = prop(node, "mask") != ()
        let what = if secure => "secure edit text" else => "edit text"
        (what, if value == "" => "blank" else if secure => to_string(len(str.graphemes(value))) + " characters" else => accessible_clean_text(value))
    } else if role == "button" => ("button", if prop(node, "disabled") == true => "dimmed" else => "")
    else if role == "checkbox" => ("checkbox", if prop(node, "checked") == true => "checked" else => "not checked")
    else if role == "radio" => ("radio button", if prop(node, "checked") == true => "selected" else => "not selected")
    else if role == "select" => {
        let options = prop_or(node, "options", [])
        let at = prop_or(node, "at", 0)
        ("pop-up button", if at >= 0 && at < len(options) => accessible_clean_text(options[at]) + ", " + to_string(at + 1) + " of " + to_string(len(options)) else => "")
    } else if role == "log" => ("log", to_string(log_count(prop_or(node, "lines", []))) + " lines")
    else if role == "region" => ("region", "")
    else => (role, "")
}

/// What focus on `node` announces: `role, label, position, value`.
share fn focus_announcement(node) = {
    let (phrase, part) = accessible_role_and_value(node)
    let name = accessible_node_name(node)
    join(filter([phrase, name, part], (s) => s != ""), ", ")
}

fn accessible_dialog_line(node) = {
    let title = accessible_clean_text(prop_or(node, "title", ""))
    let body = join(map(filter(walk(node), (n) => role_of(n) == "text"), (n) => accessible_clean_text(accessible_content_text(prop(n, "content")))), " ")
    let button_labels = map(filter(walk(node), (n) => role_of(n) == "button"), (n) => accessible_clean_text(prop_or(n, "label", "")))
    "dialog, " + title + ". " + body + (if len(button_labels) > 0 => " Buttons: " + join(button_labels, ", ") + "." else => "")
}

/// One turn of accessible output: `(state, lines)` for view `tree`, the
/// laid-out `frame`, the `focus` key, and the turn's announcements.
share fn accessible_renderer_step(state_before, tree, frame, focus, announcements = []) = {
    let mut state = state_before
    let mut lines = []
    if tree == () => return (state, map(announcements, (a) => accessible_clean_text(a)))
    let nodes = walk(tree)
    // dialogs that opened
    let dialog_keys = map(filter(nodes, (n) => role_of(n) == "dialog"), (n) => key_of(n))
    for node in filter(nodes, (n) => role_of(n) == "dialog") {
        if !contains(state.dialogs, key_of(node)) => { lines = lines + [accessible_dialog_line(node)] }
    }
    state = map_set(state, "dialogs", dialog_keys)
    // focus, and what changed at it
    let focused_node = if focus == () => () else => find_key(tree, focus)
    if focused_node != () => {
        let description = focus_announcement(focused_node)
        if focus != state.focus => { lines = lines + [description] }
        else if description != state.desc => {
            let (phrase, part) = accessible_role_and_value(focused_node)
            lines = lines + [if part == "" => description else => part]
        }
        state = map_set(map_set(state, "focus", focus), "desc", description)
    } else => { state = map_set(map_set(state, "focus", ()), "desc", ()) }
    // statuses, politely
    let mut statuses = #{}
    for node in filter(nodes, (n) => role_of(n) == "status" || prop(n, "live") == true) {
        let id = if key_of(node) == () => "status" else => show(key_of(node))
        let status_text = accessible_clean_text(accessible_content_text(prop(node, "content")))
        statuses = map_set(statuses, id, status_text)
        let was = map_get(state.statuses, id)
        if status_text != "" && was != status_text => { lines = lines + [if role_of(node) == "status" => "status: " + status_text else => status_text] }
    }
    state = map_set(state, "statuses", statuses)
    // logs: each new line once
    for node in filter(nodes, (n) => role_of(n) == "log") {
        let id = show(key_of(node))
        let log_lines = prop_or(node, "lines", [])
        let total = log_count(log_lines)
        let seen = map_get_or(state.logs, id, total)
        for line_index in min(seen, total)..total {
            let line = log_line(log_lines, line_index)
            lines = lines + [accessible_clean_text(accessible_content_text(if typeof(line) == "Tuple" => [line] else => line))]
        }
        state = map_set(state, "logs", map_set(state.logs, id, total))
    }
    (state, lines + map(announcements, (a) => accessible_clean_text(a)))
}
