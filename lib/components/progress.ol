//! progress — fractions and estimates for a `progress` bar.

let MS_A_SECOND = 1000
let SECONDS_A_MINUTE = 60
let SECONDS_AN_HOUR = 3600

/// `done / total` as a fraction in 0.0..1.0 (`()` when `total` is unknown).
share fn fraction(done, total) = if total == () || total <= 0 => () else => clamp(to_float(done) / to_float(total), 0.0, 1.0)

/// Milliseconds left at the rate so far, or `()` before there is a rate.
share fn eta_ms(started_ms, now_ms, done, total) = {
    let spent = now_ms - started_ms
    if done <= 0 || total == () || spent <= 0 => () else => to_int(to_float(spent) * to_float(total - done) / to_float(done))
}

/// A duration as text: `"45s"`, `"3m 20s"`, `"1h 5m"`.
share fn duration_text(milliseconds) = {
    if milliseconds == () => return "–"
    let seconds = milliseconds / MS_A_SECOND
    if seconds < SECONDS_A_MINUTE => to_string(seconds) + "s"
    else if seconds < SECONDS_AN_HOUR => to_string(seconds / SECONDS_A_MINUTE) + "m " + to_string(seconds % SECONDS_A_MINUTE) + "s"
    else => to_string(seconds / SECONDS_AN_HOUR) + "h " + to_string((seconds % SECONDS_AN_HOUR) / SECONDS_A_MINUTE) + "m"
}
