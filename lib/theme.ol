//! theme — tokens, colour depth, the no-colour fallback, and contrast.
//!
//! A theme is a small map of **tokens** — `fg`, `muted`, `accent`, `ok`,
//! `warn`, `danger`, `border`, `selection`, `focus`, and `bg` — each
//! defined for a light and a dark background as `"#rrggbb"`, or
//! `"default"` for the terminal's own colour. Views name tokens, never
//! colours; `resolve_style` resolves a view's style against a *theme context*
//! (the theme, the background, and the terminal's colour depth) into one
//! packed Int the cell grid stores.
//!
//! Mapping down: truecolor keeps the RGB value; 256 and 16 take the
//! perceptually nearest palette entry (CIE L*a*b* distance); `none`
//! drops colour and carries meaning in weight instead (`muted` is dim,
//! `accent`/`warn`/`danger`/`focus` bold, `selection` reverse video), so
//! no state is carried by colour alone. At 16 colours the selection is
//! reverse video too, and a token may pin its entry (`"dark16": 9`) where
//! the nearest of the sixteen would lose its hue or its contrast.
//!
//! The packed style: bits 0–7 attributes (bold 1, dim 2, italic 4,
//! underline 8, reverse 16, strike 32), bits 8–32 the foreground code,
//! bits 33–57 the background code. A colour code is 0 for the terminal
//! default, `1 + i` for palette index `i`, or `2^24 + rgb` for truecolor.

/// The token names, in the order the contrast report lists them.
share let TOKENS = ["fg", "muted", "accent", "ok", "warn", "danger", "border", "selection", "focus", "bg"]

/// The default theme: hierarchy by weight and dimness, hue for meaning.
share let DEFAULT_THEME = {
    fg:        { light: "default", dark: "default" },
    muted:     { light: "#595d62", dark: "#b1b5b9" },
    accent:    { light: "#0b5cad", dark: "#78bcff", dark16: 14 },
    ok:        { light: "#1a7336", dark: "#5fcf75" },
    warn:      { light: "#8a5a00", dark: "#e0b04a" },
    danger:    { light: "#b3261e", dark: "#ff8a80", dark16: 9 },
    border:    { light: "#8c8c8c", dark: "#6e7681" },
    selection: { light: "#d6e6fa", dark: "#26436a" },
    focus:     { light: "#0b5cad", dark: "#78bcff", dark16: 14 },
    bg:        { light: "default", dark: "default" }
}

// What "default" is taken to be when contrast is computed.
let ASSUMED_DEFAULT_COLORS = {
    light: { fg: "#1f2328", bg: "#ffffff" },
    dark:  { fg: "#d1d7e0", bg: "#161b22" }
}

/// The bold attribute bit of a packed style.
share let BOLD = 1
/// The dim attribute bit.
share let DIM = 2
/// The italic attribute bit.
share let ITALIC = 4
/// The underline attribute bit.
share let UNDERLINE = 8
/// The reverse-video attribute bit.
share let REVERSE_VIDEO = 16
/// The strike-through attribute bit.
share let STRIKE = 32

let TRUECOLOR_FLAG = 16777216  // 2^24: the truecolor flag in a colour code
let STYLE_FOREGROUND_SHIFT = 256            // 2^8
let STYLE_BACKGROUND_SHIFT = 8589934592     // 2^33
let COLOR_CODE_RANGE = 33554432      // 2^25

// A truecolor code is `red × RED_UNIT + green × GREEN_UNIT + blue`, each
// channel below CHANNEL_SPAN.
let RED_UNIT = 65536
let GREEN_UNIT = 256
let CHANNEL_SPAN = 256

// The colour depths the code branches on.
let DEPTH_NONE = "none"
let DEPTH_16 = "16"
let DEPTH_TRUECOLOR = "truecolor"

// A token's colour when it leaves the terminal's own.
let DEFAULT_COLOR = "default"

let LOWERCASE_HEX_DIGITS = "0123456789abcdef"
let HEX_DIGITS_OF_EITHER_CASE = "0123456789abcdefABCDEF"

// The xterm palette: 16 base colours, a 6 × 6 × 6 cube from 16, then a
// grey ramp from 232 that starts at 8 and climbs by 10.
let BASE_COLOR_COUNT = 16
let PALETTE_SIZE = 256
let COLOR_CUBE_SIDE = 6
let COLOR_CUBE_FACE = 36
let GRAY_RAMP_START = 232
let GRAY_RAMP_FIRST_LEVEL = 8
let GRAY_RAMP_STEP = 10

