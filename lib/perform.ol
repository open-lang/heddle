//! perform — the real effects: processes, files, HTTP, tasks, watches, the clipboard.
//!
//! The engine hands out requests `#{ id, fx }`; `perform_effect_request` starts each on
//! a task of its own and answers on the inbox channel as
//! `#{ "src": "fx", "answer": #{ id, kind, … } }`. It answers `handles`,
//! a map of id → what `cancel` needs (a process, a stop channel).
//!
//! Tasks here never read a cell: they get plain values and a channel.
//!
//! A child process runs in a process group of its own
//! (`proc.spawn(…, #{ group: true })`); a cancel ends the whole group
//! (`proc.kill(p, #{ tree: true })`), so nothing it started outlives it.

// The exit code answered when a process gave none.
let NO_EXIT_CODE = -1

// What starts the error of a command that failed and wrote nothing to stderr.
let EXIT_ERROR_PREFIX = "exit "

// A watched file is looked at this often.
let WATCH_POLL_MS = 500

// The modified time a watch keeps for a file it cannot read.
let MISSING_FILE_STAMP = -1

// The error `chan.recv_timeout` answers when nothing arrived in time.
let RECV_TIMED_OUT = "timed out"

// The framing of a child that speaks in framed messages (`opts.framing`).
let CONTENT_LENGTH_FRAMING = "content-length"

// The platform's copiers as argv lists, in the order tried.
let MACOS_CLIPBOARD_TOOLS = [["pbcopy"]]
let WINDOWS_CLIPBOARD_TOOLS = [["clip.exe"]]
let OTHER_CLIPBOARD_TOOLS = [["wl-copy"], ["xclip", "-selection", "clipboard"], ["xsel", "--clipboard", "--input"], ["clip.exe"]]

fn send_effect_answer(inbox, answer) = { let _ = chan.send(inbox, { src: "fx", answer: answer }); () }

fn run_command_and_answer(process, id, inbox, stream, stdin_text, keep_stdin = false) = {
    if stdin_text != () => {
        let _w = proc.write(process, show(stdin_text))
    }
    // a stream listed with `stdin: "open"` keeps its input for `write_stream`
    if !keep_stdin => { let _c = proc.close_stdin(process) }
    if stream => {
        let mut going = true
        while going {
            match proc.read_line(process) {
                Ok(line) => { send_effect_answer(inbox, { id: id, kind: "line", line: line }) },
                Err(error) => { going = false }
            }
        }
        let code = match proc.wait(process) { Ok(status) => status.code, Err(error) => NO_EXIT_CODE }
        let stderr_result = proc.stderr(process)
        let stderr_text = unwrap_or(stderr_result, "")
        send_effect_answer(inbox, { id: id, kind: "done", ok: code == 0, code: code, stdout: "", stderr: stderr_text, value: "", error: if code == 0 => () else => (if stderr_text == "" => EXIT_ERROR_PREFIX + to_string(code) else => stderr_text) })
    } else => {
        let out = unwrap_or(proc.read_all(process), "")
        let code = match proc.wait(process) { Ok(status) => status.code, Err(error) => NO_EXIT_CODE }
        let stderr_text = unwrap_or(proc.stderr(process), "")
        send_effect_answer(inbox, { id: id, kind: "done", ok: code == 0, code: code, stdout: out, stderr: stderr_text, value: out, error: if code == 0 => () else => (if stderr_text == "" => EXIT_ERROR_PREFIX + to_string(code) else => str.trim(stderr_text)) })
    }
    ()
}

// Spawn in a process group of its own; `grouped` stays in the handle's
// shape for the callers.
fn spawn_process_in_group(program, args, opts) = result_map(proc.spawn([program] + args, map_set(opts, "group", true)), (process) => (process, true))

/// End `process` and everything it started: its process group.
share fn kill_process_tree(process, grouped) = {
    let _k = proc.kill(process, { tree: true })
    ()
}

fn watch_file_and_answer(path, id, inbox, stop) = {
    fn stamp() = match fs.file_info(path) { Ok(info) => info.modified_ms, Err(error) => MISSING_FILE_STAMP }
    let mut last_stamp = stamp()
    let mut going = true
    while going {
        match chan.recv_timeout(stop, { timeout_ms: WATCH_POLL_MS }) {
            Ok(signal) => { going = false },
            Err(error) => if error != RECV_TIMED_OUT => { going = false } else => {
                let current_stamp = stamp()
                if current_stamp != last_stamp => {
                    last_stamp = current_stamp
                    send_effect_answer(inbox, { id: id, kind: "line", line: path })
                }
            }
        }
    }
    ()
}

fn send_http_and_answer(request, id, inbox) = {
    let method = str.to_upper(show(request.method ?? "GET"))
    let mut options = #{}
    if request.headers != () => { options = map_set(options, "headers", request.headers) }
    if request.timeout_ms != () => { options = map_set(options, "timeout_ms", request.timeout_ms) }
    let body = request.body ?? ""
    let response_result = http.request(method, show(request.url), if typeof(body) == "String" => body else => unwrap_or(json.stringify(body), ""), options)
    match response_result {
        Ok(response) => send_effect_answer(inbox, { id: id, kind: "done", ok: true, value: { status: response.status, body: response.body, headers: response.headers } }),
        Err(error) => send_effect_answer(inbox, { id: id, kind: "done", ok: false, error: show(error) })
    }
}

