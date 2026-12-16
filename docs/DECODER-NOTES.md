# Decoder notes: open points in the protocol description

Every point below is something docs/PROTOCOL.md and docs/PARSER-INTERFACE.md leave open
(or state in a way that admits two readings). For each one: the behaviour `parsers.py` chose,
the alternative, and a one-line input whose output tells the two apart, so the choice can be
checked against data recorded from a real ring.

Notation in the inputs: `uart(cmd, b1, b2, ...)` is a 16-byte UART packet (zero padded, checksum
in byte 15) and `frame(type, payload)` is a well-formed big-data frame (0xBC, type, length, CRC);
both builders are in `tests/test_decoder_spec.py`. `d = datetime(2024, 3, 10)`. `C1`-`C9b` are the labels of the
disagreements found when three independent implementations were compared (see PROVENANCE.md).

## UART history

| # | Point | Chosen | Alternative | Distinguishing input -> chosen output |
|---|---|---|---|---|
| 1 | UART checksum (byte 15) | Never verified | Skip packets with a wrong checksum | `parse_stress([bytes.fromhex('37011e32' + '00' * 12)], d)` (checksum 0) -> `[(00:00, 50)]`; alternative `[]` |
| 2 | C1: truncated series data packet (HR, stress, HRV, sub-index 1-0xFE) | Skipped unless bytes 0-14 are all present; a missing checksum byte is fine. Follows "short, truncated ... packets are skipped" | Decode the value bytes that are present | `parse_hr_log([bytes.fromhex('150250')], d)` -> `[]`; alternative `[(00:45, 80)]` |
| 3 | Truncated 0x43 steps packet | Skipped when shorter than 13 bytes (fields up to byte 12); 13-15 bytes accepted | Require all 16 bytes | `parse_steps([uart(0x43, 0x24, 0x03, 0x10, 4, 0, 1, 1, 0, 100, 0, 1, 0)[:13]])` -> one row; alternative `[]` |
| 4 | C2: same series slot sent twice with different contents | First valid (non-0, non-0xFF) value per slot wins | First copy wins even when it is 0, or last copy wins | `parse_stress([uart(0x37, 1, 0x1E, 0, 50), uart(0x37, 1, 0x1E, 70, 0)], d)` -> `[(00:00, 70), (00:30, 50)]`; alternatives `[(00:30, 50)]` / `[(00:00, 70)]` |
| 5 | C3: HR slot length that does not divide 1440 | A slot is kept when `index * slot_minutes < 1440` (starts before 24:00) | Keep only `index < 1440 // slot_minutes` | `parse_hr_log([uart(0x15, 0, 18, 7), uart(0x15, 17, 0, 80)], d)` -> `[(23:55, 80)]`; alternative `[]` |
| 6 | HR header slot length 0, missing header, several headers, header after data | 0 or missing means 5; the last non-zero header wins wherever it arrives | Use 0 literally, or apply only to packets after the header | `parse_hr_log([uart(0x15, 1, 0, 0, 0, 0, 0, 80), uart(0x15, 0, 2, 10)], d)` -> `[(00:10, 80)]`; alternative `[(00:05, 80)]`. Two headers: `parse_hr_log([uart(0x15, 0, 2, 10), uart(0x15, 0, 2, 15), uart(0x15, 1, 0, 0, 0, 0, 0, 80)], d)` -> `[(00:15, 80)]`; first-header-wins alternative `[(00:10, 80)]` |
| 7 | HR sub-index at or above header byte 2; the u32 timestamp in sub-index 1 | Both ignored; slots come only from the sub-index and `day` | Drop packets past the stated count, or date by the timestamp | `parse_hr_log([uart(0x15, 0, 2, 3), uart(0x15, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x48)], d)` -> `[(02:57, 72)]` (slot 59, 3-minute slots); alternative `[]` |
| 8 | Stress/HRV 0xFF sub-index | Carries no values and does not void the result (the void rule is stated for HR only) | Treat it like HR: whole result `[]` | `parse_stress([uart(0x37, 0xFF), uart(0x37, 1, 0x1E, 50)], d)` -> `[(00:00, 50)]`; alternative `[]` |
| 9 | Stress values above 100 (not 0xFF) | Kept | Drop as out of range | `parse_stress([uart(0x37, 1, 0x1E, 150)], d)` -> `[(00:00, 150)]`; alternative `[]` |
| 10 | Steps 0xFF "no data" reply mixed with data packets | Skipped; data packets are still returned | Whole result `[]` | `parse_steps([uart(0x43, 0xFF), uart(0x43, 0x24, 0x03, 0x10, 4, 0, 1, 1, 0, 100, 0, 1, 0)])` -> one row; alternative `[]` |
| 11 | Steps calorie-scale header after the data, several headers, no header | x10 applies to every data packet if any header has byte 3 = 1; a header with byte 3 = 0 means x1; no header at all means the scale is unknown, so calories are None (left out, the stored value is kept). Changed after the chaos loop (docs/CHAOS.md) found a lost header saved calories ten times too small | Apply only to packets after the header; treat no header as x1 | `parse_steps([uart(0x43, 0x24, 0x03, 0x10, 4, 0, 1, 1, 0, 100, 0, 1, 0), uart(0x43, 0xF0, 3, 1)])` -> calories 10; alternative 1 |
| 12 | Steps date that is valid BCD but not a real date (e.g. 2024-02-30, month 13) | Packet skipped | Keep it somehow (e.g. roll over) | `parse_steps([uart(0x43, 0x24, 0x02, 0x30, 4, 0, 1, 1, 0, 100, 0, 1, 0)])` -> `[]` |
| 13 | C4: two steps packets for the same date and slot | First wins | Last wins, or sum | `parse_steps([uart(0x43, 0x24, 3, 0x10, 4, 0, 2, 1, 0, 100, 0, 1, 0), uart(0x43, 0x24, 3, 0x10, 4, 1, 2, 1, 0, 200, 0, 1, 0)])` -> steps 100; alternatives 200 / 300 |
| 14 | Steps completion rule (byte 5 = byte 6 - 1) and header count byte 2 | Not enforced; every valid data packet is returned | Discard an incomplete sequence | `parse_steps([uart(0x43, 0x24, 0x03, 0x10, 4, 0, 5, 1, 0, 100, 0, 1, 0)])` (1 of 5) -> one row; alternative `[]` |

