// heddle bench — the SPEC §12 targets that can be measured headless.
//
//   olang tools/bench.ol [rounds]          (from the package root; default 7)
//
// Each measure is the median of `rounds` runs, in process, on the real
// engine (lib/engine.ol) with the headless terminal's bytes discarded:
//
//   first frame        new_runtime + init + the first frame of a small program     < 60 ms
//   keypress → frame   a key through update, view, layout, paint, diff; 200×60 < 8 ms
//   full diff 200×60   the bytes for a frame where every cell changed          < 3 ms
//   1M-row list scroll one frame of a list_view of 1,000,000 rows              < 16 ms
//   1M-row list memory heap growth over 300 frames of scrolling it           < 0.5 MB
//                      (after 50 frames to warm up the JIT)
//   many-boxes memory  heap growth over 300 frames of a view of 40 boxes     < 0.5 MB
//                      around a virtual list (after a warm-up): a per-box
//                      leak shows here
//   styled page        a page down (every row new) in a 1M-row virtual list at  < 10 ms
//                      200×60 whose rows hold 8 spans in 4 styles (a grid row)
//   table page         a page down in a 1M-row virtual table_view at 200×60,    < 16 ms
//                      eight columns of mixed, styled cells
//   log ingest         a frame's worth (800) of streamed lines, one frame      < 16 ms
//   keypress under load a key while the log takes 50,000 lines/s                < 16 ms
//   idle               frames written by an idle program in 5 s of clock        0
//
// HEDDLE_BENCH_MAX=1 fails the run (exit 1) when a median is over its
// target; HEDDLE_BENCH_SLACK (a factor, default 1.0) loosens every target
// for a slow machine. HEDDLE_BENCH_BASELINE=<file> fails a measure more
// than 20% slower than the same measure in that file (written by an
// earlier run to .build/bench.json). HEDDLE_BENCH_ONLY=<text> runs only
// the measures whose name holds that text.
// No test blocks here: the top level runs the bench.

use lib.engine { new_runtime, boot_runtime, run_runtime_turn, drain_runtime_output, next_runtime_due_time }
use lib.render_cells { new_cell_grid, paint_frame_to_grid, grid_change_bytes }
use lib.layout { layout }
use lib.view { box, column, row, text, list_view, table_view, log_view, status_line, progress, button, spacer }
use lib.keys { key }
use lib.effects { cmd }
use lib.theme { DEFAULT_THEME, theme_context }
use lib.components.list { list_move }
use lib.components.log { log_append, log_push, log_state }

// Rounds per measure when the command line names none.
let DEFAULT_ROUNDS = 7
// The frames run before the heap is first read (the JIT warms up), and the frames measured.
let WARMUP_FRAMES = 50
let MEASURED_FRAMES = 300
let BYTES_PER_MEGABYTE = 1048576
// A measure this many times its baseline has regressed.
let REGRESSION_FACTOR = 1.2
// The widths of the report's name column and of its median and target columns.
let NAME_COLUMN_WIDTH = 34
let VALUE_COLUMN_WIDTH = 10

let arguments = os.args()
let rounds = if len(arguments) > 1 => unwrap_or(str.parse_int(arguments[1]), DEFAULT_ROUNDS) else => DEFAULT_ROUNDS

fn median_of(samples) = {
    let sorted_samples = sort(samples)
    sorted_samples[len(sorted_samples) / 2]
}

fn time_call(action) = {
    let started = time.monotonic()
    let result = action()
    (time.monotonic() - started, result)
}

fn environment_or(name, fallback) = match os.get_env(name) { Ok(value) => value, Err(e) => fallback }

// ── the programs measured ────────────────────────────────────────────

let SMALL = { init: (a) => ({ n: 0 }, []), update: (model, message) => (map_set(model, "n", model.n + 1), []),
    view: (model) => column([text("t", "count " + to_string(model.n)), button("b", "+1", "inc")]), keys: [key("+", "Inc", "inc")] }

fn view_typical(model) = column([
    text("title", "Release 1.4.0 — " + to_string(model.n), { style: "bold" }),
    row([
        list_view("list", model.items, model.at, { width: "30%" }),
        box({ border: true, title: "Detail", dir: "column" }, [
            text("d1", "The quick brown fox jumps over the lazy dog, again and again, " + to_string(model.at), { wrap: true }),
            progress("p", to_float(model.at % 100) / 100.0, { label: "copy" }),
            log_view("log", model.log)])], { gap: 1 }),
    status_line("st", "j/k to move · q to quit", { style: "muted" })])

