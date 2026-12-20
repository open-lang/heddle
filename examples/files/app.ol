//! files — a file browser: a sortable table of a directory, a preview
//! that follows the selection, `$EDITOR` on the selected file, a confirm
//! dialog before deleting, and a filter. Listing and reading run off the
//! UI thread as owned effects: a newer preview supersedes the older.
//!
//!   olang examples/files/main.ol [directory]
use lib.view { box, column, row, text, table_view, viewport, input, status_line, dialog, button }
use lib.keys { key, fuzzy_filter }
use lib.effects { task, read_file, write_file, editor, cmd, quit, focus, clipboard }
use lib.components.list { list_move, list_follow }
use lib.components.table { table_sort, table_sort_next }
use lib.components.input { input_state, input_edit, input_value }
use lib.components.dialog { confirm_dialog }
use lib.message { msg }

share let KEYS = [
    key(["j", "down"], "Next file", "move:1", { when: "table" }),
    key(["k", "up"], "Previous file", "move:-1", { when: "table" }),
    key(["g g", "home"], "First file", "move:top", { when: "table" }),
    key(["G", "end"], "Last file", "move:bottom", { when: "table" }),
    key(["enter", "l", "right"], "Open", "open", { when: "table" }),
    key(["backspace", "h", "left"], "Parent directory", "up", { when: "table" }),
    key(["s"], "Sort by the next column", "sort"),
    key(["e"], "Edit in $EDITOR", "edit_file"),
    key(["d", "delete"], "Delete", "ask_delete", { when: "table" }),
    key(["/"], "Filter", "start_filter"),
    key(["esc"], "Clear the filter", "clear_filter", { when: "input" }),
    key(["enter"], "Keep the filter", "end_filter", { when: "input" }),
    key(["y"], "Yes, delete", "delete", { when: "dialog" }),
    key(["n"], "No, keep it", "cancel_delete", { when: "dialog" }),
    key(["c"], "Copy the path", "copy_path", { when: "table" }),
    key(["r"], "Reload", "reload"),
    key(["q"], "Quit", "quit")]

share let COLUMNS = [{ title: "name", width: "fill" }, { title: "size", width: 8, align: "right" }, { title: "kind", width: 5 }]

fn human(n) = if n == () => "" else if n < 1024 => to_string(n) + " B" else if n < 1048576 => to_string(n / 1024) + " kB" else => to_string(n / 1048576) + " MB"

/// A directory's entries, read on a task: `[#{ name, dir, size }]`.
share fn listing(dir) = {
    match fs.list_dir(dir) {
        Err(e) => Err(show(e)),
        Ok(names) => Ok(map(sort(names), (n) => {
            let p = fs.join([dir, n])
            let info = fs.file_info(p)
            match info {
                Ok(i) => { name: n, dir: i.is_dir, size: if i.is_dir => () else => i.size },
                Err(e) => { name: n, dir: false, size: () }
            }
        }))
    }
}

fn list_directory_effect(dir) = task("list", () => listing(dir), { key: "list:" + dir })

fn init(args) = {
    let dir = if len(args) > 0 => args[0] else => "."
    ({ dir: dir, entries: [], at: 0, sort: (0, "asc"), preview: "", filter: (), confirm: (), note: "", loading: true }, [list_directory_effect(dir)])
}

/// The rows shown: the filter applied, then the sort.
share fn shown(m) = {
    let es = m.entries
    let f = m.filter
    let filtered = if f == () || input_value(f) == "" => es else => fuzzy_filter(es, input_value(f), (e) => e.name)
    let rows = map(filtered, (e) => [e.name + (if e.dir => "/" else => ""), human(e.size), if e.dir => "dir" else => "file"])
    let st = m.sort
    table_sort(rows, st[0], st[1])
}

fn selected(m) = {
    let rows = shown(m)
    let at = m.at
    if at >= 0 && at < len(rows) => rows[at][0] else => ()
}

fn path_of(m, name) = fs.join([m.dir, if ends_with(name, "/") => str.substring(name, 0, str.length(name) - 1) else => name])

fn preview_file_effect(m) = {
    let name = selected(m)
    if name == () || ends_with(name, "/") => [] else => [read_file("preview", path_of(m, name), { owner: "preview" })]
}

fn moved(m, at) = {
    let m2 = #{ ...m, "at": at, "preview": "" }
    (m2, preview_file_effect(m2))
}

