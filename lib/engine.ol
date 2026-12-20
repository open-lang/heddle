//! engine — the runtime: the loop: messages, effects, ownership, one repaint per turn.
//!
//! The runtime is a state machine over plain data, so the real loop and
//! the test driver run the same code. A *turn* takes a batch of inbox
//! items — input events, effect answers, a clock tick — applies every
//! message they produce through `update`, reconciles subscriptions, and
//! then computes the view, lays it out, paints it, and diffs it once:
//!
//!   new_runtime(program, opts)   a runtime for `program` (see `program_of`)
//!   boot_runtime(runtime)        the boot check, `init`, the first frame
//!   run_runtime_turn(runtime, items) one turn over a batch of inbox items
//!   drain_runtime_output(runtime)       `(runtime, bytes, requests, cancels)`: what the
//!                           turn asks the outside world to do
//!
//! The runtime never performs I/O itself. Asynchronous effects leave as
//! *requests* (`#{ id, fx }`) for a performer — lib/perform.ol for real,
//! the stubs of lib/test.ol under test — and come back as answers
//! (`#{ id, kind, … }`). Each is keyed: a request under a key already in
//! flight cancels the older one (its id goes out in `cancels`, and its
//! answer, if it still arrives, is dropped). An effect with an `owner`
//! node is cancelled when that node leaves the view.
//!
//! Focus, scroll positions, and the cursor are kept by node key across
//! frames; the program keeps selection and values in its model. The
//! runtime adds the help overlay (`?`), the command palette (`ctrl+p`),
//! focus movement (`tab`), activation of buttons, checkboxes, radios,
//! and selects, and scrolling of logs and viewports — all from the key
//! table, so the help lists them and a program can rebind them.
//!
//! `run(program)` (lib/run.ol) is the real loop around this core.

use lib.view { box, text, role_of, key_of, prop, prop_or, children_of, walk, find_key, label_of, is_focusable }
use lib.layout { layout, focus_order, placement, topmost_placement_at_cell, measure, layout_context }
use lib.render_cells { paint_frame_to_grid, grid_change_bytes, inline_exit_bytes, grid_text }
use lib.theme { theme_context, painted_colors, DEFAULT_THEME }
use lib.leaf { GLYPHS_UNICODE, GLYPHS_ASCII, table_row_count }
use lib.keys { compile_keys, active_contexts, dispatch_chord, help_sections, palette_entries, check_keys, is_printable_chord, parse_chord }
use lib.message { msg, message_of, message_text, message_with_field, refuse, is_record_value }
use lib.effects { ASYNC_EFFECTS }
use lib.text { sanitize }
use lib.components.input { edit_op_of }
use lib.components.palette { palette_state, palette_matches, palette_edit, palette_move, palette_choice, palette_view }
use lib.components.help { help_view }
use lib.components.select { select_move }
use lib.components.log { log_count }
use lib.render_plain { new_plain_renderer_state, plain_renderer_step, plain_renderer_final_step }
use lib.render_a11y { new_accessible_renderer_state, accessible_renderer_step }

// A terminal's size and capabilities when the options give none.
let DEFAULT_SIZE = (80, 24)
let DEFAULT_CAPS = { depth: "256", unicode: true, sync: false, bg: "dark", osc52: false, mouse: true, paste: true }

// The modes that paint cells (the others print lines).
let PAINTED_MODES = ["fullscreen", "inline"]

// The keys of what the runtime keeps in flight: an `after` (as
// lib/effects.ol builds it), an effect's timeout, a subscription's child.
let AFTER_KEY_PREFIX = "after:"
let TIMEOUT_KEY_PREFIX = "timeout:"
let SUBSCRIPTION_KEY_PREFIX = "sub:"

// The id of a request and an answer that belong to no effect in flight:
// suspending, and resuming after it.
let RUNTIME_REQUEST_ID = 0

// Timers fire by due time, then in the order they were added:
// `due × TIMER_ORDER_SPAN + seq`.
let TIMER_ORDER_SPAN = 1000000

// A turn that applies more messages than this is refused.
let MAX_MESSAGES_A_TURN = 10000

// Exit codes the runtime sets by itself: `ctrl+c`, SIGTERM, SIGHUP, and a
// program in plain mode that still needs a choice.
let EXIT_INTERRUPTED = 130
let EXIT_TERMINATED = 143
let EXIT_HUNG_UP = 129
let EXIT_NEEDS_INPUT = 2

// The rows one notch of the wheel scrolls.
let WHEEL_ROWS = 3

// A row count or position past any real one: a tree's rows are not
// counted here, and it is where "end" sends a region's scroll.
let MORE_ROWS_THAN_ANY_VIEW = 1000000000

// The roles the pointer and the scroll keys treat alike.
let SELECTABLE_ROLES = ["list", "table", "tree"]
let WHEEL_SCROLLED_ROLES = ["list", "table", "tree", "log", "region"]
let SCROLLBAR_ROLES = ["list", "table", "log"]
let ACTIVATED_ROLES = ["button", "checkbox", "radio", "select"]

// With the palette open, every chord but these edits its query.
let PALETTE_COMMAND_CHORDS = ["enter", "up", "down", "esc", "tab", "shift+tab", "ctrl+c"]

// Where a placement's `vis` (`(x, y, w, h)`, the part on screen) keeps
// its width and height.
let VISIBLE_WIDTH = 2
let VISIBLE_HEIGHT = 3

// How long an animated progress bar waits for its next frame.
let ANIMATION_FRAME_MS = 80

// The mouse's side buttons, pressed: the chords of their names.
let MOUSE_SIDE_BUTTON_CHORDS = ["back", "forward"]

// The pointer's props whose message a key must send too, unless the
// node takes the focus.
let MOUSE_ONLY_PROPS = ["on_click", "on_right_click"]

// The runtime's messages a program hears when it asks for them
// (`runtime_messages`).
let PROGRAM_RUNTIME_MESSAGE_TAGS = ["heddle.resize", "heddle.focused", "heddle.terminal_focus", "heddle.overlay", "heddle.motion"]

// `auto_mode` answers inline when the first view is at most this many
// rows, or a third of the terminal if that is more.
let INLINE_HEIGHT_FLOOR = 3
let INLINE_HEIGHT_DIVISOR = 3

// ── programs ─────────────────────────────────────────────────────────

fn arm_tables_given(table_1, table_2, table_3, table_4, table_5, table_6, table_7, table_8) = filter([table_1, table_2, table_3, table_4, table_5, table_6, table_7, table_8], (table) => table != ())

/// Tables of arms merged into one `update`: each table maps a message tag
/// to `(model, msg) => (model, effects)`. A tag two tables both claim is
/// refused when the program boots, naming the tag. A message no arm
/// claims leaves the model as it is.
share fn arms(table_1, table_2 = (), table_3 = (), table_4 = (), table_5 = (), table_6 = (), table_7 = (), table_8 = ()) = {
    let tables = arm_tables_given(table_1, table_2, table_3, table_4, table_5, table_6, table_7, table_8)
    let mut merged = #{}
    let mut problems = []
    for (i, table) in enumerate(tables) {
        for (tag, arm) in entries(table) {
            if map_has_key(merged, tag) => { problems = problems + ["the tag \"" + tag + "\" is claimed by two tables of arms (" + to_string(i + 1) + " and an earlier one)"] }
            else => { merged = map_set(merged, tag, arm) }
        }
    }
    let update = (model, message) => {
        let arm = map_get(merged, message.tag)
        if arm == () => (model, []) else => arm(model, message)
    }
    { arms: true, update: update, tags: sort(map_keys(merged)), problems: problems }
}

