"""RingSync.app holds the Bluetooth grant. Rebuilding or re-signing it changes its
code hash and can silently drop that grant, so it is frozen: this test fails if
the installed app's CDHash differs from the recorded one (skipped where the app
isn't installed, e.g. CI)."""
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "RingSync.app"


@pytest.mark.skipif(not APP.exists() or not (ROOT / "ringsync.cdhash").exists() or not shutil.which("codesign"),
                    reason="RingSync.app or its recorded ringsync.cdhash (written by autosync_install.sh) not here")
def test_ringsync_app_not_rebuilt():
    out = subprocess.run(["codesign", "-dvvv", str(APP)], capture_output=True, text=True).stderr
    cdhash = next((line.split("=", 1)[1] for line in out.splitlines() if line.startswith("CDHash=")), None)
    assert cdhash == (ROOT / "ringsync.cdhash").read_text().strip(), \
        "RingSync.app was rebuilt/re-signed: Bluetooth permission may be lost (see autosync_install.sh)"
