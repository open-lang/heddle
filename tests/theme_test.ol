//! Tokens down to colour depth, the no-colour fallback, and contrast.
use lib.theme { DEFAULT_THEME, TOKENS, theme, theme_context, resolve_style, pack_style, style_attrs, style_fg, style_bg, style_with_attributes, parse_hex, palette_rgb, nearest_palette_index, contrast, luminance, check_contrast, style_contrast, background_of_osc11, has_bit, painted_colors, style_with_painted_colors, BOLD, DIM, REVERSE_VIDEO, UNDERLINE }

test "hex colours and the xterm palette" {
    assert_eq(parse_hex("#ff8000"), (255, 128, 0))
    assert_eq(parse_hex("red"), ())
    assert_eq(palette_rgb(1), (205, 0, 0))
    assert_eq(palette_rgb(16), (0, 0, 0))
    assert_eq(palette_rgb(231), (255, 255, 255))
    assert_eq(palette_rgb(196), (255, 0, 0))
    assert_eq(palette_rgb(232), (8, 8, 8))
    assert_eq(palette_rgb(255), (238, 238, 238))
}

test "nearest palette colour is perceptual" {
    assert_eq(nearest_palette_index((255, 0, 0), "256"), 196)
    assert_eq(nearest_palette_index((250, 250, 250), "256"), 231)
    assert_eq(nearest_palette_index((128, 128, 128), "256"), 244)
    assert_eq(nearest_palette_index((250, 10, 10), "16"), 9)
    assert_eq(nearest_palette_index((0, 0, 0), "16"), 0)
}

test "contrast follows WCAG" {
    assert_close(contrast((0, 0, 0), (255, 255, 255)), 21.0, 0.01)
    assert_close(contrast((255, 255, 255), (255, 255, 255)), 1.0, 0.001)
    assert_close(luminance((255, 255, 255)), 1.0, 0.0001)
    assert(contrast((118, 118, 118), (255, 255, 255)) > 4.5)
}

test "the default theme meets its contrast floors on both backgrounds" {
    assert_eq(check_contrast(DEFAULT_THEME), [])
    let bad = check_contrast(theme({ muted: "#eeeeee" }))
    assert(len(bad) >= 1)
    assert_eq(bad[0].fg, "muted")
    assert_eq(bad[0].theme, "light")
}

test "check_contrast checks every depth, on the selection too" {
    // the defaults before 0.2.0: muted on the selection fell to 2.96 at
    // 256 colours and 1.0 at 16 on a dark terminal
    let old_theme = theme({ muted: { light: "#5f6368", dark: "#a0a4a8" }, selection: { light: "#d6e6fa", dark: "#2b4a70" } })
    let bad = filter(check_contrast(old_theme), (p) => p.fg == "muted")
    assert(len(filter(bad, (p) => p.depth == "256" && p.bg == "selection" && p.theme == "dark")) == 1)
    assert_eq(check_contrast(old_theme, ["truecolor"]), [])
    // at 16 colours the selection is reverse video, and a token may pin its entry
    let colors_16 = theme_context(DEFAULT_THEME, "dark", "16")
    let selection_style = resolve_style(colors_16, { fg: "muted", bg: "selection" })
    assert(has_bit(style_attrs(selection_style), REVERSE_VIDEO))
    assert_eq(style_bg(selection_style), 0)
    assert_eq(style_fg(resolve_style(colors_16, "danger")), 1 + 9)
}

test "a token resolves to a colour code at each depth" {
    let truecolor = theme_context(DEFAULT_THEME, "dark", "truecolor")
    let danger_style = resolve_style(truecolor, "danger")
    assert_eq(style_attrs(danger_style), 0)
    assert_eq(style_fg(danger_style), 16777216 + 0xff * 65536 + 0x8a * 256 + 0x80)
    assert_eq(style_bg(danger_style), 0)
    let colors_256 = theme_context(DEFAULT_THEME, "dark", "256")
    let danger_style_256 = resolve_style(colors_256, "danger")
    assert(style_fg(danger_style_256) > 16 && style_fg(danger_style_256) <= 256)
    let colors_16 = theme_context(DEFAULT_THEME, "light", "16")
    assert(style_fg(resolve_style(colors_16, "accent")) <= 16)
    // fg is the terminal's own colour at every depth
    assert_eq(resolve_style(truecolor, "fg"), 0)
    assert_eq(resolve_style(truecolor, ()), 0)
}

