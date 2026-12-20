//! sweep — every state at every size, against the invariants.
//!
//! `sweep(program, states, opts)` renders each state — a model, or a
//! driver's state from `drive` (its focus and scroll kept) — at a grid of
//! terminal sizes from 20×6 up to 240×70, plus the program's declared
//! minimum, and checks lib/invariants.ol at each: nothing clipped without
//! a rule, the focused node visible, no layer sharing cells, no wide
//! character split, every focused input showing its cursor, text with
//! contrast against its background on a light and on a dark terminal at
//! 256 colours, 16, and truecolor (`opts.depths`) — the styles actually
//! painted, so a muted cell on a selected row is checked as it shows — no
//! action only the mouse reaches. Below the declared minimum it checks for
//! the terminal-too-small screen instead. At each size the program is
//! told it as a real resize tells it: `view(model, size)` with
//! `view_takes_size`, `heddle.resize` with `runtime_messages`.
//!
//! The default grid is 8 widths by 7 heights, the corners and the
//! common sizes; `HEDDLE_SWEEP=full` (or `opts.full`) walks every size,
//! 221 × 65 of them, and `opts.sizes` names the sizes itself.

use lib.engine { new_runtime, render_runtime_frame, run_runtime_turn, program_of }
use lib.render_cells { paint_frame_to_grid }
use lib.theme { theme_context, painted_colors, style_with_painted_colors }
use lib.invariants { frame_invariants, mouse_problems }
use lib.view { key_of }
use lib.message { refuse }
use lib.test { is_test_driver }

/// The widths of the default sweep: the narrowest, the common, the widest.
share let SWEEP_WIDTHS = [20, 30, 40, 60, 80, 120, 160, 240]
/// The heights of the default sweep.
share let SWEEP_HEIGHTS = [6, 8, 12, 20, 30, 50, 70]
/// The colour depths the sweep checks contrast at (`opts.depths`).
share let SWEEP_DEPTHS = ["256", "16", "truecolor"]

// The backgrounds the sweep checks contrast against (`opts.themes`).
let SWEEP_BACKGROUNDS = ["light", "dark"]

// A full sweep walks every size between these.
let NARROWEST_WIDTH = 20
let WIDEST_WIDTH = 240
let SHORTEST_HEIGHT = 6
let TALLEST_HEIGHT = 70

// The size a model's runtime is built at, before it is swept.
let BASE_RUNTIME_SIZE = (80, 24)

fn is_full_sweep_requested() = match os.get_env("HEDDLE_SWEEP") { Ok(setting) => setting == "full", Err(reason) => false }

/// The sizes a sweep visits under `opts` for a program declaring
/// `min_size` (or `()`): the grid, the minimum, and one cell below it.
share fn sweep_sizes(opts, min_size) = {
    if opts.sizes != () => return opts.sizes
    let full = opts.full == true || is_full_sweep_requested()
    let widths = if full => range(NARROWEST_WIDTH, WIDEST_WIDTH + 1) else => SWEEP_WIDTHS
    let heights = if full => range(SHORTEST_HEIGHT, TALLEST_HEIGHT + 1) else => SWEEP_HEIGHTS
    let mut sizes = []
    for width in widths { for height in heights { sizes = sizes + [(width, height)] } }
    if min_size != () => {
        sizes = sizes + [min_size, (min_size[0] - 1, min_size[1]), (min_size[0], min_size[1] - 1)]
    }
    filter(sizes, (size) => size[0] >= 1 && size[1] >= 1)
}

// The runtime a state is swept with: a driver's state keeps its own
// (focus, scroll); a model gets a fresh one, built once.
fn sweep_base_runtime(program, swept_state) = {
    if is_test_driver(swept_state) => swept_state.state.rt
    else => #{ ...new_runtime(program, { size: BASE_RUNTIME_SIZE, mode: "fullscreen", caps: { depth: "256", unicode: true } }), "model": swept_state, "booted": true }
}

