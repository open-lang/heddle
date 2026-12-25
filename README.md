# Heddle

A terminal UI framework for [olang](https://github.com/open-lang/olang). One
program runs full screen, inline under a command, as plain lines in a
pipe, and as announced lines for a screen reader.

```olang
use heddle { run, column, text, list_view, list_move, key, quit }

let FRUIT = ["apple", "fig", "pear"]
let KEYS = [
    key(["j", "down"], "Next", "move:1"),
    key(["k", "up"], "Previous", "move:-1"),
    key(["q"], "Quit", "quit")]

fn update(at, message) = match message.tag {
    "move" => (list_move(at, len(FRUIT), message.arg), []),
    "quit" => (at, [quit()]),
    _ => (at, [])
}

fn view(at) = column([list_view("fruit", FRUIT, at), text("chosen", FRUIT[at])])

run({ name: "fruit", init: (args) => (0, []), update: update, view: view, keys: KEYS })
```

`?` shows the keys and `ctrl+p` opens a palette of every action. Both come
from the key table.

## What it has

- Lists, tables, trees, inputs, forms, dialogs, toasts, logs and progress
- Effects as data: child processes, files, HTTP, timers and tasks
- Correct widths for CJK, emoji and combining characters
- Light and dark themes matched to the terminal's colours
- Tests that need no terminal: a driver, screen snapshots, a fuzzer, a
  sweep of terminal sizes, and session replay

## Getting started

Heddle needs olang 1.2.2 or newer.

```bash
otc add open-lang/heddle
```

Or clone it and try an example:

```bash
git clone https://github.com/open-lang/heddle
cd heddle
olang examples/counter/main.ol
olang examples/files/main.ol .
olang examples/picker/main.ol --pick banana
```

## How it renders

| context | when | output |
|---|---|---|
| full screen | a terminal, `mode: "fullscreen"` | the alternate screen |
| inline | a terminal, `mode: "inline"` | a region under the prompt |
| plain | a pipe, or `TERM=dumb` | changed lines, no escape codes |
| accessible | `HEDDLE_A11Y=1` or `--heddle-a11y` | focus, positions and dialogs as lines |

Without a `mode`, Heddle picks full screen or inline by the view's height.

## Documentation

- [Guide](docs/guide.md)
- [Testing](docs/testing.md)
- [Accessibility](docs/accessibility.md)
- [Reference](docs/reference.md): every public name
- [Design](SPEC.md): how Heddle works and why

## Status

Version 0.2. The API can change before 1.0. Heddle is developed and tested
on macOS.

## Development

```bash
olang check .
olang test
tools/verify.sh    # both, plus the benchmark and the examples in a real terminal
```

## License

MIT. See [LICENSE](LICENSE).
