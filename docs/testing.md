# Testing a Heddle program

Every Heddle program can be tested without a terminal, deterministically:
a scripted driver runs the real runtime against an emulated terminal
with a controlled clock and stubbed effects; snapshots pin screens; a
fuzzer drives random sessions from the program's own key table and
shrinks what fails; a sweep checks the layout invariants at every
terminal size; and a recorded session replays exactly. This chapter
covers each. The names are in `heddle.test` (`test.ol`; in this checkout
`lib/test.ol`, `lib/fuzz.ol`, `lib/sweep.ol`, `lib/replay.ol`).

## Table of contents

- [Driving a program](#driving-a-program)
- [Effects are stubbed by tag](#effects-are-stubbed-by-tag)
- [The clock](#the-clock)
- [Reading the screen](#reading-the-screen)
- [Snapshots](#snapshots)
- [The fuzzer](#the-fuzzer)
- [The size sweep](#the-size-sweep)
- [Record and replay](#record-and-replay)
- [The command line](#the-command-line)
- [Testing the parts](#testing-the-parts)

## Driving a program

```olang no-run
use heddle.test { drive, press, type, paste, click, settle }

test "a filter narrows the list" {
    let s = drive(PROGRAM, #{ "size": (80, 24), "effects": #{ "load": Ok("main\nfeature\nfix\n") } })
    let s2 = s |> press("/") |> type("fi") |> press("enter")
    assert_eq(s2.focused(), "branches")
    assert(str.contains(s2.text(), "feature"))
}
```

`drive(program, opts)` boots the program — the boot check, `init`, the
first frame — and settles its first effects. `opts`:

| option | default | what |
|---|---|---|
| `size` | `(80, 24)` | the terminal |
| `effects` | `#{}` | stubs by tag (below) |
| `clock` | `0` | the clock's first reading, ms |
| `mode` | `"fullscreen"` | also `"inline"`, `"plain"`, `"a11y"` |
| `caps` | 256 colours, Unicode, dark | capabilities, e.g. `#{ "depth": "none" }` |
| `args` | `[]` | `init`'s arguments |
| `auto_settle` | `false` | settle after every input |
| `default_effect` | — | `"pending"`: an unstubbed effect stays in flight instead of failing |

A program that refuses to start fails `drive` with every problem named;
`boot_check(program)` answers the list instead.

Inputs answer the next state, so they pipe: `press(s, chord)` (or each
chord of `"g g"`), `type(s, text)` (a key per grapheme), `paste(s, text)`
(one bracketed paste), `click(s, target)`, `right_click(s, target)`,
`hover(s, target)` (the pointer moved there, no button down),
`drag(s, from, to)` (the left button pressed, moved cell by cell, released) and
`wheel(s, target, dir)`
(a node key, text on the screen, or `(x, y)`), `resize(s, w, h)`,
`send(s, msg)` (straight to `update`), `answer(s, tag, result)` (answer an
effect in flight now), `advance(s, ms)`, `settle(s)`, and `finish(s)`
(end the run as the runtime would: plain output's final lines, an inline
region left in the scrollback, the program's `result`).

A driver's state is data: keep an earlier one and branch from it.

## Effects are stubbed by tag

No test starts a process or touches the network. `effects` maps a tag to
its answer:

| stub | answers |
|---|---|
| `Ok(v)` / `Err(e)` | at once (at `settle`) |
| `[a, b, c]` | each effect under the tag takes the next |
| `(fx) => Ok(…)` | a function of the effect (its `argv`, `path`, `key`) |
| `"pending"` | never — for a spinner, a cancel, a supersede |
| `#{ "after": ms, "answer": Ok(v) }` | when the clock reaches it |
| `Ok(["a", "b"])` for a `cmd` with `stream: true` | each line, then the end |

A `clipboard` copy that falls back to the platform's copier (the
terminal takes no OSC 52) is answered `Ok("test")` unless its tag is
stubbed; no test touches the real clipboard.

An effect in flight that no stub answers fails `settle`, naming it:
`unanswered effect "load" (cmd git branch)`. `performed(s)` lists every
effect the program asked for, in order — the asynchronous ones and the
rest (`focus`, `clipboard`, `emit`, `announce`, `quit`, …) — to assert on
the data. `emitted(s)` is what `emit` wrote to stdout: raw in plain mode,
sanitised in the accessible one, and in full-screen or inline only after
`finish(s)`.

A child the program talks to — a `stream` listed with `stdin: "open"`,
a language server or a REPL — is played by the test: stub its tag
`"pending"`, then `stream_line(s, tag, line)` says a line of its output
(a framed stream's message), `stream_end(s, tag, code)` ends it,
`stream_running(s, tag)` says whether it runs, and `stream_writes(s,
tag)` is everything `write_stream` sent it, in order — so a recorded
session replays through the program with no child at all.

A `task(tag, fn)` is stubbed like the rest. To run the task's own
function — a fetcher against a fixture, say — stub it with a function of
the effect that calls it: `#{ "feeds.fetched": (fx) => Ok(fx["fn"]()) }`.
The fuzzer answers a task with a value of any shape, so an arm that takes
a task's answer checks the fields it reads before it uses them.

Stubbed answers arrive one a turn, as a stream's lines arrive apart in a
real terminal. Late answers to superseded or cancelled effects are still
delivered by the stubs, so a test sees the runtime drop them
(`runtime_of(s)`'s `dropped` counts them).

## The clock

The clock moves only when a test says so. `advance(s, ms)` fires, in
order, every timer, interval, animation frame, and delayed stub answer
due in that time, settling after each; `settle(s)` delivers what is due
now without moving it. An idle program writes nothing however far the
clock moves — a test can assert that with `bytes_written(s)`.

## Reading the screen

| reader | answers |
|---|---|
| `s.text()`, `screen_text(s)` | the screen as text (plain and accessible modes: the lines printed) |
| `cells(s)` | the grid: `#{ w, h, ch, st, cursor }` — each cell's grapheme and packed style |
| `find(s, text)` | where text first shows, `(x, y)` in columns |
| `s.focused()`, `focused(s)` | the focused node's key |
| `s.node(key)`, `node(s, key)` | the node in the current view |
| `s.model()`, `model(s)` | the program's model |
| `lines(s)` | plain or accessible output so far |
| `emitted(s)` | what the program wrote with `emit` |
| `cursor(s)`, `exit_code(s)`, `result_lines(s)`, `clock(s)` | as named |

The screen is what an emulated terminal shows after the runtime's bytes,
not the painter's own grid: on every frame the driver compares the two
and fails the test at the first row they differ, so a diff that draws the
wrong thing cannot pass unnoticed.

## Snapshots

```olang no-run
snapshot(s, "board-done")
snapshot(s, "board-done-styles", #{ "styles": true })
```

`snapshot(s, name)` pins the screen's text under
`__snapshots__/<name>.snap` beside the test file; with `styles` it also
pins a map of the cells' styles (a letter per style). The first run
writes the file; later runs compare; `HEDDLE_UPDATE_SNAPSHOTS=1` accepts
the new screen. Commit the directory.

## The fuzzer

```olang no-run
test "the board survives the fuzzer" {
    fuzz(PROGRAM, #{ "rounds": 20, "steps": 30, "seed": 7, "effects": STUBS })
}
```

`fuzz` drives `rounds` random sessions of `steps` actions, drawn from the
program's own key table and the runtime's keys, typing, resizes from 1×1
to 240×70, clicks and wheel turns, clock advances, pastes of hostile text
(wide characters, emoji sequences, combining marks, escape sequences,
bidi overrides, 10,000 characters at once), and answers to whatever
effect is in flight, of every shape its kind can take — text of every
sort, errors, timeouts. Effects no stub answers stay in flight for the
fuzzer to answer.

After each step it checks the invariants below and that the terminal
shows what was painted; the first session's input also runs through the
real loop against a headless backend, with no effect performed, to check
the terminal is taken and given back exactly once. A raise or a broken
invariant fails the test with the session shrunk to the fewest steps
that still fail, written as a test to paste:

```text
heddle.fuzz: raise after 2 steps (shrunk from 18, round 3, seed 5):
  Index 0 out of bounds for list of length 0
reproduce with:
  drive(P, #{"size": (80, 24)})
    |> /* answer the effect in flight, shape 4 */
    |> press("enter")
```

Sessions are generated from the seed alone, so a failure reproduces
exactly. Control characters in the report are written as escapes
(`\u{1b}`), so a hostile paste does nothing to the terminal that prints
it. `fuzz_report` answers the report without failing.

## The size sweep

```olang no-run
test "the board holds at every size" {
    sweep(PROGRAM, [model_a, model_b, s |> press("?")])
}
```

`sweep(program, states)` renders each state — a model, or a driver's
state (its focus and scroll kept) — at a grid of sizes from 20×6 to
240×70 plus the program's declared minimum and one cell under it, and
checks at each:

- no text clipped without an overflow rule;
- the focused node is visible (when anything focusable is);
- no layer shares cells with the one below it;
- no wide character split;
- every focused input shows its cursor inside it;
- text has contrast against its background, on a light and a dark
  terminal, at 256 colours, 16, and truecolor (`#{ "depths": […] }`);
- no action only the mouse can reach;
- below the declared minimum, the terminal-too-small screen shows.

The default grid is 8 widths by 7 heights; `HEDDLE_SWEEP=full` (or
`#{ "full": true }`) visits every one of the 221 × 65 sizes, and
`#{ "sizes": [(w, h), …] }` names them. `sweep_report` answers the
problems without failing.

A program that asks for the runtime's messages (`runtime_messages`) is
told each size with `heddle.resize` before it is drawn there, as a real
resize tells it, and a view that takes the size (`view_takes_size`) is
handed it. A program that names its `background` or `depth` is swept
on those alone, and a theme that paints its `bg` is checked against it.

## Record and replay

With `HEDDLE_RECORD=session.hdl` a program writes every turn's batch —
input events, resizes, effect answers, clock readings — to a file, and
its last screen at exit. A user attaches the file to a bug report.

```olang no-run
let s = replay_file(PROGRAM, "session.hdl")          // the same engine, the same batches
assert(is_ok(verify_recording(PROGRAM, "session.hdl")))
```

`replay_test_source(path, module, name)` writes a test for a recording:
when the session ended in a raise, the test fails until the replay no
longer raises; otherwise it pins the recorded screen for the developer
to change to what should show.

## The command line

```bash
olang tools/heddle.ol replay session.hdl [--program MODULE[:NAME]] [--verify | --test [--out FILE]]
olang tools/heddle.ol sweep --program examples.board.app [--full]
olang tools/heddle.ol keys --program examples.files.app
olang tools/heddle.ol bench
```

A recording made by a program whose spec names its `module` needs no
`--program`.

## Testing the parts

Everything below the runtime is a pure function, tested natively:
`layout(node, w, h, ctx)` answers a frame (placements, ops, problems);
`paint_frame_to_grid(frame, tctx)` a grid; `grid_change_bytes(old, new, tstate)` bytes that
`feed_terminal_emulator` (the headless terminal) turns back into a grid; the component
helpers (`input_edit`, `table_sort`, `tree_toggle`, …) answer states.
The package's own suite (`tests/`) is the worked example of each.
