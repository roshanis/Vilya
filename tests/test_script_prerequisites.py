"""Shell scripts under scripts/ declare zsh cleanly."""
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent.parent
SCRIPTS = sorted((HERE / "scripts").glob("*.sh"))


@pytest.mark.parametrize("script", SCRIPTS, ids=lambda p: p.name)
def test_every_script_restarts_itself_with_zsh(script):
    lines = script.read_text().splitlines()
    assert lines[0] == "#!/bin/zsh"
    assert 'exec /bin/zsh "$0" "$@"' in lines[2]
