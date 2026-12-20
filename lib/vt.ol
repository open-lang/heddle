//! vt — the headless terminal: a small VT emulator over a cell grid.
//!
//! Tests do not trust the painter's grid alone. The runtime's bytes (the
//! diff, the cursor moves, the SGR runs, the synchronized-update wrap,
//! the inline region's growth) are fed to this emulator, and what a
//! terminal would show is read back from it. `drive` compares the two on
//! every frame, so a diff that draws the wrong thing fails the test that
//! caused it.
//!
//! It understands what Heddle writes and what a terminal program commonly
//! meets: printable text with wide characters and autowrap, CR, LF (with
//! scrolling), BS, CSI cursor moves (`H f A B C D G d`), erases (`J K`),
//! SGR (attributes, 16, 256, and truecolor), private modes (`?25` the
//! cursor, `?1049` the alternate screen, `?2026` synchronized output, the
//! rest recorded), and OSC strings (recorded: a title, an OSC 52 copy).

use lib.text { cell_width }
use lib.theme { pack_style, style_attrs, style_fg, style_bg, BOLD, DIM, ITALIC, UNDERLINE, REVERSE_VIDEO, STRIKE }

fn emulator_filled_rows(width, height, filler) = {
    let mut rows = []
    for y in 0..height { rows = rows + [col.filled(width, filler)] }
    rows
}

/// A blank emulated terminal of `width × height` cells.
share fn new_terminal_emulator(width, height) = {
    w: width, h: height, ch: emulator_filled_rows(width, height, " "), st: emulator_filled_rows(width, height, 0),
    x: 0, y: 0, style: 0, pending: false, cursor_on: true,
    alt: false, saved: (), modes: #{}, osc: [], syncs: 0, bytes: 0, scrolled: 0
}

fn set_emulator_cell(terminal, x, y, glyph, glyph_width) = {
    let width = terminal.w
    let mut glyph_rows = terminal.ch
    let mut style_rows = terminal.st
    let mut terminal_without_rows = #{ ...terminal, "ch": (), "st": () }
    let mut glyph_row = glyph_rows[y]
    let mut style_row = style_rows[y]
    glyph_rows = col.set(glyph_rows, y, [])
    style_rows = col.set(style_rows, y, [])
    let style = terminal_without_rows.style
    if glyph_row[x] == "" && x > 0 => { glyph_row = col.set(glyph_row, x - 1, " ") }
    let after = x + (if glyph_width == 2 => 2 else => 1)
    if after < width && glyph_row[after] == "" => { glyph_row = col.set(glyph_row, after, " ") }
    if glyph_width == 2 && x + 1 < width && glyph_row[x + 1] != "" && x + 2 < width && glyph_row[x + 2] == "" => { glyph_row = col.set(glyph_row, x + 2, " ") }
    glyph_row = col.set(glyph_row, x, glyph)
    style_row = col.set(style_row, x, style)
    if glyph_width == 2 && x + 1 < width => {
        glyph_row = col.set(glyph_row, x + 1, "")
        style_row = col.set(style_row, x + 1, style)
    }
    glyph_rows = col.set(glyph_rows, y, glyph_row)
    style_rows = col.set(style_rows, y, style_row)
    #{ ...terminal_without_rows, "ch": glyph_rows, "st": style_rows }
}

fn scroll_emulator_up(terminal) = {
    let width = terminal.w
    let glyph_rows = skip(terminal.ch, 1) + [col.filled(width, " ")]
    let style_rows = skip(terminal.st, 1) + [col.filled(width, 0)]
    #{ ...terminal, "ch": glyph_rows, "st": style_rows, "scrolled": terminal.scrolled + 1 }
}

fn emulator_line_feed(terminal) = {
    let y = terminal.y
    if y + 1 >= terminal.h => scroll_emulator_up(map_set(terminal, "pending", false))
    else => #{ ...terminal, "y": y + 1, "pending": false }
}

