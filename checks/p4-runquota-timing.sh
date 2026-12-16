#!/usr/bin/env bash
# CEBP Pilot 4 check: runquota's three timing-test files, idle and starved
# (`taskset -c 0`), printing each starved run's reasoned skips.
set -u
just build >/dev/null 2>&1 || { echo "BUILD-FAIL"; exit 1; }
FILES="t_finish_totals_and_profiles t_ambient_load_attribution t_host_load_reading_invariants"
rc=0
for f in $FILES; do
  if RUNQUOTA_TEST_FILTER=$f just test > ~/.cebp/idle-$f.log 2>&1; then echo "IDLE-PASS $f"; else echo "IDLE-FAIL $f"; rc=1; fi
done
for f in $FILES; do
  if RUNQUOTA_TEST_FILTER=$f taskset -c 0 just test > ~/.cebp/starved-$f.log 2>&1; then echo "STARVED-PASS $f"; else echo "STARVED-FAIL $f"; fi
  grep -h -E "SKIPPED:|\[FAILED\]|Check failed" ~/.cebp/starved-$f.log | head -8
done
exit $rc
