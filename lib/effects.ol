//! effects — what `init` and `update` ask the runtime to do, as data.
//!
//! An effect is a map with an `fx` field. `update` returns a list of
//! them beside the new model; the runtime performs each one and answers
//! with a message. Nothing here does anything by itself, so an update is
//! a pure function a test can call and compare.
//!
//! | effect | answers with |
//! |---|---|
//! | `cmd(tag, argv, opts)` | `tag`: `result` (stdout) when it exits 0, else `error`; `code`, `stdout`, `stderr` fields. With `stream: true`, each line as `tag` with the line in `arg`, then `tag + ".done"` |
//! | `after(ms, msg)` | `msg` |
//! | `read_file(tag, path)` / `write_file(tag, path, text)` | `tag` with `result` or `error` |
//! | `http(tag, request)` | `tag` with the response (`status`, `body`, `headers`) in `result`, or `error` |
//! | `task(tag, fn)` | `tag` with `fn()`'s value in `result`, run off the UI thread |
//! | `clipboard(text, tag)` | with a `tag`, `tag` with how it was copied (`"osc52"`, `"pbcopy"`, …) or `error` `"unsupported: …"`; OSC 52 where the terminal takes it, else the platform's copier |
//! | `editor(tag, text, opts)` | `tag` with the edited text, after `$EDITOR` had the terminal |
//! | `suspend()` | `resumed`, after `ctrl+z` and `fg` |
//! | `emit(text)` | nothing: `text` written to stdout (as it is in plain mode) |
//! | `focus(key)` / `announce(text)` | nothing |
//! | `write_stream(tag, text)` | nothing: `text` written to the input of the stream `tag` (one listed with `stdin: "open"`) |
//! | `quit(code)` | nothing: the program ends and the terminal is restored |
//!
//! An answer's message carries the effect's key in `key`, so one tag can
//! serve many effects told apart by key (`cmd("job", argv, #{ key: "job:build" })`).
//!
//! **Ownership.** Every asynchronous effect has a key — its tag, or
//! `opts.key`. A new effect with the same key cancels the one in flight
//! and its late answer is dropped. `opts.owner` names a node key: when
//! that node leaves the view the effect is cancelled. A cancelled child
//! process is ended with everything it started.
//!
//! Subscriptions are declared, not requested: `subscriptions(model)`
//! returns `every(ms, msg)`, `watch_file(path, msg)`, and
//! `stream(tag, argv, opts)` values, and the runtime starts and stops
//! them as the list changes.

use lib.message { message_of, is_record_value }

// The start of an `after`'s key (lib/engine.ol's `cancel` builds the
// same key to find it).
let AFTER_KEY_PREFIX = "after:"

fn effect_options_or_empty(opts) = opts ?? #{}
fn effect_key(tag, opts) = if effect_options_or_empty(opts).key != () => effect_options_or_empty(opts).key else => tag

