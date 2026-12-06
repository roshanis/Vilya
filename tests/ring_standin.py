"""A stand-in for the ring's five logging settings, for the tests of the settings
paths: read_connected.py --restore and the profile step of ring_sync.py.

It takes the place of read_connected.Tap. It answers a read request with a reply
in the layout docs/PROTOCOL.md describes, applies a write to its own state, and
records every write. It needs no Bluetooth."""
import read_connected as R


def _reply(*b) -> bytes:
    p = bytearray(16)
    p[: len(b)] = bytes(b)
    p[15] = sum(p[:15]) & 0xFF
    return bytes(p)


class RingStandIn:
    def __init__(self, enabled=False, interval_min=10, keeps_interval=False):
        self.state = {name: {"enabled": enabled} for name in R.PREFS}
        self.state["heart_rate"]["interval_min"] = interval_min
        self.keeps_interval = keeps_interval  # True: a write does not change the heart-rate interval
        self.sent = []  # every write, as (command, payload)

    async def request(self, client, cmd, sub, timeout=3.0):
        name = next(n for n, pref in R.PREFS.items() if pref[0] == cmd)
        st, sub = self.state[name], list(sub)
        if sub == R.PREFS[name][1]:  # the read request
            if name == "heart_rate":
                return _reply(cmd, 0x01, 0x01 if st["enabled"] else 0x02, st["interval_min"])
            if name == "temperature":
                return _reply(cmd, 0x03, 0x01, int(st["enabled"]))
            return _reply(cmd, 0x01, int(st["enabled"]))
        self.sent.append((cmd, sub))
        if name == "heart_rate":
            st["enabled"] = sub[1] == 0x01
            if not self.keeps_interval:
                st["interval_min"] = sub[2]
        else:
            st["enabled"] = sub[-1] == 0x01
        return None
