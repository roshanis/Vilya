"""The dashboard's numbers (daily scores, trends, baselines, battery) from ring.db, as one dict.

This is part of the reference copy (AGENTS.md): the iPhone app's Today and Trends numbers are checked
value for value against build_data and day_baseline (tools/make_dashboard_golden.py,
tools/make_scores_golden.py). The old dashboard.html page was removed with the other Mac-only extras.
"""
import math
from datetime import date, datetime, time, timedelta
from functools import cache
from pathlib import Path

import battery_stats
import body_drift
import scores
import store

HERE = Path(__file__).resolve().parent.parent

BASELINE_DAYS = 14  # the window scores.baseline uses for temperature and activity balance, and for
                    # HRV and resting HR while their normal range is learning
BASELINE_KEYS = ("resting_hr", "hrv_night", "temp_night", "spo2_night", "stress_day")


def day_baseline(metrics_for, d: date) -> dict:
    """Per metric: mean, population SD and number of days with a value over the
    BASELINE_DAYS calendar days before d, or None when fewer than
    scores.MIN_BASELINE_NIGHTS of those days have a value."""
    hist = [metrics_for(d - timedelta(days=i)) for i in range(1, BASELINE_DAYS + 1)]
    out = {}
    for k in BASELINE_KEYS:
        xs = [h[k] for h in hist if h.get(k) is not None]
        if k in ("resting_hr", "hrv_night", "temp_night"):
            xs = [v for v in xs if scores.body_value(v) is not None]
        if len(xs) < scores.MIN_BASELINE_NIGHTS:
            out[k] = None
            continue
        m = sum(xs) / len(xs)
        # (x - m) * (x - m) and math.sqrt, never ** or pow(): IEEE 754 rounds * and sqrt correctly on
        # every platform, while the C library's pow() is allowed to be off in the last bit (Apple's is),
        # and the phone's golden files must not depend on the machine that made them.
        out[k] = {"m": m, "sd": math.sqrt(sum((x - m) * (x - m) for x in xs) / len(xs)), "n": len(xs)}
    return out


def _intraday(db, d: date) -> dict:
    """Series for the selected day, including the night before (18:00 prev day)."""
    t0 = datetime.combine(d, time()) - timedelta(hours=6)
    t1 = datetime.combine(d, time()) + timedelta(days=1)
    pts = lambda k: [[t.isoformat(timespec="minutes"), v] for t, v in store.series(db, k, t0, t1)]  # noqa: E731
    hourly = [0] * 24
    day0 = datetime.combine(d, time())
    have_steps = False
    for t, v in store.series(db, "steps", day0, t1):
        hourly[t.hour] += int(v)
        have_steps = True
    kc = [v for _, v in store.series(db, "calories", day0, t1)]
    return {"hr": pts("hr"), "hrv": pts("hrv"), "spo2": pts("spo2"), "stress": pts("stress"),
            "temp": pts("temp"), "steps_hourly": hourly if have_steps else None,
            "kcal": scores.kcal(sum(kc)) if kc else None}


def _note_body_signals(db, d: date, metrics_for=None) -> bool:
    """The morning note's body rule for wake day d (note_facts), which caps Readiness's first
    sentence (docs/SCORES.md D9). A broken note module must not stop the build: then no cap."""
    try:
        import note_facts  # imported here, as in build_data's note section
        return note_facts.compute(db, d, metrics_for=metrics_for)["facts"]["body_signals"] is True
    except Exception:
        return False


def _ease_off(db, d: date, metrics_for) -> bool:
    """Whether Readiness's first sentence is capped (never "Good to go."): the morning note's body rule,
    or the early-warning nudge for the same day, which also says take it easy (promise S12)."""
    return _note_body_signals(db, d, metrics_for) or body_drift.compute(d, metrics_for) is not None


def _stored_values(note: dict):
    """The values the morning step stored with a note, or None when that part of the row is not the
    table the step writes. The note then counts as written from other data; it is never dropped."""
    record = note["note_values"]
    return record.get("values") if isinstance(record, dict) else None