fn print_emulator_glyph(terminal, glyph) = {
    let glyph_width = cell_width(glyph)
    if glyph_width == 0 => terminal else => {
        let width = terminal.w
        let wrapped = if terminal.pending || terminal.x + glyph_width > width => map_set(emulator_line_feed(terminal), "x", 0) else => terminal
        let x = wrapped.x
        let printed = set_emulator_cell(wrapped, x, wrapped.y, glyph, glyph_width)
        if x + glyph_width >= width => #{ ...printed, "x": width - 1, "pending": true }
        else => map_set(printed, "x", x + glyph_width)
    }
}

fn parse_csi_params(params_text) = if params_text == "" => [] else => map(str.split(params_text, ";"), (param) => if param == "" => -1 else => unwrap_or(str.parse_int(param), -1))

fn csi_param_or(params, index, fallback) = if index < len(params) && params[index] > 0 => params[index] else => fallback

fn erase_emulator_cells(terminal, y, first_x, end_x) = {
    let mut glyph_rows = terminal.ch
    let mut style_rows = terminal.st
    let mut terminal_without_rows = #{ ...terminal, "ch": (), "st": () }
    let mut glyph_row = glyph_rows[y]
    let mut style_row = style_rows[y]
    glyph_rows = col.set(glyph_rows, y, [])
    style_rows = col.set(style_rows, y, [])
    // an erased cell takes the current background, as terminals do
    let erased_style = pack_style(0, 0, style_bg(terminal.style))
    for x in first_x..end_x {
        glyph_row = col.set(glyph_row, x, " ")
        style_row = col.set(style_row, x, erased_style)
    }
    // no half of a wide character survives an erase edge
    let width = terminal_without_rows.w
    if first_x > 0 && first_x < width && glyph_row[first_x - 1] != "" && first_x < width && cell_width(glyph_row[first_x - 1]) == 2 => { glyph_row = col.set(glyph_row, first_x - 1, " ") }
    if end_x < width && glyph_row[end_x] == "" => { glyph_row = col.set(glyph_row, end_x, " ") }
    glyph_rows = col.set(glyph_rows, y, glyph_row)
    style_rows = col.set(style_rows, y, style_row)
    #{ ...terminal_without_rows, "ch": glyph_rows, "st": style_rows }
}

fn extended_color_from_sgr_params(params, index) = {
    // (code, consumed): 38;5;n or 38;2;r;g;b
    if index + 1 < len(params) && params[index + 1] == 5 && index + 2 < len(params) => (1 + max(0, params[index + 2]), 3)
    else if index + 1 < len(params) && params[index + 1] == 2 && index + 4 < len(params) => (16777216 + max(0, params[index + 2]) * 65536 + max(0, params[index + 3]) * 256 + max(0, params[index + 4]), 5)
    else => (0, 1)
}

fn apply_sgr_to_emulator(terminal, given_params) = {
    let params = if len(given_params) == 0 => [0] else => given_params
    let style = terminal.style
    let mut attributes = style_attrs(style)
    let mut foreground = style_fg(style)
    let mut background = style_bg(style)
    let mut index = 0
    while index < len(params) {
        let param = if params[index] < 0 => 0 else => params[index]
        let mut step = 1
        if param == 0 => { attributes = 0; foreground = 0; background = 0 }
        else if param == 1 => { attributes = attributes | BOLD }
        else if param == 2 => { attributes = attributes | DIM }
        else if param == 3 => { attributes = attributes | ITALIC }
        else if param == 4 => { attributes = attributes | UNDERLINE }
        else if param == 7 => { attributes = attributes | REVERSE_VIDEO }
        else if param == 9 => { attributes = attributes | STRIKE }
        else if param == 22 => { attributes = attributes - (attributes & (BOLD | DIM)) }
        else if param == 23 => { attributes = attributes - (attributes & ITALIC) }
        else if param == 24 => { attributes = attributes - (attributes & UNDERLINE) }
        else if param == 27 => { attributes = attributes - (attributes & REVERSE_VIDEO) }
        else if param == 29 => { attributes = attributes - (attributes & STRIKE) }
        else if param >= 30 && param <= 37 => { foreground = 1 + param - 30 }
        else if param == 38 => { let (color, consumed) = extended_color_from_sgr_params(params, index); foreground = color; step = consumed }
        else if param == 39 => { foreground = 0 }
        else if param >= 40 && param <= 47 => { background = 1 + param - 40 }
        else if param == 48 => { let (color, consumed) = extended_color_from_sgr_params(params, index); background = color; step = consumed }
        else if param == 49 => { background = 0 }
        else if param >= 90 && param <= 97 => { foreground = 1 + 8 + param - 90 }
        else if param >= 100 && param <= 107 => { background = 1 + 8 + param - 100 }
        index = index + step
    }
    map_set(terminal, "style", pack_style(attributes, foreground, background))
}

