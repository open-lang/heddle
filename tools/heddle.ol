// heddle — the command line: replay, sweep, bench, keys.
//
//   olang tools/heddle.ol replay SESSION.hdl --program MODULE[:NAME] [--verify | --test [--out FILE]]
//   olang tools/heddle.ol sweep --program MODULE[:NAME] [--full]
//   olang tools/heddle.ol keys --program MODULE[:NAME]
//   olang tools/heddle.ol bench [ROUNDS]
//
// MODULE is the `use` path of the module sharing the program (for
// example `examples.counter.app`); NAME is the shared name, `PROGRAM` by
// default. A recording made by a program whose spec names its `module`
// needs no --program. Run from the root of the project the program is
// in: each command writes a small script under .build/ that imports the
// program and runs it with olang, since olang loads modules by `use`.
//
//   replay         run the session headless and print its last screen;
//                  --verify fails unless it matches the recorded one;
//                  --test prints (or writes to --out) a test for it
//   sweep          the program's first state at every size (--full: every
//                  one of 221 × 65), the invariants checked
//   keys           the program's key table as the help shows it, and the
//                  boot check's verdict
//   bench          the §12 benchmark (tools/bench.ol in this checkout)

use cli

// The exit code for a command line that cannot be run as given.
let USAGE_EXIT_CODE = 2
// The shared name a module's program has when --program names none.
let DEFAULT_PROGRAM_NAME = "PROGRAM"
let DEFAULT_BENCH_ROUNDS = "7"

let SPEC = {
    name: "heddle", about: "Heddle's tools: replay a recorded session, sweep a program's sizes, print its keys, run the benchmark",
    commands: [
        { name: "replay", about: "replay a recorded session headless",
           flags: [{ name: "program", help: "MODULE[:NAME] sharing the program" }, { name: "verify", type: "bool", help: "fail unless the last screen matches the recording" },
                     { name: "test", type: "bool", help: "print a test that replays the session" }, { name: "out", help: "write the test to this file" }],
           args: [{ name: "session", required: true, help: "the .hdl file" }] },
        { name: "sweep", about: "check the program's first state at every size",
           flags: [{ name: "program", required: true, help: "MODULE[:NAME]" }, { name: "full", type: "bool", help: "every size, 221 × 65" }] },
        { name: "keys", about: "print the program's key table and the boot check",
           flags: [{ name: "program", required: true, help: "MODULE[:NAME]" }] },
        { name: "bench", about: "run the benchmark", args: [{ name: "rounds", default: DEFAULT_BENCH_ROUNDS, help: "rounds per measure" }] }
    ]
}

fn exit_with_error(message) = {
    println("heddle: " + message)
    os.exit(USAGE_EXIT_CODE)
}

// In this checkout the modules are `index` and `test`; in a project that
// depends on Heddle they are `heddle` and `heddle.test`.
fn heddle_module_paths() = if fs.exists("lib/engine.ol") && fs.exists("index.ol") => ("index", "test", "lib") else => ("heddle", "heddle.test", "heddle.lib")

fn split_program_reference(program_reference) = {
    if program_reference == () || program_reference == "" => exit_with_error("name the program with --program MODULE[:NAME]")
    let parts = str.split(program_reference, ":")
    (parts[0], if len(parts) > 1 => parts[1] else => DEFAULT_PROGRAM_NAME)
}

fn run_script(name, body) = {
    let _d = fs.create_dir_all(".build")
    let path = ".build/heddle-" + name + ".ol"
    match fs.write_file(path, body) { Ok(v) => (), Err(e) => exit_with_error("cannot write " + path + ": " + show(e)) }
    match os.exec(["olang", path]) {
        Err(e) => exit_with_error("cannot run olang: " + show(e)),
        Ok(result) => {
            print(result.stdout)
            print(result.stderr)
            result.code
        }
    }
}

fn module_from_recording_header(session) = {
    match fs.read_file(session) {
        Err(e) => (),
        Ok(recording_text) => {
            let first_line = str.split(recording_text, "\n")[0]
            match json.parse(first_line) { Ok(header) => header.module, Err(e) => () }
        }
    }
}

