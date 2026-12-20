# Heddle — a terminal UI framework for olang

This is Heddle's design and the reasons for it.

Heddle is a framework for writing terminal programs in olang: full-screen
tools (a database browser, a git client, a log viewer), inline interfaces
inside a command (a picker, a progress board, a form), and the plain output
the same program prints when nothing is listening but a pipe or a CI log.

It depends on olang and its standard library and nothing else. A
program is a pure function of its state, and everything else is data the
runtime performs.

---

## 1. Why another TUI framework

The field is good. Bubble Tea (Go) made the Elm architecture the default,
Ratatui (Rust) made immediate-mode rendering fast, Textual (Python) made
widgets and styling rich, Ink (JS) made React components print to a
terminal. Heddle is not a port of any of them. It exists for five things
none of them does as a whole, and each is a real cost in real tools today:

1. **One program, every terminal context.** The same program runs
   full-screen, inline under a command, and non-interactive (a pipe, a CI
   log, `TERM=dumb`, a screen reader). The non-interactive rendering is not
   a crash or a dump of escape codes; it is a readable, line-oriented
   account of the same view. Most TUI frameworks leave "what happens in CI"
   to the author, and most authors find out in CI.

2. **Tested without a terminal, down to the pixel — the cell.** A headless
   terminal, a controlled clock, and effects that are data make every
   program deterministic under test. Every Heddle program gets, for free: a
   scripted driver, screen snapshots, a fuzzer over its own key table and
   messages, a size sweep that checks layout invariants at every terminal
   size, and session recording that a user can attach to a bug report and a
   developer can replay exactly.

3. **A semantic view, so it is accessible by construction.** A view is a
   tree of roles (list, table, input, dialog, status, log), not of painted
   characters. The same tree renders to cells for sighted users and to a
   linear, announcement-oriented stream for screen readers, where a TUI is
   otherwise one of the least accessible interfaces a program can have.

4. **Keys are one table.** Bindings, the help overlay, the command palette,
   the fuzzer's vocabulary, user remapping, and the conflict check at boot
   all come from one declaration. A key cannot be bound without being
   documented, and cannot be documented without being bound.

5. **Effects have owners and lifetimes.** An asynchronous effect (a child
   process, a timer, a file read, an HTTP call) is keyed and owned. A newer
   request for the same key supersedes the old one, and leaving the view
   that asked cancels it. No leaked task keeps painting a screen that moved
   on, and the terminal is restored on every exit path, a raise included.

What Heddle deliberately does not do (section 13) matters as much: no
CSS engine, no animation system, no web renderer, no plugin marketplace.

---

## 2. Who it is for

- **CLI authors** who want one prompt, picker, or progress display that
  behaves in a terminal and in CI without two code paths.
- **Tool builders** writing full-screen programs — explorers, dashboards,
  editors of structured data — who want tests that do not flake.
- **Teams that ship to other people**, where "it corrupted my terminal"
  and "it is unusable with a screen reader" are bugs, not shrugs.

---

## 3. The program

A Heddle program is a map of pure functions and tables:

```olang
use heddle { run, box, text, list_view, list_move, key, quit, cmd }

let KEYS = [
    key(["j", "down"], "Next item", "move:1"),
    key(["k", "up"], "Previous item", "move:-1"),
    key(["enter"], "Open", "open"),
    key(["q", "ctrl+c"], "Quit", "quit")]

fn init(args) = (#{ "items": [], "at": 0, "detail": () }, [cmd("load", ["git", "branch", "--format=%(refname:short)"])])

fn update(m, msg) = match msg.tag {
    "load"  => (map_set(m, "items", lines_of(msg.result)), []),
    "move"  => (map_set(m, "at", list_move(m.at, len(m.items), msg.arg)), []),
    "open"  => (m, [cmd("detail", ["git", "log", "-1", m.items[m.at]])]),
    "detail"=> (map_set(m, "detail", msg.result), []),
    "quit"  => (m, [quit()]),
    other   => (m, [])
}

fn view(m) = box(#{ "dir": "row", "gap": 1 }, [
    list_view("branches", m.items, m.at, #{ "width": "30%" }),
    text("detail", if m.detail == () => "" else => m.detail, #{ "wrap": true })])

run(#{ "init": init, "update": update, "view": view, "keys": KEYS })
```

- `init(args) → (model, effects)`; `update(model, msg) → (model, effects)`;
  `view(model) → node`. All three are pure: they never read the terminal,
  the clock, a file, or a cell.
- A **message** is a map with a `tag` and optional `arg`, `result`,
  `error`, and source fields. Keys, effect results, timers, resizes, and
  focus changes all arrive as messages.
- An **effect** is data (section 7). The runtime performs it and answers
  with a message.