def build_data(db, today: date, days: int = 30, link_csv: bool = True, now: datetime | None = None) -> dict:
    """Everything the dashboard shows, as one dict (the phone's Today and Trends are checked against it)."""
    # the battery section and the "Last sync" time show what was known at this moment
    fixed_day = now is not None  # a page for a set day (--today or --demo), not this morning's page
    now = now or datetime.now()
    out = []
    metrics_for = cache(lambda x: store.day_metrics(db, x))
    for i in range(days - 1, -1, -1):
        d = today - timedelta(days=i)
        r = scores.daily(metrics_for, d)
        steps = r["metrics"].get("steps")
        has = ((steps is not None and steps >= 0)
               or any(v not in (None, 0) for k, v in r["metrics"].items() if k not in ("date", "steps"))
               or r["hypnogram"])
        if not (has or i == 0):
            continue
        sl = metrics_for(d)["sleep"]
        totals = {}
        for _, stg, m in (sl or {}).get("stages", []):
            if m is None or m <= 0:  # S3: a stage of 0 or below is left out, as in the scores
                continue
            totals[stg] = totals.get(stg, 0) + m
        ins = scores.insights({**r, "sleep_raw": sl}, body_signals=_ease_off(db, d, metrics_for))
        rg = r["readiness"].get("ranges") or {}
        out.append({"date": r["date"], "metrics": r["metrics"], "sleep": r["sleep"],
                    "readiness": r["readiness"], "activity": r["activity"], "insights": ins,
                    "range_text": {k: scores.range_text(k, rg.get(k)) for k in ("hrv", "resting_hr")},
                    "baseline": day_baseline(metrics_for, d),
                    "hypnogram": r["hypnogram"], "stage_totals": totals,
                    "sleep_window": [sl["start"].isoformat(timespec="minutes"),
                                     sl["end"].isoformat(timespec="minutes")] if sl else None,
                    "intraday": _intraday(db, d)})
    row = db.execute("SELECT synced_at, battery FROM sync_runs WHERE COALESCE(status,'ok')='ok' "
                     "AND synced_at <= ? ORDER BY synced_at DESC LIMIT 1",
                     (now.isoformat(timespec="minutes"),)).fetchone()
    since = datetime.combine(today - timedelta(days=days), time())
    all_hist = [h for h in store.battery_history(db) if h[0] <= now]
    hist = [h for h in all_hist if h[0] >= since]
    if hist:  # battery_log (with charging flag); one point per minute: its last reading in (ts, source) order
        by_ts = {}
        for t, pct, _chg, _src in hist:
            if pct is not None:
                by_ts[t.isoformat(timespec="minutes")] = pct
        battery = [[t, float(p)] for t, p in sorted(by_ts.items())]
    else:  # pre-battery_log databases
        battery = [[t.isoformat(timespec="minutes"), v] for t, v in store.series(
            db, "battery", since, datetime.combine(today + timedelta(days=1), time())) if t <= now]
    if link_csv:
        store.import_link_csv(db)
    readings = [(t, p, c) for t, p, c, _src in all_hist]
    proj = battery_stats.projection(readings, now)
    link = battery_stats.link_hours_per_day([x for x in store.link_samples(db, since) if x[0] <= now])
    known_hist = [h[1] for h in hist if h[1] is not None]
    last_bat = known_hist[-1] if known_hist else (row[1] if row else None)
    data = {"days": out, "battery": battery,
            "battery_proj": proj,
            "battery_label": battery_stats.level_label(last_bat),
            "battery_rates": [[t.isoformat(timespec="minutes"), r] for t, r in battery_stats.drain_rates(readings)
                              if t >= since],
            "link_hours": [[d.isoformat(), h] for d, h in sorted(link.items())],
            "last_sync": row[0].replace("T", " ") if row else None,
            "last_battery": last_bat}
    try:
        note = store.note_for_day(db, today)
        reasons = {}
        try:
            # imported here so a broken note module cannot stop the build, nor take a stored note off the page
            import note_facts
            reasons = note_facts.REASON_TEXT
            b = note_facts.compute(db, today, metrics_for=metrics_for)
            fresh_plain, fresh_fixed = note_facts.plain_text(b), note_facts.fixed_sentence(b)
        except Exception:
            if note is None:
                raise
            b = None   # show the stored row as it is
        newer = False
        if note is None:  # no stored row yet: the plain note, worked out now, nothing sent
            note = {"day": today.isoformat(), "source": "plain", "plain": fresh_plain,
                    "fixed": fresh_fixed, "ai_text": None, "reason": "none",
                    "sent": None, "sent_instructions": None, "sent_at": None}
        elif b is not None and (note["facts"] != b["facts"] or _stored_values(note) != b["values"]):
            if note["source"] == "plain" and note["sent"] is None:
                # nothing was sent: show the facts as they are now. A reason that described the
                # morning's data no longer fits, so it is replaced.
                note = {**note, "plain": fresh_plain, "fixed": fresh_fixed}
                if note["reason"] in ("nothing_to_send", "body_signals"):
                    note["reason"] = "recomputed"
            else:
                # Claude's words, or the phrases that were sent, stay as they were, and so does the last
                # sentence stored with them, which describes what those words were made from; say the
                # data changed since
                newer = True
        elif b is not None and note.get("fixed") != fresh_fixed:
            # The facts and values are the morning's, so the stored words still hold, whoever wrote them
            # and whether or not phrases were sent. Only the last sentence under the note counts nights
            # (the bundle's "local" part, which is never sent), and older nights can arrive later: it
            # follows them. Nothing is stored here, and today.json takes the note's text only.
            note = {**note, "fixed": fresh_fixed}
        data["note"] = {"day": note["day"], "source": note["source"],
                        "text": note["ai_text"] if note["source"] == "ai" else note["plain"],
                        "plain": note["plain"], "fixed": note["fixed"], "reason": note["reason"],
                        "reason_text": reasons.get(note["reason"], ""),
                        "sent": note["sent"], "sent_at": note["sent_at"],
                        "instructions": note["sent_instructions"], "newer": newer,
                        "fixed_day": fixed_day}
    except Exception:  # the morning note must never stop the dashboard build
        data["note"] = None
    data["generated_at"] = now.isoformat(timespec="minutes")
    data["today"] = today.isoformat()
    return data


