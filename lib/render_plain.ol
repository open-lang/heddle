//! render_plain — the same view as lines, for a pipe, a CI log, `TERM=dumb`.
//!
//! Plain rendering prints only what changed, as lines, and never an
//! escape sequence (every text is sanitized):
//!
//! - a status line or a toast prints its text when the text changes;
//! - a progress bar prints at each 10% step (`label: 40%`); a spinner or
//!   an indeterminate bar prints its label once, and again if it changes;
//! - a log prints each new line once;
//! - text, lists, tables, trees, and dialogs print when the program is
//!   idle (no effect in flight, no timer pending) and their content is not
//!   what was last printed for them;
//! - on exit (`plain_renderer_final_step`) whatever has not been printed in its final
//!   form is, controls included (`label: value`).
//!
//! The state remembers, by node key (or role and position for a node
//! without one), what was printed.

use lib.view { role_of, key_of, prop, prop_or, children_of, walk, label_of }
use lib.text { sanitize, expand_tabs, text_width, pad_right, spans_text }
use lib.leaf { table_row_count, table_row_at, table_cell_value, cell_spans, item_text }
use lib.components.tree { tree_rows }
use lib.components.log { log_count, log_line, log_lines }

// When a node's plain form prints: when it changes, at each progress
// step, as lines are added, once the program is idle, or only at exit.
let POLICY_CHANGE = "change"
let POLICY_STEP = "step"
let POLICY_APPEND = "append"
let POLICY_SETTLE = "settle"
let POLICY_FINAL = "final"

// A table's column is no wider than this, and columns (and the texts of
// a row) are this far apart.
let TABLE_COLUMN_WIDTH_LIMIT = 40
let COLUMN_GAP = "  "

// A progress bar prints once for each of this many steps (every 10%).
let PROGRESS_STEPS = 10.0

