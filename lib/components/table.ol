//! table — sorting and selection for a `table_view`.
//!
//! Rows stay in the model; `table_sort` answers them ordered by one
//! column (numbers as numbers, text without regard to case, stable), and
//! `table_sort_next` cycles a column's sort as a header click would.

use lib.components.list { list_move }

// The two directions of a sort.
let ASCENDING = "asc"
let DESCENDING = "desc"

// A sort's fields: `(column, direction)`.
let SORT_COLUMN = 0
let SORT_DIRECTION = 1

fn table_sort_value(row, column_index, field) = {
    if typeof(row) == "List" || typeof(row) == "Tuple" => (if column_index < len(row) => row[column_index] else => ())
    else => map_get(row, field)
}

fn is_sortable_number(value) = typeof(value) == "Int" || typeof(value) == "Float"

/// `rows` ordered by column `column_index` (an index, or for rows that are maps,
/// read by `field`), `"asc"` or `"desc"`. Numbers compare as numbers and
/// sort before text; text compares without case; blanks sort last.
share fn table_sort(rows, column_index, dir = ASCENDING, field = ()) = {
    let mut numbers = []
    let mut texts = []
    let mut blanks = []
    for (i, row) in enumerate(rows) {
        let value = table_sort_value(row, column_index, field)
        if value == () || value == "" => { blanks = blanks + [i] }
        else if is_sortable_number(value) => { numbers = numbers + [(to_float(value), i)] }
        else => { texts = texts + [(str.to_lower(show(value)), i)] }
    }
    let ordered = map(col.sort_by(numbers, (p) => p[0]), (p) => p[1]) + map(col.sort_by(texts, (p) => p[0]), (p) => p[1])
    let row_indexes = if dir == DESCENDING => reverse(ordered) + blanks else => ordered + blanks
    map(row_indexes, (i) => rows[i])
}

/// The next sort for a click on column `col`: ascending on a new column,
/// then descending, then ascending again. `sort` is `(col, dir)` or `()`.
share fn table_sort_next(sort, column_index) = {
    if sort == () || sort[SORT_COLUMN] != column_index => (column_index, ASCENDING)
    else if sort[SORT_DIRECTION] == ASCENDING => (column_index, DESCENDING)
    else => (column_index, ASCENDING)
}

/// The selected row moved by `delta` (as `list_move`).
share fn table_move(at, count, delta) = list_move(at, count, delta)

/// The current column moved by `delta` among `column_count` (`"start"` and
/// `"end"` jump), clamped: a table's `col` in the model.
share fn table_col_move(column_index, column_count, delta) = list_move(column_index, column_count, delta)