fn run_replay_command(arguments) = {
    let session = arguments.session
    if !fs.exists(session) => exit_with_error("no such recording: " + session)
    let program_reference = arguments.program ?? module_from_recording_header(session)
    let (module, name) = split_program_reference(program_reference)
    let (index_module, test_module, lib_module) = heddle_module_paths()
    let session_literal = meta.lit(session)
    if arguments.test == true => {
        let body = "use " + test_module + " { replay_test_source }\nprint(replay_test_source(" + session_literal + ", " + meta.lit(module) + ", " + meta.lit(name) + ", " + meta.lit(lib_module) + "))\n"
        if arguments.out != () => {
            let _d = fs.create_dir_all(".build")
            let path = ".build/heddle-replay-test.ol"
            let _w = fs.write_file(path, body)
            match os.exec(["olang", path]) {
                Ok(result) => { let _o = fs.write_file(arguments.out, result.stdout); println("wrote " + arguments.out); result.code },
                Err(e) => exit_with_error(show(e))
            }
        } else => run_script("replay-test", body)
    } else if arguments.verify == true => {
        run_script("replay", "use " + module + " { " + name + " }\nuse " + test_module + " { verify_recording }\nmatch verify_recording(" + name + ", " + session_literal + ") {\n    Ok(s) => println(s),\n    Err(e) => { println(e); os.exit(1) }\n}\n")
    } else => {
        run_script("replay", "use " + module + " { " + name + " }\nuse " + test_module + " { replay_file, screen_text }\nprintln(screen_text(replay_file(" + name + ", " + session_literal + ")))\n")
    }
}

fn run_sweep_command(arguments) = {
    let (module, name) = split_program_reference(arguments.program)
    let (index_module, test_module, lib_module) = heddle_module_paths()
    let full_literal = if arguments.full == true => "true" else => "false"
    run_script("sweep", "use " + module + " { " + name + " }\nuse " + test_module + " { drive, sweep_report, sweep_sizes }\nlet s = drive(" + name + ", #{ \"default_effect\": \"pending\" })\nlet ps = sweep_report(" + name + ", [s], #{ \"full\": " + full_literal + " })\nlet n = len(sweep_sizes(#{ \"full\": " + full_literal + " }, map_get(" + name + ", \"min_size\")))\nif len(ps) == 0 => println(\"sweep: \" + to_string(n) + \" sizes, no problems\") else => {\n    for p in take(ps, 40) { println(to_string(map_get(p, \"size\")[0]) + \"×\" + to_string(map_get(p, \"size\")[1]) + \"  \" + map_get(p, \"kind\") + \": \" + map_get(p, \"detail\")) }\n    println(\"sweep: \" + to_string(len(ps)) + \" problems over \" + to_string(n) + \" sizes\")\n    os.exit(1)\n}\n")
}

fn run_keys_command(arguments) = {
    let (module, name) = split_program_reference(arguments.program)
    let (index_module, test_module, lib_module) = heddle_module_paths()
    run_script("keys", "use " + module + " { " + name + " }\nuse " + index_module + " { help_sections, check_keys, program_of }\nlet p = program_of(" + name + ")\nfor s in help_sections(map_get(p, \"keys\"), map_get(p, \"builtin_keys\")) {\n    println(map_get(s, \"title\"))\n    let kw = fold(map_get(s, \"rows\"), 0, (acc, r) => max(acc, str.length(r[0])))\n    for r in map_get(s, \"rows\") { println(\"  \" + str.pad_end(r[0], kw + 2, \" \") + r[1]) }\n    println(\"\")\n}\nlet probs = check_keys(map_get(p, \"keys\"), map_get(p, \"tags\"))\nif len(probs) == 0 => println(\"boot check: sound\") else => {\n    for q in probs { println(\"  - \" + q) }\n    os.exit(1)\n}\n")
}

fn run_bench_command(arguments) = {
    if !fs.exists("tools/bench.ol") => exit_with_error("the benchmark is tools/bench.ol in a Heddle checkout; run this from there")
    match os.exec(["olang", "tools/bench.ol", show(arguments.rounds ?? DEFAULT_BENCH_ROUNDS)]) {
        Ok(result) => { print(result.stdout); print(result.stderr); result.code },
        Err(e) => exit_with_error(show(e))
    }
}

let parsed = cli.parse(SPEC, cli.args())
let code = match parsed {
    Err(e) => { println("heddle: " + e); println(cli.help(SPEC)); USAGE_EXIT_CODE },
    Ok(arguments) => if arguments.help == true => { println(cli.help(SPEC)); 0 } else => match arguments.command {
        "replay" => run_replay_command(arguments),
        "sweep" => run_sweep_command(arguments),
        "keys" => run_keys_command(arguments),
        "bench" => run_bench_command(arguments),
        _ => { println(cli.help(SPEC)); USAGE_EXIT_CODE }
    }
}
os.exit(code)