// The runtime at `size`, as a real resize leaves it: a program that hears
// `heddle.resize` (`runtime_messages`) is told the size first, so a
// layout it plans from the size is judged at that size.
fn sweep_runtime_at_size(base, size) = {
    let resize_event = { src: "input", event: { type: "resize", cols: size[0], rows: size[1] } }
    let told = if base.program.runtime_messages == true => run_runtime_turn(#{ ...base, "grid": () }, [resize_event]) else => #{ ...base, "size": size }
    render_runtime_frame(#{ ...told, "dirty": true, "grid": () })
}

fn is_swept_frame_too_small(runtime) = {
    let tree = runtime.tree
    tree != () && key_of(tree) == "heddle:too-small"
}

/// Every problem of every state at every size: a list of
/// `#{ state, size, kind, detail }` (empty when the program is sound).
share fn sweep_report(program, states, opts = #{}) = {
    let min_size = program.min_size
    let sizes = sweep_sizes(opts, min_size)
    let spec = program_of(program)
    // a program that says its background or depth is drawn only in it
    let themes = opts.themes ?? (if spec.background == () => SWEEP_BACKGROUNDS else => [spec.background])
    let depths = opts.depths ?? (if spec.depth == () => SWEEP_DEPTHS else => [spec.depth])
    let keys = program.keys ?? []
    let program_theme = spec.theme
    // every background at every depth: the colours a terminal really shows
    let mut combos = []
    for background in themes { for depth in depths { combos = combos + [(background, theme_context(program_theme, background, depth))] } }
    let mut report = []
    for (state_index, swept_state) in enumerate(states) {
        let base = sweep_base_runtime(program, swept_state)
        for size in sizes {
            let runtime = sweep_runtime_at_size(base, size)
            let below = min_size != () && (size[0] < min_size[0] || size[1] < min_size[1])
            if below => {
                if !is_swept_frame_too_small(runtime) => { report = report + [{ state: state_index, size: size, kind: "too_small", detail: "below the declared minimum the terminal-too-small screen is not shown" }] }
                continue
            }
            let frame = runtime.frame
            let focus = runtime.focus
            let mut problems = []
            for (combo_index, combo) in enumerate(combos) {
                let (background, context) = combo
                let grid = grid_with_painted_colors(paint_frame_to_grid(frame, context, runtime.glyphs), painted_colors(context))
                let found = if combo_index == 0 => frame_invariants(frame, grid, focus, background) else => filter(frame_invariants(frame, grid, focus, background), (problem) => problem.kind == "contrast")
                problems = problems + found
            }
            if state_index == 0 && size == sizes[0] => { problems = problems + mouse_problems(runtime.tree, keys) }
            report = report + map(problems, (problem) => #{ ...problem, "state": state_index, "size": size })
        }
    }
    report
}

// A painted grid as the terminal shows it under a theme that paints its
// own colours (`paint` from lib/theme.ol's `painted_colors`).
fn grid_with_painted_colors(grid, paint) = {
    if paint == () => grid else => map_set(grid, "st", map(grid.st, (style_row) => map(style_row, (style) => style_with_painted_colors(style, paint))))
}

fn sweep_problem_to_text(problem) = "state " + to_string(problem.state) + " at " + to_string(problem.size[0]) + "×" + to_string(problem.size[1]) + ": " + problem.kind + ": " + problem.detail

/// Sweep `program` over `states` (see the module notes) and fail with the
/// problems found, the first of each kind named with its state and size.
/// Answers the number of frames checked when there are none.
share fn sweep(program, states, opts = #{}) = {
    let problems = sweep_report(program, states, opts)
    if len(problems) == 0 => return len(states) * len(sweep_sizes(opts, program.min_size))
    let mut kinds = []
    for problem in problems { if !contains(kinds, problem.kind) => { kinds = kinds + [problem.kind] } }
    let firsts = map(kinds, (kind) => sweep_problem_to_text(filter(problems, (problem) => problem.kind == kind)[0]))
    let counts = map(kinds, (kind) => kind + " ×" + to_string(len(filter(problems, (problem) => problem.kind == kind))))
    refuse("heddle.sweep: " + to_string(len(problems)) + " problems (" + join(counts, ", ") + "); the first of each:\n  - " + join(firsts, "\n  - "))
    0
}
