//! The picker: filtering as you type, choosing, inline drawing, plain
//! mode with and without its flag, the fuzzer, and the sweep.
use examples.picker.app { PROGRAM, FRUIT, matches }
use lib.test { drive, press, type, paste, click, screen_text, focused, model, snapshot, exit_code, lines, finish, result_lines, cells, runtime_of }
use lib.fuzz { fuzz }
use lib.sweep { sweep }
use lib.components.input { input_state }

test "typing filters, arrows move, enter chooses" {
    let s = drive(PROGRAM, { mode: "inline", size: (50, 20) }) |> type("ber")
    let ms = matches(model(s))
    assert_eq(take(ms, 3), ["blackberry", "blueberry", "cranberry"])
    assert(str.contains(screen_text(s), "› blackberry"))
    let s2 = s |> press("down") |> press("enter") |> finish()
    assert_eq(exit_code(s2), 0)
    assert_eq(result_lines(s2), ["blueberry"])
    assert(str.contains(screen_text(s2), "Picked blueberry"))
}

test "the inline region is as tall as the picker, not the terminal" {
    let s = drive(PROGRAM, { mode: "inline", size: (50, 30) })
    assert_eq(runtime_of(s).grid.h, 10)
    let few = s |> type("xyzzy")
    assert_eq(runtime_of(few).grid.h, 3)
    assert(str.contains(screen_text(few), "no match"))
}

test "esc cancels with exit 1 and prints nothing" {
    let s = drive(PROGRAM, { mode: "inline" }) |> press("esc") |> finish()
    assert_eq(exit_code(s), 1)
    assert_eq(result_lines(s), [])
}

test "a click picks a row" {
    let s = drive(PROGRAM, { mode: "inline", size: (40, 20) }) |> click("banana") |> press("enter") |> finish()
    assert_eq(result_lines(s), ["banana"])
}

test "in a pipe the choice comes from --pick, or the picker says which flag" {
    let s = drive(PROGRAM, { mode: "plain", args: ["--pick", "fig"] }) |> finish()
    assert_eq(exit_code(s), 0)
    assert_eq(result_lines(s), ["fig"])
    let bad = drive(PROGRAM, { mode: "plain", args: ["--pick", "durian"] }) |> finish()
    assert_eq(exit_code(bad), 2)
    let none = drive(PROGRAM, { mode: "plain" }) |> finish()
    assert_eq(exit_code(none), 2)
    assert(str.contains(join(lines(none), "\n"), "pass the choice with --pick NAME"))
}

test "the picker's screen" {
    let s = drive(PROGRAM, { mode: "inline", size: (44, 12), args: ["alpha", "beta", "gamma", "delta"] }) |> type("a")
    snapshot(s, "picker-a")
}

test "the picker survives the fuzzer" {
    fuzz(PROGRAM, { rounds: 5, steps: 25, seed: 21 })
}

test "the picker holds at every size" {
    sweep(PROGRAM, [{ items: FRUIT, q: input_state("an"), at: 1, chosen: () }, { items: ["only"], q: input_state("zzz"), at: 0, chosen: () }])
}
