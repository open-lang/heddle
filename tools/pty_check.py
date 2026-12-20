#!/usr/bin/env python3
"""pty_check — the examples in a real pseudo-terminal, on the tty backend.

    python3 tools/pty_check.py            (from the repository root)

Each scenario runs an example under a pty of 100x30, sends keys, reads
what it drew, and checks that the terminal was given back: the alternate
screen left (or never taken, inline), the cursor shown, and the pty's
line discipline back to cooked (ICANON and ECHO on) — after a quit, a
SIGTERM, and a raise. Exit 1 on any failure.
"""
import fcntl, os, pty, select, signal, struct, sys, termios, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
results = []


def spawn(argv, cols=100, rows=30, env_extra=None):
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(ROOT)
        env = dict(os.environ, TERM="xterm-256color", **(env_extra or {}))
        os.execvpe(argv[0], argv, env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    return pid, fd


def read_for(fd, seconds):
    out = b""
    end = time.time() + seconds
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                chunk = os.read(fd, 65536)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
    return out


def cooked(fd):
    try:
        attrs = termios.tcgetattr(fd)
    except termios.error:
        return None
    lflag = attrs[3]
    return bool(lflag & termios.ICANON) and bool(lflag & termios.ECHO)


def wait(pid, seconds=5):
    end = time.time() + seconds
    while time.time() < end:
        done, status = os.waitpid(pid, os.WNOHANG)
        if done:
            return status
        time.sleep(0.05)
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    return None


def check(name, ok, detail=""):
    results.append(ok)
    print(("  ok   " if ok else "  FAIL ") + name + (("  — " + detail) if detail else ""))


def scenario(name, argv, keys, ending, expect_text, alt=True, env_extra=None, screen=None):
    # the final screen as Heddle painted it, read back from a recording
    rec = os.path.join(ROOT, ".build", "pty-check.hdl")
    os.makedirs(os.path.dirname(rec), exist_ok=True)
    if os.path.exists(rec):
        os.remove(rec)
    pid, fd = spawn(argv, env_extra=dict(env_extra or {}, HEDDLE_RECORD=rec))
    seen = read_for(fd, 4.0)
    raw_while_running = cooked(fd) is False
    for k in keys:
        os.write(fd, k)
        seen += read_for(fd, 0.4)
    if ending == "term":
        os.kill(pid, signal.SIGTERM)
    elif ending is not None:
        os.write(fd, ending)
    seen += read_for(fd, 1.5)
    status = wait(pid)
    tail = seen[-400:]
    back = cooked(fd)
    text = seen.decode("utf-8", "replace")
    drew = all(t in text for t in expect_text)
    if screen is not None:
        final = ""
        if os.path.exists(rec):
            import json
            for line in open(rec, encoding="utf-8"):
                row = json.loads(line)
                if "end" in row:
                    final = row.get("screen") or ""
        drew = drew and screen in final
    left_alt = (b"\x1b[?1049l" in seen) if alt else (b"\x1b[?1049h" not in seen)
    shown = seen.rfind(b"\x1b[?25h") >= max(seen.rfind(b"\x1b[?25l"), 0)
    check(name, raw_while_running and drew and left_alt and shown and back is not False and status is not None,
          f"raw while running {raw_while_running}, drew {drew}, screen given back {left_alt}, cursor shown {shown}, cooked after {back}, exit {status}")
    os.close(fd)
    return text


print("pty_check — the tty backend in a real pseudo-terminal")
scenario("counter: + + - then q (full screen)", ["olang", "examples/counter/main.ol", "--heddle-mode", "fullscreen"],
         [b"+", b"+", b"-"], b"q", [], screen="Count: 1")
scenario("counter: SIGTERM gives the terminal back", ["olang", "examples/counter/main.ol", "--heddle-mode", "fullscreen"],
         [b"+"], "term", ["1"])
scenario("files: j j, the help overlay, esc, then q", ["olang", "examples/files/main.ol", "."],
         [b"j", b"j", b"?", b"\x1b"], b"q", ["examples"])
scenario("picker: inline, the alternate screen never taken", ["olang", "examples/picker/main.ol"],
         [b"j"], b"\x1b", [], alt=False)
scenario("board: a progress board, q", ["olang", "examples/board/main.ol"], [], b"q", [])
out = scenario("a raise in update: the terminal back first, then the error", ["olang", "tests/fixtures/pty/raises.ol"], [b"x"], None, ["press x to raise"])
restored_at = out.rfind("\x1b[?1049l")
error_at = out.find("stopped with an error")
check("the error is printed after the terminal is restored", restored_at >= 0 and error_at > restored_at, f"restore at {restored_at}, error at {error_at}")
failed = results.count(False)
print(f"{len(results) - failed} of {len(results)} ok")
sys.exit(1 if failed else 0)