fn run_task_and_answer(task_function, id, inbox) = {
    match attempt(() => task_function()) {
        Ok(value) => send_effect_answer(inbox, { id: id, kind: "done", ok: true, value: value }),
        Err(error) => send_effect_answer(inbox, { id: id, kind: "done", ok: false, error: error })
    }
}

fn read_file_and_answer(path, id, inbox) = match fs.read_file(path) {
    Ok(contents) => send_effect_answer(inbox, { id: id, kind: "done", ok: true, value: contents }),
    Err(error) => send_effect_answer(inbox, { id: id, kind: "done", ok: false, error: show(error) })
}

fn write_file_and_answer(path, contents, id, inbox) = match fs.write_file(path, contents) {
    Ok(written) => send_effect_answer(inbox, { id: id, kind: "done", ok: true, value: true }),
    Err(error) => send_effect_answer(inbox, { id: id, kind: "done", ok: false, error: show(error) })
}

// The platform's clipboard tools, in the order tried.
fn platform_clipboard_tools() = {
    let os_name = os.os_type()
    if os_name == "macos" => MACOS_CLIPBOARD_TOOLS
    else if os_name == "windows" => WINDOWS_CLIPBOARD_TOOLS
    else => OTHER_CLIPBOARD_TOOLS
}

// Pipe `text` into the first copier that runs and exits 0.
fn copy_text_with_tools(tools, text_) = {
    for argv in tools {
        match proc.spawn(argv, #{}) {
            Ok(process) => {
                let _w = proc.write(process, text_)
                let _c = proc.close_stdin(process)
                let code = match proc.wait(process) { Ok(status) => status.code, Err(error) => NO_EXIT_CODE }
                if code == 0 => return Ok(argv[0])
            },
            Err(error) => ()
        }
    }
    Err("unsupported: no clipboard in this terminal (OSC 52) and no copier found (" + join(map(tools, (tool) => tool[0]), ", ") + ")")
}

/// Copy `text` with the platform's copier (`pbcopy`, `wl-copy`, `xclip`,
/// `xsel`, `clip.exe`, as the system has): `Ok(tool)` or
/// `Err("unsupported: …")`. What a `clipboard` effect falls back to where
/// the terminal does not take OSC 52. `tools` (argv lists, tried in
/// order) replaces the platform's list.
share fn copy_to_system_clipboard(text_, tools = ()) = copy_text_with_tools(tools ?? platform_clipboard_tools(), text_)

fn copy_to_clipboard_and_answer(text_, id, inbox) = match copy_to_system_clipboard(text_) {
    Ok(tool) => send_effect_answer(inbox, { id: id, kind: "done", ok: true, value: tool }),
    Err(error) => send_effect_answer(inbox, { id: id, kind: "done", ok: false, error: error })
}

/// Start request `request` (`#{ id, fx }`), answering on `inbox`; answers
/// `handles` with what a later `cancel` needs for this id.
share fn perform_effect_request(request, inbox, handles) = {
    let id = request.id
    let effect = request.fx
    let kind = effect.fx
    if kind == "cmd" && effect.watch != () => {
        let stop = chan.new()
        let spawned = spawn watch_file_and_answer(effect.watch, id, inbox, stop)
        return map_set(handles, to_string(id), { stop: stop })
    }
    if kind == "cmd" => {
        let argv = map(effect.argv ?? [], (argument) => show(argument))
        if len(argv) == 0 => { send_effect_answer(inbox, { id: id, kind: "done", ok: false, error: "cmd: an empty argv", code: NO_EXIT_CODE }); return handles }
        let options = effect.opts ?? #{}
        let mut spawn_options = #{}
        if options.cwd != () => { spawn_options = map_set(spawn_options, "cwd", options.cwd) }
        if options.env != () => { spawn_options = map_set(spawn_options, "env", options.env) }
        // a framed child: its output read a message at a time, what is
        // written to it framed (the language server protocol's way)
        let framed = options.framing == CONTENT_LENGTH_FRAMING
        if framed => { spawn_options = map_set(spawn_options, "framing", CONTENT_LENGTH_FRAMING) }
        let keep_stdin_open = options.stdin == "open"
        match spawn_process_in_group(argv[0], skip(argv, 1), spawn_options) {
            Err(error) => {
                send_effect_answer(inbox, { id: id, kind: "done", ok: false, error: show(error), code: NO_EXIT_CODE, stdout: "", stderr: show(error) })
                return handles
            },
            Ok(pair) => {
                let (process, grouped) = pair
                let spawned = spawn run_command_and_answer(process, id, inbox, options.stream == true, if keep_stdin_open => () else => options.stdin, keep_stdin_open)
                // what is written to a child goes through a writer of its own:
                // a child busy elsewhere (its input's pipe full) never holds
                // the program's thread
                let write_queue = if keep_stdin_open => chan.new() else => ()
                if keep_stdin_open => { let writer = spawn write_queued_text_to_child(process, write_queue, framed) }
                return map_set(handles, to_string(id), { proc: process, grouped: grouped, framed: framed, wq: write_queue })
            }
        }
    }
    if kind == "read_file" => { let spawned = spawn read_file_and_answer(show(effect.path), id, inbox); return handles }
    if kind == "write_file" => { let spawned = spawn write_file_and_answer(show(effect.path), show(effect.text), id, inbox); return handles }
    if kind == "http" => { let spawned = spawn send_http_and_answer(effect.request, id, inbox); return handles }
    if kind == "clipboard" => { let spawned = spawn copy_to_clipboard_and_answer(show(effect.text), id, inbox); return handles }
    if kind == "task" => { let task_function = map_get(effect, "fn"); let spawned = spawn run_task_and_answer(task_function, id, inbox); return handles }
    handles
}