// WCAG: each channel's share of relative luminance, and the flare added
// to both sides of a contrast ratio.
let LUMINANCE_OF_RED = 0.2126
let LUMINANCE_OF_GREEN = 0.7152
let LUMINANCE_OF_BLUE = 0.0722
let CONTRAST_FLARE = 0.05

// The contrast floors `check_contrast` holds a theme to.
let BODY_TEXT_CONTRAST = 4.5
let OTHER_TEXT_CONTRAST = 3.0
let BORDER_CONTRAST = 1.5

// What `check_contrast` walks: both backgrounds, and the tokens text is drawn in.
let BACKGROUND_NAMES = ["light", "dark"]
let TEXT_TOKENS = ["fg", "muted", "accent", "ok", "warn", "danger", "focus"]

// An OSC 11 answer's colour follows this; a background brighter than the
// luminance below is light.
let OSC11_RGB_PREFIX = "rgb:"
let OSC11_CHANNEL_COUNT = 3
let LIGHT_BACKGROUND_LUMINANCE = 0.35

// ── attribute bits ───────────────────────────────────────────────────
// The six attributes are bits 1..32 of a style's low byte. `&` and `|`
// compile on every tier (olang 1.0.0-rc.1); the names stay for callers.

/// Does attribute set `attributes` hold bit `bit` (one of BOLD, DIM, …)?
share fn has_bit(attributes, bit) = attributes & bit != 0

/// The attribute bits in both `bits` and `other_bits`.
share fn bits_and(bits, other_bits) = bits & other_bits

/// The attribute bits in either `bits` or `other_bits`.
share fn bits_or(bits, other_bits) = bits | other_bits

/// `bits` without the bits of `removed_bits`.
share fn bits_without(bits, removed_bits) = bits - (bits & removed_bits)

// ── colours ──────────────────────────────────────────────────────────

fn hex_digit_value(character) = {
    let digit = str.index_of(LOWERCASE_HEX_DIGITS, str.to_lower(character))
    digit ?? 0
}

/// `"#rrggbb"` as `(r, g, b)`; `()` for anything else.
share fn parse_hex(hex) = {
    if typeof(hex) != "String" || str.length(hex) != 7 || str.char_at(hex, 0) != "#" => return ()
    let characters = str.chars(hex)
    (hex_digit_value(characters[1]) * 16 + hex_digit_value(characters[2]), hex_digit_value(characters[3]) * 16 + hex_digit_value(characters[4]), hex_digit_value(characters[5]) * 16 + hex_digit_value(characters[6]))
}

let BASE_16_COLORS_RGB = [
    (0, 0, 0), (205, 0, 0), (0, 205, 0), (205, 205, 0), (0, 0, 238), (205, 0, 205), (0, 205, 205), (229, 229, 229),
    (127, 127, 127), (255, 0, 0), (0, 255, 0), (255, 255, 0), (92, 92, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255)]
let COLOR_CUBE_LEVELS = [0, 95, 135, 175, 215, 255]

/// The RGB value of xterm palette index `index` (0–255).
share fn palette_rgb(index) = {
    if index < BASE_COLOR_COUNT => BASE_16_COLORS_RGB[index]
    else if index < GRAY_RAMP_START => {
        let cube_index = index - BASE_COLOR_COUNT
        (COLOR_CUBE_LEVELS[cube_index / COLOR_CUBE_FACE], COLOR_CUBE_LEVELS[(cube_index / COLOR_CUBE_SIDE) % COLOR_CUBE_SIDE], COLOR_CUBE_LEVELS[cube_index % COLOR_CUBE_SIDE])
    } else => {
        let gray = GRAY_RAMP_FIRST_LEVEL + (index - GRAY_RAMP_START) * GRAY_RAMP_STEP
        (gray, gray, gray)
    }
}

fn srgb_channel_to_linear(channel) = {
    let fraction = to_float(channel) / 255.0
    if fraction <= 0.04045 => fraction / 12.92 else => math.pow((fraction + 0.055) / 1.055, 2.4)
}

fn lab_cube_root_curve(ratio) = if ratio > 0.008856 => math.cbrt(ratio) else => 7.787 * ratio + 16.0 / 116.0

/// sRGB `(red, green, blue)` in CIE L*a*b* (D65).
share fn rgb_to_lab(rgb) = {
    let red = srgb_channel_to_linear(rgb[0])
    let green = srgb_channel_to_linear(rgb[1])
    let blue = srgb_channel_to_linear(rgb[2])
    let x = (red * 0.4124 + green * 0.3576 + blue * 0.1805) / 0.95047
    let y = red * LUMINANCE_OF_RED + green * LUMINANCE_OF_GREEN + blue * LUMINANCE_OF_BLUE
    let z = (red * 0.0193 + green * 0.1192 + blue * 0.9505) / 1.08883
    let curve_x = lab_cube_root_curve(x)
    let curve_y = lab_cube_root_curve(y)
    let curve_z = lab_cube_root_curve(z)
    (116.0 * curve_y - 16.0, 500.0 * (curve_x - curve_y), 200.0 * (curve_y - curve_z))
}

