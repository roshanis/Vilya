"""Write the synthetic today.json that the Swift tests read (ios/RingDiaryCore/Tests/.../Fixtures).

    .venv/bin/python tools/make_today_fixture.py

Synthetic demo data only (demo_data.py, seed 7), never a real ring. tests/test_today_json.py
fails when this file no longer matches what build_dashboard.py writes, so the iPhone app and
the Mac cannot drift apart unnoticed.
"""
import json
import sys
import tempfile
from datetime import date, datetime, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "reference"))

import build_dashboard as B  # noqa: E402
import demo_data  # noqa: E402
import store  # noqa: E402

FIXTURE = ROOT / "ios" / "RingDiaryCore" / "Tests" / "RingDiaryCoreTests" / "Fixtures" / "today-demo.json"
DAY = date(2026, 11, 13)


def fixture_text() -> str:
    with tempfile.TemporaryDirectory() as d:
        demo_data.build(Path(d) / "demo.db", today=DAY)
        db = store.connect(str(Path(d) / "demo.db"))
        data = B.build_data(db, DAY, link_csv=False, now=datetime.combine(DAY, time(9)))
        db.close()
    return json.dumps(B.today_payload(data), indent=1, default=str) + "\n"


if __name__ == "__main__":
    FIXTURE.write_text(fixture_text())
    print(f"wrote {FIXTURE.relative_to(ROOT)}")
