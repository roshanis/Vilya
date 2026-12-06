"""Run the parsers against stored vectors: tests/vectors (synthetic, published)
and tests/vectors-private (real captures, local only, git-ignored)."""
import json
from datetime import datetime
from pathlib import Path

import pytest

import parsers as P

HERE = Path(__file__).parent


def dec(x):
    if isinstance(x, dict) and set(x) == {"hex"}:
        return bytes.fromhex(x["hex"])
    if isinstance(x, dict) and set(x) == {"dt"}:
        return datetime.fromisoformat(x["dt"])
    if isinstance(x, list):
        return [dec(v) for v in x]
    if isinstance(x, dict):
        return {k: dec(v) for k, v in x.items()}
    return x


def norm(x):
    """Tuples -> lists, bytes -> hex dicts, datetimes -> dt dicts, to compare with JSON."""
    if isinstance(x, (bytes, bytearray)):
        return {"hex": bytes(x).hex(" ")}
    if isinstance(x, datetime):
        return {"dt": x.isoformat(timespec="minutes")}
    if isinstance(x, (list, tuple)):
        return [norm(v) for v in x]
    if isinstance(x, dict):
        return {k: norm(v) for k, v in x.items()}
    return x


CALL = {
    "parse_steps": lambda a: P.parse_steps(a["packets"]),
    "parse_hr_log": lambda a: P.parse_hr_log(a["packets"], a["day"]),
    "parse_stress": lambda a: P.parse_stress(a["packets"], a["day"]),
    "parse_hrv": lambda a: P.parse_hrv(a["packets"], a["day"]),
    "reassemble_bigdata": lambda a: P.reassemble_bigdata(a["packets"]),
    "parse_spo2": lambda a: P.parse_spo2(a["frame"], a["now"]),
    "parse_temperature": lambda a: P.parse_temperature(a["frame"], a["now"]),
    "parse_sleep": lambda a: P.parse_sleep(a["frame"], a["now"]),
    "parse_pref": lambda a: P.parse_pref(a["packet"]),
}


def _cases():
    for d in ("vectors", "vectors-private"):
        for f in sorted((HERE / d).glob("*.json")):
            for v in json.loads(f.read_text()):
                yield pytest.param(f.stem, v, id=f"{d}/{v['name']}")


@pytest.mark.parametrize("func,vec", list(_cases()))
def test_vector(func, vec):
    args = dec(vec["args"])
    if "raises" in vec["expect"]:
        with pytest.raises(Exception) as e:
            CALL[func](args)
        assert type(e.value).__name__ == vec["expect"]["raises"]
    else:
        assert norm(CALL[func](args)) == vec["expect"]["result"]


def test_synthetic_vectors_exist():
    assert len(list((HERE / "vectors").glob("*.json"))) == len(CALL)
