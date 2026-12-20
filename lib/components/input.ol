//! input — grapheme-correct editing for `input` and `textarea`.
//!
//! An input's state is `#{ value, cursor, anchor }` in the program's
//! model: the text, the cursor as a grapheme index (0 to the number of
//! clusters), and the other end of a selection (or `()`). `input_edit`
//! applies one edit and answers the new state; the runtime turns keys
//! into edits (`edit_op_of`) and sends them as messages, so the program
//! decides what to do with each one.
//!
//! The cursor moves by grapheme cluster and deletes by grapheme cluster:
//! an emoji family, a flag, and a letter with its accents are one step.
//! A paste is one edit, whatever its length. A single-line input turns
//! newlines and tabs into spaces; both drop the other control characters,
//! which are never data a person meant to type.

use lib.keys { is_printable_chord }
use lib.text { text_width, cell_width }

/// A fresh input state holding `value`, the cursor at its end.
share fn input_state(value = "") = { value: value, cursor: len(str.graphemes(value)), anchor: () }

// A length cap so large that an input without `max_len` never reaches it.
let NO_LENGTH_LIMIT = 1000000000

// The control characters an input drops (tab and newline are handled first).
let CONTROL_CHARACTERS = "[\\x00-\\x08\\x0B-\\x1F\\x7F-\\x9F]"

// A selection range's fields: `(start, end)`, glyph indices.
let RANGE_START = 0
let RANGE_END = 1

/// The text of an input state.
share fn input_value(state) = state.value ?? ""

/// An edit: `#{ op, text }`.
share fn edit(op, text_ = ()) = { op: op, text: text_ }

fn clean_input_text(raw_text, multiline) = {
    let unix_text = str.replace(str.replace(raw_text, "\r\n", "\n"), "\r", "\n")
    let spaced_text = if multiline => str.replace(unix_text, "\t", "    ")
        else => str.replace(str.replace(unix_text, "\n", " "), "\t", " ")
    if !unwrap(re.is_match(CONTROL_CHARACTERS, spaced_text)) => spaced_text
    else => unwrap(re.replace(CONTROL_CHARACTERS, spaced_text, ""))
}

fn join_input_glyphs(glyphs, start_index, end_index) = {
    let mut joined = ""
    let mut i = start_index
    while i < end_index { joined = joined + glyphs[i]; i = i + 1 }
    joined
}

fn new_input_state_from_glyphs(state, glyphs, cursor, anchor) = { value: join(glyphs, ""), cursor: cursor, anchor: anchor }

fn input_selection_range(state) = {
    let anchor = state.anchor
    let cursor = state.cursor ?? 0
    if anchor == () || anchor == cursor => () else => (min(anchor, cursor), max(anchor, cursor))
}

// Replace glyphs [start_index, end_index) with `inserted` (a string): the
// new state, the cursor after the insertion.
fn input_with_glyphs_replaced(glyphs, start_index, end_index, inserted) = {
    let inserted_glyphs = str.graphemes(inserted)
    let before = take(glyphs, start_index)
    let after = skip(glyphs, end_index)
    let all_glyphs = before + inserted_glyphs + after
    // a join may fuse clusters (a combining mark after a base): recount
    let joined = join(all_glyphs, "")
    let recounted = str.graphemes(joined)
    let cursor = len(str.graphemes(join(before + inserted_glyphs, "")))
    { value: joined, cursor: min(cursor, len(recounted)), anchor: () }
}

fn is_input_space_glyph(glyph) = glyph == " " || glyph == "\n" || glyph == "\t"

fn input_word_start_left(glyphs, cursor) = {
    let mut i = cursor
    while i > 0 && is_input_space_glyph(glyphs[i - 1]) { i = i - 1 }
    while i > 0 && !is_input_space_glyph(glyphs[i - 1]) { i = i - 1 }
    i
}

fn input_word_end_right(glyphs, cursor) = {
    let glyph_count = len(glyphs)
    let mut i = cursor
    while i < glyph_count && is_input_space_glyph(glyphs[i]) { i = i + 1 }
    while i < glyph_count && !is_input_space_glyph(glyphs[i]) { i = i + 1 }
    i
}

// Line starts (glyph indices) of a multi-line value.
fn input_line_starts(glyphs) = {
    let mut starts = [0]
    for (i, glyph) in enumerate(glyphs) { if glyph == "\n" => { starts = starts + [i + 1] } }
    starts
}

fn input_line_index_of_cursor(starts, cursor) = {
    let mut line_index = 0
    for (i, line_start) in enumerate(starts) { if line_start <= cursor => { line_index = i } }
    line_index
}

