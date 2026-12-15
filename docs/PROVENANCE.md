# Provenance

This note records how the code was written, because that decides how it may be
licensed. The project is offered under the MIT license. Most of the note is
about the decoder, `reference/parsers.py`, which turns the ring's replies into numbers.

## How the decoder was written

1. After the earlier private decoder (see below), a protocol description
   (`docs/PROTOCOL.md`) and an interface contract (`docs/PARSER-INTERFACE.md`)
   were written by an AI coding agent session that had read that decoder. They
   hold facts only: byte layouts, field meanings, units and edge-case
   behaviour. They hold no code.
2. Three implementations were then written independently by AI coding agents
   in separate sessions. Each was given those two documents and nothing else:
   no other implementation, no source code from any other project, and no
   expected test outputs.
3. The three were compared on 22,058 generated inputs (differential testing).
   Every disagreement was settled by going back to the two documents. Where
   the documents were silent, the choice made is listed in
   `docs/DECODER-NOTES.md`, each with an input that tells the alternatives
   apart.
4. One module was written from that comparison. Two reviewers, who also worked
   from the two documents only, then attacked it: one tested each requirement
   of the contract, the other fed it hostile input.
5. The module was then run against the stored synthetic vectors in
   `tests/vectors/`. All of them pass after one correction: the vector
   `steps_corrupt_bcd_and_slot` contradicted the written format and was
   changed (see below).
6. Last, it was checked on real data from the one ring this project has been
   tested with (2026-11-15). All 115 private real-capture vectors
   (`tests/vectors-private/`, never published) pass, which meets the
   acceptance test in `docs/PARSER-INTERFACE.md`. Decoding every stored raw
   reply in a copy of a real database again gave the same tables as the
   earlier private decoder, row for row. None of the known differences listed
   below occurred in that data. This shows that the two decoders agree on
   that data. It does not show that the ring's readings are accurate.

## The earlier private decoder

Before this one there was a private decoder that had been written while
reading the ring support in Gadgetbridge (AGPL-3.0-or-later). It was never
published in this repository. It was replaced, not adapted: the two documents
above were written by a session that had read it, and the published decoder
was written by sessions that had not.

## The other files

The rest of the code was written in the same period as the earlier private
decoder, while Gadgetbridge's ring support code was being read. What it takes
from that reading is protocol facts (identifiers, command numbers, request and
settings bytes, reply layouts), which are also written down in
`docs/PROTOCOL.md`. The protocol constants in `reference/read_connected.py` were checked
against two Gadgetbridge files: `devices/yawell/ring/YawellRingConstants.java`
and `YawellRingPacketHandler.java`. The one-line steps summary at the end of
`reference/read_connected.py` calls `parsers.parse_steps`; `reference/read_connected.py` still
reads the few bytes of the settings replies itself. `tests/test_parsers.py`
dates from that period. The expected outputs stored in `tests/vectors/` were
first produced by the earlier private decoder from generated inputs.

## Where the protocol knowledge comes from

`reference/parsers.py` was written as the steps above describe, from the two documents. The
protocol facts in those documents come from public work by others and were
confirmed against this project's own captures from a Colmi R09, with thanks:

- [colmi_r02_client](https://github.com/tahnok/colmi_r02_client) by Wesley
  Ellis (MIT), which this project used as the Python connection layer until
  2026-12 (`reference/ring_client.py` now sends the same packets directly);
- [Gadgetbridge](https://gadgetbridge.org/) (AGPL-3.0-or-later): its ring
  support code was read when the earlier private decoder (above) was
  written, and the session that wrote the two documents had read that
  decoder.

## Known differences from the earlier private decoder

These follow the written protocol description where the earlier code was more
lenient:

- A steps packet whose date bytes are not valid BCD is skipped. The earlier
  code read such a byte as a number anyway.
- A sleep record whose length field runs past the end of the payload stops
  parsing. The earlier code decoded the stages that were present.
- Rows come back in chronological order, and a slot that is sent twice keeps
  its first valid value (for steps, the first well-formed packet).

Two stored expectations that encoded the earlier leniency were corrected in
the same change: the vector `steps_corrupt_bcd_and_slot` and the record length
in `test_sleep_assigned_to_wrong_day_when_end_before_start_same_day`.
