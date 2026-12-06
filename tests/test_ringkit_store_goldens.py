"""RingKit's store and ingest goldens (ios/RingKit/Tests/Golden) still match store.py and ingest.py.

If store.py's schema or rules, or ingest.py's routing or replay, change on purpose, regenerate with
tools/make_schema_golden.py, tools/make_store_golden.py and tools/make_reparse_golden.py, and the
Swift tests then show what RingStore and RingIngest must change too.
"""
import importlib.util
import json
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent


def _tool(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "tools" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_schema_golden_is_current():
    tool = _tool("make_schema_golden")
    stored = json.loads(tool.OUT.read_text())
    assert tool.comparable(stored) == tool.comparable(tool.build())


def test_reparse_golden_is_current():
    tool = _tool("make_reparse_golden")
    assert tool.OUT.read_text() == tool.render(tool.build())


# day_metrics averages with sum(), whose float result changed in Python 3.12 (the Mac's version), and
# the golden has a night where that shows.
@pytest.mark.skipif(sys.version_info < (3, 12), reason="sum() of floats changed in Python 3.12")
def test_store_golden_is_current():
    tool = _tool("make_store_golden")
    assert tool.OUT.read_text() == tool.render(tool.build())


def test_reparse_golden_leaves_ingest_untouched():
    import ingest
    import parsers
    _tool("make_reparse_golden").build()
    assert ingest.P is parsers
    assert ingest.ingest.__module__ == "ingest"


def test_goldens_hold_no_identifiers():
    import re
    # Built from pieces, so that this file itself holds none of the strings it looks for.
    ring_name, home = "R09" + "_[0-9a-f]{4}", "/Us" + "ers/"
    pattern = re.compile(r"(?i)([0-9a-f]{2}:){5}[0-9a-f]{2}|" + ring_name + "|" + home
                         + r"|@[a-z0-9-]+\.[a-z]{2,}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
    for path in sorted((ROOT / "ios" / "RingKit" / "Tests" / "Golden").glob("*.json")):
        found = pattern.search(path.read_text())
        assert found is None, f"{path.name}: {found.group(0)!r}"
