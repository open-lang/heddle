#!/usr/bin/env bash
# verify — the package's whole net in one command, one table at the end:
# the checker, the suite, the bench under its targets, and the tools run
# against the examples.
#
#   tools/verify.sh            # everything
#   tools/verify.sh --quick    # the checker and the suite
#
# Runs from the package root. Exit 1 when any step failed.
set -u
cd "$(dirname "$0")/.."
quick=0; [ "${1:-}" = "--quick" ] && quick=1
mkdir -p .build
rows=()
ok_all=0
step() {  # name, command…
  local name="$1"; shift
  local log=".build/verify-$(echo "$name" | tr ' /' '__').log"
  local t0=$(date +%s)
  if "$@" > "$log" 2>&1; then
    rows+=("$(printf '%-34s %8s  %4ss' "$name" ok $(( $(date +%s) - t0 )))")
  else
    rows+=("$(printf '%-34s %8s  %4ss' "$name" FAIL $(( $(date +%s) - t0 )))"); ok_all=1
    echo "  FAIL $name — $log"
    # the log's tail where the run is read (CI keeps no .build/)
    tail -n 40 "$log" | sed 's/^/    | /'
  fi
}

step "check" olang check .
step "check: tiers (lib hot paths)" sh -c '! olang check --tier lib/text.ol lib/render_cells.ol lib/vt.ol 2>&1 | grep -q "stays on the tree-walker"'
step "suite" olang test
if [ "$quick" = "0" ]; then
  step "bench (targets enforced)" env HEDDLE_BENCH_MAX=1 HEDDLE_BENCH_SLACK="${HEDDLE_BENCH_SLACK:-1.0}" olang tools/bench.ol 7
  step "keys: every example" sh -c 'for e in counter picker board files; do olang tools/heddle.ol keys --program examples.$e.app || exit 1; done'
  step "sweep: every example" sh -c 'for e in counter picker board files; do olang tools/heddle.ol sweep --program examples.$e.app || exit 1; done'
  step "plain: the picker refuses in a pipe" sh -c 'out=$(olang examples/picker/main.ol); code=$?; [ $code -eq 2 ] && echo "$out" | grep -q -- "--pick" && ! echo "$out" | grep -q "$(printf "\033")"'
  step "plain: the picker takes --pick" sh -c '[ "$(olang examples/picker/main.ol --pick fig | tail -1)" = "fig" ]'
  step "tty: the examples in a real pty" python3 tools/pty_check.py
fi

echo
printf '%-34s %8s  %5s\n' step result time
for r in "${rows[@]}"; do echo "$r"; done
exit $ok_all