/// A fresh plain renderer state.
share fn new_plain_renderer_state() = { printed: #{}, steps: #{}, logs: #{} }

fn plain_content_text(content) = {
    if content == () => ""
    else if typeof(content) == "String" => content
    else if typeof(content) == "List" => join(map(content, (span) => if typeof(span) == "String" => span else => show(span[0])), "")
    else => show(content)
}

fn plain_clean_text(content_text) = sanitize(expand_tabs(str.replace(str.replace(content_text, "\r\n", "\n"), "\r", "\n")))

fn plain_text_lines(content_text) = str.split(plain_clean_text(content_text), "\n")

fn plain_log_line_text(log_item) = plain_content_text(if typeof(log_item) == "Tuple" => [log_item] else => log_item)

fn plain_table_lines(node) = {
    let columns = prop_or(node, "columns", [])
    let row_count = table_row_count(node)
    let header = map(columns, (column) => sanitize(show(column.title ?? ""), false))
    let body = map(range(0, row_count), (row_index) => plain_table_row_cells(table_row_at(node, row_index), columns))
    let rows_with_header = [header] + body
    let mut widths = []
    for i in 0..len(columns) { widths = widths + [min(TABLE_COLUMN_WIDTH_LIMIT, fold(rows_with_header, 0, (widest, cells) => max(widest, text_width(cells[i]))))] }
    map(rows_with_header, (cells) => str.trim_end(join(map(enumerate(cells), (index_and_cell) => pad_right(index_and_cell[1], widths[index_and_cell[0]])), COLUMN_GAP)))
}

fn plain_table_row_cells(row, columns) = map(enumerate(columns), (index_and_column) => spans_text(cell_spans(table_cell_value(row, index_and_column[1], index_and_column[0]))))

// A node's plain form: `(policy, lines)` with policy one of "change",
// "step", "append", "settle", "final", or () for nodes printed by nothing.
fn plain_form_of_node(node) = {
    let role = role_of(node)
    let label = prop(node, "label")
    if role == "status" => (POLICY_CHANGE, plain_text_lines(plain_content_text(prop(node, "content"))))
    else if role == "text" => (if prop(node, "live") == true => POLICY_CHANGE else => POLICY_SETTLE, plain_text_lines(plain_content_text(prop(node, "content"))))
    else if role == "progressbar" => {
        let clean_label = if label == () => "" else => sanitize(show(label), false)
        let value = prop(node, "value")
        if value == () => (if clean_label == "" => ((), []) else => (POLICY_CHANGE, [clean_label + "…"]))
        else => (POLICY_STEP, [(if clean_label == "" => "" else => clean_label + ": ") + to_string(to_int(clamp(to_float(value), 0.0, 1.0) * 100.0)) + "%"])
    }
    else if role == "log" => (POLICY_APPEND, prop_or(node, "lines", []))
    else if role == "list" => {
        let items = prop(node, "items")
        let item_count = if items != () => len(items) else => prop_or(node, "count", 0)
        let row_of_index = prop(node, "row")
        let mut item_lines = []
        for i in 0..item_count { item_lines = item_lines + [item_text(if items != () => items[i] else => row_of_index(i))] }
        (POLICY_SETTLE, item_lines)
    }
    else if role == "table" => (POLICY_SETTLE, plain_table_lines(node))
    else if role == "tree" => (POLICY_SETTLE, map(tree_rows(prop_or(node, "roots", []), prop_or(node, "state", #{})), (tree_row) => str.repeat("  ", tree_row.depth) + sanitize(show(tree_row.label), false)))
    else if role == "dialog" => {
        let body = filter(walk(node), (inner) => role_of(inner) == "text")
        let button_labels = map(filter(walk(node), (inner) => role_of(inner) == "button"), (inner) => "[" + sanitize(show(prop_or(inner, "label", "")), false) + "]")
        (POLICY_SETTLE, ["== " + sanitize(show(prop_or(node, "title", "")), false) + " =="] + flatten(map(body, (inner) => plain_text_lines(plain_content_text(prop(inner, "content"))))) + (if len(button_labels) > 0 => [join(button_labels, " ")] else => []))
    }
    else if role == "input" => (POLICY_FINAL, [(if label == () => "" else => sanitize(show(label), false) + ": ") + sanitize(prop_or(node, "state", #{}).value ?? "", false)])
    else if role == "checkbox" || role == "radio" => (POLICY_FINAL, [(if prop(node, "checked") == true => "[x] " else => "[ ] ") + sanitize(show(prop_or(node, "label", "")), false)])
    else if role == "select" => {
        let options = prop_or(node, "options", [])
        let selected_index = prop_or(node, "at", 0)
        (POLICY_FINAL, [(if label == () => "" else => sanitize(show(label), false) + ": ") + (if selected_index >= 0 && selected_index < len(options) => sanitize(show(options[selected_index]), false) else => "")])
    }
    else => ((), [])
}

fn plain_node_id(node, index) = {
    let key = key_of(node)
    if key != () => show(key) else => role_of(node) + "#" + to_string(index)
}

// What prints: each node on its own, except that a dialog prints with
// everything inside it, and the texts of a row print as one line.
fn plain_printable_items(node) = {
    if node == () => return []
    let role = role_of(node)
    if role == "dialog" => return [{ node: node }]
    let children = filter(children_of(node), (child) => child != ())
    if role == "group" && prop(node, "dir") == "row" => {
        let texts = filter(children, (child) => role_of(child) == "text")
        let others = filter(children, (child) => role_of(child) != "text")
        let head = if len(texts) > 0 => [{ row: node, texts: texts }] else => []
        return head + flatten(map(others, (child) => plain_printable_items(child)))
    }
    [{ node: node }] + flatten(map(children, (child) => plain_printable_items(child)))
}

fn plain_form_of_row_texts(texts) = (POLICY_SETTLE, [str.trim_end(join(filter(map(texts, (text_node) => plain_text_lines(plain_content_text(prop(text_node, "content")))[0]), (line) => line != ""), COLUMN_GAP))])

fn plain_renderer_turn(state_before, tree, idle, final_, announcements) = {
    let mut state = state_before
    let mut lines = map(announcements, (announcement) => sanitize(show(announcement), false))
    if tree == () => return (state, lines)
    let items = plain_printable_items(tree)
    for (index, item) in enumerate(items) {
        let node = item.row ?? item.node
        let (policy, form) = if item.row != () => plain_form_of_row_texts(item.texts) else => plain_form_of_node(node)
        if policy == () => continue
        let id = (if item.row != () => "row:" else => "") + plain_node_id(node, index)
        let printed = map_get(state.printed, id)
        if policy == POLICY_CHANGE => {
            if form != printed && !(len(form) == 1 && form[0] == "") => {
                lines = lines + form
                state = map_set(state, "printed", map_set(state.printed, id, form))
            }
        } else if policy == POLICY_STEP => {
            let value = prop(node, "value")
            let step = to_int(clamp(to_float(value), 0.0, 1.0) * PROGRESS_STEPS)
            let last_step = map_get(state.steps, id)
            if last_step == () || step != last_step || (final_ && form != printed) => {
                lines = lines + form
                state = map_set(map_set(state, "steps", map_set(state.steps, id, step)), "printed", map_set(state.printed, id, form))
            }
        } else if policy == POLICY_APPEND => {
            // `form` is the log itself (a list or a log state): print the
            // lines after the last one printed, found by count and content
            let seen = map_get_or(state.logs, id, { n: 0, last: () })
            let seen_count = seen.n
            let last_line = seen.last
            let total = log_count(form)
            let mut start = seen_count
            if last_line != () && (seen_count > total || seen_count == 0 || log_line(form, seen_count - 1) != last_line) => {
                // a capped log dropped its head: find the last printed line
                let mut line_index = total - 1
                let mut found = -1
                while line_index >= 0 && found < 0 {
                    if log_line(form, line_index) == last_line => { found = line_index }
                    line_index = line_index - 1
                }
                start = found + 1
            }
            for line_index in start..total { lines = lines + [sanitize(plain_log_line_text(log_line(form, line_index)), false)] }
            state = map_set(state, "logs", map_set(state.logs, id, { n: total, last: if total > 0 => log_line(form, total - 1) else => () }))
        } else if policy == POLICY_SETTLE => {
            if (idle || final_) && form != printed && !(len(form) == 0) && !(len(form) == 1 && form[0] == "") => {
                lines = lines + form
                state = map_set(state, "printed", map_set(state.printed, id, form))
            }
        } else if policy == POLICY_FINAL && final_ => {
            if form != printed => {
                lines = lines + form
                state = map_set(state, "printed", map_set(state.printed, id, form))
            }
        }
    }
    (state, lines)
}

/// One turn of plain output for view `tree`: `(state, lines)`. `idle` is
/// true when nothing is in flight; announcements print as they come.
share fn plain_renderer_step(state, tree, idle, announcements = []) = plain_renderer_turn(state, tree, idle, false, announcements)

/// The last of plain output, at exit: everything not yet printed in its
/// final form.
share fn plain_renderer_final_step(state, tree, announcements = []) = plain_renderer_turn(state, tree, true, true, announcements)
