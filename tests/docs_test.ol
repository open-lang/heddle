//! The generated reference is current, and every shared name documented.
use tools.reference { reference_text }

test "docs/reference.md is what tools/reference.ol writes" {
    let current_folder = unwrap(os.cwd())
    let root = if fs.exists(fs.join([current_folder, "index.ol"])) => current_folder else => fs.dirname(current_folder)
    let _ = os.chdir(root)
    let current_reference = unwrap(fs.read_file("docs/reference.md"))
    assert(current_reference == reference_text(), "docs/reference.md is stale: run olang tools/reference.ol")
    assert(!str.contains(current_reference, "*(undocumented)*"), "a shared name has no /// comment")
}
