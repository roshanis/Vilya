"""Encapsulation guard for the RingSyncModel split across RingSyncModel*.swift.

When RingSyncModel.swift was split into focused extension files, members accessed across only one
file keep compiler-enforced `private` or `private(set)` (including `loggingPrefs`, whose sole
mutator `setLoggingPreferences(_:)` lives in `RingSyncModel.swift`), while cross-file members
widened to internal for extension access are guarded here: no Swift file outside
`RingSyncModel*.swift` may mutate (directly, via bindings, chained member/optional-chain/subscript
writes, mutating method calls, or `inout`) any formerly `private(set)` member or reach any
formerly `private` member (including `.link`, `.store`, and `.lastPhoneSnapshot`).
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_ROOT = ROOT / "ios" / "RingDiary"
APP_DIR = APP_ROOT / "RingDiary"

# Every `private(set)` property on RingSyncModel: readable by views, writable ONLY inside
# RingSyncModel*.swift.
FORMERLY_PRIVATE_SET = (
    "isFinding", "exclusiveLinkUse", "isImporting", "syncFraction", "syncStageLabel",
    "syncProblem", "candidates", "searched", "ringName", "pairedToThisPhone",
    "confirming", "lastSync", "stepsReadAt", "message", "importSummary",
    "restoreSummary", "phoneSummary", "phoneHasToday", "phoneHasData", "phoneDataVersion",
    "remindersOn", "weekReminderOn", "driftNoticeOn", "wakeMinute", "startedWithRing",
    "loggingSummary", "loggingIsOn", "loggingPrefs", "isDemo", "widgetMayShowOldScores",
    "nearbyRun", "nearbyMeter", "nearbyStartedAt", "lastNearbyEnd", "gestureTest",
)

# Every `private` property, method, and nested type on RingSyncModel that must remain unreachable
# outside RingSyncModel*.swift.
FORMERLY_PRIVATE_UNIQUE = (
    "syncNowAsked", "driftSending", "demoDatabase", "defaults", "pinStore", "router",
    "store", "link", "lastPhoneSnapshot", "started", "startTask",
    "syncTask", "armTimer", "reminderPlan", "weekPlan", "expiryPlan", "backgroundTaskID",
    "Key", "policy", "refreshPairing", "openStoreIfNeeded", "makeLink", "syncAsOnOpening",
    "resetDeviceSyncState", "runSync", "show", "backgroundTimeRanOut",
    "saveLog", "armIfDue", "scheduleBackgroundRefresh", "notificationsOff",
    "planReminders", "postDriftNoticeIfDue", "planWeekReminders",
    "planExpiryWarnings", "publishWidget", "endExclusiveUse",
    "nearbyTask", "nearbyBackgroundTaskID", "nearbySessionsKey", "aTestIsRunning",
    "nearbyBackgroundTimeRanOut", "endNearbyBackgroundTask", "nearbySessionsLeft",
    "countNearbySession", "storedNearbySessions", "nearbyToday",
    "gestureTask", "gestureBackgroundTaskID", "gestureBackgroundTimeRanOut",
    "endGestureBackgroundTask", "loadDemo",
)

# Formerly `private` names that also appear on unrelated types outside RingSyncModel
# (e.g. UIApplication.shared.endBackgroundTask, DailyTagsFile.log, DayPage.night,
# SummaryModel.appExpiryDate, PersonalExperiments.finish). Still forbidden on any RingSyncModel
# receiver (`ring.`, `RingSyncModel.`, `RingSyncModel.shared.`, `$ring.`).
FORMERLY_PRIVATE_SHARED_NAMES = (
    "endBackgroundTask", "log", "night", "appExpiryDate", "finish",
)

FORMERLY_PRIVATE_NAMES = FORMERLY_PRIVATE_UNIQUE + FORMERLY_PRIVATE_SHARED_NAMES

_COMMENT_OR_STRING = re.compile(r'/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\])*"', re.DOTALL)
# Zero or more chained member/optional-chain/forced-unwrap/subscript postfixes on a value property
# (Swift postfix `?`/`!` never has leading whitespace, avoiding false matches on ternary `a ? .b : .c`).
_CHAIN = r"(?:[?!]?\s*\.\s*\w+|[?!]?\[[^\[\]\n]*\])*"
_ASSIGN_OP = r"\s*(?<![!<>=])(?:[+\-*/%&|^]|<<|>>)?=(?!=)"
_MUTATING_CALL = (
    r"[?!]?\s*\.\s*"
    r"(?:toggle|take|append|remove\w*|sort|insert\w*|popLast|reverse|shuffle|swapAt|replaceSubrange)"
    r"\s*\("
)
_SYNC_RECEIVER = r"(?:\b(?:ring|syncModel|RingSyncModel(?:\.shared)?)|\$ring)"


def _strip(source: str) -> str:
    return _COMMENT_OR_STRING.sub('""', source)


def _find_violations(source: str) -> list[str]:
    code = _strip(source)
    hits: list[str] = []
    for name in FORMERLY_PRIVATE_SET:
        escaped = re.escape(name)
        if re.search(rf"\.\s*{escaped}\b{_CHAIN}(?:{_ASSIGN_OP}|{_MUTATING_CALL})", code):
            hits.append(f"mutates private(set) member .{name}")
        if re.search(rf"\$\w+(?:\.\w+)*\.{escaped}\b", code):
            hits.append(f"binds private(set) member .{name}")
        if re.search(rf"(?<!&)&(?!&|=)\s*[A-Za-z_]\w*{_CHAIN}[?!]?\s*\.\s*{escaped}\b", code):
            hits.append(f"passes private(set) member .{name} as inout")
    for name in FORMERLY_PRIVATE_UNIQUE:
        escaped = re.escape(name)
        if re.search(rf"\.\s*{escaped}\b", code):
            hits.append(f"accesses private member .{name}")
    for name in FORMERLY_PRIVATE_SHARED_NAMES:
        escaped = re.escape(name)
        if re.search(rf"{_SYNC_RECEIVER}\??\.\s*{escaped}\b", code):
            hits.append(f"accesses private RingSyncModel member .{name}")
    return hits


def test_encapsulation_checker_catches_external_mutations_and_private_access():
    bad_samples = [
        ("ring.exclusiveLinkUse = true", "mutates private(set) member .exclusiveLinkUse"),
        ("ring.lastSync = nil", "mutates private(set) member .lastSync"),
        ("ring.lastSync?.battery = 50", "mutates private(set) member .lastSync"),
        ("ring.loggingPrefs = .standard", "mutates private(set) member .loggingPrefs"),
        ("ring.loggingPrefs.hrIntervalMinutes = 10", "mutates private(set) member .loggingPrefs"),
        ("ring.loggingPrefs.stressEnabled.toggle()", "mutates private(set) member .loggingPrefs"),
        ("ring.nearbyMeter.take(reading)", "mutates private(set) member .nearbyMeter"),
        ("ring.candidates.append(c)", "mutates private(set) member .candidates"),
        ("ring.candidates.insert(c, at: 0)", "mutates private(set) member .candidates"),
        ("ring.candidates.remove(at: 0)", "mutates private(set) member .candidates"),
        ("ring.candidates.removeAll()", "mutates private(set) member .candidates"),
        ("ring.candidates.sort(by: { $0.name < $1.name })", "mutates private(set) member .candidates"),
        ("ring.candidates[0] = x", "mutates private(set) member .candidates"),
        ("ring.importSummary?.lines[0] = \"x\"", "mutates private(set) member .importSummary"),
        ("pass(&ring.nearbyMeter)", "passes private(set) member .nearbyMeter as inout"),
        ("pass(&ring.loggingPrefs.hrIntervalMinutes)", "passes private(set) member .loggingPrefs as inout"),
        ("Toggle(isOn: $ring.remindersOn)", "binds private(set) member .remindersOn"),
        ("Picker(selection: $ring.loggingPrefs.hrIntervalMinutes)", "binds private(set) member .loggingPrefs"),
        ("ring.link?.disconnect()", "accesses private member .link"),
        ("let s = ring.store", "accesses private member .store"),
        ("let snap = ring.lastPhoneSnapshot", "accesses private member .lastPhoneSnapshot"),
        ("RingSyncModel.shared.syncTask?.cancel()", "accesses private member .syncTask"),
        ("ring.publishWidget()", "accesses private member .publishWidget"),
        ("ring.resetDeviceSyncState()", "accesses private member .resetDeviceSyncState"),
        ("let l = ring.log", "accesses private RingSyncModel member .log"),
        ("let n = ring.night", "accesses private RingSyncModel member .night"),
        ("RingSyncModel.appExpiryDate", "accesses private RingSyncModel member .appExpiryDate"),
    ]
    for snippet, expected in bad_samples:
        hits = _find_violations(snippet)
        assert expected in hits, (snippet, hits)
    # Benign reads of private(set) properties and unrelated-type uses must pass.
    ok_samples = [
        "if ring.exclusiveLinkUse || ring.isFinding { return }",
        "if privacyMode && ring.widgetMayShowOldScores { return }",
        "if ring.lastSync?.battery == 50 || ring.wakeMinute != 450 { return }",
        "let xs = ring.candidates.sorted { $0.name < $1.name }",
        "let x = ring.isFinding ? .one : .two",
        "let d = ring.dashboardStore; let p = page.night; let e = model.appExpiryDate",
        "UIApplication.shared.endBackgroundTask(id)",
        "contents = .log(log); mutate { $0.finish(id: id, on: today) }",
        '// ring.link = nil; ring.exclusiveLinkUse = true; "ring.store"',
    ]
    for snippet in ok_samples:
        assert _find_violations(snippet) == [], snippet


def test_single_file_members_keep_compiler_private_or_private_set():
    core = (APP_DIR / "RingSyncModel.swift").read_text(encoding="utf-8")
    assert "@Published private(set) var loggingPrefs: RingLoggingPreferences" in core
    assert "func setLoggingPreferences(_ next: RingLoggingPreferences)" in core
    for prop in (
        "@Published private(set) var phoneSummary: TodaySummary?",
        "@Published private(set) var phoneHasToday = false",
        "@Published private(set) var phoneHasData = false",
        "@Published private(set) var phoneDataVersion = 0",
        "@Published private(set) var widgetMayShowOldScores = false",
        "private(set) var isDemo = false",
        "private var started = false",
    ):
        assert prop in core, prop

    sync_ext = (APP_DIR / "RingSyncModel+Sync.swift").read_text(encoding="utf-8")
    for helper in (
        "private func show(_ progress: SyncProgress)",
        "private func backgroundTimeRanOut()",
        "private func endBackgroundTask()",
        "private func finish(_ result: SyncResult?,",
    ):
        assert helper in sync_ext, helper

    nearby_ext = (APP_DIR / "RingSyncModel+NearbyAndGesture.swift").read_text(encoding="utf-8")
    for helper in (
        "private func endExclusiveUse()",
        "private var aTestIsRunning: Bool",
        'private static let nearbySessionsKey = "nearby.sessions"',
    ):
        assert helper in nearby_ext, helper


def test_no_file_outside_ring_sync_model_breaks_its_encapsulation():
    sync_model_files = set(APP_DIR.glob("RingSyncModel*.swift"))
    assert len(sync_model_files) >= 2
    other_swift = sorted(p for p in APP_ROOT.rglob("*.swift") if p not in sync_model_files)
    assert other_swift

    problems: list[str] = []
    for path in other_swift:
        rel = path.relative_to(ROOT).as_posix()
        for hit in _find_violations(path.read_text(encoding="utf-8")):
            problems.append(f"{rel}: {hit}")
    assert problems == [], "\n".join(problems)


def test_all_tracked_members_still_live_in_ring_sync_model():
    combined = "\n".join(
        _strip(p.read_text(encoding="utf-8")) for p in sorted(APP_DIR.glob("RingSyncModel*.swift"))
    )
    missing = [
        name for name in (*FORMERLY_PRIVATE_SET, *FORMERLY_PRIVATE_NAMES)
        if not re.search(rf"\b{re.escape(name)}\b", combined)
    ]
    assert missing == [], f"Tracked RingSyncModel members missing (update encapsulation list): {missing}"