/// Run `argv` (a list: the program, then its arguments). `opts`:
/// `timeout_ms`, `cwd`, `env`, `stdin`, `stream`, `key`, `owner`.
share fn cmd(tag, argv, opts = #{}) = { fx: "cmd", tag: tag, argv: argv, opts: effect_options_or_empty(opts), key: effect_key(tag, opts), owner: effect_options_or_empty(opts).owner }

/// Send `msg` after `ms` milliseconds. Keyed by the message's tag (or
/// `opts.key`), so a newer `after` for the same tag replaces the older.
share fn after(ms, msg, opts = #{}) = {
    let message = message_of(msg)
    { fx: "after", ms: ms, msg: message, tag: message.tag, key: AFTER_KEY_PREFIX + effect_key(show(message.tag), opts), owner: effect_options_or_empty(opts).owner }
}

/// Read the file at `path`: `tag` with its text in `result`, or `error`.
share fn read_file(tag, path, opts = #{}) = { fx: "read_file", tag: tag, path: path, key: effect_key(tag, opts), owner: effect_options_or_empty(opts).owner }

/// Write `text` to `path`: `tag` with `result` `true`, or `error`.
share fn write_file(tag, path, text_, opts = #{}) = { fx: "write_file", tag: tag, path: path, text: text_, key: effect_key(tag, opts), owner: effect_options_or_empty(opts).owner }

/// An HTTP request `#{ method, url, body, headers, timeout_ms }`.
share fn http(tag, request, opts = #{}) = { fx: "http", tag: tag, request: request, key: effect_key(tag, opts), owner: effect_options_or_empty(opts).owner }

/// Run `work()` off the UI thread: `tag` with its value, or `error` when
/// it raised. `work` must not read a cell: it runs on another thread.
share fn task(tag, work, opts = #{}) = { fx: "task", tag: tag, "fn": work, key: effect_key(tag, opts), owner: effect_options_or_empty(opts).owner }

/// Copy `text` to the system clipboard: through the terminal (OSC 52)
/// where the terminal is known to take it, else through the platform's
/// copier (`pbcopy`, `wl-copy`, `xclip`, `xsel`, `clip.exe`) off the UI
/// thread. With a `tag`, the program hears how it went: `tag` with
/// `result` the way it was copied (`"osc52"`, `"pbcopy"`, …), or `error`
/// `"unsupported: …"` when there was no way.
share fn clipboard(text_, tag = ()) = { fx: "clipboard", text: text_, tag: tag, key: "heddle:clipboard", owner: () }

/// Hand the terminal to `$EDITOR` (or `opts.editor`) on a file holding
/// `text`, and answer `tag` with the edited text when it exits — less the
/// final newline the editor added when `text` had none
/// (`opts.keep_final_newline: true` keeps it). `opts.suffix` ends the
/// file's name (`".sql"`), for the editor's highlighting.
share fn editor(tag, text_, opts = #{}) = { fx: "editor", tag: tag, text: text_, opts: effect_options_or_empty(opts), key: effect_key(tag, opts) }

/// Suspend the program (as `ctrl+z` does); `resumed` arrives after `fg`.
share fn suspend() = { fx: "suspend" }

/// Write `text` to the program's own output, in order with what the
/// runtime prints. In plain mode (a pipe, a file) it is written as it is
/// — never sanitised, no newline added — between the plain renderer's
/// lines, so a filter can stream its data (`emit(csv_chunk)`); in the
/// accessible stream it is written sanitised; in full-screen and inline
/// it is held, sanitised, and written once the terminal is restored.
share fn emit(text_) = { fx: "emit", text: text_ }

/// Move the focus to the node with `key`.
share fn focus(key) = { fx: "focus", key: key }

/// Say `text` to assistive output (and print it in plain mode).
share fn announce(text_) = { fx: "announce", text: text_ }

/// End the program with exit `code`, the terminal restored.
share fn quit(code = 0) = { fx: "quit", code: code }

/// Cancel the effect in flight under `key`; its answer will not arrive.
share fn cancel(key) = { fx: "cancel", key: key }

/// Deliver `msg` as the next message (after this update's effects).
share fn send(msg) = { fx: "send", msg: message_of(msg) }

// ── subscriptions ────────────────────────────────────────────────────

/// While listed, `msg` every `ms` milliseconds (its `arg` untouched).
share fn every(ms, msg) = {
    let message = message_of(msg)
    { sub: "every", ms: max(1, ms), msg: message, id: "every:" + to_string(ms) + ":" + show(message.tag) + ":" + show(message.arg) }
}

/// While listed, `msg` (with the path as `arg`) when the file at `path`
/// changes, checked twice a second.
share fn watch_file(path, msg) = {
    let message = message_of(msg)
    { sub: "watch", path: path, msg: message, id: "watch:" + path + ":" + show(message.tag) }
}

/// While listed, a child process whose output lines arrive as `tag` with
/// the line in `arg` (and `tag + ".done"` when it exits); ended when the
/// subscription leaves the list. `opts` as `cmd`'s, and: `stdin: "open"`
/// (the child's input stays open for `write_stream` — a language server,
/// a REPL), `framing: "content-length"` (its output is messages framed as
/// the language server protocol frames them, one a line, and what is
/// written to it is framed the same way), `epoch` (a new value starts the
/// child again: a restart).
share fn stream(tag, argv, opts = #{}) = {
    let options = effect_options_or_empty(opts)
    let epoch = options.epoch
    { sub: "stream", tag: tag, argv: argv, opts: options,
       id: "stream:" + tag + ":" + join(map(argv, (argument) => show(argument)), " ") + (if epoch == () => "" else => "#" + show(epoch)) }
}

/// Write `text` to the input of the stream `tag` (a `stream` listed with
/// `stdin: "open"`): framed as one message when the stream is framed.
/// Nothing answers. Written before the stream's child started, it waits
/// for it; to a stream that ended, it goes nowhere.
share fn write_stream(tag, text_) = { fx: "write_stream", tag: tag, text: text_ }

/// The asynchronous effects: performed off the UI thread and answered.
share let ASYNC_EFFECTS = ["cmd", "read_file", "write_file", "http", "task", "editor"]

/// Is `candidate` an effect value (a map with a known `fx`)?
share fn is_effect(candidate) = is_record_value(candidate) && candidate.fx != ()
