//! The file browser: listing, moving, opening, sorting (the selection
//! kept), the preview superseding itself, $EDITOR, the delete dialog, the
//! filter, the palette, the fuzzer, and the sweep — no disk touched.
use examples.files.app { PROGRAM, listing, shown }
use lib.test { drive, press, type, paste, click, settle, screen_text, focused, model, snapshot, exit_code, performed, runtime_of, lines, finish, cells, find }
use lib.fuzz { fuzz }
use lib.sweep { sweep }
use lib.components.input { input_state }

let TREE = #{
    ".": [{ name: "README.md", dir: false, size: 2048 }, { name: "lib", dir: true, size: () }, { name: "a.txt", dir: false, size: 10 }, { name: "zeta.log", dir: false, size: 5000000 }],
    "lib": [{ name: "core.ol", dir: false, size: 900 }] }

fn directory_of_effect(fx) = {
    let d = str.substring(fx.key, 5, str.length(fx.key))
    if starts_with(d, "./") => str.substring(d, 2, str.length(d)) else => d
}
let STUBS = {
    list: (fx) => { let es = map_get(TREE, directory_of_effect(fx)); if es == () => Err("no such directory") else => Ok(Ok(es)) },
    preview: (fx) => Ok("contents of " + fx.path),
    edited: Ok("new text"),
    saved: Ok(true),
    deleted: Ok("") }

fn start() = drive(PROGRAM, { size: (80, 20), effects: STUBS })

test "the directory lists, sorted by name, with a preview of the selection" {
    let s = start()
    assert_eq(map(shown(model(s)), (r) => r[0]), ["a.txt", "lib/", "README.md", "zeta.log"])
    assert(str.contains(screen_text(s), "contents of ./a.txt"))
    assert(str.contains(screen_text(s), "4.8 MB") || str.contains(screen_text(s), "4 MB"))
    assert_eq(focused(s), "files")
}

test "moving previews each file; the older read is superseded" {
    let s = start() |> press("j") |> press("j") |> settle()
    assert(str.contains(screen_text(s), "contents of ./README.md"))
    let reads = filter(performed(s), (f) => f.tag == "preview")
    assert_eq(len(reads), 2)
}

test "enter opens a directory; backspace goes up" {
    let s = start() |> press("j") |> press("enter") |> settle()
    assert_eq(model(s).dir, "./lib")
    assert(str.contains(screen_text(s), "core.ol"))
    let up = s |> press("backspace") |> settle()
    assert(str.contains(screen_text(up), "README.md"))
}

test "sorting keeps the reader on the same file" {
    let s = start() |> press("G")
    assert_eq(shown(model(s))[model(s).at][0], "zeta.log")
    let s2 = s |> press("s")
    assert_eq(model(s2).sort, (1, "asc"))
    assert_eq(shown(model(s2))[model(s2).at][0], "zeta.log")
}

test "e hands the file to $EDITOR and saves what comes back" {
    let s = start() |> press("e") |> settle()
    let fx = map(performed(s), (f) => f.fx)
    assert(contains(fx, "editor") && contains(fx, "write_file"))
    assert(str.contains(screen_text(s), "saved"))
}

test "delete asks first; n keeps the file, y removes it" {
    let s = start() |> press("d")
    assert(str.contains(screen_text(s), "Delete a.txt?"))
    let kept = s |> press("n")
    assert(!str.contains(screen_text(kept), "Delete a.txt?"))
    assert_eq(len(filter(performed(kept), (f) => f.tag == "deleted")), 0)
    let gone = s |> press("y") |> settle()
    let rm = filter(performed(gone), (f) => f.tag == "deleted")
    assert_eq(rm[0].argv, ["rm", "-r", "--", "./a.txt"])
}

test "the dialog's buttons work too, and it holds the focus" {
    let s = start() |> press("d")
    assert_eq(focused(s), "confirm:yes")
    let s2 = s |> press("tab") |> press("enter")
    assert_eq(model(s2).confirm, ())
}

test "/ filters as you type; esc clears it" {
    let s = start() |> press("/") |> type("zl")
    assert_eq(focused(s), "filter")
    assert_eq(map(shown(model(s)), (r) => r[0]), ["zeta.log"])
    let s2 = s |> press("esc")
    assert_eq(len(shown(model(s2))), 4)
    assert_eq(focused(s2), "files")
}

test "an unreadable directory says so" {
    let s = drive(PROGRAM, { size: (80, 20), effects: STUBS, args: ["nowhere"] })
    assert(str.contains(screen_text(s), "cannot list: no such directory"))
}

test "the listing reads a real directory" {
    let here = unwrap(os.cwd())
    let es = unwrap(listing(here))
    assert(len(es) > 0)
    assert(is_err(listing(fs.join([here, "no-such-directory-here"]))))
}

test "the browser's screen" {
    snapshot(start() |> press("j") |> press("j") |> settle(), "files-readme")
}

test "the browser survives the fuzzer" {
    fuzz(PROGRAM, { rounds: 4, steps: 25, seed: 41, effects: STUBS })
}

test "the browser holds at every size" {
    let m = { dir: ".", entries: map_get(TREE, "."), at: 2, sort: (0, "asc"), preview: "line one\nline two", filter: (), confirm: (), note: "4 entries", loading: false }
    sweep(PROGRAM, [m, map_set(m, "confirm", "a.txt"), map_set(m, "filter", input_state("zz"))])
}

test "c copies the selected path and says how" {
    let s = start() |> press("c") |> settle()
    assert(str.contains(screen_text(s), "copied the path (osc52)"))
    let s2 = drive(PROGRAM, { size: (80, 20), effects: map_set(STUBS, "copied", Err("unsupported: no copier")), caps: { osc52: false } }) |> press("c") |> settle()
    assert(str.contains(screen_text(s2), "not copied: unsupported"))
}

test "the table reads its rows through a source, a directory's name styled, and reads a row out by column" {
    let s = start()
    let g = cells(s)
    let (x, y) = find(s, "lib/")
    assert(g.st[y][x] != 0)
    let a = drive(PROGRAM, { size: (80, 20), effects: STUBS, mode: "a11y" })
    assert(contains(lines(a), "row 1 of 4, name: a.txt, size: 10 B, kind: file"), join(lines(a), "\n"))
}