test "with no colour, meaning moves into weight" {
    let mono = theme_context(DEFAULT_THEME, "dark", "none")
    assert_eq(resolve_style(mono, "muted"), DIM)
    assert_eq(resolve_style(mono, "danger"), BOLD)
    assert_eq(resolve_style(mono, "selection"), REVERSE_VIDEO)
    assert_eq(resolve_style(mono, { fg: "accent", underline: true }), BOLD + UNDERLINE)
    assert_eq(resolve_style(mono, { bg: "selection" }), REVERSE_VIDEO)
    assert_eq(resolve_style(mono, "bold"), BOLD)
}

test "styles pack and unpack" {
    let packed = pack_style(BOLD + DIM, 17, 300)
    assert_eq(style_attrs(packed), 3)
    assert_eq(style_fg(packed), 17)
    assert_eq(style_bg(packed), 300)
    assert_eq(style_attrs(style_with_attributes(packed, BOLD + REVERSE_VIDEO)), BOLD + DIM + REVERSE_VIDEO)
    let largest = pack_style(63, 16777216 + 16777215, 16777216 + 16777215)
    assert_eq(style_fg(largest), 16777216 + 16777215)
    assert_eq(style_bg(largest), 16777216 + 16777215)
}

test "a painted style's contrast, reverse video included" {
    let colors = theme_context(DEFAULT_THEME, "light", "truecolor")
    assert(style_contrast(0, "light") > 10.0)
    assert(style_contrast(resolve_style(colors, "muted"), "light") >= 4.5)
    assert(style_contrast(resolve_style(colors, "selection"), "light") > 4.5)
    assert(style_contrast(REVERSE_VIDEO, "dark") > 10.0)
}

test "the background from an OSC 11 answer" {
    assert_eq(background_of_osc11("\u{1b}]11;rgb:ffff/ffff/ffff\u{1b}\\"), "light")
    assert_eq(background_of_osc11("\u{1b}]11;rgb:1e1e/1e1e/1e1e\u{7}"), "dark")
    assert_eq(background_of_osc11("garbage"), ())
    assert_eq(len(TOKENS), 10)
}

test "a program's own tokens beside the ten resolve as they do" {
    let syntax_theme = theme(#{ "syntax.keyword": { light: "#8f3f71", dark: "#d3869b", dark16: 13 } })
    let truecolor = theme_context(syntax_theme, "dark", "truecolor")
    let keyword_style = resolve_style(truecolor, "syntax.keyword")
    assert(style_fg(keyword_style) != 0)
    let colors_16 = theme_context(syntax_theme, "dark", "16")
    assert_eq(style_fg(resolve_style(colors_16, "syntax.keyword")), 14)
    // with no colour, a token of the program's own is plain
    assert_eq(resolve_style(theme_context(syntax_theme, "dark", "none"), "syntax.keyword"), 0)
}

test "a theme that sets its background paints it; the default leaves the terminal's own" {
    assert_eq(painted_colors(theme_context(DEFAULT_THEME, "dark", "256")), ())
    let context = theme_context(theme({ bg: { light: "#fafafa", dark: "#101418" } }), "dark", "truecolor")
    let painted = painted_colors(context)
    assert(painted != () && painted[1] != 0)
    assert_eq(style_bg(style_with_painted_colors(0, painted)), painted[1])
    // a style's own colour stays; only what it leaves is painted
    let danger = resolve_style(context, "danger")
    let danger_painted = style_with_painted_colors(danger, painted)
    assert_eq(style_fg(danger_painted), style_fg(danger))
    assert_eq(style_bg(danger_painted), painted[1])
    assert_eq(style_with_painted_colors(danger, ()), danger)
}
