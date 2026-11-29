#!/data/data/com.termux/files/usr/bin/bash
# Run ONE flutter test file (or several, sequentially) and always end with a
# clear result line, so the caller knows exactly when it finished.
# Usage: tool/run_test.sh test/foo_test.dart [test/bar_test.dart ...]
# Env:   T=seconds per file (default 540)
unset -f find grep rg 2>/dev/null
cd "$(dirname "$0")/.." || exit 2
T="${T:-540}"
overall=0
for f in "$@"; do
  out="$(mktemp)"
  timeout "$T" flutter test "$f" >"$out" 2>&1
  code=$?
  summary="$(/data/data/com.termux/files/usr/bin/grep -E '^[0-9:]+ \+[0-9]+.*(All tests passed|Some tests failed)' "$out" | tail -1)"
  [ $code -eq 124 ] && summary="TIMEOUT after ${T}s"
  [ -z "$summary" ] && summary="NO RESULT LINE (compile error?)"
  echo "RESULT $f :: $summary (exit $code)"
  if [ $code -ne 0 ]; then
    overall=1
    /data/data/com.termux/files/usr/bin/grep -E 'Expected|Actual|Error:|\[E\]' -A3 "$out" | head -20
  fi
  rm -f "$out"
done
echo "ALL DONE (exit $overall)"
exit $overall