fn set_emulator_modes(terminal, is_private, params, on) = {
    let mut updated = terminal
    for param in params {
        let name = (if is_private => "?" else => "") + to_string(param)
        updated = map_set(updated, "modes", map_set(updated.modes, name, on))
        if is_private && param == 25 => { updated = map_set(updated, "cursor_on", on) }
        if is_private && param == 2026 && !on => { updated = map_set(updated, "syncs", updated.syncs + 1) }
        if is_private && param == 1049 && on != updated.alt => {
            let width = updated.w
            let height = updated.h
            if on => {
                updated = map_set(updated, "saved", { ch: updated.ch, st: updated.st, x: updated.x, y: updated.y })
                updated = map_set(map_set(updated, "ch", emulator_filled_rows(width, height, " ")), "st", emulator_filled_rows(width, height, 0))
            } else => {
                let saved = updated.saved
                if saved != () => {
                    updated = map_set(map_set(map_set(map_set(updated, "ch", saved.ch), "st", saved.st), "x", saved.x), "y", saved.y)
                }
            }
            updated = map_set(updated, "alt", on)
        }
    }
    updated
}

fn apply_csi_to_emulator(given_terminal, params_text, final_) = {
    let is_private = starts_with(params_text, "?")
    let params = parse_csi_params(if is_private => str.substring(params_text, 1, str.length(params_text)) else => params_text)
    let width = given_terminal.w
    let height = given_terminal.h
    let terminal = map_set(given_terminal, "pending", false)
    let x = terminal.x
    let y = terminal.y
    match final_ {
        "H" => #{ ...terminal, "y": clamp(csi_param_or(params, 0, 1) - 1, 0, height - 1), "x": clamp(csi_param_or(params, 1, 1) - 1, 0, width - 1) },
        "f" => #{ ...terminal, "y": clamp(csi_param_or(params, 0, 1) - 1, 0, height - 1), "x": clamp(csi_param_or(params, 1, 1) - 1, 0, width - 1) },
        "A" => map_set(terminal, "y", max(0, y - csi_param_or(params, 0, 1))),
        "B" => map_set(terminal, "y", min(height - 1, y + csi_param_or(params, 0, 1))),
        "C" => map_set(terminal, "x", min(width - 1, x + csi_param_or(params, 0, 1))),
        "D" => map_set(terminal, "x", max(0, x - csi_param_or(params, 0, 1))),
        "G" => map_set(terminal, "x", clamp(csi_param_or(params, 0, 1) - 1, 0, width - 1)),
        "d" => map_set(terminal, "y", clamp(csi_param_or(params, 0, 1) - 1, 0, height - 1)),
        "J" => {
            let mode = if len(params) > 0 && params[0] > 0 => params[0] else => 0
            let mut erased = terminal
            if mode == 2 || mode == 3 => { for row in 0..height { erased = erase_emulator_cells(erased, row, 0, width) } }
            else if mode == 1 => {
                for row in 0..y { erased = erase_emulator_cells(erased, row, 0, width) }
                erased = erase_emulator_cells(erased, y, 0, min(width, x + 1))
            } else => {
                erased = erase_emulator_cells(erased, y, x, width)
                for row in (y + 1)..height { erased = erase_emulator_cells(erased, row, 0, width) }
            }
            erased
        },
        "K" => {
            let mode = if len(params) > 0 && params[0] > 0 => params[0] else => 0
            if mode == 2 => erase_emulator_cells(terminal, y, 0, width) else if mode == 1 => erase_emulator_cells(terminal, y, 0, min(width, x + 1)) else => erase_emulator_cells(terminal, y, x, width)
        },
        "m" => if is_private => terminal else => apply_sgr_to_emulator(terminal, params),
        "h" => set_emulator_modes(terminal, is_private, params, true),
        "l" => set_emulator_modes(terminal, is_private, params, false),
        _ => terminal
    }
}

