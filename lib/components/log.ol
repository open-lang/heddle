//! log — the lines of a `log_view`, kept in the model.
//!
//! Two shapes, both accepted by `log_view`:
//!
//! - a plain list of lines, with `log_append` keeping the newest `cap`
//!   (trimmed in steps, so most appends do not trim) — simple, and fine
//!   for a few thousand lines at a modest rate;
//! - a *log state* from `log_state()`, fed with `log_push` (lines) or
//!   `log_feed` (text in chunks, the unfinished last line kept apart).
//!   Its lines live in chunks of 256, so an append copies one chunk, not
//!   the whole log: this is the shape for a stream of 50,000 lines a
//!   second, where the model is replaced on every message and a list
//!   would be copied whole each time.
//!
//! `log_count` and `log_line` read either shape by index, which is all a
//! virtualized view needs.

use lib.message { is_record_value }

let LOG_CHUNK_LINES = 256

// How many lines a log keeps when the caller names no `cap`.
let DEFAULT_LOG_CAP = 10000

/// A fresh log state: no lines, nothing partial.
share fn log_state() = { log: true, chunks: [], count: 0, partial: "" }

/// Is `value` a log state (rather than a list of lines)?
share fn is_log_state(value) = is_record_value(value) && value.log == true

/// The number of lines in a list or a log state.
share fn log_count(lines_or_state) = if is_log_state(lines_or_state) => lines_or_state.count else => len(lines_or_state)

/// Line `index` of a list or a log state.
share fn log_line(lines_or_state, index) =
    if is_log_state(lines_or_state) => lines_or_state.chunks[index / LOG_CHUNK_LINES][index % LOG_CHUNK_LINES]
    else => lines_or_state[index]

/// Every line, as one list (for a whole-log use, not a frame).
share fn log_lines(lines_or_state) = if is_log_state(lines_or_state) => flatten(lines_or_state.chunks) else => lines_or_state

/// The last `line_count` lines, as a list.
share fn log_tail(lines_or_state, line_count) = {
    let total = log_count(lines_or_state)
    map(range(max(0, total - line_count), total), (i) => log_line(lines_or_state, i))
}

/// A log state with `lines` appended, keeping at least the newest `cap`
/// (whole chunks are dropped from the front once it holds more).
share fn log_push(state, lines, cap = DEFAULT_LOG_CAP) = {
    let new_lines = if typeof(lines) == "List" => lines else => [lines]
    let mut chunks = state.chunks
    let mut count = state.count
    for line in new_lines {
        let chunk_count = len(chunks)
        if chunk_count == 0 || len(chunks[chunk_count - 1]) >= LOG_CHUNK_LINES => { chunks = chunks + [[line]] }
        else => {
            let mut last_chunk = chunks[chunk_count - 1]
            chunks = col.set(chunks, chunk_count - 1, [])
            last_chunk = last_chunk + [line]
            chunks = col.set(chunks, chunk_count - 1, last_chunk)
        }
        count = count + 1
    }
    // drop whole chunks from the front while what remains still holds `cap`
    while len(chunks) > 1 && count - len(chunks[0]) >= cap {
        count = count - len(chunks[0])
        chunks = skip(chunks, 1)
    }
    #{ ...state, "chunks": chunks, "count": count }
}

/// `lines` (a list) with `new_lines` appended, keeping the newest `cap`
/// (trimmed once it grows a quarter past `cap`, so most appends do not
/// trim). For a fast stream, use a log state and `log_push`.
share fn log_append(lines, new_lines, cap = DEFAULT_LOG_CAP) = {
    let all_lines = lines + (if typeof(new_lines) == "List" => new_lines else => [new_lines])
    let total = len(all_lines)
    if total > cap + cap / 4 => skip(all_lines, total - cap) else => all_lines
}

/// A log (a state, or a list) with a chunk of text fed in: whole lines
/// appended, the unfinished tail kept as `partial` until its newline.
share fn log_feed(lines_or_state, chunk, cap = DEFAULT_LOG_CAP) = {
    let state = if is_log_state(lines_or_state) => lines_or_state else => log_push(log_state(), lines_or_state, cap)
    let pending_text = (state.partial ?? "") + str.replace(chunk, "\r\n", "\n")
    let parts = str.split(pending_text, "\n")
    let whole = take(parts, len(parts) - 1)
    map_set(log_push(state, whole, cap), "partial", parts[len(parts) - 1])
}