fn update(m, msg) = match msg.tag {
    "list" => {
        let r = msg.result
        if msg.error != () => (#{ ...m, "note": "cannot list: " + show(msg.error), "loading": false }, [])
        else => match r {
            Ok(es) => {
                let m2 = #{ ...m, "entries": es, "loading": false, "at": 0, "note": to_string(len(es)) + " entries" }
                (m2, preview_file_effect(m2))
            },
            Err(e) => (#{ ...m, "note": "cannot list: " + e, "loading": false }, []),
            _ => (m, [])
        }
    },
    "move" => moved(m, list_move(m.at, len(shown(m)), msg.arg)),
    "select" => moved(m, msg.arg),
    "open" => {
        let name = selected(m)
        if name == () => (m, [])
        else if ends_with(name, "/") => {
            let dir = path_of(m, name)
            (#{ ...m, "dir": dir, "entries": [], "loading": true, "filter": () }, [list_directory_effect(dir)])
        } else => (m, [focus("preview")])
    },
    "up" => {
        let parent = fs.dirname(m.dir)
        let dir = if parent == "" || parent == m.dir => ".." else => parent
        (#{ ...m, "dir": dir, "entries": [], "loading": true }, [list_directory_effect(dir)])
    },
    "preview" => (map_set(m, "preview", if msg.error != () => "(cannot read: " + show(msg.error) + ")" else => show(msg.result)), []),
    "sort" => {
        let old = shown(m)
        let s2 = table_sort_next(m.sort, (m.sort[0] + 1) % 3)
        let m2 = map_set(m, "sort", s2)
        (map_set(m2, "at", list_follow(old, m.at, shown(m2), (r) => r[0])), [])
    },
    "edit_file" => {
        let name = selected(m)
        if name == () || ends_with(name, "/") => (m, []) else => (m, [editor("edited", m.preview, { suffix: "-" + name })])
    },
    "edited" => {
        let name = selected(m)
        if msg.error != () || name == () => (map_set(m, "note", "not saved: " + show(msg.error)), [])
        else => (#{ ...m, "preview": show(msg.result), "note": "saving " + name }, [write_file("saved", path_of(m, name), show(msg.result))])
    },
    "saved" => (map_set(m, "note", if msg.error == () => "saved" else => "not saved: " + show(msg.error)), []),
    "ask_delete" => { let name = selected(m); if name == () => (m, []) else => (map_set(m, "confirm", name), []) },
    "cancel_delete" => (map_set(m, "confirm", ()), []),
    "delete" => {
        let name = m.confirm
        if name == () => (m, []) else => (map_set(m, "confirm", ()), [cmd("deleted", ["rm", "-r", "--", path_of(m, name)])])
    },
    "deleted" => (map_set(m, "note", if msg.error == () => "deleted" else => "not deleted: " + show(msg.error)), [list_directory_effect(m.dir)]),
    "start_filter" => (map_set(m, "filter", m.filter ?? input_state("")), [focus("filter")]),
    "filter_edit" => (#{ ...m, "filter": input_edit(m.filter, msg.arg), "at": 0 }, []),
    "clear_filter" => (#{ ...m, "filter": (), "at": 0 }, [focus("files")]),
    "end_filter" => (m, [focus("files")]),
    "copy_path" => { let name = selected(m); if name == () => (m, []) else => (m, [clipboard(path_of(m, name), "copied")]) },
    "copied" => (map_set(m, "note", if msg.error == () => "copied the path (" + show(msg.result) + ")" else => "not copied: " + show(msg.error)), []),
    "reload" => (map_set(m, "loading", true), [list_directory_effect(m.dir)]),
    "quit" => (m, [quit()]),
    _ => (m, [])
}

// A row as the table paints it: a directory's name in the accent colour
// (a styled cell); the rows themselves stay plain text in the model.
fn styled_row(r) = [if r[2] == "dir" => { text: r[0], style: "accent" } else => r[0], r[1], r[2]]

fn view(m) = {
    let rows = shown(m)
    let status = if m.loading => "loading " + m.dir + "…" else => m.note
    column([
        text("path", m.dir, { style: "accent", truncate: "start" }),
        row([
            table_view("files", COLUMNS, (), m.at, { count: len(rows), row: (i) => styled_row(rows[i]), width: "50%", sort: m.sort, on_select: "select", label: "Files", empty: if m.loading => "…" else => "empty" }),
            box({ border: true, title: if selected(m) == () => "Preview" else => selected(m), dir: "column" }, [
                viewport("preview", text("preview:text", m.preview, { overflow: "clip" }), (), { label: "Preview" })])
        ], { gap: 1 }),
        if m.filter == () => () else => row([text("filter:label", "/", { style: "accent", width: 2 }), input("filter", m.filter, { on_edit: "filter_edit", label: "Filter" })], { height: 1 }),
        status_line("status", status + " · ? for keys", { style: "muted", truncate: "end" }),
        if m.confirm == () => () else => confirm_dialog("Delete " + m.confirm + "?", "It is removed from disk, not moved to a bin.", "delete", "cancel_delete", ("Delete", "Keep"))
    ])
}

share let PROGRAM = { name: "files", module: "examples.files.app:PROGRAM", mode: "fullscreen", init: init, update: update, view: view, keys: KEYS,
    handles: ["list", "move", "select", "open", "up", "preview", "sort", "edit_file", "edited", "saved", "ask_delete", "cancel_delete", "delete", "deleted", "start_filter", "filter_edit", "clear_filter", "end_filter", "copy_path", "copied", "reload", "quit"],
    min_size: (40, 8) }