/// A program spec with its defaults filled in: `init`, `update` (a
/// function, or the value of `arms(...)`), `view`, `subscriptions`,
/// `keys`, `name`, `mode`, `min_size`, `theme`, `builtin_keys`,
/// `handles` (the tags `update` handles, for the boot check),
/// `runtime_messages` (deliver `heddle.resize` — at boot and on each
/// change — `heddle.focused` on every move of the focus,
/// `heddle.overlay` as the help or the palette opens and closes (its arg
/// `"help"`, `"palette"` or `()`), and `heddle.motion` at boot (`"reduced"`
/// when the person asked for less motion, else `"full"`)),
/// `on_paste` (the tag a paste outside an input arrives under),
/// `result` (`(model) → text or ()`, printed to stdout once the terminal
/// is restored — a picker's choice), `needs_input` (in plain mode, where
/// no key can be read, a program still waiting when it goes idle ends
/// with exit 2 and this text, which names the flag to pass instead),
/// `view_takes_size` (`true`: `view(model, (cols, rows))`), `background`
/// (`"light"` or `"dark"`: the theme's side, whatever the terminal's is)
/// `depth` (`"truecolor"`, `"256"` or `"16"`: the colours used, unless
/// `NO_COLOR` says none) and `theme_of` (`(model) → { theme, background,
/// depth }`: the theme the model chooses now, read each frame).
share fn program_of(spec) = {
    let update = spec.update
    let is_arms = is_record_value(update) && update.arms == true
    let init = spec.init ?? ((args) => (#{}, []))
    {
        init: init,
        update: if is_arms => update.update else => update ?? ((model, message) => (model, [])),
        tags: if is_arms => update.tags else => spec.handles,
        arm_problems: if is_arms => update.problems else => [],
        view: program_view_of(spec),
        subscriptions: spec.subscriptions,
        keys: spec.keys ?? [],
        name: spec.name ?? "heddle-app",
        mode: spec.mode ?? "auto",
        min_size: spec.min_size,
        theme: spec.theme ?? DEFAULT_THEME,
        background: spec.background,
        depth: spec.depth,
        theme_of: spec.theme_of,
        builtin_keys: spec.builtin_keys != false,
        runtime_messages: spec.runtime_messages == true,
        on_paste: spec.on_paste,
        result: spec.result,
        needs_input: spec.needs_input,
        spec: spec
    }
}

// The program's view as the runtime calls it, `(model, size)`: a view
// that asks for the size (`view_takes_size`) is handed it, any other is
// called with the model alone.
fn program_view_of(spec) = {
    let view = spec.view
    if view == () => (model, size) => text("heddle:empty", "")
    else if spec.view_takes_size == true => view
    else => (model, size) => view(model)
}

// The theme context for a program on a terminal: the program's own
// `background` and `depth` win over what was detected, but no colour
// (`NO_COLOR`, output that is not a terminal) stays none.
fn program_theme_context(program, terminal_caps) = theme_context_of_choice(program.theme, program.background, program.depth, terminal_caps)

fn theme_context_of_choice(chosen_theme, background, depth, terminal_caps) = {
    let shown_depth = if terminal_caps.depth == "none" => "none" else => depth ?? terminal_caps.depth
    theme_context(chosen_theme, background ?? terminal_caps.bg, shown_depth)
}

// The theme the model chooses now (`theme_of(model)`: `{ theme,
// background, depth }`, any left out the program's own), so a program
// can preview and switch its theme as it runs. A new choice repaints the
// whole screen: a painted background changes every cell.
fn runtime_with_theme_of_model(runtime) = {
    let program = runtime.program
    if program.theme_of == () => return runtime
    let chosen = program.theme_of(runtime.model) ?? {}
    let choice = (chosen.theme ?? program.theme, chosen.background ?? program.background, chosen.depth ?? program.depth)
    // the context is made again only when the choice changed: mapping
    // every token to the depth is not a frame's work
    if choice == runtime.tchoice => return runtime
    let (chosen_theme, background, depth) = choice
    let context = theme_context_of_choice(chosen_theme, background, depth, runtime.caps)
    let chose = #{ ...runtime, "tchoice": choice }
    if context == runtime.tctx => chose else => #{ ...chose, "tctx": context, "grid": () }
}

// ── the state ────────────────────────────────────────────────────────

/// A runtime for program spec `spec`. `opts`: `size` `(cols, rows)`,
/// `mode` (`"fullscreen"`, `"inline"`, `"plain"`, `"a11y"`), `caps`
/// (lib/backend.ol's `detect_caps`), `now` (ms), `args`, `keys_file`
/// (a remap's parsed-and-applied table problems come from `keys_problems`).
share fn new_runtime(spec, opts = #{}) = {
    let program = program_of(spec)
    let terminal_caps = map_merge(DEFAULT_CAPS, opts.caps ?? #{})
    let keys = opts.keys ?? program.keys
    {
        program: program, model: (), keys: keys, compiled: compile_keys(keys, program.builtin_keys),
        size: opts.size ?? DEFAULT_SIZE, mode: opts.mode ?? "fullscreen", caps: terminal_caps,
        tctx: program_theme_context(program, terminal_caps),
        glyphs: if terminal_caps.unicode == false => GLYPHS_ASCII else => GLYPHS_UNICODE,
        now: opts.now ?? 0, args: opts.args ?? [],
        keys_problems: opts.keys_problems ?? [],
        focus: (), focus_req: (), mem: #{}, pending: [], overlay: (), palette: palette_state(),
        inflight: #{}, next_id: 1, timers: [], subs: #{}, memo: #{}, stream_wait: [],
        tree: (), frame: (), grid: (), tstate: { x: 0, y: 0 }, dirty: true, anim_due: (),
        queue: [], out: "", requests: [], cancels: [], announce: [], lines: [], emits: [], held: [], asked: [],
        quit: (), refused: (), dropped: 0, booted: false, too_small: false, frames: 0, last_msg: (), hover: (), tchoice: (), memos: #{},
        plain: new_plain_renderer_state(), a11y: new_accessible_renderer_state()
    }
}

fn runtime_program_field(runtime, field) = map_get(runtime.program, field)

// ── the boot check ───────────────────────────────────────────────────

fn key_table_message_tags(table) = map(table, (binding) => binding.msg.tag)

/// The nodes of `tree` that only a mouse can reach: a `on_click` or an
/// `on_right_click` on a node that takes no focus, sending a message no
/// key sends. Each as text. (`on_hover` only adds to what the screen
/// shows, so it is never the only way.)
share fn mouse_only(tree, table) = {
    let tags = key_table_message_tags(table)
    let mut problems = []
    for node in walk(tree) {
        if is_focusable(node) => continue
        for name in MOUSE_ONLY_PROPS {
            let spec = prop(node, name)
            if spec == () => continue
            let tag = message_of(spec).tag
            if !contains(tags, tag) => { problems = problems + ["only the mouse reaches \"" + show(tag) + "\" (a " + role_of(node) + (if key_of(node) == () => "" else => " \"" + show(key_of(node)) + "\"") + " with " + name + "): give it a key, or bind a key that sends it"] }
        }
    }
    problems
}

/// Every reason the program must not start: duplicate arms, key table
/// conflicts, unhandled messages, remap problems, mouse-only actions.
share fn boot_problems(runtime, tree) = {
    let program = runtime.program
    program.arm_problems + check_keys(runtime.keys, program.tags) + runtime.keys_problems + (if tree == () => [] else => mouse_only(tree, runtime.keys))
}

// ── messages and effects ─────────────────────────────────────────────

fn update_shape_error_text(what, got, message) = "heddle: " + what + " must return (model, effects), got " + typeof(got) + (if message == () => "" else => " for the message \"" + show(message.tag) + "\"")

fn unpack_model_and_effects(what, returned, message) = {
    if typeof(returned) != "Tuple" || len(returned) != 2 => { refuse(update_shape_error_text(what, returned, message)); (returned, []) }
    else => {
        let effects = returned[1]
        (returned[0], if effects == () => [] else if typeof(effects) == "List" => effects else => [effects])
    }
}

fn cancel_inflight_effect(runtime, key) = {
    let inflight_record = map_get(runtime.inflight, key)
    if inflight_record == () => runtime else => #{ ...runtime, "inflight": map_remove(runtime.inflight, key), "cancels": runtime.cancels + [inflight_record.id] }
}

fn cancel_runtime_timers(runtime, key) = map_set(runtime, "timers", filter(runtime.timers, (timer) => timer.key != key))

fn add_runtime_timer(runtime, due, key, message, kind, id, owner = ()) = {
    let timer = { due: due, key: key, msg: message, kind: kind, id: id, seq: runtime.next_id, owner: owner }
    #{ ...cancel_runtime_timers(runtime, key), "timers": cancel_runtime_timers(runtime, key).timers + [timer], "next_id": runtime.next_id + 1 }
}

fn base64_encode_text(plain_text) = base64.encode(plain_text)

// Every effect the program asks for, in order, for `performed` in a test
// (taken out by each drain).
fn record_and_perform_effect(runtime, effect) = {
    if !is_record_value(effect) || effect.fx == () => { refuse("heddle: an effect must be a map from cmd, after, quit, …; got " + typeof(effect) + ": " + show(effect)); return runtime }
    perform_runtime_effect(map_set(runtime, "asked", runtime.asked + [effect]), effect)
}

// The program's own output, `emit(text)`: in plain mode written as it is
// (raw, never sanitised), between the lines the plain renderer prints, in
// order; in the accessible stream sanitised; in full-screen and inline
// held, sanitised, and written once the terminal is restored.
fn record_emitted_text(runtime, text_) = {
    let emitted = if typeof(text_) == "String" => text_ else => show(text_)
    let mode = runtime.mode
    if mode == "plain" => map_set(runtime, "emits", runtime.emits + [(len(runtime.lines), emitted)])
    else if mode == "a11y" => map_set(runtime, "emits", runtime.emits + [(len(runtime.lines), sanitize(emitted))])
    else => map_set(runtime, "held", runtime.held + [sanitize(emitted)])
}

fn perform_runtime_effect(runtime, effect) = {
    let kind = effect.fx
    let now = runtime.now
    if kind == "quit" => map_set(runtime, "quit", effect.code ?? 0)
    else if kind == "focus" => #{ ...runtime, "focus_req": effect.key, "dirty": true }
    else if kind == "announce" => map_set(runtime, "announce", runtime.announce + [show(effect.text)])
    else if kind == "send" => map_set(runtime, "queue", runtime.queue + [effect.msg])
    else if kind == "emit" => record_emitted_text(runtime, effect.text)
    else if kind == "clipboard" => {
        // OSC 52 where the terminal is known to take it; else the platform's
        // copier, performed and answered like any asynchronous effect
        if runtime.caps.osc52 == true && contains(PAINTED_MODES, runtime.mode) => {
            let runtime_after_copy = map_set(runtime, "out", runtime.out + "\u{1b}]52;c;" + base64_encode_text(show(effect.text)) + "\u{7}")
            let tag = effect.tag
            if tag == () => runtime_after_copy else => enqueue_runtime_message(runtime_after_copy, #{ ...msg(tag), "result": "osc52", "source": "effect", "key": effect.key })
        } else => request_async_effect(runtime, effect, now)
    }
    else if kind == "after" => add_runtime_timer(runtime, now + max(0, effect.ms), effect.key, effect.msg, "after", (), effect.owner)
    else if kind == "cancel" => cancel_runtime_timers(cancel_inflight_effect(runtime, effect.key), AFTER_KEY_PREFIX + show(effect.key))
    else if kind == "suspend" => map_set(runtime, "requests", runtime.requests + [{ id: RUNTIME_REQUEST_ID, fx: effect }])
    else if kind == "write_stream" => request_stream_write(runtime, effect)
    else if contains(ASYNC_EFFECTS, kind) => request_async_effect(runtime, effect, now)
    else => { refuse("heddle: unknown effect \"" + show(kind) + "\""); runtime }
}

// The request id of the stream `tag` in flight (a subscription's child),
// or `()`.
fn inflight_stream_request_id(runtime, tag) = {
    let mut id = ()
    for (key, inflight_record) in entries(runtime.inflight) {
        let effect = inflight_record.fx
        if id == () && effect.tag == tag && (effect.opts ?? #{}).stream == true && effect.watch == () => { id = inflight_record.id }
    }
    id
}

// Text for a stream's input: a request the loop writes at once (no
// answer); one for a stream this turn's subscriptions have not started
// yet waits for it.
fn request_stream_write(runtime, effect) = {
    let id = inflight_stream_request_id(runtime, effect.tag)
    if id == () => map_set(runtime, "stream_wait", runtime.stream_wait + [effect])
    else => map_set(runtime, "requests", runtime.requests + [{ id: id, fx: effect }])
}

// An asynchronous effect in flight under its key (superseding an older
// one), and its request for the performer.
fn request_async_effect(runtime, effect, now) = {
    let kind = effect.fx
    let key = effect.key
    let runtime_without_older = cancel_inflight_effect(runtime, key)
    let id = runtime_without_older.next_id
    let inflight_record = { id: id, fx: effect, owner: effect.owner, started: now, tag: effect.tag }
    let runtime_with_request = #{ ...runtime_without_older, "inflight": map_set(runtime_without_older.inflight, key, inflight_record), "next_id": id + 1, "requests": runtime_without_older.requests + [{ id: id, fx: effect }] }
    let timeout_ms = if kind == "cmd" => (effect.opts ?? #{}).timeout_ms else if kind == "http" => () else => ()
    if timeout_ms != () => add_runtime_timer(runtime_with_request, now + timeout_ms, TIMEOUT_KEY_PREFIX + to_string(id), (), "timeout", id) else => runtime_with_request
}

// Effects in order; a `()` in the list is nothing (so an update may
// write `if cond => cmd(…) else => ()`).
fn perform_runtime_effects(runtime, effects) = fold(effects, runtime, (runtime_so_far, effect) => if effect == () => runtime_so_far else => record_and_perform_effect(runtime_so_far, effect))

// A message that leaves the model as it was draws no frame on the
// screen: the view is the model's, and what else it reads (the focus,
// the size, an overlay, a node's memory, a spinner) marks the frame
// itself. The plain and accessible steps run on every message, since
// they also say when a program is done.
fn apply_program_message(runtime, message) = {
    let (next_model, effects) = unpack_model_and_effects("update", (runtime_program_field(runtime, "update"))(runtime.model, message), message)
    let paints = runtime.mode == "fullscreen" || runtime.mode == "inline"
    let changed = !paints || next_model != runtime.model
    let runtime_after_update = #{ ...runtime, "model": next_model, "dirty": runtime.dirty || changed, "last_msg": message }
    perform_runtime_effects(runtime_after_update, effects)
}

fn find_inflight_effect_by_id(runtime, id) = {
    let mut found = ()
    for (key, inflight_record) in entries(runtime.inflight) { if found == () && inflight_record.id == id => { found = (key, inflight_record) } }
    found
}

// The message an answer to effect `effect` makes.
fn effect_answer_to_message(effect, answer) = {
    let kind = effect.fx
    let tag = effect.tag
    let ok = answer.ok == true
    let base = #{ ...msg(tag), "source": "effect", "key": effect.key }
    if kind == "cmd" => {
        let stream = (effect.opts ?? #{}).stream == true
        let answer_tag = if stream => tag + ".done" else => tag
        let message = #{ ...base, "tag": answer_tag, "code": answer.code ?? (if ok => 0 else => -1), "stdout": answer.stdout ?? "", "stderr": answer.stderr ?? "" }
        if ok => map_set(message, "result", answer.value ?? (answer.stdout ?? "")) else => map_set(message, "error", answer.error ?? "failed")
    }
    else if ok => map_set(base, "result", answer.value)
    else => map_set(base, "error", show(answer.error ?? "failed"))
}

/// Apply one answer: `#{ id, kind: "line" | "done", ok, value, error,
/// code, stdout, stderr, line }`. An answer whose id is no longer in
/// flight (superseded, cancelled, owner gone) is dropped and counted.
share fn apply_effect_answer(runtime, answer) = {
    let id = answer.id
    let found = if id == RUNTIME_REQUEST_ID => () else => find_inflight_effect_by_id(runtime, id)
    if id == RUNTIME_REQUEST_ID => (if answer.kind == "resumed" => apply_program_message(map_set(runtime, "grid", ()), map_set(msg("resumed"), "source", "runtime")) else => runtime)
    else if found == () => map_set(runtime, "dropped", runtime.dropped + 1)
    else if answer.kind == "line" => apply_stream_line_answer(runtime, found[1], answer)
    else => {
        let (key, inflight_record) = found
        let effect = inflight_record.fx
        let runtime_without_request = cancel_runtime_timers(map_set(runtime, "inflight", map_remove(runtime.inflight, key)), TIMEOUT_KEY_PREFIX + to_string(id))
        let runtime_after_answer = if effect.fx == "editor" => map_set(runtime_without_request, "grid", ()) else => runtime_without_request
        // a copy without a tag answers no one
        if effect.fx == "clipboard" && effect.tag == () => runtime_after_answer else => apply_program_message(runtime_after_answer, effect_answer_to_message(effect, answer))
    }
}

// A line of a stream (or a watched file's change): a message, the
// effect staying in flight.
fn apply_stream_line_answer(runtime, inflight_record, answer) = {
    let effect = inflight_record.fx
    if effect.watch != () => {
        let subscription = map_get(runtime.subs, effect.sub)
        if subscription == () => runtime else => apply_program_message(runtime, #{ ...subscription.sub.msg, "arg": answer.line, "source": "sub" })
    } else => apply_program_message(runtime, #{ ...msg(effect.tag, answer.line), "source": "effect", "stream": true, "key": effect.key })
}

// ── the runtime's own messages ───────────────────────────────────────

fn focused_node_placement(runtime) = {
    let frame = runtime.frame
    if frame == () || runtime.focus == () => () else => placement(frame, runtime.focus)
}

fn move_runtime_focus(runtime, delta) = {
    let frame = runtime.frame
    if frame == () => return runtime
    let order = map(focus_order(frame), (placed) => placed.key)
    if len(order) == 0 => return runtime
    let current = col.index_of(order, runtime.focus)
    let index = if current == () => (if delta > 0 => 0 else => len(order) - 1) else => ((current + delta) % len(order) + len(order)) % len(order)
    set_runtime_focus(runtime, order[index])
}

// Queue `heddle.focused` (key: the new focus, arg: the old) when the
// focus changed and the program asked for the runtime's messages —
// whatever moved it: tab, the mouse, a `focus(key)` effect, the focused
// node leaving the view.
fn queue_focus_changed_message(runtime, old, key) =
    if old != key && runtime_program_field(runtime, "runtime_messages") => map_set(runtime, "queue", runtime.queue + [#{ ...msg("heddle.focused", old), "key": key, "source": "runtime", "arg": old }])
    else => runtime

fn set_runtime_focus(runtime, key) = queue_focus_changed_message(#{ ...runtime, "focus": key, "dirty": true }, runtime.focus, key)

fn node_message(node, spec, arg, source) = {
    let message = message_of(spec)
    if message == () => () else => {
        let keyed = if message.key == () => map_set(message, "key", key_of(node)) else => message
        let with_arg = if arg != () && keyed.arg == () => map_set(keyed, "arg", arg) else => keyed
        map_set(with_arg, "source", source)
    }
}

// A pointer's message for `node` at its placement `placed`: the cell under the
// pointer, from the node's top left, in `at` — `(column, row)`.
fn node_pointer_message(node, spec, arg, placed, x, y) = {
    let message = node_message(node, spec, arg, "mouse")
    if message == () => () else => map_set(message, "at", (x - placed.x, y - placed.y))
}

fn activate_placed_node(runtime, placed, source) = {
    if placed == () => return runtime
    let node = placed.node
    let role = role_of(node)
    if prop(node, "disabled") == true => return runtime
    let message = if role == "button" || role == "checkbox" || role == "radio" => node_message(node, prop(node, "msg"), (), source)
        else if role == "select" => {
            let option_count = len(prop_or(node, "options", []))
            node_message(node, prop(node, "on_change"), select_move(prop_or(node, "at", 0), option_count, 1), source)
        } else if prop(node, "on_submit") != () => node_message(node, prop(node, "on_submit"), (), source)
        else => ()
    if message == () => runtime else => map_set(runtime, "queue", runtime.queue + [message])
}

fn runtime_node_memory(runtime, key) = map_get_or(runtime.mem, to_string(key), #{})
fn set_runtime_node_memory(runtime, key, node_memory) = #{ ...runtime, "mem": map_set(runtime.mem, to_string(key), node_memory), "dirty": true }

fn scroll_placed_node(runtime, placed, how) = {
    if placed == () => return runtime
    let node = placed.node
    let key = key_of(node)
    let role = role_of(node)
    let height = max(1, placed.h)
    let step = if how == "page-" => 0 - (height - 1) else if how == "page+" => height - 1 else if typeof(how) == "Int" => how else => 0
    if role == "log" => {
        let line_count = log_count(prop_or(node, "lines", []))
        let max_top = max(0, line_count - height)
        let memory = runtime_node_memory(runtime, key)
        let top = memory.top ?? max_top
        let new_top = if how == "start" => 0 else if how == "end" => max_top else => clamp(top + step, 0, max_top)
        set_runtime_node_memory(runtime, key, { top: new_top, follow: new_top >= max_top })
    } else if role == "region" => {
        if prop(node, "scroll") != () => {
            let on_scroll = prop(node, "on_scroll")
            if on_scroll == () => runtime else => map_set(runtime, "queue", runtime.queue + [node_message(node, on_scroll, if how == "start" => "start" else if how == "end" => "end" else => step, "key")])
        } else => {
            let memory = runtime_node_memory(runtime, key)
            let top = memory.top ?? 0
            let new_top = if how == "start" => 0 else if how == "end" => MORE_ROWS_THAN_ANY_VIEW else => max(0, top + step)
            set_runtime_node_memory(runtime, key, { top: new_top })
        }
    } else if contains(SELECTABLE_ROLES, role) && prop(node, "on_select") != () => {
        let row_count = if role == "table" => table_row_count(node) else if role == "tree" => MORE_ROWS_THAN_ANY_VIEW else if prop(node, "items") != () => len(prop(node, "items")) else => prop_or(node, "count", 0)
        let at = if role == "tree" => prop_or(node, "state", #{}).at ?? 0 else => prop_or(node, "at", 0)
        let target = if how == "start" => 0 else if how == "end" => row_count - 1 else => at + step
        map_set(runtime, "queue", runtime.queue + [node_message(node, prop(node, "on_select"), clamp(target, 0, max(0, row_count - 1)), "mouse")])
    } else => runtime
}

fn runtime_palette_entries(runtime) = palette_entries(runtime.keys, runtime_program_field(runtime, "builtin_keys"))

fn apply_runtime_message(runtime, message) = {
    let tag = message.tag
    let arg = message.arg
    if tag == "heddle.focus" => move_runtime_focus(runtime, if typeof(arg) == "Int" => arg else => 1)
    else if tag == "heddle.help" => {
        if runtime.overlay == "help" => #{ ...runtime, "overlay": (), "dirty": true }
        else => #{ ...runtime, "overlay": "help", "dirty": true, "focus_req": "heddle:help:body" }
    }
    else if tag == "heddle.palette" => #{ ...runtime, "overlay": "palette", "palette": palette_state(), "dirty": true, "focus_req": "heddle:palette:query" }
    else if tag == "heddle.close" => #{ ...runtime, "overlay": (), "dirty": true }
    else if tag == "heddle.quit" => map_set(runtime, "quit", EXIT_INTERRUPTED)
    else if tag == "heddle.activate" => activate_placed_node(runtime, focused_node_placement(runtime), "key")
    else if tag == "heddle.choose" => {
        let placed = focused_node_placement(runtime)
        if placed == () => runtime else => {
            let node = placed.node
            let option_count = len(prop_or(node, "options", []))
            let change_message = node_message(node, prop(node, "on_change"), select_move(prop_or(node, "at", 0), option_count, if typeof(arg) == "Int" => arg else => 1), "key")
            if change_message == () => runtime else => map_set(runtime, "queue", runtime.queue + [change_message])
        }
    }
    else if tag == "heddle.scroll" => scroll_placed_node(runtime, focused_node_placement(runtime), arg)
    else if tag == "heddle.palette_move" => {
        let match_count = len(palette_matches(runtime.palette, runtime_palette_entries(runtime)))
        #{ ...runtime, "palette": palette_move(runtime.palette, match_count, if typeof(arg) == "Int" => arg else => 1), "dirty": true }
    }
    else if tag == "heddle.palette_run" => {
        let choice = palette_choice(runtime.palette, runtime_palette_entries(runtime))
        let closed = #{ ...runtime, "overlay": (), "dirty": true }
        if choice == () => closed else => map_set(closed, "queue", closed.queue + [map_set(choice.msg, "source", "palette")])
    }
    else if contains(PROGRAM_RUNTIME_MESSAGE_TAGS, tag) => {
        if runtime_program_field(runtime, "runtime_messages") => apply_program_message(runtime, message) else => runtime
    }
    else => runtime
}

fn is_runtime_message(message) = starts_with(show(message.tag), "heddle.")

// A runtime message applied. A program that asks for the runtime's
// messages hears its overlay open and close: `heddle.overlay`, its arg
// `"help"`, `"palette"` or `()`.
fn runtime_after_runtime_message(runtime, message) = {
    let applied = apply_runtime_message(runtime, message)
    if applied.overlay == runtime.overlay || !runtime_program_field(runtime, "runtime_messages") => applied
    else => enqueue_runtime_message(applied, map_set(msg("heddle.overlay", applied.overlay), "source", "runtime"))
}

/// Apply every queued message, oldest first (each may queue more).
share fn apply_queued_messages(runtime_before) = {
    let mut runtime = runtime_before
    let mut applied = 0
    while len(runtime.queue) > 0 {
        let queue = runtime.queue
        let message = queue[0]
        runtime = map_set(runtime, "queue", skip(queue, 1))
        runtime = if is_runtime_message(message) => runtime_after_runtime_message(runtime, message) else => apply_program_message(runtime, message)
        applied = applied + 1
        if applied > MAX_MESSAGES_A_TURN => { refuse("heddle: more than " + to_string(MAX_MESSAGES_A_TURN) + " messages in one turn; the last was \"" + show(message.tag) + "\" — a message that sends itself?"); break }
    }
    runtime
}

fn enqueue_runtime_message(runtime, message) = map_set(runtime, "queue", runtime.queue + [message])

// ── input ────────────────────────────────────────────────────────────

fn runtime_active_contexts(runtime) = {
    let placed = focused_node_placement(runtime)
    let base = if placed == () => [] else => placed.ctxs
    let overlay = runtime.overlay
    let extra = if overlay == () => [] else => ["overlay", overlay]
    active_contexts(runtime.compiled, base + extra, runtime.model)
}

fn apply_key_chord(runtime, raw_chord) = {
    let chord = unwrap_or(parse_chord(raw_chord), raw_chord)
    let overlay = runtime.overlay
    let placed = focused_node_placement(runtime)
    let node = placed.node
    // the palette's query owns typing
    if overlay == "palette" && !contains(PALETTE_COMMAND_CHORDS, chord) => {
        let op = edit_op_of(chord)
        if op != () => return #{ ...runtime, "palette": palette_edit(runtime.palette, op), "dirty": true }
    }
    // a node that takes text (`on_text`: an editor of the program's own)
    // owns the printable keys; its other keys are the table's
    if overlay == () && node != () && prop(node, "on_text") != () && is_printable_chord(chord) => {
        return enqueue_runtime_message(runtime, #{ ...msg(prop(node, "on_text"), if chord == "space" => " " else => chord), "key": key_of(node), "source": "key", "arg": (if chord == "space" => " " else => chord) })
    }
    // a focused input owns printable keys and its editing keys
    if overlay == () && node != () && role_of(node) == "input" => {
        let multiline = prop(node, "multiline") == true
        let op = edit_op_of(chord, multiline)
        if op != () => return enqueue_runtime_message(runtime, #{ ...msg(prop_or(node, "on_edit", "edit"), op), "key": key_of(node), "source": "key", "arg": op })
        if chord == "enter" && prop(node, "on_submit") != () => return enqueue_runtime_message(runtime, node_message(node, prop(node, "on_submit"), (), "key"))
    }
    let dispatched = dispatch_chord(runtime.compiled, runtime.pending, chord, runtime_active_contexts(runtime))
    let runtime_with_pending = map_set(runtime, "pending", dispatched.pending)
    let binding = dispatched.binding
    if binding == () => return runtime_with_pending
    // an overlay is modal: only its keys and the runtime's global ones
    if overlay != () && binding.ctx == "global" && binding.builtin != true => return runtime_with_pending
    // and so is a dialog that says it is: only the keys of the contexts
    // inside it, and the runtime's own
    if overlay == () && binding.builtin != true && is_focus_held_by_modal_dialog(runtime) && !contains(focused_node_placement(runtime).ctxs, binding.ctx) => return runtime_with_pending
    enqueue_runtime_message(runtime_with_pending, map_set(binding.msg, "source", "key"))
}

// Whether a dialog with `modal: true` is open: it traps the focus, so
// the focus is inside it.
fn is_focus_held_by_modal_dialog(runtime) = {
    let frame = runtime.frame
    if frame == () || focused_node_placement(runtime) == () => return false
    for placed in frame.nodes { if placed.role == "dialog" && prop(placed.node, "modal") == true => return true }
    false
}

fn row_index_under_pointer(placed, y, runtime) = {
    let node = placed.node
    let role = role_of(node)
    let top = runtime_node_memory(runtime, key_of(node)).top ?? 0
    let header_rows = if role == "table" && prop(node, "header") != false => 1 else => 0
    let row_in_node = y - placed.y - header_rows
    if row_in_node < 0 => () else => top + row_in_node
}

fn node_row_count(node) = {
    let role = role_of(node)
    if role == "table" => table_row_count(node)
    else if role == "log" => log_count(prop_or(node, "lines", []))
    else if prop(node, "items") != () => len(prop(node, "items"))
    else => prop_or(node, "count", 0)
}

fn apply_mouse_event(runtime, event) = {
    let frame = runtime.frame
    if frame == () => return runtime
    let x = event.x
    let y = event.y
    let action = event.action
    let button = event.button
    if action == "wheel" => {
        let placed = topmost_placement_at_cell(frame, x, y, (candidate) => contains(WHEEL_SCROLLED_ROLES, candidate.role) || prop(candidate.node, "on_wheel") != ())
        // a node of the program's own that scrolls (`on_wheel`) hears the rows
        if placed != () && prop(placed.node, "on_wheel") != () => return enqueue_runtime_message(runtime, node_pointer_message(placed.node, prop(placed.node, "on_wheel"), if button == "up" => 0 - WHEEL_ROWS else => WHEEL_ROWS, placed, x, y))
        return scroll_placed_node(runtime, placed, if button == "up" => 0 - WHEEL_ROWS else => WHEEL_ROWS)
    }
    if action == "move" => return apply_pointer_move(runtime, frame, x, y)
    // the side buttons are keys: `back` and `forward` in the key table
    if action == "press" && contains(MOUSE_SIDE_BUTTON_CHORDS, button) => return apply_key_chord(runtime, button)
    if action == "press" && button == "right" => return apply_right_press(runtime, frame, x, y)
    if action != "press" && action != "drag" => return runtime
    if button != "left" && button != () => return runtime
    let target = topmost_placement_at_cell(frame, x, y, (candidate) => candidate.focusable || prop(candidate.node, "on_click") != () || prop(candidate.node, "on_select") != ())
    if target == () => return runtime
    let node = target.node
    let role = role_of(node)
    // a drag over a node that follows one (`on_drag`: a selection made by
    // the pointer) is said where it is, the focus left where it is
    if action == "drag" && prop(node, "on_drag") != () => return enqueue_runtime_message(runtime, node_pointer_message(node, prop(node, "on_drag"), (), target, x, y))
    let runtime_focused = if target.focusable && target.key != () => set_runtime_focus(runtime, target.key) else => runtime
    // a press on a scrollbar moves there
    let on_bar = x == target.x + target.w - 1 && node_row_count(node) > target.h
    if on_bar && contains(SCROLLBAR_ROLES, role) => {
        let row_count = node_row_count(node)
        let height = max(1, target.h)
        let fraction = to_float(y - target.y) / to_float(max(1, height - 1))
        let index = clamp(to_int(fraction * to_float(row_count - 1)), 0, max(0, row_count - 1))
        if role == "log" => return set_runtime_node_memory(runtime_focused, key_of(node), { top: clamp(index - height / 2, 0, max(0, row_count - height)), follow: index >= row_count - 1 })
        if prop(node, "on_select") != () => return enqueue_runtime_message(runtime_focused, node_message(node, prop(node, "on_select"), index, "mouse"))
        return runtime_focused
    }
    if action == "drag" => return runtime_focused
    let on_click = prop(node, "on_click")
    if on_click != () => return enqueue_runtime_message(runtime_focused, node_pointer_message(node, on_click, (), target, x, y))
    if contains(ACTIVATED_ROLES, role) => return activate_placed_node(runtime_focused, target, "mouse")
    if contains(SELECTABLE_ROLES, role) && prop(node, "on_select") != () => {
        let row_index = row_index_under_pointer(target, y, runtime_focused)
        if row_index == () => return runtime_focused
        let row_count = if role == "tree" => MORE_ROWS_THAN_ANY_VIEW else => node_row_count(node)
        if row_index >= row_count => return runtime_focused
        return enqueue_runtime_message(runtime_focused, node_message(node, prop(node, "on_select"), row_index, "mouse"))
    }
    runtime_focused
}

// A right press: the node under it that offers something there
// (`on_right_click`, a context menu) hears it with the pointer's cell,
// and takes the focus if it can.
fn apply_right_press(runtime, frame, x, y) = {
    let target = topmost_placement_at_cell(frame, x, y, (candidate) => prop(candidate.node, "on_right_click") != ())
    if target == () => return runtime
    let runtime_focused = if target.focusable && target.key != () => set_runtime_focus(runtime, target.key) else => runtime
    enqueue_runtime_message(runtime_focused, node_pointer_message(target.node, prop(target.node, "on_right_click"), (), target, x, y))
}

// The pointer moving with no button down: the node under it with an
// `on_hover` hears `over` and the pointer's cell, and the node it left
// hears `leave` once.
fn apply_pointer_move(runtime, frame, x, y) = {
    let target = topmost_placement_at_cell(frame, x, y, (candidate) => prop(candidate.node, "on_hover") != ())
    let over = if target == () => () else => { key: key_of(target.node), spec: prop(target.node, "on_hover") }
    let before = runtime.hover
    let mut moved = map_set(runtime, "hover", over)
    if before != () && (over == () || over.key != before.key || over.spec != before.spec) => {
        let left = node_message({ key: before.key }, before.spec, "leave", "mouse")
        if left != () => { moved = enqueue_runtime_message(moved, left) }
    }
    if target == () => return moved
    enqueue_runtime_message(moved, node_pointer_message(target.node, over.spec, "over", target, x, y))
}

fn apply_pasted_text(runtime, pasted_text) = {
    let overlay = runtime.overlay
    if overlay == "palette" => return #{ ...runtime, "palette": palette_edit(runtime.palette, { op: "paste", text: pasted_text }), "dirty": true }
    let placed = focused_node_placement(runtime)
    let node = placed.node
    if overlay == () && node != () && prop(node, "on_text") != () => {
        return enqueue_runtime_message(runtime, #{ ...msg(prop(node, "on_text"), pasted_text), "key": key_of(node), "source": "paste", "arg": pasted_text })
    }
    if overlay == () && node != () && role_of(node) == "input" => {
        let op = { op: "paste", text: pasted_text }
        return enqueue_runtime_message(runtime, #{ ...msg(prop_or(node, "on_edit", "edit"), op), "key": key_of(node), "source": "paste", "arg": op })
    }
    let on_paste = runtime_program_field(runtime, "on_paste")
    if on_paste == () => runtime else => enqueue_runtime_message(runtime, map_set(msg(on_paste, pasted_text), "source", "paste"))
}

/// Apply one input event (see lib/backend.ol for the shapes).
share fn apply_input_event(runtime, event) = {
    let kind = event.type
    if kind == "key" => apply_key_chord(runtime, event.key)
    else if kind == "paste" => apply_pasted_text(runtime, show(event.text))
    else if kind == "mouse" => apply_mouse_event(runtime, event)
    else if kind == "resize" => {
        let resized = #{ ...runtime, "size": (max(1, event.cols), max(1, event.rows)), "dirty": true }
        enqueue_runtime_message(resized, map_set(msg("heddle.resize", (event.cols, event.rows)), "source", "runtime"))
    }
    else if kind == "focus" => enqueue_runtime_message(runtime, map_set(msg("heddle.terminal_focus", event.focused == true), "source", "runtime"))
    else if kind == "signal" => {
        let name = event.name
        if name == "term" => map_set(runtime, "quit", EXIT_TERMINATED)
        else if name == "hup" => map_set(runtime, "quit", EXIT_HUNG_UP)
        else if name == "int" => apply_key_chord(runtime, "ctrl+c")
        else if name == "eof" => (if runtime.mode == "a11y" => map_set(runtime, "quit", 0) else => runtime)
        else if name == "tstp" => map_set(runtime, "requests", runtime.requests + [{ id: RUNTIME_REQUEST_ID, fx: { fx: "suspend" } }])
        else if name == "cont" => apply_program_message(map_set(runtime, "grid", ()), map_set(msg("resumed"), "source", "runtime"))
        else => runtime
    }
    else => runtime
}

// ── the clock ────────────────────────────────────────────────────────

/// The clock reads `now`: every timer due by then fires, oldest first,
/// and every interval subscription due by then ticks once.
share fn advance_runtime_clock(runtime_before, now) = {
    let mut runtime = map_set(runtime_before, "now", max(now, runtime_before.now))
    let due = col.sort_by(filter(runtime.timers, (timer) => timer.due <= now), (timer) => timer.due * TIMER_ORDER_SPAN + timer.seq)
    if len(due) > 0 => {
        let ids = map(due, (timer) => timer.seq)
        runtime = map_set(runtime, "timers", filter(runtime.timers, (timer) => !contains(ids, timer.seq)))
        for timer in due {
            if timer.kind == "timeout" => {
                let found = find_inflight_effect_by_id(runtime, timer.id)
                if found != () => {
                    let (key, inflight_record) = found
                    let effect = inflight_record.fx
                    let timeout_ms = (effect.opts ?? #{}).timeout_ms
                    runtime = map_set(cancel_inflight_effect(runtime, key), "queue", runtime.queue + [effect_answer_to_message(effect, { ok: false, error: "timed out after " + to_string(timeout_ms) + "ms", code: -1 })])
                }
            } else => { runtime = enqueue_runtime_message(runtime, map_set(timer.msg, "source", "timer")) }
        }
    }
    // interval subscriptions
    let mut subs = runtime.subs
    for (id, running) in entries(subs) {
        if running.sub.sub == "every" && running.next <= now => {
            let interval_ms = running.sub.ms
            let behind = (now - running.next) / interval_ms
            subs = map_set(subs, id, map_set(running, "next", running.next + (behind + 1) * interval_ms))
            runtime = enqueue_runtime_message(runtime, map_set(running.sub.msg, "source", "sub"))
        }
    }
    runtime = map_set(runtime, "subs", subs)
    let animation_due = runtime.anim_due
    if animation_due != () && animation_due <= now => #{ ...runtime, "anim_due": (), "dirty": true } else => runtime
}

/// When the runtime next needs the clock: the earliest timer, interval,
/// or animation frame, or `()` when it can wait for input alone.
share fn next_runtime_due_time(runtime) = {
    let mut best = runtime.anim_due
    for timer in runtime.timers { if best == () || timer.due < best => { best = timer.due } }
    for (id, running) in entries(runtime.subs) {
        let next_due = running.next
        if next_due != () && (best == () || next_due < best) => { best = next_due }
    }
    best
}

// ── subscriptions ────────────────────────────────────────────────────

fn reconcile_subscriptions(runtime) = {
    let list_subscriptions = runtime_program_field(runtime, "subscriptions")
    if list_subscriptions == () => return runtime
    let wanted = list_subscriptions(runtime.model)
    let list = wanted ?? []
    let ids = map(list, (listed) => listed.id)
    let mut updated = runtime
    let mut subs = runtime.subs
    // stop what left the list
    for (id, running) in entries(subs) {
        if !contains(ids, id) => {
            subs = map_remove(subs, id)
            if running.sub.sub == "stream" => { updated = cancel_inflight_effect(updated, SUBSCRIPTION_KEY_PREFIX + id) }
        }
    }
    updated = map_set(updated, "subs", subs)
    // start what joined it
    for subscription in list {
        let id = subscription.id
        if !map_has_key(updated.subs, id) => {
            let kind = subscription.sub
            let now = updated.now
            if kind == "every" => { updated = map_set(updated, "subs", map_set(updated.subs, id, { sub: subscription, next: now + subscription.ms })) }
            else if kind == "watch" => {
                updated = map_set(updated, "subs", map_set(updated.subs, id, { sub: subscription, next: () }))
                updated = record_and_perform_effect(updated, { fx: "cmd", tag: "heddle.watch", argv: [], watch: subscription.path, opts: #{}, key: SUBSCRIPTION_KEY_PREFIX + id, owner: (), sub: id })
            }
            else if kind == "stream" => {
                updated = map_set(updated, "subs", map_set(updated.subs, id, { sub: subscription, next: () }))
                updated = record_and_perform_effect(updated, { fx: "cmd", tag: subscription.tag, argv: subscription.argv, opts: map_set(subscription.opts ?? #{}, "stream", true), key: SUBSCRIPTION_KEY_PREFIX + id, owner: () })
                // what was written to it before it started
                let inflight_record = map_get(updated.inflight, SUBSCRIPTION_KEY_PREFIX + id)
                let waiting = updated.stream_wait
                let mine = filter(waiting, (waiting_write) => waiting_write.tag == subscription.tag)
                if inflight_record != () && len(mine) > 0 => {
                    updated = map_set(updated, "requests", updated.requests + map(mine, (waiting_write) => { id: inflight_record.id, fx: waiting_write }))
                    updated = map_set(updated, "stream_wait", filter(waiting, (waiting_write) => waiting_write.tag != subscription.tag))
                }
            }
        }
    }
    updated
}

// ── the frame ────────────────────────────────────────────────────────

fn expand_memo_nodes(node, old_cache, new_cache) = {
    if node == () => return ((), new_cache)
    if role_of(node) == "memo" => {
        let key = key_of(node)
        let inputs = prop(node, "inputs")
        let cached = map_get(old_cache, to_string(key))
        let built = if cached != () && cached.inputs == inputs => cached.node else => {
            let build = prop(node, "build")
            let raw = build()
            let (expanded, inner_cache) = expand_memo_nodes(raw, old_cache, #{})
            expanded
        }
        // the node keeps its memo's key and inputs, so its layout is kept too
        let marked = if built == () => () else => map_set(built, "memo", { key: to_string(key), inputs: inputs })
        return (marked, map_set(new_cache, to_string(key), { inputs: inputs, node: built }))
    }
    let children = children_of(node)
    if len(children) == 0 => return (node, new_cache)
    let mut cache = new_cache
    let mut expanded_children = []
    for child in children {
        let (expanded_child, next_cache) = expand_memo_nodes(child, old_cache, cache)
        cache = next_cache
        expanded_children = expanded_children + [expanded_child]
    }
    (map_set(node, "children", expanded_children), cache)
}

fn terminal_too_small_view(runtime) = {
    let min_size = runtime_program_field(runtime, "min_size")
    let (width, height) = runtime.size
    text("heddle:too-small", "Terminal too small: needs " + to_string(min_size[0]) + "×" + to_string(min_size[1]) + ", is " + to_string(width) + "×" + to_string(height) + ". Enlarge it, or press ctrl+c to quit.", { wrap: true, truncate: "end" })
}

fn is_terminal_too_small(runtime) = {
    let min_size = runtime_program_field(runtime, "min_size")
    if min_size == () => false else => {
        let (width, height) = runtime.size
        width < min_size[0] || height < min_size[1]
    }
}

fn runtime_overlay_node(runtime) = {
    let overlay = runtime.overlay
    if overlay == "help" => help_view(help_sections(runtime.keys, runtime_program_field(runtime, "builtin_keys")))
    else if overlay == "palette" => palette_view(runtime.palette, runtime_palette_entries(runtime))
    else => ()
}

fn view_with_overlay(runtime, app) = {
    let overlay_node = runtime_overlay_node(runtime)
    if overlay_node == () => app else => { role: "group", key: (), props: { dir: "column" }, children: [if prop(app, "height") == () => map_set(app, "props", map_set(app.props ?? #{}, "height", "fill")) else => app, overlay_node] }
}

fn has_animated_progress(frame) = {
    for placed in frame.nodes {
        if placed.role == "progressbar" && prop(placed.node, "value") == () && placed.vis[VISIBLE_WIDTH] > 0 && placed.vis[VISIBLE_HEIGHT] > 0 => return true
    }
    false
}

fn runtime_layout_context_fields(runtime) = { glyphs: runtime.glyphs, mem: runtime.mem, focus: runtime.focus, now: runtime.now, still: runtime.caps.reduced_motion == true, memos: runtime.memos }

fn layout_runtime_frame(runtime, tree) = {
    let (width, rows) = runtime.size
    let height = if runtime.mode == "inline" => {
        let (measured_width, measured_height) = measure(tree, width, layout_context(runtime_layout_context_fields(runtime)))
        clamp(measured_height, 1, max(1, rows - 1))
    } else => rows
    layout(tree, width, height, runtime_layout_context_fields(runtime))
}

// Settle the focus against a frame: a requested key if it is there, the
// current key if it still is, else the node now at its old position, the
// `autofocus` node, or the first — always preferring a node with a cell
// on screen, so a terminal too small for the focused node moves the
// focus to one a reader can see.
fn resolve_focus_in_frame(runtime, frame) = {
    let order = focus_order(frame)
    let shown = filter(order, (placed) => placed.vis[VISIBLE_WIDTH] > 0 && placed.vis[VISIBLE_HEIGHT] > 0)
    let pool = if len(shown) > 0 => shown else => order
    let keys = map(pool, (placed) => placed.key)
    let requested = runtime.focus_req
    let current = runtime.focus
    if requested != () && contains(keys, requested) => return requested
    if current != () && contains(keys, current) => return current
    if len(keys) == 0 => return ()
    let autofocused = filter(pool, (placed) => prop(placed.node, "autofocus") == true)
    if len(autofocused) > 0 => return first(autofocused).key
    let old_index = runtime.focus_index
    let all_keys = map(order, (placed) => placed.key)
    // the node that took the old position, or the nearest shown one after it
    if old_index != () && len(all_keys) > 0 => {
        let start_index = clamp(old_index, 0, len(all_keys) - 1)
        for key in skip(all_keys, start_index) { if contains(keys, key) => return key }
        for key in reverse(take(all_keys, start_index)) { if contains(keys, key) => return key }
    }
    keys[0]
}

fn cancel_effects_of_departed_owners(runtime, frame) = {
    let present = map(filter(frame.nodes, (placed) => placed.key != ()), (placed) => placed.key)
    let mut updated = runtime
    for (key, inflight_record) in entries(runtime.inflight) {
        let owner = inflight_record.owner
        if owner != () && !contains(present, owner) => { updated = cancel_inflight_effect(updated, key) }
    }
    for timer in runtime.timers {
        let owner = timer.owner
        if owner != () && !contains(present, owner) => { updated = cancel_runtime_timers(updated, timer.key) }
    }
    updated
}

/// Compute the frame if anything changed: the view once, the memo
/// cache, the overlays, the layout, the focus, then the paint and the
/// diff (or the plain or accessible step). The bytes join `out`.
share fn render_runtime_frame(runtime_before) = {
    if !runtime_before.dirty => return runtime_before
    let too_small = is_terminal_too_small(runtime_before)
    // the help and the palette cannot show on the too-small screen
    let mut runtime = #{ ...runtime_with_theme_of_model(runtime_before), "too_small": too_small, "overlay": (if too_small => () else => runtime_before.overlay) }
    let app = if runtime.too_small => terminal_too_small_view(runtime) else => (runtime_program_field(runtime, "view"))(runtime.model, runtime.size)
    let (expanded, cache) = expand_memo_nodes(app, runtime.memo, #{})
    runtime = map_set(runtime, "memo", cache)
    let tree = view_with_overlay(runtime, expanded ?? text("heddle:empty", ""))
    let mode = runtime.mode
    let mut frame = layout_runtime_frame(runtime, tree)
    let focus = resolve_focus_in_frame(runtime, frame)
    if focus != runtime.focus => {
        // a `focus(key)` effect, the focused node leaving, or the first
        // frame: the program hears of it as it does of tab and a click
        runtime = queue_focus_changed_message(map_set(runtime, "focus", focus), runtime.focus, focus)
        frame = layout_runtime_frame(runtime, tree)
    }
    let order = map(focus_order(frame), (placed) => placed.key)
    runtime = map_set(map_set(map_set(runtime, "focus_req", ()), "focus_index", col.index_of(order, focus)), "mem", map_merge(runtime.mem, frame.mem))
    runtime = cancel_effects_of_departed_owners(runtime, frame)
    runtime = #{ ...runtime, "tree": tree, "frame": frame, "frames": runtime.frames + 1, "memos": frame.memos }
    // a spinner moves only where it is painted
    let paints = mode == "fullscreen" || mode == "inline"
    // and not at all for a person who asked for less motion
    let moves = paints && runtime.caps.reduced_motion != true
    runtime = map_set(runtime, "anim_due", if moves && has_animated_progress(frame) => runtime.now + ANIMATION_FRAME_MS else => ())
    if mode == "plain" => {
        let idle = map_len(runtime.inflight) == 0 && len(runtime.timers) == 0
        // idle with nothing to wait for, a program is done: no key can come.
        // One that still wants a choice says which flag gives it, and only that.
        let needs = runtime_program_field(runtime, "needs_input")
        let done = idle && runtime.quit == () && runtime.subs == #{} && len(runtime.queue) == 0
        if done && needs != () => {
            runtime = map_set(map_set(map_set(runtime, "quit", EXIT_NEEDS_INPUT), "refused_input", true), "lines", runtime.lines + ["heddle: " + runtime_program_field(runtime, "name") + " needs a choice, and there is no terminal to ask in: " + show(needs)])
        } else => {
            let (plain_state, lines) = plain_renderer_step(runtime.plain, tree, idle, runtime.announce)
            runtime = map_set(map_set(map_set(runtime, "plain", plain_state), "lines", runtime.lines + lines), "announce", [])
            if done => { runtime = map_set(runtime, "quit", 0) }
        }
    } else if mode == "a11y" => {
        let (accessible_state, lines) = accessible_renderer_step(runtime.a11y, tree, frame, focus, runtime.announce)
        runtime = map_set(map_set(map_set(runtime, "a11y", accessible_state), "lines", runtime.lines + lines), "announce", [])
    } else => {
        let grid = paint_frame_to_grid(frame, runtime.tctx, runtime.glyphs, runtime.grid)
        let (bytes, terminal_state) = grid_change_bytes(runtime.grid, grid, runtime.tstate, { sync: runtime.caps.sync == true, inline: mode == "inline", paint: painted_colors(runtime.tctx) })
        runtime = map_set(map_set(map_set(runtime, "grid", grid), "tstate", terminal_state), "out", runtime.out + bytes)
    }
    map_set(runtime, "dirty", false)
}

// ── turns ────────────────────────────────────────────────────────────

/// Boot: the boot check over the key table, the arms, a remap, and the
/// first view (refusing with every problem named in `refused`), then
/// `init(args)`, its effects, the subscriptions, and the first frame.
share fn boot_runtime(runtime_before) = {
    let init_result = unpack_model_and_effects("init", (runtime_program_field(runtime_before, "init"))(runtime_before.args), ())
    let (model, effects) = init_result
    let runtime_with_model = map_set(runtime_before, "model", model)
    let first_view = (runtime_program_field(runtime_with_model, "view"))(model, runtime_with_model.size)
    let problems = boot_problems(runtime_with_model, first_view)
    if len(problems) > 0 => return map_set(runtime_with_model, "refused", problems)
    // the terminal's size, before the first frame, to a program that asks
    // and whether the person asked for less motion
    let runtime_told_size = if runtime_program_field(runtime_with_model, "runtime_messages") => {
        let told_size = enqueue_runtime_message(runtime_with_model, #{ ...msg("heddle.resize", runtime_with_model.size), "source": "runtime", "boot": true })
        enqueue_runtime_message(told_size, #{ ...msg("heddle.motion", if runtime_with_model.caps.reduced_motion == true => "reduced" else => "full"), "source": "runtime", "boot": true })
    } else => runtime_with_model
    let runtime_booted = perform_runtime_effects(map_set(runtime_told_size, "booted", true), effects)
    let runtime_subscribed = reconcile_subscriptions(apply_queued_messages(runtime_booted))
    let runtime_framed = render_runtime_frame(map_set(runtime_subscribed, "dirty", true))
    // the focus settled by the first frame may change what shows
    render_runtime_frame(apply_queued_messages(runtime_framed))
}

/// One turn: every item of the batch (`#{ src: "input", event }`,
/// `#{ src: "fx", answer }`, `#{ src: "tick", now }`), then every
/// message they queued, the subscriptions, and one frame.
share fn run_runtime_turn(runtime_before, items) = {
    let mut runtime = runtime_before
    let item_count = len(items)
    for (i, item) in enumerate(items) {
        let source = item.src
        if source == "input" => { runtime = apply_input_event(runtime, item.event) }
        else if source == "fx" => { runtime = apply_effect_answer(runtime, item.answer) }
        else if source == "tick" => { runtime = advance_runtime_clock(runtime, item.now) }
        runtime = apply_queued_messages(runtime)
        if runtime.quit != () => break
        // keys typed ahead: one that moved the focus (opened a dialog, a
        // field) lays the frame out before the next input, so what is
        // typed after it goes where the focus went
        if source == "input" && runtime.focus_req != () && i + 1 < item_count && len(filter(skip(items, i + 1), (x) => x.src == "input")) > 0 => {
            runtime = render_runtime_frame(reconcile_subscriptions(runtime))
            runtime = apply_queued_messages(runtime)
        }
    }
    runtime = reconcile_subscriptions(runtime)
    runtime = render_runtime_frame(runtime)
    // a focus the frame settled may queue a message; apply it now
    if len(runtime.queue) > 0 => render_runtime_frame(reconcile_subscriptions(apply_queued_messages(runtime))) else => runtime
}

/// What the turns so far ask of the outside world, taken out of the
/// runtime: `(runtime, bytes, requests, cancels, lines)` — bytes for the
/// terminal, effect requests to perform, ids to cancel, and the lines
/// the plain or accessible renderer printed.
share fn drain_runtime_output(runtime) = {
    let drained = drain_all_runtime_output(runtime)
    (drained.rt, drained.bytes, drained.requests, drained.cancels, drained.lines)
}

/// `drain_runtime_output` with everything a turn produced, as a map: `rt`, `bytes`,
/// `requests`, `cancels`, `lines`, `emits` (the program's own output,
/// `[(at, text)]`: `text` goes before `lines[at]`, or after the last line
/// when `at` is `len(lines)`), and `asked` (every effect the program
/// asked for, in order).
share fn drain_all_runtime_output(runtime) = {
    let emptied = #{ ...runtime, "out": "", "requests": [], "cancels": [], "lines": [], "emits": [], "asked": [] }
    { rt: emptied, bytes: runtime.out, requests: runtime.requests, cancels: runtime.cancels, lines: runtime.lines,
       emits: runtime.emits, asked: runtime.asked }
}

/// The bytes that end a run cleanly in the current mode: an inline region
/// leaves its last frame above a fresh line; plain output prints the
/// final view's text. Answers `(runtime, bytes, lines)`; the program's
/// `result` (on a zero exit) waits in `runtime.result_lines`, and what it
/// emitted in full-screen or inline in `runtime.emit_after`, for stdout once
/// the terminal is back.
share fn finish_runtime(runtime_before) = {
    // what the program emitted while the terminal was drawn waits for stdout
    let runtime = map_set(runtime_before, "emit_after", runtime_before.held ?? [])
    let mode = runtime.mode
    let result_of = runtime_program_field(runtime, "result")
    let result = if result_of == () || runtime.model == () => () else => result_of(runtime.model)
    let result_lines = if result == () || runtime.quit != 0 => [] else => [show(result)]
    if mode == "inline" => (map_set(runtime, "result_lines", result_lines), inline_exit_bytes(runtime.grid, runtime.tstate), [])
    else if mode == "plain" && runtime.refused_input == true => (runtime, "", [])
    else if mode == "plain" => {
        let (plain_state, lines) = plain_renderer_final_step(runtime.plain, runtime.tree, runtime.announce)
        (#{ ...runtime, "plain": plain_state, "result_lines": result_lines }, "", lines)
    } else => (map_set(runtime, "result_lines", result_lines), "", [])
}

/// The mode `"auto"` resolves to for `spec` at terminal size `(cols,
/// rows)`: `"inline"` when the first view's natural height is at most a
/// third of the terminal (a picker, a prompt, a progress line), else
/// `"fullscreen"`. The first view is computed from `init(args)` without
/// performing anything.
share fn auto_mode(spec, size, args = []) = {
    let program = program_of(spec)
    let height_or_failure = attempt(() => {
        let (model, effects) = unpack_model_and_effects("init", (program.init)(args), ())
        let tree = (program.view)(model, size)
        let (width, height) = measure(tree, size[0], layout_context())
        height
    })
    match height_or_failure {
        Ok(height) => if height <= max(INLINE_HEIGHT_FLOOR, size[1] / INLINE_HEIGHT_DIVISOR) => "inline" else => "fullscreen",
        Err(failure) => "fullscreen"
    }
}

/// The keys of the nodes in the current frame.
share fn node_keys_in_frame(runtime) = {
    let frame = runtime.frame
    if frame == () => [] else => map(filter(frame.nodes, (placed) => placed.key != ()), (placed) => placed.key)
}
