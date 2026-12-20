//! view — the semantic tree a program's `view` returns.
//!
//! A node is `#{ role, key, props, children }`. Its role is what it *is*
//! (a list, a table, an input, a dialog, a status), not how it is
//! painted, so the same tree becomes cells for a sighted reader, a
//! linear announcing stream for a screen reader, and lines in a CI log.
//! Nothing in a view is an escape sequence; styles are theme tokens.
//!
//! Every node that can take focus or carry state has a stable `key`: the
//! runtime keeps focus, scroll position, and the cursor attached to keys
//! across repaints. State itself (a list's selection, an input's value)
//! lives in the program's model and is passed in; the pure helpers that
//! move it are in `lib/components/`.
//!
//! | constructor | role |
//! |---|---|
//! | `box(props, children)` | `group` |
//! | `text(key, content, props)`, `rich(spans, props)` | `text` |
//! | `list_view`, `table_view`, `tree_view` | `list`, `table`, `tree` |
//! | `input`, `textarea` | `input` |
//! | `button`, `checkbox`, `radio`, `select` | control roles |
//! | `dialog(title, body, actions, props)` | `dialog` |
//! | `toast`, `status_line` | `status` |
//! | `log_view` | `log` |
//! | `progress`, `spinner` | `progressbar` |
//! | `viewport(key, child, scroll, props)` | `region` |
//! | `memo(key, inputs, build)` | expands to what `build()` returns |

/// The roles that take focus unless `props.focusable` is `false`.
share let FOCUSABLE_ROLES = ["list", "table", "tree", "input", "button", "checkbox", "radio", "select", "region", "log"]

fn new_view_node(role, key, props, children) = { role: role, key: key, props: props, children: children }

