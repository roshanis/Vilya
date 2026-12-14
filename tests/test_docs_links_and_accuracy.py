# SPDX-License-Identifier: MIT
"""Checks across tracked Markdown documents: every relative link and heading anchor resolves,
and key architecture, security, accuracy and provenance docs stay aligned with the codebase."""
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def _tracked_markdown() -> list[Path]:
    out = subprocess.check_output(["git", "-C", str(ROOT), "ls-files", "*.md"], text=True)
    return sorted(ROOT / line for line in out.splitlines() if line)


def _slugify(heading: str) -> str:
    s = heading.strip().lower()
    s = re.sub(r"[^\w\s-]", "", s)
    return re.sub(r"\s+", "-", s)


def _anchors(path: Path) -> set[str]:
    seen: dict[str, int] = {}
    out: set[str] = set()
    for m in re.finditer(r"^#{1,6}\s+(.+)$", path.read_text(encoding="utf-8"), re.M):
        base = _slugify(m.group(1))
        n = seen.get(base, 0)
        seen[base] = n + 1
        out.add(base if n == 0 else f"{base}-{n}")
    return out


def test_every_markdown_relative_link_and_anchor_resolves():
    mds = _tracked_markdown()
    assert mds, "expected tracked markdown files"
    anchors_by_file = {p.resolve(): _anchors(p) for p in mds}
    for path in mds:
        text = path.read_text(encoding="utf-8")
        for lineno, line in enumerate(text.splitlines(), 1):
            for m in re.finditer(r"\[([^\]]+)\]\(([^)]+)\)", line):
                target = m.group(2).strip()
                if target.startswith(("http://", "https://", "mailto:")):
                    continue
                if "#" in target:
                    file_part, frag = target.split("#", 1)
                else:
                    file_part, frag = target, None
                dest = (path.parent / file_part).resolve() if file_part else path.resolve()
                assert dest.exists(), f"{path.relative_to(ROOT)}:{lineno} -> missing file {target!r}"
                if frag and dest in anchors_by_file:
                    assert frag in anchors_by_file[dest], (
                        f"{path.relative_to(ROOT)}:{lineno} -> missing anchor {target!r}"
                    )


def test_architecture_lists_ringreport_and_all_golden_generators():
    arch = (ROOT / "docs" / "ARCHITECTURE.md").read_text(encoding="utf-8")
    assert "RingReport" in arch
    assert "AES-256-GCM" in arch
    for gen in sorted((ROOT / "tools").glob("make_*_golden.py")):
        assert f"tools/{gen.name}" in arch, gen.name


def test_core_docs_drop_stale_claims():
    sec = (ROOT / "SECURITY.md").read_text(encoding="utf-8")
    assert "optional morning note request" not in sec
    assert "reference/ring_guard.py" in sec

    prov = (ROOT / "docs" / "PROVENANCE.md").read_text(encoding="utf-8")
    assert "also uses as a dependency for the" not in prov
    assert "reference/ring_client.py" in prov

    acc = (ROOT / "docs" / "ACCURACY.md").read_text(encoding="utf-8")
    assert "never sent to Claude" not in acc
    assert "median of its lowest 3 valid heart-rate readings" in acc
    assert "RingHistory.reparse()" in acc
