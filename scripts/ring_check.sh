#!/bin/zsh
# Needs zsh (every Mac has /bin/zsh). Started with sh or bash by mistake: run again with zsh.
[ -n "$ZSH_VERSION" ] || { [ -x /bin/zsh ] && exec /bin/zsh "$0" "$@"; echo "This script needs zsh, which comes with macOS (/bin/zsh)." >&2; exit 1; }
# One-shot ring check, a development diagnostic. Run from Terminal.app (an app
# that holds the macOS Bluetooth permission). First run: macOS asks once for
# Bluetooth and once for Input Monitoring for Terminal; allow both, then rerun.
#   ./scripts/ring_check.sh            # 60 s gesture window
#   ./scripts/ring_check.sh 120        # longer window
# What it does: read the logging settings (it does not change them), read
# info/battery/HR/steps, then log ring BLE packets AND Mac input events during
# the window. It does not set the ring's clock: setting it before the history is
# read can make the ring drop the day's activity (the sync sets it, last).
[[ "${0:A:h:t}" == "scripts" ]] && cd "${0:A:h:h}" || cd "${0:A:h}"
if [[ ! -x .venv/bin/python ]]; then
  echo "Set up first: the .venv folder is missing in $PWD. Run: python3 -m venv .venv && .venv/bin/pip install -r requirements.txt"
  exit 1
fi
# Mac input events need two extra packages (requirements-diagnostics.txt) and the Input Monitoring
# permission. Without the packages the check still runs, without the Mac input events.
INPUT=(--listen-input)
if ! .venv/bin/python -c "import hid, Quartz" >/dev/null 2>&1; then
  INPUT=()
  echo "Mac input events are left out: two extra packages are missing. To add them: .venv/bin/pip install -r requirements-diagnostics.txt"
fi
OUT="ring-check-$(date +%Y%m%d-%H%M%S).txt"
{
  echo "== macOS Bluetooth view of the ring =="
  system_profiler SPBluetoothDataType 2>/dev/null | grep -E -A5 "R0[0-9]_|R1[0-9]_"
  echo; echo "== ring =="
  PYTHONUNBUFFERED=1 .venv/bin/python mac/read_connected.py "${INPUT[@]}" --seconds "${1:-60}"
} 2>&1 | grep --line-buffered -vE '^Details:|Did not expect this packet' | tee "$OUT"
echo "saved $OUT"