fn input_line_end(glyphs, starts, line_index) =
    if line_index + 1 < len(starts) => starts[line_index + 1] - 1 else => len(glyphs)

fn input_glyphs_display_width(glyphs, start_index, end_index) = {
    let mut width = 0
    for i in start_index..end_index { width = width + cell_width(glyphs[i]) }
    width
}

// The glyph index on line `line_index` nearest display column `target_column`.
fn input_glyph_at_column(glyphs, starts, line_index, target_column) = {
    let line_start = starts[line_index]
    let line_end = input_line_end(glyphs, starts, line_index)
    let mut width = 0
    let mut i = line_start
    while i < line_end && width + cell_width(glyphs[i]) <= target_column {
        width = width + cell_width(glyphs[i])
        i = i + 1
    }
    i
}

fn input_cursor_moved_vertically(glyphs, cursor, direction) = {
    let starts = input_line_starts(glyphs)
    let line_index = input_line_index_of_cursor(starts, cursor)
    let target_line = line_index + direction
    if target_line < 0 => 0
    else if target_line >= len(starts) => len(glyphs)
    else => input_glyph_at_column(glyphs, starts, target_line, input_glyphs_display_width(glyphs, starts[line_index], cursor))
}

fn input_home_position(glyphs, cursor, multiline) =
    if multiline => { let starts = input_line_starts(glyphs); starts[input_line_index_of_cursor(starts, cursor)] } else => 0
fn input_end_position(glyphs, cursor, multiline) =
    if multiline => { let starts = input_line_starts(glyphs); input_line_end(glyphs, starts, input_line_index_of_cursor(starts, cursor)) }
    else => len(glyphs)

/// `state` after edit `edit_to_apply` (`#{ op, text }`). Ops: `insert` and `paste`
/// (text; one edit, replacing a selection), `backspace`, `delete`,
/// `left`, `right`, `home`, `end`, `word_left`, `word_right`,
/// `kill_start`, `kill_end`, `kill_word` (back), `kill_word_right`,
/// `select_left`, `select_right`, `select_home`, `select_end`,
/// `select_all`, `set` (replace the value), and for a textarea (`multiline`)
/// `up`, `down`, `newline`. `max` caps the length in graphemes.
share fn input_edit(state, edit_to_apply, multiline = false, max_len = ()) = {
    let op = if typeof(edit_to_apply) == "String" => edit_to_apply else => edit_to_apply.op
    let edit_text = if typeof(edit_to_apply) == "String" => () else => edit_to_apply.text
    let value = state.value ?? ""
    let glyphs = str.graphemes(value)
    let glyph_count = len(glyphs)
    let cursor = clamp(state.cursor ?? glyph_count, 0, glyph_count)
    let selection = input_selection_range(state)
    let anchor_or_cursor = state.anchor ?? cursor
    match op {
        "insert" => {
            let cleaned = clean_input_text(if edit_text == () => "" else => show(edit_text), multiline)
            let (start_index, end_index) = selection ?? (cursor, cursor)
            let room = if max_len == () => NO_LENGTH_LIMIT else => max(0, max_len - (glyph_count - (end_index - start_index)))
            let cleaned_glyphs = str.graphemes(cleaned)
            let fitted = if len(cleaned_glyphs) > room => join(take(cleaned_glyphs, room), "") else => cleaned
            input_with_glyphs_replaced(glyphs, start_index, end_index, fitted)
        },
        "paste" => input_edit(state, edit("insert", edit_text), multiline, max_len),
        "newline" => if multiline => input_edit(state, edit("insert", "\n"), true, max_len) else => state,
        "backspace" => {
            if selection != () => input_with_glyphs_replaced(glyphs, selection[RANGE_START], selection[RANGE_END], "")
            else if cursor == 0 => map_set(state, "anchor", ())
            else => input_with_glyphs_replaced(glyphs, cursor - 1, cursor, "")
        },
        "delete" => {
            if selection != () => input_with_glyphs_replaced(glyphs, selection[RANGE_START], selection[RANGE_END], "")
            else if cursor >= glyph_count => map_set(state, "anchor", ())
            else => input_with_glyphs_replaced(glyphs, cursor, cursor + 1, "")
        },
        "left" => new_input_state_from_glyphs(state, glyphs, if selection != () => selection[RANGE_START] else => max(0, cursor - 1), ()),
        "right" => new_input_state_from_glyphs(state, glyphs, if selection != () => selection[RANGE_END] else => min(glyph_count, cursor + 1), ()),
        "home" => new_input_state_from_glyphs(state, glyphs, input_home_position(glyphs, cursor, multiline), ()),
        "end" => new_input_state_from_glyphs(state, glyphs, input_end_position(glyphs, cursor, multiline), ()),
        "word_left" => new_input_state_from_glyphs(state, glyphs, input_word_start_left(glyphs, cursor), ()),
        "word_right" => new_input_state_from_glyphs(state, glyphs, input_word_end_right(glyphs, cursor), ()),
        "up" => if multiline => new_input_state_from_glyphs(state, glyphs, input_cursor_moved_vertically(glyphs, cursor, -1), ()) else => state,
        "down" => if multiline => new_input_state_from_glyphs(state, glyphs, input_cursor_moved_vertically(glyphs, cursor, 1), ()) else => state,
        "kill_start" => { let line_start = input_home_position(glyphs, cursor, multiline); input_with_glyphs_replaced(glyphs, line_start, cursor, "") },
        "kill_end" => { let line_end = input_end_position(glyphs, cursor, multiline); input_with_glyphs_replaced(glyphs, cursor, line_end, "") },
        "kill_word" => if selection != () => input_with_glyphs_replaced(glyphs, selection[RANGE_START], selection[RANGE_END], "")
            else => input_with_glyphs_replaced(glyphs, input_word_start_left(glyphs, cursor), cursor, ""),
        "kill_word_right" => input_with_glyphs_replaced(glyphs, cursor, input_word_end_right(glyphs, cursor), ""),
        "select_left" => new_input_state_from_glyphs(state, glyphs, max(0, cursor - 1), anchor_or_cursor),
        "select_right" => new_input_state_from_glyphs(state, glyphs, min(glyph_count, cursor + 1), anchor_or_cursor),
        "select_home" => new_input_state_from_glyphs(state, glyphs, input_home_position(glyphs, cursor, multiline), anchor_or_cursor),
        "select_end" => new_input_state_from_glyphs(state, glyphs, input_end_position(glyphs, cursor, multiline), anchor_or_cursor),
        "select_all" => new_input_state_from_glyphs(state, glyphs, glyph_count, 0),
        "set" => input_state(clean_input_text(if edit_text == () => "" else => show(edit_text), multiline)),
        _ => state
    }
}

