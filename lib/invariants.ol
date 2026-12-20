//! invariants — what must hold of every frame, at every size.
//!
//! The size sweep checks these at each size and the fuzzer after each
//! step. Each problem is `#{ kind, detail }`:
//!
//!   clipped      content cut without an overflow rule (from layout)
//!   focus        the focused node is not on screen
//!   layer        a layer shares a cell with the one below it
//!   wide         half of a wide character on the grid
//!   cursor       a focused input without its cursor inside it
//!   contrast     text without contrast against its background
//!   mouse_only   an action only the mouse can reach

use lib.layout { placement, focus_order }
use lib.text { cell_width }
use lib.theme { style_contrast, style_attrs, DIM }
use lib.engine { mouse_only }

// A placement's `vis` is `(x, y, width, height)`.
let VIS_X = 0
let VIS_Y = 1
let VIS_WIDTH = 2
let VIS_HEIGHT = 3

// The layer dialogs are placed in; toasts are in the one above.
let DIALOG_LAYER = 1

// A wide character takes two cells: its own, then an empty continuation.
let WIDE_CELL_WIDTH = 2
let WIDE_CONTINUATION = ""

fn new_invariant_problem(kind, detail) = { kind: kind, detail: detail }

/// The clipped-content problems of a frame.
share fn clip_problems(frame) = map(frame.problems, (problem) => new_invariant_problem("clipped", show(problem.role) + (if problem.key == () => "" else => " \"" + show(problem.key) + "\"") + ": " + show(problem.detail)))

/// Is the focused node on screen?
share fn focus_problems(frame, focus) = {
    if focus == () => return []
    let placed = placement(frame, focus)
    if placed == () => return [new_invariant_problem("focus", "the focused node \"" + show(focus) + "\" is not in the frame")]
    let visible = placed.vis
    // when no focusable node has a cell (a terminal one column wide), the
    // focus has nowhere to be seen; that is the size's problem, not the view's
    let any_shown = len(filter(focus_order(frame), (node) => node.vis[VIS_WIDTH] > 0 && node.vis[VIS_HEIGHT] > 0)) > 0
    if (visible[VIS_WIDTH] <= 0 || visible[VIS_HEIGHT] <= 0) && any_shown => [new_invariant_problem("focus", "the focused " + show(placed.role) + " \"" + show(focus) + "\" has no cell on screen, while others have")] else => []
}

/// Does every cell inside a dialog or toast belong to that layer (or one above)?
share fn layer_problems(frame, grid) = {
    let layer_rows = grid.ly
    let mut problems = []
    for layer_rect in frame.layers {
        let layer = layer_rect.layer
        let mut cells_below = 0
        for y in layer_rect.y..(layer_rect.y + layer_rect.h) {
            if y < 0 || y >= len(layer_rows) => continue
            let row = layer_rows[y]
            for x in layer_rect.x..(layer_rect.x + layer_rect.w) {
                if x >= 0 && x < len(row) && row[x] < layer => { cells_below = cells_below + 1 }
            }
        }
        if cells_below > 0 => { problems = problems + [new_invariant_problem("layer", to_string(cells_below) + " cells inside the " + (if layer == DIALOG_LAYER => "dialog" else => "toast") + " \"" + show(layer_rect.key) + "\" belong to a layer below it")] }
    }
    problems
}

/// Is any wide character split: a continuation without its head, or a
/// head without its continuation?
share fn wide_problems(grid) = {
    let mut problems = []
    let char_rows = grid.ch
    let width = if len(char_rows) == 0 => 0 else => len(char_rows[0])
    let blank_row = col.filled(width, " ")
    for y in 0..len(char_rows) {
        let row = char_rows[y]
        // a blank row holds nothing to split (a native comparison)
        if row == blank_row => continue
        for x in 0..width {
            let cell = row[x]
            if cell == WIDE_CONTINUATION => {
                if x == 0 || cell_width(row[x - 1]) != WIDE_CELL_WIDTH => { problems = problems + [new_invariant_problem("wide", "a continuation cell without its wide character at (" + to_string(x) + ", " + to_string(y) + ")")] }
            } else if cell != " " && cell_width(cell) == WIDE_CELL_WIDTH => {
                if x + 1 >= width || row[x + 1] != WIDE_CONTINUATION => { problems = problems + [new_invariant_problem("wide", "the wide character \"" + cell + "\" at (" + to_string(x) + ", " + to_string(y) + ") has no second cell")] }
            }
        }
    }
    problems
}

/// Does the focused input show its cursor inside itself?
share fn cursor_problems(frame, grid, focus) = {
    if focus == () => return []
    let placed = placement(frame, focus)
    if placed.role != "input" => return []
    let visible = placed.vis
    if visible[VIS_WIDTH] <= 0 || visible[VIS_HEIGHT] <= 0 => return []
    let cursor = grid.cursor
    if cursor == () => return [new_invariant_problem("cursor", "the focused input \"" + show(focus) + "\" shows no cursor")]
    let (x, y) = cursor
    if x < visible[VIS_X] || x >= visible[VIS_X] + visible[VIS_WIDTH] || y < visible[VIS_Y] || y >= visible[VIS_Y] + visible[VIS_HEIGHT] => [new_invariant_problem("cursor", "the cursor of \"" + show(focus) + "\" is at (" + to_string(x) + ", " + to_string(y) + "), outside it")] else => []
}

/// Text cells whose colours lack contrast on background `background_name`
/// (dim text is left to the terminal): one problem per style.
share fn contrast_problems(grid, background_name, floor = 3.0) = {
    // contrast belongs to a style: check each style on the grid once
    let mut styles = []
    for style_row in grid.st { styles = styles + col.unique(style_row) }
    let mut problems = []
    for style in col.unique(styles) {
        if style == 0 || style_attrs(style) & DIM != 0 => continue
        let ratio = style_contrast(style, background_name)
        if ratio < floor => { problems = problems + [new_invariant_problem("contrast", "a style on screen has contrast " + str.fixed(ratio, 2) + " on a " + background_name + " background (needs " + str.fixed(floor, 1) + ")" + first_text_position_in_style(grid, style))] }
    }
    problems
}

// Where the first text in style `style` is, for a message.
fn first_text_position_in_style(grid, style) = {
    let char_rows = grid.ch
    let style_rows = grid.st
    let mut found = ""
    for y in 0..len(style_rows) {
        if found != "" => break
        let at = col.index_of(style_rows[y], style)
        if at != () => { found = ": \"" + char_rows[y][at] + "\" at (" + to_string(at) + ", " + to_string(y) + ")" }
    }
    found
}

/// Every invariant over one frame and its grid: clipping, focus, layers,
/// wide characters, the cursor, and (with `background_name`) contrast.
share fn frame_invariants(frame, grid, focus, background_name = ()) =
    clip_problems(frame) + focus_problems(frame, focus) + layer_problems(frame, grid) + wide_problems(grid) + cursor_problems(frame, grid, focus) + (if background_name == () => [] else => contrast_problems(grid, background_name))

/// The mouse-only actions of a view, as problems.
share fn mouse_problems(tree, keys) = map(mouse_only(tree, keys), (t) => new_invariant_problem("mouse_only", t))