## Big data

| # | Point | Chosen | Alternative | Distinguishing input -> chosen output |
|---|---|---|---|---|
| 15 | Big-data CRC | Never checked, in reassembly or in parse_* | Reject frames with a bad CRC | `parse_spo2(bytes.fromhex('bc2a03000000015f61'), d)` (CRC 0) -> `[(03-09 00:00, 96)]`; alternative `[]` |
| 16 | Byte 0 of a frame passed to parse_* | Not checked; only the type byte routes | Require 0xBC | `parse_spo2(bytes.fromhex('002a0300' + '0000' + '015f61'), d)` -> `[(03-09 00:00, 96)]`; alternative `[]` |
| 17 | Frame shorter than its length field | Decode the payload bytes present | Return `[]` | `parse_spo2(frame(0x2A, bytes([1, 95, 97]) + bytes(46))[:9], d)` -> `[(03-09 00:00, 96)]`; alternative `[]` |
| 18 | reassemble_bigdata: a stray 0xBC inside garbage | Taken as a frame start; if its length runs past the data, it and everything after it are an incomplete trailing frame | Resynchronise on a later 0xBC | `reassemble_bigdata([bytes.fromhex('00bcff'), bytes.fromhex('bc2a00000000')])` -> `[]`; alternative `[bc2a00000000]` |
| 19 | reassemble_bigdata: frame with fewer than 6 header bytes at the end | Incomplete, not returned | n/a (only one sensible reading) | `reassemble_bigdata([bytes.fromhex('bc2a0000ff')])` -> `[]` |
| 20 | SpO2 blocks after the days_ago = 0 block | Ignored ("the block with days_ago = 0 is the last one") | Keep decoding | `parse_spo2(frame(0x2A, bytes([0]) + bytes(48) + bytes([1, 95, 97])), d)` -> `[]`; alternative `[(03-09 00:00, 96)]` |
| 21 | SpO2 trailing partial block | Every complete (min, max) pair is kept; a lone min byte is dropped | Drop the whole partial block | `parse_spo2(frame(0x2A, bytes([1, 95, 97, 96])), d)` -> `[(03-09 00:00, 96)]`; alternative `[]` |
| 22 | SpO2 value 0xFF | No special meaning (only 0 means no reading) | Treat 0xFF as invalid | `parse_spo2(frame(0x2A, bytes([1, 0xFF, 0xFF])), d)` -> `[(03-09 00:00, 255)]`; alternative `[]` |
| 23 | C5: two SpO2 or temperature blocks with the same days_ago | One reading per timestamp, first valid value wins | Return both (duplicate timestamps), or last wins | `parse_spo2(frame(0x2A, bytes([1, 95, 97]) + bytes(46) + bytes([1, 96, 100])), d)` -> `[(03-09 00:00, 96)]`; alternatives two rows / `98` |
| 24 | Temperature: does days_ago = 0 end the series? | No; PROTOCOL gives no end rule for temperature | Stop like SpO2 | `parse_temperature(frame(0x25, bytes([0, 30]) + bytes(48) + bytes([1, 30, 100])), d)` -> `[(03-09 00:00, 30.0)]`; alternative `[]` |
| 25 | C6: temperature block cut off after an odd number of value bytes | Each byte is a reading on its own; a lone hh:00 value is kept | Read whole (hh:00, hh:30) pairs only | `parse_temperature(frame(0x25, bytes([0, 30]) + bytes(48) + bytes([1, 30, 121])), d)` -> `[(03-09 00:00, 32.1)]`; alternative `[]` |
| 26 | Temperature "shorter than 50 bytes" | Applies to the whole payload; a later partial block keeps its values | Require every block to be complete | `parse_temperature(frame(0x25, bytes([1, 30]) + bytes(48) + bytes([0, 30, 100])), d)` -> `[(03-10 00:00, 30.0)]` (one full block, then a 3-byte block); alternative `[]` |
| 27 | Sleep: unknown stage label | `"0x"` + two uppercase hex digits | Lowercase (`"0x0a"`) | `parse_sleep(frame(0x27, bytes([1, 0, 6, 10, 0, 20, 0, 0x0A, 10])), d)[0]['stages'][0][1]` -> `'0x0A'`; alternative `'0x0a'` |
| 28 | Sleep: which "minute values >= 1440" stop parsing | Only start and end (stage durations are one byte and cannot reach 1440) | n/a | `parse_sleep(frame(0x27, bytes([1, 0, 4, 0xA0, 5, 20, 0])), d)` (start 1440) -> `[]` |
| 29 | Sleep: record length L < 4 | Corrupt: stops parsing, earlier records kept | Skip it and continue at offset + 2 + L | `parse_sleep(frame(0x27, bytes([2, 0, 2, 1, 0, 0, 4, 10, 0, 20, 0])), d)` -> `[]`; alternative one session (00:10-00:20) |
| 30 | Sleep: odd L | Trailing odd byte ignored; next record starts at offset + 2 + L | Treat as corrupt | `parse_sleep(frame(0x27, bytes([1, 0, 5, 10, 0, 20, 0, 2])), d)` -> one session, no stages; alternative `[]` |
| 31 | Sleep: count byte vs records present | At most payload[0] records; fewer present stops at the payload end; extra bytes ignored | Parse every record present | `parse_sleep(frame(0x27, bytes([1]) + bytes([0, 4, 10, 0, 20, 0]) * 2), d)` -> one session; alternative two |
| 32 | Sleep: start == end | Same day (only start > end moves to the previous day) | Treat as a 24-hour session | `parse_sleep(frame(0x27, bytes([1, 0, 4, 10, 0, 10, 0])), d)[0]['start']` -> `2024-03-10 00:10`; alternative `2024-03-09 00:10` |
| 33 | Sleep: revised or duplicate nights in one frame | All kept, stable sort by start, durations not checked against end - start | Merge or deduplicate | `parse_sleep(frame(0x27, bytes([2]) + bytes([0, 4, 10, 0, 20, 0]) * 2), d)` -> two identical sessions; alternative one |
| 34 | C9a: session start before datetime.min (now = 0001-01-01, start > end) | Skip that record and continue (not a listed stop condition) | Stop parsing | `parse_sleep(bytes.fromhex('bc270f00d54602000401000000000600000a00020a'), datetime(1, 1, 1))` -> one session (00:00-00:10); alternative `[]` |
| 35 | C9b: stage starts past datetime.max (now = 9999-12-31) | Keep the session and every stage whose start is representable; cut the list there | Drop the whole session | `parse_sleep(bytes.fromhex('bc271300db7101001000000a0002ff02ff02ff02ff02ff02ff'), datetime(9999, 12, 31, 12))` -> one session with 6 stages; alternative `[]` |

