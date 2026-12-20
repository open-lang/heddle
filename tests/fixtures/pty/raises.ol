// A program whose update raises on `x`: the pty check's proof that the
// terminal comes back before the error is printed.
use lib.view { text }
use lib.keys { key }
use lib.effects { quit }
use lib.run { run }

fn init(args) = (#{ "n": 0 }, [])
fn update(m, msg) = match msg.tag {
    "boom" => { let broken = unwrap(Err("the update raised on purpose")); (m, []) },
    "quit" => (m, [quit()]),
    _ => (m, [])
}
fn view(m) = text("t", "press x to raise", #{})
run(#{ "name": "raises", "mode": "fullscreen", "init": init, "update": update, "view": view,
    "keys": [key(["x"], "Raise", "boom"), key(["q"], "Quit", "quit")], "handles": ["boom", "quit"] })