/// Feed `output` to the emulator: the terminal after them.
share fn feed_terminal_emulator(given_terminal, output) = {
    let mut terminal = map_set(given_terminal, "bytes", given_terminal.bytes + str.length(output))
    let glyphs = str.graphemes(output)
    let glyph_total = len(glyphs)
    let mut index = 0
    while index < glyph_total {
        let glyph = glyphs[index]
        if glyph == "\u{1b}" => {
            if index + 1 >= glyph_total => break
            let introducer = glyphs[index + 1]
            if introducer == "[" => {
                let mut scan = index + 2
                let mut params = ""
                while scan < glyph_total && str.char_code(glyphs[scan]) >= 0x20 && str.char_code(glyphs[scan]) <= 0x3F {
                    params = params + glyphs[scan]
                    scan = scan + 1
                }
                while scan < glyph_total && str.char_code(glyphs[scan]) >= 0x20 && str.char_code(glyphs[scan]) <= 0x2F { scan = scan + 1 }
                if scan < glyph_total => { terminal = apply_csi_to_emulator(terminal, params, glyphs[scan]) }
                index = scan + 1
            } else if introducer == "]" => {
                let mut scan = index + 2
                let mut body = ""
                while scan < glyph_total && glyphs[scan] != "\u{7}" && !(glyphs[scan] == "\u{1b}" && scan + 1 < glyph_total && glyphs[scan + 1] == "\\") {
                    body = body + glyphs[scan]
                    scan = scan + 1
                }
                terminal = map_set(terminal, "osc", terminal.osc + [body])
                index = if scan < glyph_total && glyphs[scan] == "\u{7}" => scan + 1 else => scan + 2
            } else => { index = index + 2 }
        } else if glyph == "\r\n" => {
            terminal = map_set(emulator_line_feed(terminal), "x", 0)
            index = index + 1
        } else if glyph == "\r" => {
            terminal = map_set(map_set(terminal, "x", 0), "pending", false)
            index = index + 1
        } else if glyph == "\n" => {
            terminal = emulator_line_feed(terminal)
            index = index + 1
        } else if glyph == "\u{8}" => {
            terminal = map_set(map_set(terminal, "x", max(0, terminal.x - 1)), "pending", false)
            index = index + 1
        } else if str.char_code(glyph) < 32 => { index = index + 1 }
        else => {
            terminal = print_emulator_glyph(terminal, glyph)
            index = index + 1
        }
    }
    terminal
}

/// What the emulated screen shows, as a grid (lib/render_cells.ol's
/// shape), the cursor included when it is visible.
share fn emulator_screen_grid(terminal) = { w: terminal.w, h: terminal.h, ch: terminal.ch, st: terminal.st,
    ly: emulator_filled_rows(0, 0, 0), cursor: if terminal.cursor_on => (terminal.x, terminal.y) else => () }

/// The emulated screen resized to `width × height` (text kept at the top left, as
/// a terminal that reflows nothing would).
share fn resize_terminal_emulator(terminal, width, height) = {
    let mut glyph_rows = []
    let mut style_rows = []
    for y in 0..height {
        let mut glyph_row = col.filled(width, " ")
        let mut style_row = col.filled(width, 0)
        if y < terminal.h => {
            let old_glyph_row = terminal.ch[y]
            let old_style_row = terminal.st[y]
            for x in 0..min(width, terminal.w) {
                glyph_row = col.set(glyph_row, x, old_glyph_row[x])
                style_row = col.set(style_row, x, old_style_row[x])
            }
            if width > 0 && glyph_row[width - 1] != "" && cell_width(glyph_row[width - 1]) == 2 => { glyph_row = col.set(glyph_row, width - 1, " ") }
            if width > 0 && glyph_row[0] == "" => { glyph_row = col.set(glyph_row, 0, " ") }
        }
        glyph_rows = glyph_rows + [glyph_row]
        style_rows = style_rows + [style_row]
    }
    #{ ...terminal, "w": width, "h": height, "ch": glyph_rows, "st": style_rows, "x": min(terminal.x, max(0, width - 1)) }
}
