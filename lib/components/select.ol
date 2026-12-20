//! select — the choice a `select` shows.

/// `at` moved by `delta` among `option_count` options, wrapping at either end.
share fn select_move(at, option_count, delta) =
    if option_count <= 0 => 0 else => ((at + delta) % option_count + option_count) % option_count

/// The chosen option, or `()`.
share fn select_value(options, at) = if at >= 0 && at < len(options) => options[at] else => ()
