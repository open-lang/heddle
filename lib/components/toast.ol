//! toast — transient notices kept in the model, expiring on the clock.
//!
//! Toasts are a list `[#{ id, text, style, until }]`. `toast_add` adds
//! one that lasts `ttl_ms`; the program schedules `after(ttl_ms, …)` and
//! calls `toast_expire` with the message's clock reading, and the view
//! shows `toast_nodes(toasts)`.

use lib.view { toast }

// How long a toast lasts when the caller names no `ttl_ms`.
let DEFAULT_TOAST_MS = 3000

/// `toasts` with a toast of `text` added at clock `now`, lasting `ttl_ms`.
share fn toast_add(toasts, text, now, ttl_ms = DEFAULT_TOAST_MS, style = ()) =
    toasts + [{ id: to_string(now) + ":" + to_string(len(toasts)), text: text, style: style, until: now + ttl_ms }]

/// `toasts` without the toasts that have expired by `now`.
share fn toast_expire(toasts, now) = filter(toasts, (notice) => notice.until > now)

/// The nodes that show `toasts` (newest at the bottom).
share fn toast_nodes(toasts) = map(toasts, (notice) => toast(notice.text, { key: "toast:" + notice.id, style: notice.style }))