// A child's writer: each text in turn to its input, until `()` (or the
// queue closes, or the child's input does).
fn write_queued_text_to_child(process, write_queue, framed) = {
    let mut going = true
    while going {
        match chan.recv(write_queue) {
            Ok(queued_text) => if queued_text == () => { going = false } else => {
                let write_result = if framed => proc.write_frame(process, queued_text) else => proc.write(process, queued_text)
                if is_err(write_result) => { going = false }
            },
            Err(error) => { going = false }
        }
    }
    ()
}

/// Write a `write_stream` request's text (`#{ id, fx }`: the stream's own
/// request id) to its child's input: one framed message when the stream
/// is framed, else the text as it is — queued for the stream's writer
/// thread, so a child that is not reading never holds the caller. A stream that ended (or a test's,
/// with no child) takes nothing.
share fn write_to_stream_input(handles, request) = {
    let handle = map_get(handles, to_string(request.id))
    if handle.proc != () => {
        let stream_text = show(request.fx.text)
        if handle.wq != () => { let _q = chan.send(handle.wq, stream_text) }
        else => { let _w = if handle.framed == true => proc.write_frame(handle.proc, stream_text) else => proc.write(handle.proc, stream_text) }
    }
    ()
}

/// Cancel the request `id`: end its process tree, or stop its watch.
/// Answers `handles` without it.
share fn cancel_request(id, handles) = {
    let handle = map_get(handles, to_string(id))
    if handle == () => return handles
    if handle.wq != () => { let _q = chan.send(handle.wq, ()) }
    if handle.proc != () => { kill_process_tree(handle.proc, handle.grouped) }
    if handle.stop != () => { let _ = chan.send(handle.stop, true) }
    map_remove(handles, to_string(id))
}

/// The text an editor hands back for `original`: the file as it was
/// read, less the one final newline the editor added — an editor ends a
/// file with a newline, so a one-word value would come back with one.
/// A newline `original` ended with, and any the user typed beyond the
/// last, are kept. `keep` (the editor's `keep_final_newline`) keeps it all.
share fn text_from_editor(original, back, keep = false) = {
    if keep || ends_with(original, "\n") => back
    else if ends_with(back, "\r\n") => str.substring(back, 0, str.length(back) - 2)
    else if ends_with(back, "\n") => str.substring(back, 0, str.length(back) - 1)
    else => back
}

/// Run `$EDITOR` (or `opts.editor`) on a temporary file holding `text`,
/// attached to the terminal, and read it back: `Ok(text)` or `Err`. The
/// final newline the editor added is dropped (`text_from_editor`) unless
/// `opts.keep_final_newline` is true.
/// `foreground` is the backend's, or `()` to go through `/dev/tty`.
share fn run_editor(text_, opts, foreground) = {
    let directory = os.temp_dir()
    let path = fs.join([directory, "heddle-edit-" + to_string(os.pid()) + "-" + to_string(time.now_ms()) + (opts.suffix ?? ".txt")])
    match fs.write_file(path, text_) {
        Err(error) => return Err("cannot write " + path + ": " + show(error)),
        Ok(value) => ()
    }
    let editor = opts.editor ?? (match os.get_env("VISUAL") { Ok(value) => value, Err(error) => unwrap_or(os.get_env("EDITOR"), "vi") })
    let ran = if foreground != () => foreground(["sh", "-c", editor + " \"$1\"", "sh", path]) else => {
        match os.exec(["sh", "-c", editor + " \"$1\" </dev/tty >/dev/tty 2>&1", "sh", path]) {
            Ok(status) => Ok(status.code),
            Err(error) => Err(show(error))
        }
    }
    let back = fs.read_file(path)
    let _rm = fs.remove_file(path)
    match ran {
        Err(error) => Err("the editor did not run: " + error),
        Ok(code) => if code != 0 => Err("the editor exited with " + to_string(code)) else => result_map(back, (edited) => text_from_editor(text_, edited, opts.keep_final_newline == true))
    }
}
