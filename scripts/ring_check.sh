#!/bin/zsh
# One-shot ring check, a development diagnostic. Run from Terminal.app (an app
# that holds the macOS Bluetooth permission). First run: macOS asks once for
# Bluetooth and once for Input Monitoring for Terminal; allow both, then rerun.
#   ./scripts/ring_check.sh            # 60 s gesture window
#   ./scripts/ring_check.sh 120        # longer window
# What it does: set the ring's clock, read the logging settings (it does not
# change them), read info/battery/HR/steps, then log ring BLE packets AND Mac
# input events during the window.
[[ "${0:A:h:t}" == "scripts" ]] && cd "${0:A:h:h}" || cd "${0:A:h}"
OUT="ring-check-$(date +%Y%m%d-%H%M%S).txt"
{
  echo "== macOS Bluetooth view of the ring =="
  system_profiler SPBluetoothDataType 2>/dev/null | grep -E -A5 "R0[0-9]_|R1[0-9]_"
  echo; echo "== ring =="
  PYTHONUNBUFFERED=1 .venv/bin/python mac/read_connected.py --set-time --listen-input --seconds "${1:-60}"
} 2>&1 | grep --line-buffered -vE '^Details:|Did not expect this packet' | tee "$OUT"
echo "saved $OUT"