let TYPICAL = { init: (a) => ({ n: 0, at: 0, items: map(range(0, 500), (i) => "item number " + to_string(i)), log: map(range(0, 200), (i) => "log line " + to_string(i)) }, []),
    update: (model, message) => if message.tag == "move" => (map_set(model, "at", list_move(model.at, 500, message.arg)), []) else => (model, []),
    view: view_typical, keys: [key(["j"], "Next", "move:1", { when: "list" }), key(["k"], "Previous", "move:-1", { when: "list" })] }

let MILLION = map(range(0, 1000000), (i) => i)
let BIG = { init: (a) => ({ at: 0 }, []),
    update: (model, message) => (map_set(model, "at", list_move(model.at, 1000000, message.arg)), []),
    view: (model) => list_view("big", MILLION, model.at, #{}), keys: [key(["j"], "Next", "move:1", { when: "list" })] }

// A virtual list whose rows are a grid's: 8 spans in 4 styles.
fn styled_row(row_index) = [
    (str.pad_start(to_string(row_index), 8, " "), ()), ("  ", ()), ("row " + to_string(row_index) + " name", "accent"), ("  ", ()),
    ("NULL", { fg: "muted", italic: true }), ("  ", ()), ("2026-09-26 12:00:00", "ok"), ("  a long text value that runs on and on across the screen to the edge of the terminal and past it", ())]
let STYLED = { init: (a) => ({ at: 0 }, []),
    update: (model, message) => (map_set(model, "at", list_move(model.at, 1000000, message.arg)), []),
    view: (model) => list_view("grid", (), model.at, { count: 1000000, row: styled_row }),
    keys: [key(["j"], "Next", "move:1", { when: "list" }), key(["pgdown"], "Next page", "move:60", { when: "list" })] }

// A virtual table of a million rows, eight columns of mixed cells, the
// third current: the explorer's grid as a table_view.
let TABLE_COLUMNS = map(range(0, 8), (i) => { title: "column " + to_string(i), width: 22 })
fn table_row(row_index) = [row_index, "row " + to_string(row_index), (), "2026-09-26", [("NULL", { fg: "muted", italic: true })], row_index * 3, "text value " + to_string(row_index), "a long text value past the edge of the column"]
let TABLE = { init: (a) => ({ at: 0 }, []),
    update: (model, message) => (map_set(model, "at", list_move(model.at, 1000000, message.arg)), []),
    view: (model) => table_view("grid", TABLE_COLUMNS, (), model.at, { count: 1000000, row: table_row, col: 2 }),
    keys: [key(["pgdown"], "Next page", "move:60", { when: "table" })] }

// The explorer's shape: a status column, two panes of nested boxes with
// borders and titles, and a virtual list — about forty boxes.
fn view_boxes(model) = column([
    row(map(range(0, 8), (i) => box({ border: true, width: "fill" }, [text("h" + to_string(i), "pane " + to_string(i))])), { height: 3 }),
    row([
        column(map(range(0, 12), (i) => box({ dir: "row", height: 1 }, [text("s" + to_string(i), "table_" + to_string(i)), spacer(), text("n" + to_string(i), to_string(i * 1000))])), { width: 30 }),
        box({ border: true, title: "Results", dir: "column", width: "fill" }, [
            row(map(range(0, 6), (i) => box({ width: "fill" }, [text("c" + to_string(i), "col " + to_string(i))])), { height: 1 }),
            list_view("grid", (), model.at, { count: 1000000, row: styled_row })])], { height: "fill", gap: 1 }),
    row([status_line("st", "row " + to_string(model.at), { style: "muted" }), spacer(), text("hint", "q quits")], { height: 1 })])
let BOXES = { init: (a) => ({ at: 0 }, []),
    update: (model, message) => (map_set(model, "at", list_move(model.at, 1000000, message.arg)), []),
    view: view_boxes, keys: [key(["j"], "Next", "move:1", { when: "list" })] }

fn update_log(model, message) = match message.tag {
    "tail" => (map_set(model, "lines", log_push(model.lines, [message.arg], 10000)), []),
    "mark" => (map_set(model, "marks", model.marks + 1), []),
    _ => (model, [])
}
let LOGGER = { init: (a) => ({ lines: log_state(), marks: 0 }, [cmd("tail", ["tail", "-f", "app.log"], { stream: true })]), update: update_log,
    view: (model) => column([log_view("log", model.lines), status_line("st", "marks " + to_string(model.marks))]), keys: [key("m", "Mark", "mark")] }

fn key_event(chord) = { src: "input", event: { type: "key", key: chord } }

fn boot_program(program, size) = {
    let (runtime_state, bytes, requests, cancels, lines) = drain_runtime_output(boot_runtime(new_runtime(program, { size: size, caps: { depth: "256" } })))
    runtime_state
}

// ── the measures ─────────────────────────────────────────────────────

fn measure_first_frame() = {
    let (elapsed_ms, runtime_state) = time_call(() => boot_runtime(new_runtime(SMALL, { size: (80, 24) })))
    elapsed_ms
}

fn measure_keypress_frame() = {
    let booted_runtime = boot_program(TYPICAL, (200, 60))
    let (elapsed_ms, runtime_after) = time_call(() => run_runtime_turn(booted_runtime, [key_event("j")]))
    elapsed_ms
}

fn measure_full_diff() = {
    let colors = theme_context(DEFAULT_THEME, "dark", "truecolor")
    let grid_before = paint_frame_to_grid(layout(column(map(range(0, 60), (i) => text("a" + to_string(i), str.repeat("abcdefghij", 20), { style: if i % 2 == 0 => "accent" else => "muted" }))), 200, 60), colors)
    let grid_after = paint_frame_to_grid(layout(column(map(range(0, 60), (i) => text("b" + to_string(i), str.repeat("KLMNOPQRST", 20), { style: if i % 2 == 0 => "danger" else => "ok" }))), 200, 60), colors)
    let (elapsed_ms, bytes) = time_call(() => grid_change_bytes(grid_before, grid_after, { x: 0, y: 0 }, { sync: true }))
    elapsed_ms
}

fn measure_million_scroll() = {
    let booted_runtime = boot_program(BIG, (120, 40))
    let (elapsed_ms, runtime_after) = time_call(() => run_runtime_turn(booted_runtime, [key_event("j")]))
    elapsed_ms
}

// One turn drained as the real loop drains it (the frame's bytes leave
// the runtime; kept, they would read as a leak of a frame's size).
fn run_drained_turn(runtime_state, items) = {
    let (drained_runtime, bytes, requests, cancels, lines) = drain_runtime_output(run_runtime_turn(runtime_state, items))
    drained_runtime
}

// Heap growth, in MB, over 300 frames of `program` scrolling, after 50 frames
// to warm up (the JIT's own growth would hide a small per-frame leak).
fn heap_growth_over_frames(program, size) = {
    let mut runtime_state = boot_program(program, size)
    for i in 0..WARMUP_FRAMES { runtime_state = run_drained_turn(runtime_state, [key_event("j")]) }
    let before = runtime.memory().heap
    for i in 0..MEASURED_FRAMES { runtime_state = run_drained_turn(runtime_state, [key_event("j")]) }
    let after = runtime.memory().heap
    to_float(after - before) / to_float(BYTES_PER_MEGABYTE)
}

fn measure_million_memory() = heap_growth_over_frames(BIG, (120, 40))
fn measure_boxes_memory() = heap_growth_over_frames(BOXES, (200, 60))

fn measure_table_page() = {
    let booted_runtime = boot_program(TABLE, (200, 60))
    let (elapsed_ms, runtime_after) = time_call(() => run_runtime_turn(booted_runtime, [key_event("pgdown")]))
    elapsed_ms
}

// A page down: every row of the list changes.
fn measure_styled_page() = {
    let booted_runtime = boot_program(STYLED, (200, 60))
    let (elapsed_ms, runtime_after) = time_call(() => run_runtime_turn(booted_runtime, [key_event("pgdown")]))
    elapsed_ms
}

fn log_line_batch(line_count, first_number) = map(range(first_number, first_number + line_count), (i) => { src: "fx", answer: { id: 1, kind: "line", line: "2026-09-26T12:00:00Z INFO request " + to_string(i) + " served in 3ms" } })

fn measure_log_ingest() = {
    let booted_runtime = boot_program(LOGGER, (120, 40))
    // 50,000 lines a second at 60 frames a second is ~833 lines a frame
    let (elapsed_ms, runtime_after) = time_call(() => run_runtime_turn(booted_runtime, log_line_batch(800, 0)))
    elapsed_ms
}

fn measure_key_under_load() = {
    let mut runtime_state = boot_program(LOGGER, (120, 40))
    for batch in 0..10 { runtime_state = run_runtime_turn(runtime_state, log_line_batch(800, batch * 800)) }
    let (elapsed_ms, runtime_after) = time_call(() => run_runtime_turn(runtime_state, log_line_batch(800, 9000) + [key_event("m")]))
    elapsed_ms
}

fn count_idle_frames() = {
    let booted_runtime = boot_program(SMALL, (80, 24))
    let frames_before = booted_runtime.frames
    let mut runtime_state = booted_runtime
    let due = next_runtime_due_time(runtime_state)
    for second in 1..6 { runtime_state = run_runtime_turn(runtime_state, [{ src: "tick", now: second * 1000 }]) }
    let (drained_runtime, bytes, requests, cancels, lines) = drain_runtime_output(runtime_state)
    (runtime_state.frames - frames_before) + (if bytes == "" => 0 else => 1) + (if due == () => 0 else => 1)
}

let MEASURES = [
    ("first frame", measure_first_frame, 60.0, "ms"),
    ("keypress → frame, 200×60", measure_keypress_frame, 8.0, "ms"),
    ("full diff, 200×60", measure_full_diff, 3.0, "ms"),
    ("1M-row list, one frame", measure_million_scroll, 16.0, "ms"),
    ("1M-row list, heap over 300 frames", measure_million_memory, 0.5, "MB"),
    ("40 boxes, heap over 300 frames", measure_boxes_memory, 0.5, "MB"),
    ("styled page, 200×60, 8 spans/row", measure_styled_page, 10.0, "ms"),
    ("table page, 200×60, 8 columns", measure_table_page, 16.0, "ms"),
    ("log ingest, 800 lines + frame", measure_log_ingest, 16.0, "ms"),
    ("keypress under 50k lines/s", measure_key_under_load, 16.0, "ms")]

let slack = unwrap_or(str.parse_float(environment_or("HEDDLE_BENCH_SLACK", "1.0")), 1.0)
let strict = environment_or("HEDDLE_BENCH_MAX", "") == "1"
let baseline_path = environment_or("HEDDLE_BENCH_BASELINE", "")
let baseline = if baseline_path == "" => #{} else => match fs.read_file(baseline_path) { Ok(baseline_text) => unwrap_or(json.parse(baseline_text), #{}), Err(e) => #{} }

println("heddle bench — median of " + to_string(rounds) + " rounds, olang " + runtime.version())
println("")
println(str.pad_end("measure", NAME_COLUMN_WIDTH, " ") + str.pad_start("median", VALUE_COLUMN_WIDTH, " ") + str.pad_start("target", VALUE_COLUMN_WIDTH, " ") + "   result")
let mut failures = []
let mut results = #{}
let heap_at_start = runtime.memory().heap
let name_filter = environment_or("HEDDLE_BENCH_ONLY", "")
for (name, measure, target, unit) in MEASURES {
    if name_filter != "" && !str.contains(name, name_filter) => continue
    let mut samples = []
    for i in 0..rounds { samples = samples + [measure()] }
    let median_value = median_of(samples)
    let limit = target * slack
    let baseline_value = map_get(baseline, name)
    let regressed = baseline_value != () && median_value > to_float(baseline_value) * REGRESSION_FACTOR
    let ok = median_value <= limit && !regressed
    results = map_set(results, name, median_value)
    let verdict = if median_value > limit => "over" else if regressed => "regressed (was " + str.fixed(to_float(baseline_value), 2) + ")" else => "ok"
    if !ok => { failures = failures + [name] }
    println(str.pad_end(name, NAME_COLUMN_WIDTH, " ") + str.pad_start(str.fixed(median_value, 2) + " " + unit, VALUE_COLUMN_WIDTH, " ") + str.pad_start("< " + (if target < 1.0 => str.fixed(target, 1) else => str.fixed(target, 0)), VALUE_COLUMN_WIDTH, " ") + "   " + verdict)
}
let idle_frame_count = count_idle_frames()
println(str.pad_end("idle: frames in 5 s of clock", NAME_COLUMN_WIDTH, " ") + str.pad_start(to_string(idle_frame_count), VALUE_COLUMN_WIDTH, " ") + str.pad_start("0", VALUE_COLUMN_WIDTH, " ") + "   " + (if idle_frame_count == 0 => "ok" else => "over"))
if idle_frame_count != 0 => { failures = failures + ["idle"] }
let heap_at_end = runtime.memory().heap
println("")
println("heap after the runs: " + to_string((heap_at_end - heap_at_start) / BYTES_PER_MEGABYTE) + " MB above the start (the 1M-row list itself is ~" + to_string(len(MILLION) * 16 / BYTES_PER_MEGABYTE) + " MB)")
let _d = fs.create_dir_all(".build")
let _w = fs.write_file(".build/bench.json", unwrap_or(json.stringify(results), "{}"))
if len(failures) > 0 && strict => {
    println("bench: over target: " + join(failures, ", "))
    os.exit(1)
} else => ()