- `subscriptions(model) → [sub]` (optional) declares what the program
  listens to while a model holds: an interval, a file watch, a child
  process's output. The runtime starts and stops them as the list changes.
- `mode` — `"fullscreen"`, `"inline"`, or `"auto"` (the default: inline
  when the program's view is short and the command was run in a pipeline,
  full-screen otherwise); overridable by `--heddle-mode` and
  `HEDDLE_MODE`.

A larger program splits `update` into tables of arms, one per module,
merged with `arms(...)`; a message tag names its arm. The runtime refuses
at boot a tag two tables both claim.

---

## 4. The view: a semantic tree

A node is `#{ role, key, props, children }`. Authors build it with
constructors; nothing in a view is a raw escape sequence.

| constructor | role | notes |
|---|---|---|
| `box(props, children)` | `group` | layout container (section 5); optional `border`, `title`, `label` |
| `text(key, content, props)` | `text` | spans with style tokens; `wrap`, `truncate` (`end`, `middle`, `start`) |
| `rich(spans)` | `text` | `[(text, style)]` for inline emphasis |
| `list_view`, `table_view`, `tree_view` | `list`, `table`, `tree` | virtualized; selection and focus are model fields |
| `input`, `textarea` | `input` | value, cursor, and selection live in the model |
| `button`, `checkbox`, `radio`, `select` | control roles | activate by key or mouse |
| `dialog(title, body, actions)` | `dialog` | a layer above the page; traps focus |
| `toast`, `status_line` | `status` | announced politely to assistive output |
| `log_view` | `log` | append-only, follows the tail unless scrolled |
| `progress`, `spinner` | `progressbar` | determinate or not |
| `viewport(key, child, scroll)` | `region` | scrolls a child larger than its box |

Every node that can take focus or carry state has a stable `key`. The
runtime keeps focus, scroll position, and selection attached to keys across
repaints, so a list re-sorted by an update does not lose the reader's
place.

A **component** is a pair: a view function and the pure helpers that move
its state (`list_move`, `input_edit`, `table_sort`). Component state lives
in the program's model, never hidden inside the framework, so it is
serializable, testable, and replayable.

---

## 5. Layout

A small, predictable flexbox subset, computed in cells:

- `dir`: `row` or `column`; `gap`; `pad` (1 to 4 values); `align`,
  `justify` (`start`, `center`, `end`, `between`).
- Sizes per child: a fixed number of cells, a percentage, `fill` with an
  optional weight, `fit` (content size), plus `min` and `max`.
- Overflow is explicit: `clip`, `truncate` (text), `wrap` (text), or
  `scroll` (inside a `viewport`). Nothing overflows silently — the size
  sweep (section 9) reports any node whose content was clipped without
  one of these.
- Layers: the page, then dialogs, then toasts, in that order. A layer
  covers the one below it; it never shares cells with it.
- Borders are drawn with the box-drawing set, and fall back to ASCII
  (`+-|`) when the terminal or locale cannot show them.

Layout is a pure function `layout(node, width, height) → frame`, tested
natively without a terminal.

---

## 6. Text is correct

Width is where terminal programs quietly break. Heddle measures in
**grapheme clusters and their display width** (UAX #29 clusters, East
Asian Width, emoji presentation):

- A wide character never splits across a cell boundary, a border, or a
  truncation point; it is replaced by a space and the ellipsis when it
  would.
- Truncation and wrapping count display width, not bytes or code points.
- Input editing moves the cursor by grapheme, deletes by grapheme, and
  handles paste (bracketed) as one edit.
- Tabs expand to a configurable stop; control characters in data are shown
  as visible escapes (`^[`), never sent to the terminal. A log line cannot
  move the cursor or change the title.

Right-to-left shaping is out of scope for v1 (section 13).

---

## 7. Effects and their lifetimes

Effects are data the runtime performs:

| effect | answers with |
|---|---|
| `cmd(tag, argv, opts)` | the exit code, stdout, stderr; `opts.timeout_ms`, `cwd`, `env`, `stream: true` for line-by-line messages |
| `after(ms, msg)` | `msg` |
| `read_file(tag, path)` / `write_file(tag, path, text)` | `Ok` or `Err` |
| `http(tag, request)` | the response |
| `task(tag, fn)` | the function's value, run off the UI thread |
| `clipboard(text)` | nothing (OSC 52, where the terminal allows it) |
| `editor(tag, text, opts)` | the edited text, after handing the terminal to `$EDITOR` and taking it back |
| `suspend()` | a `resumed` message after `ctrl+z` and `fg` |
| `focus(key)` / `announce(text)` | nothing |
| `quit(code)` | nothing: the program ends and the terminal is restored |

