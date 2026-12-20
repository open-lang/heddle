//! spinner — the frames a `spinner` shows. The runtime animates a
//! spinner on screen from its clock (80 ms a frame), so a program keeps
//! no spinner state; these are for a program that draws its own.

use lib.leaf { GLYPHS_UNICODE }

/// The spinner frames for a terminal that shows Unicode.
share let SPINNER_FRAMES = GLYPHS_UNICODE.spin

// How long each frame shows, as the runtime's own spinner does.
let SPINNER_FRAME_MS = 80

/// The frame shown at clock `now` (ms).
share fn spinner_frame(now, frames = SPINNER_FRAMES) = frames[(now / SPINNER_FRAME_MS) % len(frames)]
