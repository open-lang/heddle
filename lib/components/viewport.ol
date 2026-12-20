//! viewport — scrolling a region the program keeps the offset of.

/// `scroll` moved by `delta` rows, kept within `content_h` rows shown
/// `view_h` at a time.
share fn viewport_scroll(scroll, delta, content_h, view_h) = clamp(scroll + delta, 0, max(0, content_h - view_h))

/// `scroll` moved a page forward (`dir` 1) or back (-1).
share fn viewport_page(scroll, dir, content_h, view_h) = viewport_scroll(scroll, dir * max(1, view_h - 1), content_h, view_h)
