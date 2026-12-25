//! Heddle — a terminal UI framework for olang.
//!
//! A program is a map of pure functions and tables: `init(args) →
//! (model, effects)`, `update(model, msg) → (model, effects)`, `view(model)
//! → node`, an optional `subscriptions(model) → [sub]`, and a key table.
//! The runtime performs the effects (data), answers with messages, keeps
//! focus and scroll by node key, and renders the same semantic view
//! full-screen, inline under a command, as plain lines in a pipe or CI
//! log, or as a linear, announcing stream for a screen reader.
//!
//!     use heddle { run, box, text, list_view, list_move, key, quit, cmd }
//!
//!     let KEYS = [key(["j", "down"], "Next", "move:1"), key(["q"], "Quit", "quit")]
//!     fn init(args) = (#{ "items": ["a", "b"], "at": 0 }, [])
//!     fn update(m, msg) = match msg.tag {
//!         "move" => (map_set(m, "at", list_move(map_get(m, "at"), 2, msg.arg)), []),
//!         "quit" => (m, [quit()]),
//!         _ => (m, [])
//!     }
//!     fn view(m) = list_view("items", map_get(m, "items"), map_get(m, "at"))
//!     run(#{ "init": init, "update": update, "view": view, "keys": KEYS })
//!
//! The names, by what you are doing:
//!
//!   running      run, arms, program_of, choose_mode, detect_caps, keys_path,
//!                line_backend, headless_backend, headless_log
//!   the view     box, row, column, text, rich, spacer, list_view, table_view,
//!                tree_view, input, textarea, button, checkbox, radio, select,
//!                dialog, toast, status_line, log_view, progress, spinner,
//!                viewport, memo; reading one: role_of, key_of, prop, find_key,
//!                walk, label_of
//!   messages     msg, message_of, message_text
//!   effects      cmd, after, read_file, write_file, http, task, clipboard,
//!                editor, suspend, emit, focus, announce, quit, cancel, send,
//!                write_stream; subscriptions every, watch_file, stream
//!   keys         key, parse_chord, help_sections, palette_entries,
//!                fuzzy_score, fuzzy_filter, check_keys, remap, remap_file
//!   components   list_move, list_page, list_follow, list_filter; item_words,
//!                item_text; table_sort, table_sort_next, table_move,
//!                table_col_move, table_widths, table_hscroll, cell_spans;
//!                tree_state, tree_rows, tree_move,
//!                tree_toggle, tree_expand, tree_collapse, tree_selected;
//!                input_state, input_edit, textarea_edit, input_value, edit,
//!                selected_text; select_move; log_append, log_feed,
//!                log_state; toast_add, toast_expire, toast_nodes; fraction,
//!                eta_ms, duration_text; viewport_scroll, viewport_page;
//!                spinner_frame; form_state, form_view, form_update,
//!                form_submit, form_values, form_errors; confirm_dialog,
//!                alert_dialog; help_view; palette_view
//!   text         text_width, cell_width, truncate, wrap, sanitize,
//!                expand_tabs, pad_right, slice_cols
//!   theme        theme, DEFAULT_THEME, check_contrast, contrast
//!   layout       layout, measure, focus_order, placement
//!
//! Testing lives in `heddle.test` (lib/test.ol and friends through
//! test.ol): drive, press, type, paste, click, resize, advance, settle,
//! stream_line, stream_end, stream_writes, snapshot, fuzz, sweep, replay.
//!
//! The docs: README.md, docs/guide.md, docs/testing.md,
//! docs/accessibility.md; SPEC.md is the design.

share use lib.run { run, keys_path }
share use lib.engine { arms, program_of, mouse_only, auto_mode }
share use lib.backend { line_backend, tty_backend, default_backend, tty_event, headless_backend, headless_log, detect_caps, choose_mode, color_depth, unicode_ok, program_args }
share use lib.view { box, row, column, text, rich, made_with, spacer, list_view, table_view, tree_view, input, textarea, button, checkbox, radio, select, dialog, toast, status_line, log_view, progress, spinner, viewport, memo,
    role_of, key_of, prop, prop_or, find_key, walk, keys_in, label_of, FOCUSABLE_ROLES }
share use lib.message { msg, message_of, message_text }
share use lib.effects { cmd, after, read_file, write_file, http, task, clipboard, editor, suspend, emit, focus, announce, quit, cancel, send, every, watch_file, stream, write_stream }
share use lib.keys { key, parse_chord, chord_of, help_sections, palette_entries, fuzzy_score, fuzzy_filter, check_keys, remap, remap_file, BUILTIN_KEYS }
share use lib.components.list { list_move, list_page, list_follow, list_filter, list_selected }
share use lib.components.table { table_sort, table_sort_next, table_move, table_col_move }
share use lib.components.tree { tree_state, tree_rows, tree_move, tree_toggle, tree_expand, tree_collapse, tree_selected }
share use lib.components.input { input_state, input_edit, textarea_edit, input_value, edit, selected_text, edit_op_of }
share use lib.components.select { select_move, select_value }
share use lib.components.log { log_append, log_feed, log_state, log_push, log_count, log_line, log_lines, log_tail }
share use lib.components.toast { toast_add, toast_expire, toast_nodes }
share use lib.components.progress { fraction, eta_ms, duration_text }
share use lib.components.viewport { viewport_scroll, viewport_page }
share use lib.components.spinner { spinner_frame, SPINNER_FRAMES }
share use lib.components.form { form_state, form_view, form_update, form_submit, form_values, form_errors }
share use lib.components.dialog { confirm_dialog, alert_dialog }
share use lib.components.help { help_view }
share use lib.components.palette { palette_view, palette_state }
share use lib.text { text_width, cell_width, truncate, wrap, sanitize, expand_tabs, pad_right, pad_left, slice_cols, ELLIPSIS }
share use lib.theme { theme, DEFAULT_THEME, TOKENS, check_contrast, contrast, CONTRAST_DEPTHS }
share use lib.layout { layout, measure, focus_order, placement }
share use lib.leaf { table_widths, table_hscroll, item_words, item_text, cell_spans }

/// The version of this package.
share let VERSION = "0.3.0"
