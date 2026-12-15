"""Log macOS input events during a time window, to see whether ring gestures
arrive as keyboard / mouse / media-key input via the ring's HID link.

Two sources, both run in background threads:
1. Quartz CGEventTap (listen-only, session level): keyboard, mouse clicks/moves,
   scroll and NX_SYSDEFINED media keys (a camera-shutter ring usually sends
   Volume Up). Keycodes only, no typed text. Mouse moves are counted, not
   logged one by one.
2. hidapi: if a HID device whose name contains the ring prefix exists, read its
   raw input reports.

Needs macOS "Input Monitoring" permission for the app running it (Terminal);
macOS asks once.
"""
import threading
import time
from datetime import datetime

import hid
import Quartz as Q

NX_SYSDEFINED = 14
MEDIA_KEYS = {0: "SOUND_UP", 1: "SOUND_DOWN", 7: "MUTE", 16: "PLAY", 17: "NEXT",
              18: "PREVIOUS", 19: "FAST", 20: "REWIND"}
TYPE_NAMES = {
    Q.kCGEventKeyDown: "keyDown", Q.kCGEventKeyUp: "keyUp",
    Q.kCGEventFlagsChanged: "flags", Q.kCGEventLeftMouseDown: "leftDown",
    Q.kCGEventLeftMouseUp: "leftUp", Q.kCGEventRightMouseDown: "rightDown",
    Q.kCGEventRightMouseUp: "rightUp", Q.kCGEventOtherMouseDown: "otherDown",
    Q.kCGEventScrollWheel: "scroll", NX_SYSDEFINED: "systemDefined",
}
MOVES = {Q.kCGEventMouseMoved, Q.kCGEventLeftMouseDragged, Q.kCGEventRightMouseDragged}


def ts() -> str:
    return datetime.now().strftime("%H:%M:%S.%f")[:-3]


class InputListener:
    def __init__(self, seconds: float, out=print, name_prefix: str = "R0"):
        self.seconds = seconds
        self.out = out
        self.prefix = name_prefix
        self.events: list[str] = []
        self.moves = 0
        self.hid_reports = 0
        self.tap_ok = None
        self.threads: list[threading.Thread] = []

    # ---- CGEventTap ----
    def _cb(self, _proxy, etype, event, _refcon):
        if etype in MOVES:
            self.moves += 1
            return event
        name = TYPE_NAMES.get(etype, f"type{etype}")
        detail = ""
        if etype in (Q.kCGEventKeyDown, Q.kCGEventKeyUp):
            detail = f"keycode={Q.CGEventGetIntegerValueField(event, Q.kCGKeyboardEventKeycode)}"
        elif etype == Q.kCGEventScrollWheel:
            dy = Q.CGEventGetIntegerValueField(event, Q.kCGScrollWheelEventDeltaAxis1)
            dx = Q.CGEventGetIntegerValueField(event, Q.kCGScrollWheelEventDeltaAxis2)
            detail = f"dy={dy} dx={dx}"
        elif etype == NX_SYSDEFINED:
            try:
                from AppKit import NSEvent
                ns = NSEvent.eventWithCGEvent_(event)
                if ns.subtype() == 8:
                    d1 = ns.data1()
                    key, down = (d1 & 0xFFFF0000) >> 16, ((d1 & 0xFF00) >> 8) == 0x0A
                    detail = f"media {MEDIA_KEYS.get(key, key)} {'down' if down else 'up'}"
                else:
                    detail = f"subtype={ns.subtype()}"
            except Exception as e:  # AppKit missing etc.
                detail = f"(decode failed {e})"
        src = Q.CGEventGetIntegerValueField(event, Q.kCGEventSourceStateID)
        line = f"[{ts()}] INPUT {name} {detail} src={src}"
        self.events.append(line)
        self.out(line)
        return event

    def _tap_thread(self):
        mask = 0
        for t in list(TYPE_NAMES) + list(MOVES):
            mask |= Q.CGEventMaskBit(t)
        tap = Q.CGEventTapCreate(Q.kCGSessionEventTap, Q.kCGHeadInsertEventTap,
                                 Q.kCGEventTapOptionListenOnly, mask, self._cb, None)
        if tap is None:
            self.tap_ok = False
            self.out(f"[{ts()}] INPUT event tap NOT created: grant Terminal 'Input Monitoring' in "
                     "System Settings > Privacy & Security, then rerun")
            return
        self.tap_ok = True
        src = Q.CFMachPortCreateRunLoopSource(None, tap, 0)
        Q.CFRunLoopAddSource(Q.CFRunLoopGetCurrent(), src, Q.kCFRunLoopCommonModes)
        Q.CGEventTapEnable(tap, True)
        Q.CFRunLoopRunInMode(Q.kCFRunLoopDefaultMode, self.seconds, False)

    # ---- raw HID from the ring, if macOS exposes it ----
    def _hid_thread(self):
        devs = [d for d in hid.enumerate() if (d["product_string"] or "").startswith(self.prefix)]
        if not devs:
            self.out(f"[{ts()}] HID: no HID device named {self.prefix}* (ring's HID link not exposed)")
            return
        end = time.monotonic() + self.seconds
        for d in devs:
            self.out(f"[{ts()}] HID: found {d['product_string']} vid=0x{d['vendor_id']:04x} "
                     f"pid=0x{d['product_id']:04x} usage_page=0x{d['usage_page']:x} usage={d['usage']}")
        handles = []
        for d in devs:
            try:
                h = hid.device()
                h.open_path(d["path"])
                h.set_nonblocking(True)
                handles.append((d, h))
            except Exception as e:
                self.out(f"[{ts()}] HID: open failed for usage 0x{d['usage_page']:x}/{d['usage']}: {e}")
        while time.monotonic() < end and handles:
            for d, h in handles:
                r = h.read(64)
                if r:
                    self.hid_reports += 1
                    self.out(f"[{ts()}] HID report usage 0x{d['usage_page']:x}/{d['usage']}: "
                             f"{bytes(r).hex(' ')}")
            time.sleep(0.005)
        for _, h in handles:
            h.close()

    def start(self):
        for fn in (self._tap_thread, self._hid_thread):
            t = threading.Thread(target=fn, daemon=True)
            t.start()
            self.threads.append(t)

    def join(self):
        for t in self.threads:
            t.join(timeout=self.seconds + 5)

    def summary(self) -> str:
        return (f"input events: {len(self.events)} (+{self.moves} mouse moves), "
                f"raw HID reports from ring: {self.hid_reports}, event tap ok: {self.tap_ok}")