fn props_with_value(props, name, prop_value) = map_set(props ?? #{}, name, prop_value)

fn props_value_at(props, name) = if props == () => () else => map_get(props, name)

/// A layout container. Props: `dir` (`row`/`column`), `gap`, `pad`,
/// `align`, `justify`, `width`, `height`, `min`, `max`, `border`
/// (`true`, `"single"`, `"double"`, `"round"`, `"heavy"`),
/// `border_style` (the token the border is drawn in, `"border"` unless
/// set: `"focus"` for the panel that has it), `title` (at the top edge's
/// left: text, bold, or a span list), `title_end` (at its right: a count,
/// a state), `label` (the accessible name), `overflow` (`"clip"`), `context` (a key
/// context name for the subtree), `style`, and `key`. A box the program
/// draws an editor of its own in takes `focusable: true` and: `on_text`
/// (the tag the printable keys and a paste arrive under while it has the
/// focus, the text in `arg`, before the key table), `on_click` and
/// `on_drag` (the pointer's cell from the box's top left in the
/// message's `at`), `on_wheel` (the wheel's rows, ±3, in `arg`). Any
/// node may take `on_right_click` (a right press, its cell in `at`: a
/// context menu; a key must send it too unless the node takes the focus)
/// and `on_hover` (the pointer moving over it: `arg` `"over"` with its
/// cell in `at`, then `"leave"` once as it goes).
share fn box(props, children) = new_view_node("group", props_value_at(props, "key"), props ?? #{}, filter(children, (c) => c != ()))

/// A column of `children`: `box` with `dir: column`.
share fn column(children, props = #{}) = box(props_with_value(props, "dir", "column"), children)

/// A row of `children`: `box` with `dir: row`.
share fn row(children, props = #{}) = box(props_with_value(props, "dir", "row"), children)

/// Text. `content` is a string or a span list `[(text, style)]`. Props:
/// `style`, `wrap` (true), `truncate` (`"end"`, `"middle"`, `"start"`),
/// `align` (`"left"`, `"center"`, `"right"`), `overflow`, `live`
/// (true: announced when it changes, and printed as it changes in plain
/// output — for a value a reader must hear, like a count), and `caret`
/// (a display column of the first line: the terminal's cursor shows
/// there — an editor of the program's own says its caret this way).
share fn text(key, content, props = #{}) = new_view_node("text", key, props_with_value(props, "content", content), [])

/// Inline emphasis: a span list `[(text, style)]` as one text node.
share fn rich(spans, props = #{}) = new_view_node("text", props_value_at(props, "key"), props_with_value(props, "content", spans), [])

/// olang's signature: "Made with olang", "Made with" muted and "olang"
/// bold. The keys overlay ends with it; a program can wear it once more
/// where it says its own name.
share fn made_with(key = "made_with") = rich([("Made with ", "muted"), ("olang", "bold")], { key: key })

/// A virtualized list. `items` is a list of strings or span lists (or
/// give `props.count` and `props.row: (i) => item` for a source that is
/// not in memory); `at` is the selected index, a model field. An item may
/// also be `#{ content, label, cells }`: `content` is painted, and a
/// screen reader hears `label`, or `cells` (`[(name, value)]`) read as
/// `name: value, …`. Props: `on_select` (the message a click or wheel
/// sends, with the index as `arg`), `label`, `empty` (the text shown
/// when there are no items), `scrollbar` (`false`: none; `"border"`:
/// drawn as the right border of the box the list stands against, so a
/// framed list keeps its last column), `rows_key` (for a list read by
/// `row(i)`: a value that changes whenever its rows do, such as a
/// revision; while it stays, the rows drawn are kept and only the
/// selection moves — a list of `items` keeps them while the items stay).
share fn list_view(key, items, at, props = #{}) = new_view_node("list", key, props_with_value(props_with_value(props, "items", items), "at", at), [])

/// A virtualized table. `columns` is `[#{ title, width, min, max, align,
/// field, style }]` (`width` a number, `"30%"`, `"fill"` or `"fill:2"`,
/// or `"fit"`; `align` `"left"`, `"right"`, `"center"`, or by default
/// right when every value is a number); `rows` a list of lists (or of
/// maps, read by each column's `field`) — or `()` with `props.count` and
/// `props.row: (i) => row` for rows not in memory; `at` the selected row.
/// A cell is text, a number, `()` (blank), a span list `[(text, style)]`,
/// or `#{ text | spans, style, label }`. Props: `sort` (`(column index,
/// "asc" | "desc")`), `col` (the current column: kept on screen, marked
/// in the header and the selected row, announced), `hoff` (the first
/// column shown, a model field; the runtime keeps it when absent),
/// `widths` (a list of numbers from the model that win over the
/// columns' own), `gap` (cells between columns, 1), `on_select`,
/// `label`, `empty`, `header` (`false`: no titles' row, the columns
/// alone), `scrollbar` (`false` or `"border"`, as `list_view`). Columns wider
/// than the table scroll sideways; `‹` and `›` in the header say more
/// are off screen.
share fn table_view(key, columns, rows, at, props = #{}) = new_view_node("table", key, props_with_value(props_with_value(props_with_value(props, "columns", columns), "rows", rows), "at", at), [])

/// A tree. `roots` are `#{ id, label, children }` maps; `state` is the tree
/// state from `tree_state()` (`#{ at, open }`), a model field.
share fn tree_view(key, roots, state, props = #{}) = new_view_node("tree", key, props_with_value(props_with_value(props, "roots", roots), "state", state), [])

/// A one-line text input. `state` is the input state from `input_state()`
/// (`#{ value, cursor, anchor }`), a model field. Props: `placeholder`,
/// `mask` (a character shown instead of each one typed), `on_edit` (the
/// tag an edit arrives under; default `"edit"`), `on_submit`, `label`.
share fn input(key, state, props = #{}) = new_view_node("input", key, props_with_value(props, "state", state), [])

/// A multi-line text input over the same state as `input`. Props as
/// `input`, plus `rows` (its natural height).
share fn textarea(key, state, props = #{}) = new_view_node("input", key, props_with_value(props_with_value(props, "state", state), "multiline", true), [])

/// A button that sends `message` (`"tag:arg"`, a map, or a `msg`) when
/// activated by `enter`, `space`, or a click.
share fn button(key, label, message, props = #{}) = new_view_node("button", key, props_with_value(props_with_value(props, "label", label), "msg", message), [])

/// A checkbox showing `checked`, sending `message` when toggled.
share fn checkbox(key, label, checked, message, props = #{}) = new_view_node("checkbox", key, props_with_value(props_with_value(props_with_value(props, "label", label), "checked", checked == true), "msg", message), [])

/// A radio button showing `selected`, sending `message` when chosen.
share fn radio(key, label, selected, message, props = #{}) = new_view_node("radio", key, props_with_value(props_with_value(props_with_value(props, "label", label), "checked", selected == true), "msg", message), [])

/// A choice among `options` (strings) with `at` chosen. `up`/`down`
/// (and a click) send `props.on_change` with the new index as `arg`.
/// Props: `label`, `expanded` (show every option).
share fn select(key, options, at, props = #{}) = new_view_node("select", key, props_with_value(props_with_value(props, "options", options), "at", at), [])

/// A dialog: a layer above the page that traps focus. `body` is a node
/// or a string; `actions` a list of buttons, or of `(label, message)`
/// pairs. Props: `key` (default `"dialog"`), `width` and `height` (a
/// number of cells, `"90%"`, a fraction such as `0.9`, or `"fill"`; by
/// default it fits its content, at least 40 columns when there is room),
/// `modal` (`true`: it holds the keys too, so only the bindings of
/// `"dialog"` and the contexts inside it fire, with the runtime's own —
/// the page's global keys and predicates wait until it closes).
share fn dialog(title, body, actions, props = #{}) = {
    let key = if props_value_at(props, "key") == () => "dialog" else => props_value_at(props, "key")
    let body_node = if typeof(body) == "String" => text(key + ":body", body, { wrap: true }) else => body
    let mut buttons = []
    for (index, action) in enumerate(actions) {
        let action_button = if typeof(action) == "Tuple" => button(key + ":action:" + to_string(index), action[0], action[1]) else => action
        buttons = buttons + [action_button]
    }
    new_view_node("dialog", key, props_with_value(props, "title", title), [body_node, box({ dir: "row", gap: 2, justify: "end", key: key + ":actions" }, buttons)])
}

/// A transient notice in the toast layer, announced politely. Props:
/// `key`, `style` (a token: `"ok"`, `"warn"`, `"danger"`).
share fn toast(message_text_, props = #{}) = {
    let key = if props_value_at(props, "key") == () => "toast:" + message_text_ else => props_value_at(props, "key")
    new_view_node("status", key, props_with_value(props_with_value(props, "content", message_text_), "layer", "toast"), [])
}

/// A one-line status, announced politely when it changes.
share fn status_line(key, content, props = #{}) = new_view_node("status", key, props_with_value(props, "content", content), [])

/// An append-only log that follows its tail unless scrolled back.
/// `lines` is a list of strings. Props: `wrap`, `label`.
share fn log_view(key, lines, props = #{}) = new_view_node("log", key, props_with_value(props, "lines", lines), [])

/// A determinate progress bar at `fraction` (0.0 to 1.0), or an
/// indeterminate one when `fraction` is `()`. Props: `label` (drawn
/// before the bar, announced, and printed in plain output), `hide_label`
/// (true: announced and printed but not drawn — when a column beside the
/// bar already names it).
share fn progress(key, fraction, props = #{}) = new_view_node("progressbar", key, props_with_value(props, "value", fraction), [])

/// A spinner: indeterminate progress, animated by the runtime's clock
/// while it is on screen. Props: `label`.
share fn spinner(key, props = #{}) = new_view_node("progressbar", key, props_with_value(props_with_value(props, "value", ()), "spinner", true), [])

/// A region that scrolls `child`, which may be taller than the box.
/// `scroll` is the first row shown (a model field), or `()` to let the
/// runtime keep it, following the focus inside.
share fn viewport(key, child, scroll = (), props = #{}) = new_view_node("region", key, props_with_value(props, "scroll", scroll), [child])

/// A subtree built by `build()` and rebuilt only when `inputs` change:
/// the runtime keeps the last build under `key`, and its layout while its
/// inputs, its place, the focus among its nodes and their memory stay.
share fn memo(key, inputs, build) = new_view_node("memo", key, { inputs: inputs, build: build }, [])

/// A blank box that takes `size` cells along its parent's direction (or
/// fills, with `size = "fill"`): space between things.
share fn spacer(size = "fill") = box({ width: size, height: size, spacer: true }, [])

// ── reading a tree ───────────────────────────────────────────────────

/// A node's role.
share fn role_of(node) = node.role
/// A node's key, or `()`.
share fn key_of(node) = node.key
/// A node's prop `name`, or `()`.
share fn prop(node, name) = props_value_at(node.props, name)
/// A node's prop `name`, or `fallback`.
share fn prop_or(node, name, fallback) = {
    let found = props_value_at(node.props, name)
    found ?? fallback
}
/// A node's children.
share fn children_of(node) = node.children ?? []

/// Does this node take focus?
share fn is_focusable(node) = {
    let focusable = prop(node, "focusable")
    if focusable != () => focusable == true
    else => key_of(node) != () && contains(FOCUSABLE_ROLES, role_of(node))
}

/// Every node of the tree, depth first, in document order (a memo node
/// stands for itself; the runtime expands memos before a walk matters).
share fn walk(node) = {
    if node == () => return []
    let mut nodes = [node]
    for child in children_of(node) { nodes = nodes + walk(child) }
    nodes
}

/// The first node with `key`, or `()`.
share fn find_key(node, key) = {
    if node == () => return ()
    if key_of(node) == key => return node
    for child in children_of(node) {
        let found = find_key(child, key)
        if found != () => return found
    }
    ()
}

/// Every key in the tree.
share fn keys_in(node) = filter(map(walk(node), (n) => key_of(n)), (k) => k != ())

/// The accessible name of a node: its `label`, its `title`, its text.
share fn label_of(node) = {
    let label = prop(node, "label")
    if label != () => return show(label)
    let title = prop(node, "title")
    if title != () => return show(title)
    let content = prop(node, "content")
    if content == () => ""
    else if typeof(content) == "String" => content
    else => join(map(content, (sp) => sp[0]), "")
}
