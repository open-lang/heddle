# Accessibility

A terminal interface is otherwise one of the least accessible a program
can have: a screen reader reads a painted screen as a grid of characters,
with no idea which of them is a list, which row is selected, or that a
dialog just opened. Heddle's view is a tree of roles rather than of
characters, so the same program renders to cells for a sighted reader
and to a linear, announcing stream for a screen reader. This chapter
covers the accessible mode, what it says, and the rest of what Heddle
does so that no meaning depends on sight, colour, or a mouse.

## Table of contents

- [Turning it on](#turning-it-on)
- [What is announced](#what-is-announced)
- [Input](#input)
- [Colour and weight](#colour-and-weight)
- [Keys, not the mouse](#keys-not-the-mouse)
- [Plain output](#plain-output)
- [Checking it](#checking-it)
- [Limits](#limits)

## Turning it on

`HEDDLE_A11Y=1` or `--heddle-a11y` on any Heddle program's command line
selects the accessible mode. There is no portable way for a program to
detect a screen reader, so Heddle does not guess: the user asks, once,
in their environment. The program does not branch on the mode.

## What is announced

The accessible mode writes lines, and leaves the cursor on the last, so a
terminal screen reader (VoiceOver, NVDA, Orca, a braille display) reads
each as it arrives:

| when | what |
|---|---|
| focus moves | the node's role, name, position, and value: `list, branches, 2 of 14, feature` · `table, Files, row 3 of 40, name: README.md, size: 2 kB, kind: file` (with a current column, `…, column 2 of 3, size`) · `tree, Files, 3 of 9, src, expanded, level 1` · `edit text, Search, blank` · `secure edit text, Password, 8 characters` · `checkbox, Verbose, checked` · `radio button, Fast, selected` · `pop-up button, Level, high, 3 of 3` · `button, Save` |
| the focused node changes | only what changed: `3 of 14, main` after a move; the new value after an edit |
| a status line or toast changes | `status: 3 of 5 done`, politely, once per change |
| a dialog opens | `dialog, Delete a.txt?. It is removed from disk. Buttons: Delete, Keep.` |
| a log grows | each new line, once |
| the program says so | the text of an `announce(text)` effect |

A node's name is its `label` prop, else its `title`, else its text, else
its key: give a list or an input a `label` that says what it holds.

A table row is read as its cells after their columns' names, empty
cells left out. A list painted as a grid (a row of padded, styled spans)
is not read as its painted line: give each item `cells` —
`#{ "content": spans, "cells": [("id", 3), ("title", "Async")] }` is
heard as `id: 3, title: Async` — or a `label` with the words to say.

## Input

The same key table drives the accessible mode: every binding, the help
(`?`, which the stream reads out as a dialog), and the command palette
(`ctrl+p`), where every action can be found by typing a word of its
description.

On a terminal the accessible mode reads keys directly. Off one (a
screen reader driving a pipe, a script), it reads input a line at a
time: a line that names a key (`j`, `down`, `enter`, `ctrl+p`, `?`)
presses it, an empty line is `enter`, and anything else is pasted into
the focused input.

## Colour and weight

Colour is reserved for meaning — state, selection, focus, severity — and
the default theme carries hierarchy in weight and dimness, not hue. With
no colour (`NO_COLOR`, `TERM=dumb`, or a monochrome terminal) each
meaning moves into weight: `muted` is dim, `accent`, `warn`, `danger`,
and `focus` are bold, `selection` is reverse video. A selected row always
carries a `›` marker as well as its highlight, a focused control a `›`,
and a focused button reverse video, so the selection is never said by
colour alone.

Every theme token is defined for a light and a dark background and
checked for contrast on both, at truecolor, 256, and 16 colours: body
text at 4.5:1, the other text tokens at 3:1 — on the background and on
the selection, since a selected row may hold any of them (a dim NULL in
a grid) — and the border at 1.5:1 (`check_contrast`). At 16 colours,
whose entries a user's palette redefines, the selection is reverse
video, and a token may pin its entry (`"dark16": 9`) where the nearest
of the sixteen would lose its hue or its contrast. The size sweep checks
the colours actually painted, after they are mapped to each depth, on
both backgrounds.

## Keys, not the mouse

The mouse is supported — click to focus and activate, the wheel to
scroll, a drag on a scrollbar — and is never the only way. A node with an
`on_click` that takes no focus and whose message no key sends refuses the
program at boot, naming it. Every focusable node is reached with `tab`,
and a dialog keeps the focus inside itself until it closes.

## Plain output

In a pipe or a CI log a Heddle program prints lines, never an escape
sequence: a status when it changes, progress at 10% steps, each log line
once, lists and tables when the program is idle, the final view on exit.
Control characters in data are shown as visible escapes (`^[`), so a log
line cannot move a reader's cursor or retitle their terminal.

## Checking it

The accessible stream is a pure function of the view, so it is tested
natively (`drive(P, #{ "mode": "a11y" })`, then `lines(s)`). What a test
cannot say is whether it is *usable*: milestone H4 asks for every example
to be tried under VoiceOver and NVDA by a person.

## Limits

- Right-to-left scripts show in logical order; there is no bidi shaping
  in v1.
- Screen readers are not detected; the user turns the mode on.
- Typing in the accessible mode announces the input's whole value after
  each edit, which is verbose; a screen reader's own echo of typed
  characters depends on the terminal.
