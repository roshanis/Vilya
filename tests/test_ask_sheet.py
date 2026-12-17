"""Ask Raavu's screen: no answer from before a switch may show, and the button follows today's check-in.

Source checks on the SwiftUI files (the app target is built only on the macOS runner); the request logic
itself is tested in Swift (`AskRaavuTests.testASwitchEndsTheRunningRequest`).
"""
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios" / "RingDiary" / "RingDiary"


def test_a_switch_ends_the_running_question():
    src = (APP / "AskSheet.swift").read_text()
    assert ".onChange(of: sample) { _, _ in stopAsking() }" in src
    assert ".onChange(of: useApple) { _, _ in stopAsking() }" in src
    stop = src[src.index("private func stopAsking()"):src.index("private func ask(")]
    assert "requests.invalidate()" in stop and "answer = nil" in stop and "job?.cancel()" in stop
    job = src[src.index("let id = requests.start()"):src.index("/// Ask Raavu's fixed texts.")]
    # Both awaits are followed by the same guard before anything is shown.
    assert job.count("guard requests.isCurrent(id), !Task.isCancelled else { return }") == 2


def test_the_ask_button_follows_todays_check_in_not_the_shown_page():
    src = (APP / "TodayView.swift").read_text()
    offered = src[src.index("func askOffered("):src.index("/// The check-in card's report")]
    assert "checkInWaits(day: index.today, isToday: true" in offered
    assert "dash.shownPage != nil" in offered and "!privacyMode" in offered and "!shown.nightPage" in offered