# ------------------------------------------------------------------ today.json for the iPhone app
# The shape of the small summary the iPhone app can read (docs/IPHONE.md). The Mac no longer writes it;
# tools/make_today_fixture.py keeps the app's fixture in step with this function.
TODAY_SCHEMA = 1
TODAY_DAYS = 7


def today_payload(data: dict) -> dict:
    """The last TODAY_DAYS calendar days of scores and reasons (days without data are left out),
    this morning's note, the last sync and battery. No raw series, no ring name or address, no paths."""
    cutoff = (date.fromisoformat(data["today"]) - timedelta(days=TODAY_DAYS - 1)).isoformat()
    days = []
    for d in data["days"]:
        if str(d["date"]) < cutoff:
            continue
        totals = d.get("stage_totals") or {}
        asleep = sum(totals.get(k, 0) for k in ("light", "deep", "rem")) if totals else None
        days.append({
            "date": d["date"] if isinstance(d["date"], str) else d["date"].isoformat(),
            "sleep": d["sleep"]["score"], "readiness": d["readiness"]["score"],
            "activity": d["activity"]["score"],
            "calibrating": bool(d["readiness"].get("calibrating")),
            "steps": d["metrics"].get("steps"), "asleep_minutes": asleep or None,
            "sleep_window": d.get("sleep_window"),
            "insights": {k: d["insights"].get(k) for k in ("sleep", "readiness", "activity")}})
    note = data.get("note")
    out_note = None
    if note and note.get("text") and note.get("day") == data["today"] and not note.get("fixed_day"):
        out_note = {"day": note["day"], "text": note["text"],
                    "author": "claude" if note.get("source") == "ai" else "plain",
                    "newer_data": bool(note.get("newer"))}
    pct = data.get("last_battery")
    return {"schema": TODAY_SCHEMA, "kind": "ring-diary-today",
            "generated_at": data["generated_at"], "day": data["today"],
            "last_sync": data.get("last_sync"),
            "battery": {"percent": None if pct is None else int(pct),
                        "label": battery_stats.level_label(None if pct is None else int(pct))},
            "note": out_note, "days": days}
