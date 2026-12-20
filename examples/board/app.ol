//! board — a progress board: jobs run as streaming child processes, each
//! with a progress bar fed by its output, a shared log, and a summary.
//! In a CI log (plain mode) the same program prints each job's progress
//! at 10% steps and each log line once.
//!
//!   olang examples/board/main.ol
use lib.view { box, column, row, text, progress, spinner, log_view, status_line, toast }
use lib.keys { key }
use lib.effects { cmd, cancel, quit, after }
use lib.components.log { log_append }
use lib.components.toast { toast_add, toast_expire, toast_nodes }

/// The jobs: a name and how many steps its script takes.
share let JOBS = [("build", 6), ("test", 8), ("lint", 3), ("package", 4), ("publish", 2)]

share let KEYS = [
    key(["r"], "Retry failed jobs", "retry"),
    key(["c"], "Cancel running jobs", "cancel_all"),
    key(["q"], "Quit", "quit")]

fn script(name, steps) = "i=0; while [ $i -lt " + to_string(steps) + " ]; do i=$((i+1)); echo \"progress $i/" + to_string(steps) + " " + name + " step $i\"; sleep 0.3; done"

/// The effect that runs job `name`: its output streams back line by line.
share fn job_effect(name, steps) = cmd("job", ["sh", "-c", script(name, steps)], { stream: true, key: "job:" + name })

fn job_state(name, steps) = { name: name, steps: steps, done: 0, state: "running" }

fn init(args) = {
    let jobs = map(JOBS, (j) => job_state(j[0], j[1]))
    ({ jobs: jobs, log: [], toasts: [], now: 0 }, map(JOBS, (j) => job_effect(j[0], j[1])))
}

fn name_of(key_) = if key_ == () => "" else => str.substring(key_, 4, str.length(key_))

fn set_job(m, name, f) = map_set(m, "jobs", map(m.jobs, (j) => if j.name == name => f(j) else => j))

// "progress 3/6 build step 3" → 3
fn progress_of(line) = {
    let parts = str.split(line, " ")
    if len(parts) >= 2 && parts[0] == "progress" => unwrap_or(str.parse_int(str.split(parts[1], "/")[0]), ()) else => ()
}

fn finished(m, name, ok) = {
    let m2 = set_job(m, name, (j) => #{ ...j, "state": (if ok => "done" else => "failed"), "done": (if ok => j.steps else => j.done) })
    let note = if ok => name + " finished" else => name + " failed"
    let m3 = map_set(m2, "toasts", toast_add(m2.toasts, note, m2.now, 3000, if ok => "ok" else => "danger"))
    (m3, [after(3000, "expire")])
}

fn update(m, msg) = match msg.tag {
    "job" => {
        let name = name_of(msg.key)
        let n = progress_of(msg.arg)
        let m2 = map_set(m, "log", log_append(m.log, [msg.arg], 2000))
        (if n == () => m2 else => set_job(m2, name, (j) => map_set(j, "done", n)), [])
    },
    "job.done" => finished(m, name_of(msg.key), msg.error == ()),
    "retry" => {
        let failed = filter(m.jobs, (j) => j.state == "failed")
        let m2 = fold(failed, m, (acc, j) => set_job(acc, j.name, (x) => job_state(x.name, x.steps)))
        (m2, map(failed, (j) => job_effect(j.name, j.steps)))
    },
    "cancel_all" => {
        let running = filter(m.jobs, (j) => j.state == "running")
        let m2 = fold(running, m, (acc, j) => set_job(acc, j.name, (x) => map_set(x, "state", "failed")))
        (map_set(m2, "log", log_append(m2.log, ["cancelled " + to_string(len(running)) + " jobs"])), map(running, (j) => cancel("job:" + j.name)))
    },
    "expire" => (map_set(m, "toasts", toast_expire(m.toasts, m.now + 3000)), []),
    "quit" => (m, [quit(if len(filter(m.jobs, (j) => j.state == "failed")) > 0 => 1 else => 0)]),
    _ => (m, [])
}

fn job_row(j) = {
    let name = j.name
    let st = j.state
    let mark = if st == "running" => spinner("spin:" + name, { width: 1 })
        else if st == "done" => text("mark:" + name, "✓", { style: "ok", width: 1 })
        else => text("mark:" + name, "✗", { style: "danger", width: 1 })
    let frac = to_float(j.done) / to_float(max(1, j.steps))
    row([mark, text("name:" + name, name, { width: 8, truncate: "end" }), progress("bar:" + name, frac, { label: name, hide_label: true }),
         text("state:" + name, st, { width: 7, style: if st == "failed" => "danger" else if st == "done" => "ok" else => "muted", truncate: "end" })], { gap: 1, height: 1 })
}

fn summary(m) = {
    let jobs = m.jobs
    let done = len(filter(jobs, (j) => j.state == "done"))
    let failed = len(filter(jobs, (j) => j.state == "failed"))
    to_string(done) + " of " + to_string(len(jobs)) + " done" + (if failed > 0 => " · " + to_string(failed) + " failed · r to retry" else => "") + " · q to quit"
}

fn view(m) = column([
    box({ border: "round", title: "Release", dir: "column", pad: [0, 1], height: len(m.jobs) + 2 }, map(m.jobs, (j) => job_row(j))),
    log_view("log", m.log, { label: "Output" }),
    status_line("summary", summary(m), { style: "muted", truncate: "end" })
] + toast_nodes(m.toasts))

share let PROGRAM = { name: "board", module: "examples.board.app:PROGRAM", mode: "fullscreen", init: init, update: update, view: view, keys: KEYS,
    handles: ["job", "job.done", "retry", "cancel_all", "expire", "quit"], min_size: (30, 9) }
