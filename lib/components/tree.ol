//! tree — the state of a `tree_view` and the pure helpers that move it.
//!
//! A tree is a list of roots, each `#{ id, label, children }` (children
//! optional). Its state is `#{ at, open }`: the index of the selected
//! row among the *visible* rows, and a map of the ids that are open.
//! `tree_rows` flattens what is visible, which is what the view paints
//! and what `at` indexes.

/// A fresh tree state: the first row selected, everything closed (or
/// the ids in `open_ids` open).
share fn tree_state(open_ids = []) = {
    let mut open = #{}
    for id in open_ids { open = map_set(open, to_string(id), true) }
    { at: 0, open: open }
}

fn is_tree_branch_open(state, id) = map_get(state.open ?? #{}, to_string(id)) == true

fn tree_rows_at_depth(nodes, state, depth) = {
    let mut rows = []
    for node in nodes {
        let children = node.children ?? []
        let open = is_tree_branch_open(state, node.id)
        rows = rows + [{ id: node.id, label: node.label ?? show(node.id), depth: depth, branch: len(children) > 0, open: open, node: node }]
        if open && len(children) > 0 => { rows = rows + tree_rows_at_depth(children, state, depth + 1) }
    }
    rows
}

/// The visible rows of `roots` under state `state`, in order: each
/// `#{ id, label, depth, branch, open, node }`.
share fn tree_rows(roots, state) = tree_rows_at_depth(roots, state, 0)

/// `state` with the selection moved by `delta` rows (clamped).
share fn tree_move(state, roots, delta) = {
    let row_count = len(tree_rows(roots, state))
    let at = (state.at ?? 0) + delta
    map_set(state, "at", if row_count == 0 => 0 else => clamp(at, 0, row_count - 1))
}

/// The selected row, or `()`.
share fn tree_selected(state, roots) = {
    let rows = tree_rows(roots, state)
    let at = state.at ?? 0
    if at >= 0 && at < len(rows) => rows[at] else => ()
}

fn tree_state_with_branch_open(state, id, is_open) = {
    let open = state.open ?? #{}
    map_set(state, "open", if is_open => map_set(open, to_string(id), true) else => map_remove(open, to_string(id)))
}

/// `state` with the selected branch opened or closed.
share fn tree_toggle(state, roots) = {
    let row = tree_selected(state, roots)
    if row == () || !row.branch => state else => tree_state_with_branch_open(state, row.id, !row.open)
}

/// Open the selected branch; on an open branch or a leaf, move into it.
share fn tree_expand(state, roots) = {
    let row = tree_selected(state, roots)
    if row == () => state
    else if row.branch && !row.open => tree_state_with_branch_open(state, row.id, true)
    else if row.branch => tree_move(state, roots, 1)
    else => state
}

/// Close the selected branch; on a closed branch or a leaf, go to the parent.
share fn tree_collapse(state, roots) = {
    let rows = tree_rows(roots, state)
    let at = state.at ?? 0
    if at < 0 || at >= len(rows) => return state
    let row = rows[at]
    if row.branch && row.open => return tree_state_with_branch_open(state, row.id, false)
    let depth = row.depth
    let mut i = at - 1
    while i >= 0 {
        if rows[i].depth < depth => return map_set(state, "at", i)
        i = i - 1
    }
    state
}