/// `textarea`'s editing: `input_edit` with newlines, `up`, and `down`.
share fn textarea_edit(state, edit_to_apply, max_len = ()) = input_edit(state, edit_to_apply, true, max_len)

/// The selected text of an input state, or `""`.
share fn selected_text(state) = {
    let selection = input_selection_range(state)
    if selection == () => ""
    else => join_input_glyphs(str.graphemes(state.value ?? ""), selection[RANGE_START], selection[RANGE_END])
}

/// The edit a key makes in a focused input, or `()` when the key is not
/// the input's (it goes to the key table then). A text input owns the
/// printable keys and the editing keys; a textarea also owns `enter`,
/// `up`, and `down`.
share fn edit_op_of(chord, multiline = false) = {
    if chord == "space" => return edit("insert", " ")
    if is_printable_chord(chord) => return edit("insert", chord)
    match chord {
        "backspace" => edit("backspace"),
        "ctrl+h" => edit("backspace"),
        "delete" => edit("delete"),
        "left" => edit("left"),
        "right" => edit("right"),
        "home" => edit("home"),
        "end" => edit("end"),
        "ctrl+a" => edit("home"),
        "ctrl+e" => edit("end"),
        "ctrl+b" => edit("left"),
        "ctrl+f" => edit("right"),
        "ctrl+u" => edit("kill_start"),
        "ctrl+k" => edit("kill_end"),
        "ctrl+w" => edit("kill_word"),
        "alt+backspace" => edit("kill_word"),
        "alt+d" => edit("kill_word_right"),
        "alt+b" => edit("word_left"),
        "alt+f" => edit("word_right"),
        "alt+left" => edit("word_left"),
        "alt+right" => edit("word_right"),
        "ctrl+left" => edit("word_left"),
        "ctrl+right" => edit("word_right"),
        "shift+left" => edit("select_left"),
        "shift+right" => edit("select_right"),
        "shift+home" => edit("select_home"),
        "shift+end" => edit("select_end"),
        "enter" => if multiline => edit("newline") else => (),
        "up" => if multiline => edit("up") else => (),
        "down" => if multiline => edit("down") else => (),
        _ => ()
    }
}
