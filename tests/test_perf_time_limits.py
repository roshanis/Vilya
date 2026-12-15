# SPDX-License-Identifier: MIT
"""The 3-year performance test must not fail a build on a slow shared runner.

Its time limits are enforced only with RAAVU_PERF_STRICT=1; the row counts, query plans and backup size
are always checked. This file checks the Swift test and docs/ARCHITECTURE.md agree on that.
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TEST = ROOT / "ios" / "RingKit" / "Tests" / "RingKitTests" / "ThreeYearPerformanceTests.swift"


def test_no_time_is_asserted_outside_the_switch():
    text = TEST.read_text(encoding="utf-8")
    helper = text[text.index("private func assertFast("):]
    helper = helper[:helper.index("\n    }\n") + 1]
    assert "guard Self.timeLimitsEnforced() else" in helper
    rest = text.replace(helper, "")
    # Every remaining direct assertion is about a size or a count, never about seconds.
    for call in re.findall(r"XCTAssertLessThan\(([^,]+),", rest):
        assert not re.search(r"seconds|t90|t365|elapsed", call), call
    assert text.count("assertFast(") >= 6  # the helper and its five uses


def test_the_switch_is_the_documented_one():
    text = TEST.read_text(encoding="utf-8")
    assert 'environment["RAAVU_PERF_STRICT"] == "1"' in text
    assert "func testTimeLimitsAreEnforcedOnlyWhenAskedFor()" in text
    doc = (ROOT / "docs" / "ARCHITECTURE.md").read_text(encoding="utf-8")
    assert "RAAVU_PERF_STRICT=1" in doc
    assert "printed, not asserted" in doc
    assert "RAAVU_PERF_STRICT=1 swift test --package-path ios/RingKit" in (ROOT / "README.md").read_text(encoding="utf-8")
