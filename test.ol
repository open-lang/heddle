//! heddle.test — the testing surface in one import:
//! `use heddle.test { drive, press, settle, snapshot, fuzz, sweep }`.
share use lib.test { drive, press, type, paste, click, right_click, hover, drag, wheel, resize, advance, settle, send, answer, finish,
    screen_text, cells, find, focused, node, model, lines, performed, emitted, runtime_of, exit_code, cursor, clock, bytes_written, result_lines,
    snapshot, boot_check, driver_of, stream_line, stream_end, stream_running, stream_writes }
share use lib.fuzz { fuzz, fuzz_report, fuzz_actions, fuzz_vocabulary, restore_problem }
share use lib.sweep { sweep, sweep_report, sweep_sizes, SWEEP_WIDTHS, SWEEP_HEIGHTS, SWEEP_DEPTHS }
share use lib.invariants { frame_invariants }
share use lib.replay { replay, replay_file, read_recording, verify_recording, replay_test_source }