fn squared_lab_distance(lab, other_lab) = {
    let lightness_delta = lab[0] - other_lab[0]
    let a_delta = lab[1] - other_lab[1]
    let b_delta = lab[2] - other_lab[2]
    lightness_delta * lightness_delta + a_delta * a_delta + b_delta * b_delta
}

/// The palette index nearest `rgb` by L*a*b* distance: among the 240
/// fixed entries (16–255) for depth `"256"`, among the 16 base colours
/// for depth `"16"`.
share fn nearest_palette_index(rgb, depth) = {
    let target = rgb_to_lab(rgb)
    let (first_index, end_index) = if depth == DEPTH_16 => (0, BASE_COLOR_COUNT) else => (BASE_COLOR_COUNT, PALETTE_SIZE)
    let mut best = first_index
    let mut best_distance = -1.0
    for index in first_index..end_index {
        let distance = squared_lab_distance(target, PALETTE_IN_LAB[index])
        if best_distance < 0.0 || distance < best_distance => {
            best = index
            best_distance = distance
        }
    }
    best
}

// The palette in L*a*b*, computed once.
let PALETTE_IN_LAB = map(range(0, PALETTE_SIZE), (i) => rgb_to_lab(palette_rgb(i)))

/// WCAG relative luminance of `(r, g, b)`.
share fn luminance(rgb) = LUMINANCE_OF_RED * srgb_channel_to_linear(rgb[0]) + LUMINANCE_OF_GREEN * srgb_channel_to_linear(rgb[1]) + LUMINANCE_OF_BLUE * srgb_channel_to_linear(rgb[2])

/// The WCAG contrast ratio of two colours, 1.0 to 21.0.
share fn contrast(color, other_color) = {
    let color_luminance = luminance(color)
    let other_luminance = luminance(other_color)
    let lighter = if color_luminance > other_luminance => color_luminance else => other_luminance
    let darker = if color_luminance > other_luminance => other_luminance else => color_luminance
    (lighter + CONTRAST_FLARE) / (darker + CONTRAST_FLARE)
}

// ── themes and contexts ──────────────────────────────────────────────

/// The default theme with `overrides` (a map of token → `#{ light, dark }`
/// or one `"#rrggbb"` for both) laid over it. A name that is not one of
/// the ten is a token of the program's own (`"syntax.keyword"`), named
/// in a view's style as the ten are; the contrast check reads the ten.
share fn theme(overrides = #{}) = {
    let mut result = DEFAULT_THEME
    for (token, colors) in entries(overrides) {
        let both = if typeof(colors) == "String" => { light: colors, dark: colors } else => colors
        result = map_set(result, token, both)
    }
    result
}

fn theme_token_color_code(theme_tokens, token, background_name, depth) = {
    let definition = map_get(theme_tokens, token)
    let color = if definition == () => DEFAULT_COLOR else => map_get_or(definition, background_name, DEFAULT_COLOR)
    // a token may name its 16-colour entry itself (`dark16`, `light16`: 0–15),
    // where the nearest of the sixteen would lose its hue or its contrast
    let pinned = if definition == () || depth != DEPTH_16 => () else => map_get(definition, background_name + "16")
    if depth == DEPTH_NONE || (color == DEFAULT_COLOR && pinned == ()) => 0
    else if typeof(pinned) == "Int" => 1 + clamp(pinned, 0, BASE_COLOR_COUNT - 1)
    else => {
        let rgb = parse_hex(color)
        if rgb == () => 0
        else if depth == DEPTH_TRUECOLOR => TRUECOLOR_FLAG + rgb[0] * RED_UNIT + rgb[1] * GREEN_UNIT + rgb[2]
        else => 1 + nearest_palette_index(rgb, depth)
    }
}

