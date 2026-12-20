//! The progress board: streamed output feeding progress, failure and
//! retry, cancelling, the CI-log rendering, the fuzzer, and the sweep.
use examples.board.app { PROGRAM, JOBS }
use lib.test { drive, press, settle, advance, screen_text, model, snapshot, exit_code, lines, finish, performed, runtime_of }
use lib.fuzz { fuzz }
use lib.sweep { sweep }

// Each job's script answered with its progress lines; `failing` fail.
fn stub(failing) = (fx) => {
    let name = str.substring(fx.key, 4, str.length(fx.key))
    let steps = filter(JOBS, (j) => j[0] == name)[0][1]
    if contains(failing, name) => Err(name + ": 2 problems")
    else => Ok(map(range(1, steps + 1), (i) => "progress " + to_string(i) + "/" + to_string(steps) + " " + name + " step " + to_string(i)))
}

fn state_of(s, name) = filter(model(s).jobs, (j) => j.name == name)[0].state

test "every job streams to done" {
    let s = drive(PROGRAM, { size: (70, 20), effects: { job: stub([]) } })
    assert_eq(map(model(s).jobs, (j) => j.state), ["done", "done", "done", "done", "done"])
    assert(str.contains(screen_text(s), "5 of 5 done"))
    assert(str.contains(screen_text(s), "publish step 2"))
    assert(str.contains(screen_text(s), "100%"))
}

test "a failed job shows, and r retries only it" {
    let s = drive(PROGRAM, { size: (70, 20), effects: { job: [stub([]), stub([]), stub(["lint"]), stub([]), stub([]), stub([])] } })
    assert_eq(state_of(s, "lint"), "failed")
    assert(str.contains(screen_text(s), "1 failed"))
    assert(str.contains(screen_text(s), "lint failed"))
    let s2 = s |> press("r") |> settle()
    assert_eq(state_of(s2, "lint"), "done")
    assert_eq(len(filter(performed(s2), (f) => f.key == "job:lint")), 2)
    assert_eq(exit_code(s2 |> press("q")), 0)
}

test "c cancels what is running; their answers are dropped" {
    let s = drive(PROGRAM, { size: (70, 20), effects: { job: "pending" } })
    assert_eq(map_len(runtime_of(s).inflight), 5)
    let s2 = s |> press("c")
    assert_eq(map_len(runtime_of(s2).inflight), 0)
    assert(str.contains(screen_text(s2), "cancelled 5 jobs"))
    assert_eq(exit_code(s2 |> press("q")), 1)
}

test "toasts leave after three seconds" {
    let s = drive(PROGRAM, { size: (70, 20), effects: { job: stub([]) } })
    assert(str.contains(screen_text(s), "finished"))
    let s2 = s |> advance(3000)
    assert(!str.contains(screen_text(s2), "finished"))
}

test "in a CI log the board prints steps and lines, once each" {
    let s = drive(PROGRAM, { mode: "plain", effects: { job: stub([]) } }) |> finish()
    let out = lines(s)
    assert(contains(out, "build: 100%"))
    assert(contains(out, "test: 50%"))
    assert_eq(len(filter(out, (l) => l == "progress 3/3 lint step 3")), 1)
    assert(!str.contains(join(out, "\n"), "\u{1b}"))
}

test "the board's screen" {
    let s = drive(PROGRAM, { size: (60, 14), effects: { job: [stub([]), stub([]), stub(["lint"]), stub([]), stub([])] } }) |> advance(3000)
    snapshot(s, "board-done")
}

test "the board survives the fuzzer" {
    fuzz(PROGRAM, { rounds: 4, steps: 25, seed: 31 })
}

test "the board holds at every size" {
    let jobs = map(JOBS, (j) => { name: j[0], steps: j[1], done: j[1] / 2, state: "running" })
    sweep(PROGRAM, [{ jobs: jobs, log: map(range(0, 50), (i) => "line " + to_string(i)), toasts: [], now: 0 }])
}
