# Writing a Heddle program

This guide builds up a Heddle program piece by piece: the program map,
the view, layout, keys, effects, components, the contexts a program runs
in, and the theme. Testing has its own chapter ([testing.md](testing.md));
so does accessibility ([accessibility.md](accessibility.md)). Every name
is in the [reference](reference.md).

## Table of contents

- [The program](#the-program)
- [Messages](#messages)
- [The view](#the-view)
- [Layout](#layout)
- [Keys](#keys)
- [Effects](#effects)
- [Subscriptions](#subscriptions)
- [Components](#components)
- [Focus, scrolling, and the mouse](#focus-scrolling-and-the-mouse)
- [Contexts: full-screen, inline, plain, accessible](#contexts-full-screen-inline-plain-accessible)
- [Theme](#theme)
- [Performance](#performance)
- [Layout of a program](#layout-of-a-program)

## The program

A program is a map:

| key | what |
|---|---|
| `init(args)` | `(model, effects)`: the first model and what to do at once; `args` are the command's arguments without Heddle's own flags |
| `update(model, msg)` | `(model, effects)` for each message — or `arms(table, …)`, below |
| `view(model)` | the node to show; `view(model, (cols, rows))` with `view_takes_size` |
| `subscriptions(model)` | optional: `[every(…), watch_file(…), stream(…)]` while the model holds |
| `keys` | the key table |
| `name` | the program's name: the config directory, messages |
| `mode` | `"fullscreen"`, `"inline"`, `"plain"`, `"a11y"`, or `"auto"` (the default) |
| `min_size` | `(cols, rows)` below which the terminal-too-small screen shows |
| `theme` | a theme from `theme(overrides)` |
| `background` | `"light"` or `"dark"`: draw on that side of the theme whatever the terminal's background is |
| `depth` | `"truecolor"`, `"256"` or `"16"`: the colours used, whatever the terminal says (no colour, `NO_COLOR` or a pipe, stays none) |
| `theme_of(model)` | the theme the model chooses now, `{ theme, background, depth }` (any left out is the program's own): a program that previews or switches its theme as it runs keeps the choice in its model, and the screen is repainted when it changes |
| `view_takes_size` | `true` to call `view(model, (cols, rows))`, so a layout planned from the width needs no copy of the size in the model |
| `result(model)` | text printed to stdout after the terminal is restored — a picker's choice |
| `needs_input` | in plain mode a program still waiting for a key when it goes idle ends with exit 2 and this text, which should name the flag to pass instead |
| `handles` | the tags `update` handles, for the boot check (an `arms` update knows its own) |
| `on_paste` | the tag a paste arrives under when no input has the focus |
| `runtime_messages` | `true` to receive `heddle.resize` (at boot, before the first frame, with the terminal's `(cols, rows)` in `arg`, and on every change), `heddle.focused` (on every move of the focus — tab, a click, a `focus(key)` effect, the focused node leaving; `key` the new focus, `arg` the old), `heddle.terminal_focus`, `heddle.overlay` (the help or the palette opened or closed: `arg` `"help"`, `"palette"` or `()`; a program that keeps a history can count the help as a place and close it with `send(msg("heddle.close"))`), `heddle.motion` (at boot: `"reduced"` when the person set `HEDDLE_REDUCED_MOTION=1`, else `"full"`) |
| `builtin_keys` | `false` to leave out the runtime's keys (`tab`, `?`, `ctrl+p`, …) |
| `module` | `"examples.board.app:PROGRAM"`: where a recording's replay finds the program |

`init`, `update`, and `view` are pure: they never read the terminal, the
clock, a file, or a cell. Everything else is an effect.

A program with several parts splits `update` into tables of *arms*, one
per module, merged by `arms(...)`: a message's tag names its arm, and a
tag two tables both claim refuses the program at boot.

```olang no-run
let NAV = #{ "move": (m, msg) => (map_set(m, "at", list_move(map_get(m, "at"), 10, msg.arg)), []) }
let FILES = #{ "open": (m, msg) => (m, [read_file("opened", map_get(m, "path"))]),
               "opened": (m, msg) => (map_set(m, "text", msg.result), []) }
share let PROGRAM = #{ "init": init, "update": arms(NAV, FILES), "view": view, "keys": KEYS }
```

## Messages

A message is an object, so `update` reads it with a dot:

| field | what |
|---|---|
| `tag` | what happened: a key's action, an effect's tag |
| `arg` | `1` from `"move:1"`, an index from a click, an edit, a streamed line |
| `result` | an effect's answer on success, else `()` |
| `error` | an effect's failure as text, else `()` |
| `key` | the node a message came from, or an effect's key |
| `source` | `"key"`, `"mouse"`, `"paste"`, `"effect"`, `"timer"`, `"sub"`, `"palette"`, `"runtime"` |

A command's answer also has `code`, `stdout`, and `stderr`.

## The view

`view(model)` returns a tree of nodes, `#{ role, key, props, children }`,
built with constructors. A node's role says what it is; the renderers
decide how that looks in each context.

```olang no-run
column([
    text("title", "Release 1.4", #{ "style": "bold" }),
    row([list_view("jobs", names, at, #{ "width": "30%" }),
         log_view("log", map_get(m, "log"))], #{ "gap": 1 }),
    status_line("status", summary, #{ "style": "muted", "truncate": "end" })])
```

Every node that takes focus or scrolls needs a stable `key`; the runtime
keeps focus and scroll by key across repaints. Text takes a string or a
span list `[(text, style)]` for inline emphasis (`rich(spans)`). A child
that is `()` is left out, so `if cond => node else => ()` reads naturally.

`memo(key, inputs, build)` keeps an expensive subtree until its inputs
change: the runtime stores the last build under the key, and its layout
too, laid out again only when its inputs, its place, the focus among its
nodes or their memory change. So a key in one panel of five lays out that
panel. A subtree with a spinner is laid out each frame.

## Layout

Layout is a flexbox subset computed in cells. A `box` (and `row`,
`column`) lays its children along `dir` with `gap` cells between them,
inside `pad` (1 to 4 numbers) and an optional `border` with a `title`:

| prop | values |
|---|---|
| `width` / `height` | a number of cells, `"30%"`, `"fill"`, `"fill:2"` (a weight), `"fit"` |
| `min` / `max` | bounds along the parent's direction (`min_width` and friends for either axis) |
| `align` | across: `stretch` (the default), `start`, `center`, `end` |
| `justify` | along, when nothing fills: `start`, `center`, `end`, `between` |
| `overflow` | `"clip"`: content cut here is expected |
| `border` | `true`, `"single"`, `"round"`, `"double"`, `"heavy"`; `+-|` without Unicode |
| `border_style` | the border's style, a token (`"focus"` for the panel that has the focus) or a style map |
| `title` | at the left of the top edge, bold: text, or spans (`[("HN", "accent"), (" top", ())]`) in their own styles |
| `title_end` | at the right of the top edge (`"213 unread"`): text or spans, kept whole while the title is cut |

A list, table or tree whose rows outrun its height draws a scroll bar in
its last column; `scrollbar: false` leaves it out, and `scrollbar:
"border"` draws it on the right border of the box it stands in (the
border's line where the thumb is not), so the rows keep that column. A
`table_view` with `header: false` shows its columns without the titles'
row.

Lists, tables, trees, logs, and viewports fill by default; text and
controls fit. A child with no size along its parent's direction is
measured, and measuring a list or table samples up to 100 of its rows to
find their width: give a row of columns `width: "fill"` (or a number)
when its size is known, and the frame skips that work. Nothing overflows silently: a leaf that cannot show its
content records a *problem* unless its text truncates or wraps, it
scrolls, or a box around it clips. The size sweep reports every problem
at every size ([testing.md](testing.md#the-size-sweep)).

Dialogs and toasts are layers above the page wherever they appear in the
tree; a dialog traps the focus, and one with `modal: true` holds the keys
too: only the bindings of `"dialog"` and the contexts inside it fire (with
the runtime's own, such as the help), never the page's global keys or
predicates (`confirm_dialog` and `alert_dialog` are modal). Below its declared `min_size` a program
shows the terminal-too-small screen instead of a broken layout. A
dialog fits its content (at least 40 columns when there is room); its
`width` and `height` props take a number of cells, `"90%"`, a fraction
(`0.9`), or `"fill"` (the terminal less a margin).

## Keys

```olang no-run
key(keys, description, message, opts)
```

`keys` is a chord (`"j"`, `"ctrl+d"`, `"alt+enter"`, `"shift+tab"`,
`"f5"`) or a list of them; a chord may be a sequence (`"g g"`). The
mouse's side buttons are the chords `"back"` and `"forward"`.
`opts.when` is a context: a named one — a role (`"list"`, `"table"`,
`"input"`, `"dialog"`, `"log"`) or a box's `context` prop — or a function
of the model. `opts.hidden` leaves a key out of the help, and only the
help. `opts.id` names the action for remapping (default: the message's
text, `"move:1"`).

A key is tried in the focused node's contexts innermost first, then the
predicates that hold, then globally. A focused input owns the printable
keys and its editing keys, and sends them as edits (below).

From the one table the runtime builds the help (`?`: each action's keys
in a column at most 18 wide — a longer list of chords wraps at its
commas, so the descriptions keep their room), the command palette
(`ctrl+p` or `:`), the fuzzer's vocabulary, remapping from
`~/.config/<name>/keys.toml` (or `$XDG_CONFIG_HOME`, or `HEDDLE_KEYS`):

```toml
[keys]
"move:1" = ["n", "down"]
quit = "x"
```

and the boot check, which refuses to start on a chord bound twice in one
context, a chord that is also the start of a sequence there, a chord that
does not parse, a key without a description, a message no arm handles,
a remap of an unknown action, and an action only the mouse can reach.

The runtime's own keys — `tab`/`shift+tab` (focus), `?` (help), `ctrl+p` or `:`
(palette), `esc` (close an overlay), `ctrl+c` (quit, exit 130), `enter`
and `space` on controls, arrows on selects, logs, and viewports — are in
the same table; a program binding the same chord in the same context
replaces one.

## Effects

`update` returns effects beside the model:

```olang no-run
"refresh" => (m, [cmd("status", ["git", "status", "--short"], #{ "timeout_ms": 5000 })]),
"status" => (map_set(m, "status", if msg.error == () => msg.result else => "git: " + msg.error), []),
```

| effect | answers |
|---|---|
| `cmd(tag, argv, opts)` | `result` (stdout) on exit 0, else `error`; `code`, `stdout`, `stderr`. `opts`: `timeout_ms`, `cwd`, `env`, `stdin`, `stream`, `key`, `owner`. With `stream: true`, each line arrives as `tag` with the line in `arg`, then `tag + ".done"` |
| `after(ms, msg)` | `msg`; a newer `after` for the same tag replaces the older |
| `read_file(tag, path)` / `write_file(tag, path, text)` | `result` or `error` |
| `http(tag, #{ method, url, body, headers, timeout_ms })` | the response `#{ status, body, headers }` |
| `task(tag, fn)` | `fn()`'s value, run on another thread (it must not read a cell) |
| `clipboard(text, tag)` | with a `tag`: `result` how it was copied (`"osc52"`, `"pbcopy"`, `"wl-copy"`, …) or `error` `"unsupported: …"`. OSC 52 where the terminal is known to take it (iTerm2, WezTerm, kitty, foot, Windows Terminal, VS Code, or `HEDDLE_OSC52=1`); elsewhere the platform's copier — `pbcopy`, `wl-copy`, `xclip`, `xsel`, `clip.exe` — run off the UI thread |
| `editor(tag, text, opts)` | the edited text, after `$EDITOR` had the terminal — less the final newline the editor added when `text` had none (`keep_final_newline: true` keeps it); `suffix` ends the file's name |
| `suspend()` | `resumed`, after `fg` |
| `emit(text)` | nothing: `text` on stdout — as it is in plain mode (below), sanitised in the accessible stream, held until the terminal is restored in full-screen and inline |
| `focus(key)`, `announce(text)`, `quit(code)`, `cancel(key)`, `send(msg)` | nothing |
| `write_stream(tag, text)` | nothing: `text` goes to the input of the stream `tag` (a `stream` listed with `stdin: "open"`), framed when the stream is; written before the child started, it waits for it |

**Ownership.** Every asynchronous effect has a key — its tag, or
`opts.key`. A newer effect under a key cancels the one in flight, and its
late answer is dropped. `opts.owner` names a node: when the node leaves
the view, the effect is cancelled. A cancelled child process is ended
with everything it started. An answer carries the effect's key in
`msg.key`, so one tag can serve many effects:

```olang no-run
map(jobs, (j) => cmd("job", ["make", j], #{ "key": "job:" + j, "stream": true }))
```

**One repaint per turn.** Messages that arrive together are all applied,
then the view is computed and drawn once.

**Restore is guaranteed.** The terminal is given back on every way out —
a quit, `ctrl+c`, a signal, a raise in `update` or `view` — before the
error is printed.

## Subscriptions

`subscriptions(model)` declares what the program listens to while a model
holds; the runtime starts and stops them as the list changes:

```olang no-run
fn subscriptions(m) = if map_get(m, "live") => [every(1000, "tick"), stream("tail", ["tail", "-f", "app.log"])] else => []
```

`every(ms, msg)` repeats; `watch_file(path, msg)` sends when the file
changes; `stream(tag, argv, opts)` runs a child process whose lines arrive
as messages and which ends when the subscription leaves the list. A child
the program talks to keeps its input open (`stdin: "open"`, written with
`write_stream`); a language server frames its messages (`framing:
"content-length"`: each arrives as one message, and what is written is
framed the same way); `epoch` starts the child again when it changes:

```olang no-run
fn subscriptions(m) = [stream("lsp", ["olang", "lsp"], #{ "stdin": "open", "framing": "content-length", "epoch": map_get(m, "lsp_epoch") })]
"hover" => (m, [write_stream("lsp", hover_request(m))]),
```

## Components

State lives in the model; each component is a view constructor and pure
helpers that move its state:

| component | view | helpers |
|---|---|---|
| list | `list_view(key, items, at, props)` | `list_move`, `list_page`, `list_follow` (keep the place across a re-sort), `list_filter` |
| table | `table_view(key, columns, rows, at, props)` | `table_sort`, `table_sort_next`, `table_move`, `table_col_move`, `table_widths`, `table_hscroll` |
| tree | `tree_view(key, roots, st, props)` | `tree_state`, `tree_rows`, `tree_move`, `tree_toggle`, `tree_expand`, `tree_collapse`, `tree_selected` |
| input, textarea | `input(key, st, props)`, `textarea(…)` | `input_state`, `input_edit`, `textarea_edit`, `input_value`, `selected_text` |
| select | `select(key, options, at, props)` | `select_move` |
| log | `log_view(key, lines, props)` | `log_state`, `log_push`, `log_feed`, `log_append`, `log_count`, `log_line`, `log_tail` |
| toast | `toast(text, props)` | `toast_add`, `toast_expire`, `toast_nodes` |
| dialog | `dialog(title, body, actions)` | `confirm_dialog`, `alert_dialog` |
| progress, spinner | `progress(key, fraction)`, `spinner(key)` | `fraction`, `eta_ms`, `duration_text` |
| viewport | `viewport(key, child, scroll)` | `viewport_scroll`, `viewport_page` |
| form | `form_view(key, spec, st)` | `form_state`, `form_update`, `form_submit`, `form_values`, `form_errors` |

Lists, tables, and logs are virtualized: they draw only the rows on
screen, so a million items cost what twenty do. A list or a table can
also read rows from a function (`#{ "count": n, "row": (i) => … }`) for
data that is not in memory.

A table's cells keep their own styles — a cell is text, a number, `()`,
a span list, or `#{ text, style }` — and a column of numbers aligns
right. Column widths are a number, a percentage, `"fit"`, or `"fill"`
(with a weight, `"fill:2"`), within `min` and `max`; `widths` from the
model win, so a reader can resize a column. A table wider than its box
scrolls sideways: give it `col`, the current column (a model field moved
with `table_col_move`), and the runtime keeps that column on screen,
marks it in the header and the selected row, and shows `‹` and `›` where
columns are off screen:

```olang no-run
table_view("rows", COLUMNS, (), map_get(m, "at"), #{
    "count": map_get(m, "total"), "row": (i) => row_cells(m, i),
    "col": map_get(m, "col"), "widths": map_get(m, "widths"), "label": "Results" })
```

A screen reader hears a table row as its cells after their columns'
names (`row 3 of 40, id: 3, title: Async, year: 2017`). A list item can
say the same: `#{ "content": spans, "cells": [("id", 3), ("title",
"Async")] }` paints `content` and is announced as `id: 3, title: Async`
(or give it a `label`).

An input sends each edit as a message — `edit` by default, or its
`on_edit` — with the edit in `arg`; the program applies it:

```olang no-run
"edit" => (map_set(m, "query", input_edit(map_get(m, "query"), msg.arg)), []),
```

Editing is by grapheme: an emoji family, a flag, and a letter with its
accents are one step and one delete, and a paste is one edit.

A log that takes a fast stream should be a `log_state()` fed with
`log_push`: its lines live in chunks, so an append copies one chunk
rather than the whole log (a plain list in the model is copied on every
message).

## Focus, scrolling, and the mouse

The runtime keeps the focus by node key: a re-sort, a re-render, or a
node appearing above it does not move it. When the focused node goes,
the focus takes the node now in its place; when a terminal is too small
to show it, the focus moves to a node that is shown. `tab` and
`shift+tab` walk the focusable nodes in order; `focus(key)` moves it.
With `runtime_messages`, every move of the focus — whatever made it —
arrives as `heddle.focused`, so a model that draws the focused pane
differently can follow it.

A list, table, or tree keeps its selection in view with as little
scrolling as it can; the scroll position is the runtime's, kept by key.
A log follows its tail until scrolled back and follows again at the end.
A viewport with `scroll: ()` scrolls itself to keep the focus inside
visible; with a model field, it sends `on_scroll`.

The mouse clicks to focus and activate, turns the wheel over lists,
logs, and viewports, and drags on a scrollbar. It is never the only way:
an `on_click` whose message no key sends refuses the program at boot.

A program that draws an editor of its own (a code editor: lines it
colours and scrolls itself) puts it in a box with `focusable: true` and
a `context` for its keys, and says where its caret is with a text's
`caret` (a display column: the terminal's cursor shows there). While the
box has the focus, `on_text` takes the printable keys and a paste as
text, before the key table — so `?` and `:` type rather than open the
help and the palette — and every other key goes through the table, its
own context first. The pointer's cell, from the box's top left, comes in
the message's `at` for `on_click` and `on_drag`; `on_wheel` hears the
wheel's rows (±3) in `arg`.

Any node can offer more to the pointer. `on_right_click` hears a right
press with its cell in `at`, for a context menu; like `on_click`, a key
must send the same message unless the node takes the focus.
`on_hover` hears the pointer moving over it with no button down: `arg`
is `"over"` and `at` its cell on every move, then `"leave"` once when
the pointer goes elsewhere. Hover only adds to the screen, so nothing
may depend on it.

A message whose `update` gives back the model as it was draws no frame:
the view is the model's. A view must read only the model and the size
(the focus, overlays, a node's memory and a spinner mark the frame
themselves).

## Contexts: full-screen, inline, plain, accessible

The runtime chooses the rendering per run; the program does not branch
on it.

- **Full-screen** draws on the alternate screen with a cell diff.
- **Inline** draws a region under the prompt as tall as the view (not the
  terminal), grows and shrinks it, and leaves the last frame in the
  scrollback. `auto` picks inline for a view a third of the terminal's
  height or less.
- **Plain** (stdout not a terminal, or `TERM=dumb`) prints what changed
  as lines: statuses when they change, progress at 10% steps, each log
  line once, lists and tables when the program is idle, the final view on
  exit. It never writes an escape sequence of its own. No key can be
  read, so an idle program ends; one that needs a choice declares
  `needs_input` naming its flag. A program whose output *is* its data (a
  filter: `explorer data.db "select …" > out.csv`) streams it with
  `emit(text)`: in plain mode the text is written as it is — never
  sanitised, no newline added — in order with the renderer's lines, a
  chunk at a time, so the whole result never has to live in the model:

  ```olang no-run
  "chunk" => if msg.result == () => (m, [quit(0)])
             else => (m, [emit(msg.result), task("chunk", () => next_chunk(cursor))]),
  ```
- **Accessible** (`HEDDLE_A11Y=1`, `--heddle-a11y`) announces instead of
  painting ([accessibility.md](accessibility.md)).

Capabilities are detected, never assumed: colour depth (`NO_COLOR`,
`CLICOLOR_FORCE`, `COLORTERM`, `TERM`), Unicode (the locale;
`HEDDLE_ASCII=1` forces the ASCII set), the background (OSC 11, then
`COLORFGBG`), synchronized output, the kitty keyboard protocol, OSC 52.

## Theme

A theme is ten tokens — `fg`, `muted`, `accent`, `ok`, `warn`, `danger`,
`border`, `selection`, `focus`, `bg` — each for a light and a dark
background. Views name tokens (`#{ "style": "danger" }`, or
`#{ "style": #{ "fg": "accent", "bold": true } }`), never colours. Each
token is mapped to the terminal's colour depth by perceptual nearest
match; with no colour, meaning moves into weight (a focused row is bold
with a `›` marker), so nothing is said by colour alone.
`theme(#{ "accent": #{ "light": "#7a3e9d", "dark": "#c49be0" } })`
overrides a token, and a name that is not one of the ten adds a token of
the program's own (an editor's `"syntax.keyword"`), named in a style and
mapped to the depth as the ten are; `check_contrast(t)` names any pair the renderer
combines (each text token on the background and on the selection, the
border on the background) that falls under its floor at truecolor, 256,
or 16 colours. At 16 colours the selection is reverse video, and a token
may pin its palette entry: `#{ "light": "#b3261e", "dark": "#ff8a80",
"dark16": 9 }`.

The default theme's `fg` and `bg` are the terminal's own. A theme that
sets `bg` (or `fg`) is painted: every cell a view leaves to the terminal,
and the erased screen, take it, so a program can pin its own dark or light
page. With the program's `background` and `depth` it is drawn the same
on any terminal. A program that lets the person switch or preview a
theme keeps the choice in its model and says it with `theme_of(model)`:
like the view, it is read each frame, and a new choice repaints the
screen.

## Performance

Measured by `olang tools/bench.ol` (M-class laptop, olang 0.86.0,
median of 9, in process):

| measure | median | target |
|---|---|---|
| first frame, a small program | 1.4 ms | < 60 ms |
| a key to its frame, 200×60, a typical view | 4.7 ms | < 8 ms |
| diff of a fully changed 200×60 frame | 2.3 ms | < 3 ms |
| one frame of a 1,000,000-row list | 5.2 ms | < 16 ms |
| heap growth over 300 frames of that list (after a warm-up) | 0.0 MB | < 0.5 MB |
| heap growth over 300 frames of a view of 40 boxes | 0.04 MB | < 0.5 MB |
| a page of a virtual list whose rows hold 8 spans in 4 styles | 7.2 ms | < 10 ms |
| a page of a 1,000,000-row virtual table, 8 columns | 13.0 ms | < 16 ms |
| 800 streamed lines and one frame (50,000 lines/s) | 10.7 ms | < 16 ms |
| a key while the log takes 50,000 lines/s | 12.3 ms | < 16 ms |
| frames written by an idle program in 5 s | 0 | 0 |

A program's `width: "fill"` on a row of unsized columns saves measuring
them (above); `memo` keeps a built node and its layout, so a panel
whose inputs did not change costs nothing to lay out. A list keeps the
rows it drew while its `items` (or, read by `row(i)`, its `rows_key`) stay,
so a moved selection draws two rows. Plain ASCII text is measured without
looking at its characters one by one.

Only changed cells are written; a painted row whose ops did not change is
reused; a row's adjacent ASCII spans are written in one splice, whatever
their styles; runs of one style share one SGR; `view` runs once a frame.

## Layout of a program

Keep the program in a module that shares it, and run it from a
separate entry file, so tests can import the program without running it:

```text
myapp/
  app.ol        share let PROGRAM = #{ … }
  main.ol       use app { PROGRAM }  use heddle { run }  run(PROGRAM)
  app_test.ol   use app { PROGRAM }  use heddle.test { drive, … }
```

The four examples in `examples/` follow this shape: `counter`, `picker`
(inline, with a result for scripts), `board` (streamed jobs, progress,
a log, toasts), and `files` (a table, a preview, `$EDITOR`, a confirm
dialog, a filter).