/// A theme context: `theme_tokens` resolved for background `background` (`"light"` or
/// `"dark"`) at colour `depth` (`"truecolor"`, `"256"`, `"16"`, `"none"`).
/// Every token's colour code is computed once here.
share fn theme_context(theme_tokens, background = "dark", depth = "256") = {
    let mut codes = #{}
    for token in TOKENS { codes = map_set(codes, token, theme_token_color_code(theme_tokens, token, background, depth)) }
    // a program's own tokens beside the ten (an editor's syntax colours):
    // named in a view as the ten are, mapped to the depth the same way
    for token in map_keys(theme_tokens) { if !map_has_key(codes, token) => { codes = map_set(codes, token, theme_token_color_code(theme_tokens, token, background, depth)) } }
    { theme: theme_tokens, bg: background, depth: depth, codes: codes, cache: #{} }
}

/// The colours a theme context paints where a cell leaves the terminal's
/// own: `(fg, bg)` colour codes from the `fg` and `bg` tokens, or `()`
/// when both are the terminal's (`"default"`), as in the default theme.
/// A theme that sets `bg` is drawn on its own background, whatever the
/// terminal's is.
share fn painted_colors(context) = {
    let foreground = context_color_code(context, "fg")
    let background = context_color_code(context, "bg")
    if foreground == 0 && background == 0 => () else => (foreground, background)
}

/// Packed style `style` with the painted colours `paint` (from
/// `painted_colors`, or `()`) where it leaves the terminal's own.
share fn style_with_painted_colors(style, paint) = {
    if paint == () => style else => {
        let foreground = if style_fg(style) == 0 => paint[0] else => style_fg(style)
        let background = if style_bg(style) == 0 => paint[1] else => style_bg(style)
        pack_style(style_attrs(style), foreground, background)
    }
}

/// Pack attributes and colour codes into one style Int.
share fn pack_style(attributes, foreground, background) = attributes + foreground * STYLE_FOREGROUND_SHIFT + background * STYLE_BACKGROUND_SHIFT

/// The attribute bits of a packed style.
share fn style_attrs(style) = style % STYLE_FOREGROUND_SHIFT
/// The foreground colour code of a packed style.
share fn style_fg(style) = (style / STYLE_FOREGROUND_SHIFT) % COLOR_CODE_RANGE
/// The background colour code of a packed style.
share fn style_bg(style) = style / STYLE_BACKGROUND_SHIFT

// Weight in place of colour, when there is none.
fn colorless_token_attributes(token) = match token {
    "muted" => DIM,
    "accent" => BOLD,
    "warn" => BOLD,
    "danger" => BOLD,
    "focus" => BOLD,
    "selection" => REVERSE_VIDEO,
    _ => 0
}

fn attribute_bits_of_style_spec(spec) = {
    let mut bits = 0
    if spec.bold == true => { bits = bits + BOLD }
    if spec.dim == true => { bits = bits + DIM }
    if spec.italic == true => { bits = bits + ITALIC }
    if spec.underline == true => { bits = bits + UNDERLINE }
    if spec.reverse == true => { bits = bits + REVERSE_VIDEO }
    if spec.strike == true => { bits = bits + STRIKE }
    bits
}

fn context_color_code(context, token) = {
    if token == () => 0 else => map_get_or(context.codes, token, 0)
}

fn attribute_bits_in_either(bits, other_bits) = bits | other_bits

/// A view's style — `()`, a token name (`"muted"`, `"danger"`, …, or
/// `"bold"`), or a map `#{ fg, bg, bold, dim, italic, underline,
/// reverse, strike }` — resolved against theme context `ctx` into a
/// packed style. With depth `none` a token's meaning moves into weight.
share fn resolve_style(context, spec) = {
    let is_colorless = context.depth == DEPTH_NONE
    // with sixteen colours, whose entries a user's palette redefines, the
    // selection is reverse video: every text token then keeps the contrast
    // it has on the background, on a selected row too
    let reverses_selection = is_colorless || context.depth == DEPTH_16
    if spec == () => 0
    else if typeof(spec) == "String" => {
        if spec == "bold" => BOLD
        else if spec == "dim" => DIM
        else if spec == "reverse" => REVERSE_VIDEO
        else if spec == "underline" => UNDERLINE
        else if spec == "selection" => pack_style(if reverses_selection => REVERSE_VIDEO else => 0, 0, if reverses_selection => 0 else => context_color_code(context, "selection"))
        else => pack_style(if is_colorless => colorless_token_attributes(spec) else => 0, context_color_code(context, spec), 0)
    } else => {
        let foreground_token = spec.fg
        let background_token = spec.bg
        let base = attribute_bits_of_style_spec(spec)
        let is_reversed_selection = reverses_selection && background_token == "selection"
        let attributes = if is_colorless => attribute_bits_in_either(attribute_bits_in_either(base, colorless_token_attributes(foreground_token)), if background_token != () && background_token != "bg" => REVERSE_VIDEO else => 0)
            else if is_reversed_selection => attribute_bits_in_either(base, REVERSE_VIDEO)
            else => base
        pack_style(attributes, context_color_code(context, foreground_token), if is_reversed_selection => 0 else => context_color_code(context, background_token))
    }
}

/// A packed style with `extra` attribute bits added.
share fn style_with_attributes(style, extra) = {
    let attributes = style_attrs(style)
    style - attributes + (attributes | extra)
}

/// The RGB a colour code shows as, with `default` read as the theme's
/// assumed default for background `background_name` (`role` is `"fg"` or `"bg"`).
share fn color_code_to_rgb(code, background_name, role) = {
    if code == 0 => parse_hex(map_get(map_get(ASSUMED_DEFAULT_COLORS, background_name), role))
    else if code >= TRUECOLOR_FLAG => {
        let packed_rgb = code - TRUECOLOR_FLAG
        (packed_rgb / RED_UNIT, (packed_rgb / GREEN_UNIT) % CHANNEL_SPAN, packed_rgb % CHANNEL_SPAN)
    } else => palette_rgb(code - 1)
}

/// The contrast of the text in packed style `style` against its background,
/// on background `background_name`; reverse video swaps the two.
share fn style_contrast(style, background_name) = {
    let is_reversed = style_attrs(style) & REVERSE_VIDEO != 0
    let foreground = color_code_to_rgb(style_fg(style), background_name, "fg")
    let background = color_code_to_rgb(style_bg(style), background_name, "bg")
    if is_reversed => contrast(background, foreground) else => contrast(foreground, background)
}

// The contrast a text token needs: body text 4.5, the rest 3.0.
fn required_contrast_of_token(token) = if token == "fg" => BODY_TEXT_CONTRAST else => OTHER_TEXT_CONTRAST

/// The colour depths `check_contrast` looks at by default.
share let CONTRAST_DEPTHS = ["truecolor", "256", "16"]

/// Every pair of `theme_tokens` the renderer combines that falls under its contrast
/// floor, at every colour depth in `depths` and on both backgrounds: each
/// text token on the background and on the selection (a selected row may
/// hold any of them), and the border on the background at 1.5. A pair is
/// resolved exactly as the painter resolves it — mapped to the depth's
/// palette, reverse video where the depth draws the selection so. Each
/// problem names the pair, the background, the depth, the ratio, and the
/// floor. Empty when the theme is sound.
share fn check_contrast(theme_tokens, depths = CONTRAST_DEPTHS) = {
    let mut problems = []
    for background_name in BACKGROUND_NAMES {
        for depth in depths {
            let context = theme_context(theme_tokens, background_name, depth)
            for token in TEXT_TOKENS {
                let required = required_contrast_of_token(token)
                let ratio = style_contrast(resolve_style(context, { fg: token }), background_name)
                if ratio < required => { problems = problems + [{ fg: token, bg: "bg", theme: background_name, depth: depth, ratio: ratio, needs: required }] }
                let selection_ratio = style_contrast(resolve_style(context, { fg: token, bg: "selection" }), background_name)
                if selection_ratio < required => { problems = problems + [{ fg: token, bg: "selection", theme: background_name, depth: depth, ratio: selection_ratio, needs: required }] }
            }
            let border_ratio = style_contrast(resolve_style(context, "border"), background_name)
            if border_ratio < BORDER_CONTRAST => { problems = problems + [{ fg: "border", bg: "bg", theme: background_name, depth: depth, ratio: border_ratio, needs: BORDER_CONTRAST }] }
        }
    }
    problems
}

/// The background an OSC 11 answer (`"\e]11;rgb:rrrr/gggg/bbbb\e\\"`)
/// describes: `"light"`, `"dark"`, or `()` when it cannot be read.
share fn background_of_osc11(reply) = {
    let prefix_at = str.index_of(reply, OSC11_RGB_PREFIX)
    if prefix_at == () => return ()
    let body = str.substring(reply, prefix_at + str.length(OSC11_RGB_PREFIX), str.length(reply))
    let parts = str.split(body, "/")
    if len(parts) < OSC11_CHANNEL_COUNT => return ()
    let mut channels = []
    for part in take(parts, OSC11_CHANNEL_COUNT) {
        let digits = filter(str.chars(part), (c) => str.index_of(HEX_DIGITS_OF_EITHER_CASE, c) != ())
        let leading_digits = take(digits, 2)
        if len(leading_digits) == 0 => return ()
        let channel = if len(leading_digits) == 2 => hex_digit_value(leading_digits[0]) * 16 + hex_digit_value(leading_digits[1]) else => hex_digit_value(leading_digits[0]) * 17
        channels = channels + [channel]
    }
    if luminance((channels[0], channels[1], channels[2])) > LIGHT_BACKGROUND_LUMINANCE => "light" else => "dark"
}