**Ownership.** Every asynchronous effect has a key: its tag by default,
or `opts.key`. A new effect with the same key cancels the one in flight;
its late answer is dropped, never delivered. An effect may name an
`owner` node key; when that node leaves the view, the effect is
cancelled. A cancelled child process is ended with its process group, so
no grandchild survives.

**One repaint per turn.** Messages that arrive together are all applied,
then the view is computed and diffed once. A burst of 10,000 streamed log
lines is at most one frame per frame interval, not 10,000 repaints.

**Restore is guaranteed.** The runtime restores the terminal (cooked
mode, main screen, cursor, mouse and paste reporting off) on a normal
quit, on `ctrl+c`, on a raise anywhere in the program, on SIGTERM and
SIGHUP, and on panic. A raise in `update` or `view` does not leave the
screen half-drawn: the terminal is restored first, then the error and its
olang stack are printed.

---

## 8. Keys as one table

```olang
key(keys, description, message, opts)
```

- `keys` is a list of chords: `"j"`, `"ctrl+d"`, `"alt+enter"`,
  `"shift+tab"`, `"f5"`, and sequences like `"g g"`.
- `opts.when` is a context (a function of the model, or a named context
  such as `"list"`, `"dialog"`, or `"input"`). The key applies only there.
  A text input owns printable keys while it has focus.
- `opts.hidden` leaves a key out of the help. Nothing else can hide it.

From the one table the runtime builds:

- the **bindings**, dispatched by the focused context first, then outward;
- the **help overlay** (`?` by default), grouped by context;
- the **command palette** (`ctrl+p` or `:`), listing every described action,
  fuzzy-searched;
- the **fuzzer's vocabulary** (section 9);
- **user remapping** from a `keys.toml` in the program's config
  directory, validated against the table;
- the **boot check**: two bindings of one chord in one context, a message
  no arm handles, or a remap of an unknown action refuses to start, naming
  each conflict.

The mouse is supported (click to focus and activate, wheel to scroll, and
drag on a scrollbar) but is never the only way to do anything. The boot
check refuses an action reachable only by mouse.

---

## 9. Testing is first-class

`heddle.test` is part of the framework, not an add-on:

```olang
use heddle.test { drive }

test "enter on a branch shows its last commit" {
    let s = drive(PROGRAM, #{ "size": (80, 24), "effects": #{ "load": Ok("main\nfeature\n"), "detail": Ok("abc123 fix the parser") } })
    let s2 = s |> press("j") |> press("enter") |> settle()
    assert_eq(s2.focused(), "branches")
    assert(str.contains(s2.text(), "abc123 fix the parser"))
}
```

- **The headless terminal.** `drive` runs the real runtime against an
  in-memory cell grid with a controlled clock. `press`, `type`, `paste`,
  `click`, `resize`, and `advance(ms)` send input; `settle()` runs until no
  message or effect is pending. `text()`, `cells()`, `find(text)`,
  `focused()`, and `node(key)` read back the screen and the semantic tree.
- **Effects are stubbed by tag.** A test hands the answers; an effect it
  did not answer fails the test by name. No test starts a real process or
  touches the network unless it opts in.
- **Snapshots.** `snapshot(s, name)` pins the screen's text, and optionally
  its styles, under `__snapshots__/`. `HEDDLE_UPDATE_SNAPSHOTS=1`
  refreshes them.
- **The fuzzer.** `fuzz(PROGRAM, #{ rounds, seed })` drives random
  sequences drawn from the program's own key table, resizes, pastes of
  hostile text (wide characters, control characters, 10,000 characters
  long), and effect answers of every shape, including errors and
  timeouts. It fails on a raise, a restore failure, or a broken invariant,
  and shrinks the failing sequence to the fewest steps that still fail.
- **The size sweep.** `sweep(PROGRAM, states)` renders each state at
  every size from 20×6 up to 240×70, plus the program's declared
  minimum, and checks the invariants:
  - no text clipped without an overflow rule;
  - the focused node is visible;
  - no layer shares cells with the one below it;
  - no wide character split;
  - every input shows its cursor;
  - text has contrast against its background in every theme.

  Below the declared minimum it checks for the "terminal too small"
  screen instead.
- **Record and replay.** With `HEDDLE_RECORD=session.hdl`, a program
  writes every input event, resize, effect answer, and clock reading to a
  file. `heddle replay session.hdl` re-runs it deterministically, in a real
  terminal or headless, and `heddle replay --test` turns it into a failing
  test. A user attaches the file to a bug report instead of a description.

---

## 10. Every context

The renderer is chosen per run. The program does not branch on it.

| context | detection | rendering |
|---|---|---|
| full-screen | a TTY, and the mode is `fullscreen` | alternate screen, cell diff, synchronized updates (DEC 2026) where supported |
| inline | a TTY, and the mode is `inline` | draws below the prompt, grows and shrinks, leaves the final frame in scrollback on exit |
| plain | stdout is not a TTY, or `TERM=dumb` | line-oriented: see below |
| accessible | `HEDDLE_A11Y=1`, `--heddle-a11y`, or a detected screen reader where the platform exposes one | linear: see below |