## Settings and arguments

| # | Point | Chosen | Alternative | Distinguishing input -> chosen output |
|---|---|---|---|---|
| 36 | C7: settings reply shorter than 4 bytes | ValueError only when a byte the kind needs is missing (byte 2 for spo2/stress/hrv, byte 3 for temperature and the HR interval) | Require at least 4 bytes | `parse_pref(b'\x2c\x01\x01')` -> `{'kind': 'spo2', 'enabled': True}`; alternative ValueError |
| 37 | C8: temperature reply byte 1 not 0x03 (and byte 1 of the other kinds) | Byte 1 is never checked | Require 0x03 for temperature | `parse_pref(b'\x3a\x00\x00\x01')` -> `{'kind': 'temperature', 'enabled': True}`; alternative ValueError |
| 38 | Meaning of `enabled` | True only when the flag byte is 1 (HR "2 = off" and any other value are off) | Non-zero means on | `parse_pref(uart(0x16, 1, 2, 5))['enabled']` -> `False`; alternative `True` |
| 39 | Write acknowledgements and error replies (id \| 0x80) | An error id raises ValueError; a write ack long enough to hold the flag is decoded as if it were a read | Reject replies whose byte 1 is the write code 02 | `parse_pref(uart(0x2C, 2, 1))` -> `{'kind': 'spo2', 'enabled': True}`; alternative ValueError |
| 40 | R09 extra bytes (HR byte 4 = 0x05, SpO2 byte 3 = 0x1E) | Ignored | Expose them | `parse_pref(uart(0x16, 1, 1, 30, 5))` -> no extra key |
| 41 | `day` / `now` arguments | Only the date is used, so a `date` works too | Require `datetime` | `parse_stress([uart(0x37, 1, 0x1E, 50)], date(2024, 3, 10))` -> `[(2024-03-10 00:00, 50)]` |
