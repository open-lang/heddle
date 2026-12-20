//! The counter, driven headless: keys, the mouse, the help, a snapshot,
//! the fuzzer, and the size sweep.
use examples.counter.app { PROGRAM }
use lib.test { drive, press, type, click, screen_text, focused, model, snapshot, exit_code, lines, finish }
use lib.fuzz { fuzz }
use lib.sweep { sweep }

test "the counter counts" {
    let s = drive(PROGRAM, { size: (40, 10) })
    assert(str.contains(s.text(), "Count: 0"))
    let s2 = s |> press("+") |> press("+") |> press("k")
    assert(str.contains(screen_text(s2), "Count: 3"))
    let s3 = s2 |> press("-") |> press("0")
    assert(str.contains(s3.text(), "Count: 0"))
    assert_eq(exit_code(s3 |> press("q")), 0)
}

test "the buttons work by key and by click" {
    let s = drive(PROGRAM, { size: (40, 10) })
    assert_eq(focused(s), "inc")
    let s2 = s |> press("enter") |> press("tab") |> press("space") |> press("space")
    assert_eq(model(s2).n, -1)
    assert_eq(model(s2 |> click("+1")).n, 0)
}

test "the counter's screen" {
    let s = drive(PROGRAM, { size: (40, 8) }) |> press("+") |> press("+")
    snapshot(s, "counter-two")
    snapshot(s |> press("?"), "counter-help")
}

test "the counter in a pipe prints lines" {
    let s = drive(PROGRAM, { mode: "plain" }) |> press("+") |> finish()
    assert(contains(lines(s), "Count: 1"))
}

test "the counter survives the fuzzer" {
    fuzz(PROGRAM, { rounds: 5, steps: 25, seed: 11 })
}

test "the counter holds at every size" {
    sweep(PROGRAM, [{ n: 0 }, { n: -12345 }])
}