**Plain rendering** prints only what changed, as lines. A status or
progress node prints its text when it changes meaningfully (a progress bar
at 10% steps, not per frame). A log prints each new line once. A table or
list prints once when its data settles. On exit the final view is printed
as text. Input is not requested: a program that needs a choice in plain
mode takes it from flags or fails with a message naming the flag. No
escape sequence is ever written to a non-TTY.

**Accessible rendering** keeps the interactive program but writes a
linear stream instead of a painted screen. When focus moves it announces
the node's role, label, and position ("list, branches, 2 of 14,
feature"); a status or toast is announced politely; a dialog announces
its title and body. The cursor is left on the announced line, so a
terminal screen reader reads it. The same key table drives it.

**Capabilities** are detected, never assumed: colour depth (truecolor,
256, 16, none; `NO_COLOR` and `CLICOLOR_FORCE` honoured), light or dark
background (an OSC 11 query with a timeout, falling back to the theme's
default), box-drawing, synchronized output, bracketed paste, focus
events, the kitty keyboard protocol (for unambiguous chords), mouse, and
OSC 52. Each missing capability has a defined fallback.

---

## 11. Theme

- A theme is a small set of **tokens**: `fg`, `muted`, `accent`, `ok`,
  `warn`, `danger`, `border`, `selection`, `focus`, and `bg` (usually the
  terminal's own), each defined for a light and a dark background.
- Views name tokens, never colours. Colour is reserved for meaning
  (state, selection, focus, severity). The default theme uses weight and
  dimness for hierarchy, not hue.
- Each token is mapped down to the terminal's colour depth by perceptual
  nearest match. With no colour, state falls back to glyphs and weight (a
  focused row gets a `›` marker and bold), so no meaning is carried by
  colour alone.
- The size sweep checks each token pair's contrast in both backgrounds.

---

## 12. Performance targets

Measured on an M-class laptop in a GPU-accelerated terminal, and enforced
by a benchmark in CI that fails a regression above 20%:

| measure | target |
|---|---|
| start to first frame (a small program) | < 60 ms |
| a keypress to the frame that shows it, 200×60, typical view | < 8 ms |
| cell diff and write, 200×60, full change | < 3 ms |
| scrolling a `list_view` of 1,000,000 rows | a steady 60 frames a second, memory flat |
| a stream of 50,000 log lines a second into `log_view` | the UI stays responsive (a keypress < 16 ms) |
| idle | no frames written, no wakeups above 1 a second |

Only changed cells are written. Consecutive cells with the same style are
batched into one write, and the cursor moves are minimised. `view` is
called at most once per frame. A `memo(key, inputs, build)` helper skips
subtrees whose inputs have not changed.

---

## 13. Non-goals (v1)

- **No CSS or stylesheet language.** Props and tokens only; one way to
  style a node.
- **No animation system.** Spinners and progress are the motion. No
  transitions, easing, or gradients.
- **No web or GUI renderer.** The semantic tree could feed one later; v1
  does not ship it.
- **No legacy Windows console.** v1 supports Windows Terminal and
  ConPTY-era consoles only.
- **No right-to-left shaping or bidi.** Planned for v2; text in those
  scripts shows in logical order.
- **No retained widget objects.** Every piece of state is in the model.
- **No plugin system.** Components are olang functions; a library is a
  module.

---

## 14. What olang must add

What this needed from olang (the `tty` module, `str.width`, process
groups, signals as events) has landed in olang.

---

## 15. Package layout

```
heddle/
  index.ol            the front door: run, the constructors, the effects, key, arms
  lib/engine.ol       the loop: messages, effects, ownership, subscriptions, one repaint per turn
  lib/view.ol         node constructors and roles
  lib/layout.ol       the flex subset, pure
  lib/text.ol         width, wrapping, truncation, sanitising, pure
  lib/render_cells.ol the cell grid and the diff (full-screen and inline)
  lib/render_plain.ol line-oriented output
  lib/render_a11y.ol  the linear, announcing stream
  lib/keys.ol         the key table: bindings, help, palette, remapping, boot check
  lib/theme.ol        tokens, capability mapping, contrast
  lib/components/     list, table, tree, input, textarea, select, dialog, toast, log, progress, viewport, palette, help, form
  lib/test.ol         drive, stubs, snapshots, fuzz, sweep
  lib/replay.ol       record and replay
  tools/heddle.ol     the CLI: replay, sweep, bench, keys (print a program's key table)
  examples/           counter, picker (inline), progress board, file browser
  docs/               guide, reference (generated), testing, accessibility
```
