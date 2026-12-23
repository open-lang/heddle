//! The real performers: a command's output and exit, a stream, a cancel
//! that ends everything the command started, files, and tasks.
use lib.perform { perform_effect_request, cancel_request, kill_process_tree, copy_to_system_clipboard, text_from_editor, run_editor, write_to_stream_input }
use lib.effects { cmd, read_file, write_file, task, write_stream }

// How long a test waits for a performer's answer.
let ANSWER_TIMEOUT_MS = 5000

fn receive_answer(inbox, timeout_ms) = match chan.recv_timeout(inbox, { timeout_ms: timeout_ms }) {
    Ok(item) => item.answer,
    Err(e) => ()
}

// The pattern's first character in brackets: it does not match its own
// text, so the shell that runs pgrep is not found (procps' pgrep on Linux
// leaves out only itself, where macOS's leaves out its ancestors too).
fn is_process_running(marker) = match os.exec(["sh", "-c", "pgrep -f '[" + str.substring(marker, 0, 1) + "]" + str.substring(marker, 1, str.length(marker)) + "' || true"]) {
    Ok(found) => str.trim(found.stdout) != "",
    Err(e) => false
}

test "a command answers its output and exit code" {
    let inbox = chan.new()
    let handles = perform_effect_request({ id: 1, fx: cmd("c", ["sh", "-c", "echo out; echo err >&2; exit 3"]) }, inbox, #{})
    let answer = receive_answer(inbox, ANSWER_TIMEOUT_MS)
    assert_eq(answer.id, 1)
    assert_eq(answer.code, 3)
    assert_eq(str.trim(answer.stdout), "out")
    assert(!answer.ok)
    assert_eq(answer.error, "err")
}

test "a command that cannot start answers an error" {
    let inbox = chan.new()
    let handles = perform_effect_request({ id: 2, fx: cmd("c", ["no-such-program-heddle"]) }, inbox, #{})
    let answer = receive_answer(inbox, ANSWER_TIMEOUT_MS)
    assert(!answer.ok)
}

test "a stream answers line by line, then done" {
    let inbox = chan.new()
    let handles = perform_effect_request({ id: 3, fx: cmd("s", ["sh", "-c", "echo one; echo two"], { stream: true }) }, inbox, #{})
    let first_answer = receive_answer(inbox, ANSWER_TIMEOUT_MS)
    let second_answer = receive_answer(inbox, ANSWER_TIMEOUT_MS)
    let done_answer = receive_answer(inbox, ANSWER_TIMEOUT_MS)
    assert_eq(map(filter([first_answer, second_answer], (a) => a.kind == "line"), (a) => a.line), ["one", "two"])
    assert_eq(done_answer.kind, "done")
    assert(done_answer.ok)
}

test "a cancel ends the command and everything it started" {
    let inbox = chan.new()
    // digits of this run's own: pgrep looks at every process on the
    // machine, another run of this test included
    let marker = "31." + join(map(str.chars(crypto.random_hex(4)), (digit) => to_string(str.char_code(digit))), "")
    let handles = perform_effect_request({ id: 4, fx: cmd("long", ["sh", "-c", "sleep " + marker + " & sleep " + marker + "; echo never"]) }, inbox, #{})
    time.sleep(300)
    assert(is_process_running(marker))
    let cancel_started_ms = time.monotonic_ms()
    let handles_after_cancel = cancel_request(4, handles)
    // the reader sees the pipe close as soon as the whole tree is gone
    let answer = receive_answer(inbox, ANSWER_TIMEOUT_MS)
    assert(answer != ())
    assert(time.monotonic_ms() - cancel_started_ms < 3000)
    time.sleep(100)
    assert(!is_process_running(marker))
    assert_eq(map_len(handles_after_cancel), 0)
}

test "files are read and written off the UI thread" {
    let inbox = chan.new()
    let path = fs.join([os.temp_dir(), "heddle-perform-" + to_string(os.pid()) + ".txt"])
    let write_handles = perform_effect_request({ id: 5, fx: write_file("w", path, "hello") }, inbox, #{})
    assert(receive_answer(inbox, ANSWER_TIMEOUT_MS).ok)
    let read_handles = perform_effect_request({ id: 6, fx: read_file("r", path) }, inbox, #{})
    assert_eq(receive_answer(inbox, ANSWER_TIMEOUT_MS).value, "hello")
    let _ = fs.remove_file(path)
    let missing_read_handles = perform_effect_request({ id: 7, fx: read_file("r", path) }, inbox, #{})
    assert(!receive_answer(inbox, ANSWER_TIMEOUT_MS).ok)
}

test "a task answers its value, or its raise as an error" {
    let inbox = chan.new()
    let value_handles = perform_effect_request({ id: 8, fx: task("t", () => [1, 2, 3] |> map((x) => x * 2)) }, inbox, #{})
    assert_eq(receive_answer(inbox, ANSWER_TIMEOUT_MS).value, [2, 4, 6])
    let raise_handles = perform_effect_request({ id: 9, fx: task("t", () => [][1]) }, inbox, #{})
    let answer = receive_answer(inbox, ANSWER_TIMEOUT_MS)
    assert(!answer.ok)
    assert(str.contains(answer.error, "out of bounds"))
}

test "the platform copier: the first tool that runs takes the text; none is unsupported" {
    let path = fs.join([os.temp_dir(), "heddle-clip-" + crypto.random_hex(4) + ".txt"])
    let copied_with = copy_to_system_clipboard("copied text", [["heddle-no-such-copier"], ["sh", "-c", "cat > \"$1\"", "sh", path]])
    assert_eq(copied_with, Ok("sh"))
    assert_eq(unwrap(fs.read_file(path)), "copied text")
    let _r = fs.remove_file(path)
    let none = copy_to_system_clipboard("x", [["heddle-no-such-copier"]])
    assert(is_err(none))
    assert(str.starts_with(match none { Err(e) => e, Ok(v) => "" }, "unsupported"))
}

test "the editor hands back what the user wrote, not the newline it added" {
    assert_eq(text_from_editor("word", "word\n"), "word")
    assert_eq(text_from_editor("word", "word\r\n"), "word")
    assert_eq(text_from_editor("word", "word\n\n"), "word\n")
    assert_eq(text_from_editor("two\nlines\n", "two\nlines\n"), "two\nlines\n")
    assert_eq(text_from_editor("word", "word"), "word")
    assert_eq(text_from_editor("word", "word\n", true), "word\n")
    // through a real editor that appends a line, as vi does on save
    let edited = run_editor("value", { editor: "sh -c 'printf \"%s\\n\" \"$(cat \"$1\")!\" > \"$1\"' sh" }, (argv) => match os.exec(argv) { Ok(x) => Ok(x.code), Err(e) => Err(show(e)) })
    assert_eq(edited, Ok("value!"))
}

test "a stream with its input open takes what is written to it, as lines or framed" {
    let inbox = chan.new()
    // a child that echoes its input: each line written comes back a line
    let echo_handles = perform_effect_request({ id: 7, fx: cmd("echo", ["cat"], { stream: true, stdin: "open" }) }, inbox, #{})
    write_to_stream_input(echo_handles, { id: 7, fx: write_stream("echo", "hello\n") })
    let echo_answer = receive_answer(inbox, ANSWER_TIMEOUT_MS)
    assert_eq(echo_answer.kind, "line")
    assert_eq(echo_answer.line, "hello")
    let echo_handles_after_cancel = cancel_request(7, echo_handles)
    // framed as the language server protocol frames it: a message in, a message out
    let framed_inbox = chan.new()
    let framed_handles = perform_effect_request({ id: 8, fx: cmd("lsp", ["cat"], { stream: true, stdin: "open", framing: "content-length" }) }, framed_inbox, #{})
    write_to_stream_input(framed_handles, { id: 8, fx: write_stream("lsp", "{\"id\":1}") })
    let framed_answer = receive_answer(framed_inbox, ANSWER_TIMEOUT_MS)
    assert_eq(framed_answer.kind, "line")
    assert_eq(framed_answer.line, "{\"id\":1}")
    let framed_handles_after_cancel = cancel_request(8, framed_handles)
    // to a stream that ended (or none), a write goes nowhere
    write_to_stream_input(framed_handles_after_cancel, { id: 8, fx: write_stream("lsp", "x") })
}

test "a child that does not read its input never holds the writer: the text waits in the stream's queue" {
    let inbox = chan.new()
    let handles = perform_effect_request({ id: 9, fx: cmd("busy", ["sleep", "5"], { stream: true, stdin: "open" }) }, inbox, #{})
    // more than a pipe holds (64 KB), written at once
    let chunk = str.repeat("x", 1000) + "\n"
    let write_started = time.monotonic()
    for i in 0..300 { write_to_stream_input(handles, { id: 9, fx: write_stream("busy", chunk) }) }
    assert(time.monotonic() - write_started < 500.0)
    let handles_after_cancel = cancel_request(9, handles)
}
