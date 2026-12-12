#!/usr/bin/env python3
"""Validate and extract user-facing release notes from CHANGELOG.md.

  changelog.py --self-test
  changelog.py --lint [CHANGELOG.md]
  changelog.py --check 0.2.0 [CHANGELOG.md]
  changelog.py --extract 0.2.0 [CHANGELOG.md]
  changelog.py --check-file notes.md

Keep a Changelog headings are expected:
  ## [Unreleased]
  ## [X.Y.Z] — YYYY-MM-DD   (or - YYYY-MM-DD, or without a date)

Standard library only.
"""
import argparse
import re
import sys
import tempfile
from datetime import datetime
from pathlib import Path

# SemVer 2.0.0 without build metadata (matching scripts/appcast_add_item.py).
_ID = r"(?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*)"
SEMVER = re.compile(rf"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-({_ID}(?:\.{_ID})*))?$")

SECTION_HEADING = re.compile(r"^##\s+\[([^\]]+)\](?:\s+[—-]\s+(\d{4}-\d{2}-\d{2}))?\s*$")
BULLET_LINE = re.compile(r"^\s*[-*]\s+\S")
SUBHEADING_LINE = re.compile(r"^#{3,6}\s+\S")

PLACEHOLDER_PATTERNS = [
    (re.compile(r"\b(?:TBD|TODO|FIXME|WIP|XXX)\b", re.IGNORECASE), "draft placeholder marker"),
    (re.compile(r"\bplaceholder\b", re.IGNORECASE), "placeholder text"),
    (re.compile(r"\blorem ipsum\b", re.IGNORECASE), "lorem ipsum text"),
    (re.compile(r"<insert\b", re.IGNORECASE), "template placeholder"),
]

LOW_SIGNAL_ONLY = re.compile(
    r"^(?:minor\s+)?(?:misc(?:ellaneous)?\s+)?(?:bug\s+fixes?(?:\s+and\s+(?:minor\s+)?improvements?)?|improvements?|updates?|changes?|various\s+fixes?)\.?$",
    re.IGNORECASE,
)

INTERNAL_JARGON_PATTERNS = [
    (re.compile(r"\bSparkle\b"), "updater framework name ('Sparkle')"),
    (re.compile(r"\b(?:SUUpdater|SPUStandardUpdaterController|SUPublicEDKey|SUFeedURL)\b"), "internal updater symbol"),
    (re.compile(r"\b(?:AXUIElement|CGEvent|NSWorkspace|NSPanel|CALayer)\b"), "macOS API symbol"),
    (re.compile(r"log\s+show\s+--predicate", re.IGNORECASE), "developer console command"),
    (re.compile(r"\b(?:storageKey|schemaVersion|edSignature)\b"), "internal schema or signing identifier"),
    (re.compile(r"\bCFBundle\w+\b"), "Info.plist key"),
]


def semver_key(version: str):
    """Sort key implementing SemVer precedence: 0.2.0-beta.1 < 0.2.0-beta.2 < 0.2.0 < 0.2.1."""
    m = SEMVER.match(version)
    if not m:
        raise ValueError(f"'{version}' is not SemVer (expected X.Y.Z or X.Y.Z-beta.N)")
    core = tuple(int(g) for g in m.groups()[:3])
    if m.group(4) is None:
        return core, 1, ()
    pre = tuple((0, int(p), "") if p.isdigit() else (1, 0, p) for p in m.group(4).split("."))
    return core, 0, pre


def validate_notes_body(body: str, label: str, *, allow_empty: bool = False) -> None:
    """Validate that a Markdown release notes body is user-facing, clean and substantive."""
    text = body.strip()
    if not text:
        if allow_empty:
            return
        raise ValueError(f"{label}: release notes are empty")

    lines = text.splitlines()
    bullets = []
    prose_chars = 0
    for line in lines:
        stripped = line.strip()
        if not stripped or SUBHEADING_LINE.match(stripped):
            continue
        if BULLET_LINE.match(line):
            content = re.sub(r"^\s*[-*]\s+", "", line).strip()
            bullets.append(content)
            prose_chars += len(content)
        else:
            prose_chars += len(stripped)

    if not allow_empty:
        if not bullets and prose_chars < 40:
            raise ValueError(f"{label}: release notes must include at least one bullet describing user-visible changes")
        if prose_chars < 20:
            raise ValueError(f"{label}: release notes are too brief ({prose_chars} characters)")
        if len(bullets) == 1 and prose_chars == len(bullets[0]) and LOW_SIGNAL_ONLY.match(bullets[0]):
            raise ValueError(f"{label}: generic single-line release notes ('{bullets[0]}') are not allowed")

    for pattern, reason in PLACEHOLDER_PATTERNS:
        if pattern.search(text):
            raise ValueError(f"{label}: contains {reason}")

    for pattern, reason in INTERNAL_JARGON_PATTERNS:
        if pattern.search(text):
            raise ValueError(f"{label}: leaks {reason} into user-facing release notes")


def parse_changelog(text: str):
    """Parse CHANGELOG.md into an ordered list of (version, date_or_none, body) tuples."""
    lines = text.splitlines()
    first_nonempty = next((line.strip() for line in lines if line.strip()), "")
    if not first_nonempty.startswith("# "):
        raise ValueError("CHANGELOG.md must start with a top-level '# Changelog' heading")

    sections = []
    current_version = None
    current_date = None
    current_lines = []

    for lineno, line in enumerate(lines, start=1):
        if line.startswith("## "):
            m = SECTION_HEADING.match(line)
            if not m:
                raise ValueError(
                    f"line {lineno}: invalid section heading {line!r} "
                    "(expected '## [Unreleased]' or '## [X.Y.Z] — YYYY-MM-DD')"
                )
            if current_version is not None:
                sections.append((current_version, current_date, "\n".join(current_lines).strip()))
            current_version = m.group(1).strip()
            current_date = m.group(2)
            if current_date is not None:
                try:
                    datetime.strptime(current_date, "%Y-%m-%d")
                except ValueError as exc:
                    raise ValueError(f"line {lineno}: invalid ISO date '{current_date}'") from exc
            current_lines = []
        elif current_version is not None:
            current_lines.append(line)

    if current_version is not None:
        sections.append((current_version, current_date, "\n".join(current_lines).strip()))

    if not sections:
        raise ValueError("CHANGELOG.md contains no release sections")
    return sections


def lint_changelog(text: str) -> None:
    sections = parse_changelog(text)
    if sections[0][0] != "Unreleased":
        raise ValueError("CHANGELOG.md must begin with a '## [Unreleased]' section")

    seen = set()
    previous_key = None
    previous_version = None
    for version, date_str, body in sections:
        if version in seen:
            raise ValueError(f"duplicate changelog section '[{version}]'")
        seen.add(version)

        if version == "Unreleased":
            if date_str is not None:
                raise ValueError("'## [Unreleased]' must not carry a release date")
            validate_notes_body(body, "[Unreleased]", allow_empty=True)
            continue

        key = semver_key(version)
        if previous_key is not None and key >= previous_key:
            raise ValueError(
                f"versions must be listed newest-first: [{version}] is not older than [{previous_version}]"
            )
        previous_key = key
        previous_version = version
        validate_notes_body(body, f"[{version}]", allow_empty=False)


def extract_version(text: str, version: str) -> str:
    semver_key(version)  # ensure valid SemVer
    sections = parse_changelog(text)
    matches = [(ver, body) for ver, _, body in sections if ver == version]
    if not matches:
        raise ValueError(f"version [{version}] not found in CHANGELOG.md")
    if len(matches) > 1:
        raise ValueError(f"version [{version}] appears multiple times in CHANGELOG.md")
    body = matches[0][1]
    validate_notes_body(body, f"[{version}]", allow_empty=False)
    return body


def self_test() -> None:
    sample = """# Changelog

All notable user-facing changes to Tessera are recorded here.

## [Unreleased]

- Polished Settings layout and wording.

## [0.2.0] — 2026-12-15

### Added
- Built-in changelog validation for releases.

### Fixed
- Border width now displays half-point values accurately.

## [0.2.0-beta.42] — 2026-12-10

- Rebalance remaining windows automatically when snapping with the Ring or a shortcut.
"""
    lint_changelog(sample)
    extracted = extract_version(sample, "0.2.0")
    assert "### Added" in extracted and "half-point values" in extracted

    # Empty Unreleased section is valid immediately after cutting a release.
    empty_unreleased = sample.replace("- Polished Settings layout and wording.\n", "")
    lint_changelog(empty_unreleased)

    bad_cases = [
        ("missing unreleased", "# Changelog\n\n## [0.2.0] — 2026-12-15\n\n- Added a feature for users.\n"),
        ("empty version", "# Changelog\n\n## [Unreleased]\n\n## [0.2.0] — 2026-12-15\n\n"),
        ("generic notes", "# Changelog\n\n## [Unreleased]\n\n## [0.2.0] — 2026-12-15\n\n- Bug fixes and improvements.\n"),
        ("placeholder", "# Changelog\n\n## [Unreleased]\n\n## [0.2.0] — 2026-12-15\n\n- TBD finish release notes.\n"),
        ("sparkle leak", "# Changelog\n\n## [Unreleased]\n\n## [0.2.0] — 2026-12-15\n\n- Updated Sparkle updater.\n"),
        ("api leak", "# Changelog\n\n## [Unreleased]\n\n## [0.2.0] — 2026-12-15\n\n- Fixed AXUIElement retry timing.\n"),
        ("console cmd leak", "# Changelog\n\n## [Unreleased]\n\n## [0.2.0] — 2026-12-15\n\n- Use `log show --predicate` to debug.\n"),
        ("wrong order", "# Changelog\n\n## [Unreleased]\n\n## [0.1.0] — 2026-10-01\n\n- First release notes entry.\n\n## [0.2.0] — 2026-12-01\n\n- Newer release placed below older.\n"),
        ("duplicate", "# Changelog\n\n## [Unreleased]\n\n## [0.2.0] — 2026-12-01\n\n- First copy of notes.\n\n## [0.2.0] — 2026-12-02\n\n- Second copy of notes.\n"),
        ("bad date", "# Changelog\n\n## [Unreleased]\n\n## [0.2.0] — 2026-02-30\n\n- Invalid calendar date.\n"),
    ]
    for name, content in bad_cases:
        try:
            lint_changelog(content)
        except ValueError:
            continue
        raise AssertionError(f"lint_changelog unexpectedly accepted {name}")

    try:
        extract_version(sample, "0.3.0")
    except ValueError:
        pass
    else:
        raise AssertionError("extract_version unexpectedly succeeded for missing version")

    with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".md", delete=False) as handle:
        handle.write("- Polished Settings navigation and wording.\n")
        temp_path = Path(handle.name)
    try:
        validate_notes_body(temp_path.read_text(encoding="utf-8"), str(temp_path))
    finally:
        temp_path.unlink(missing_ok=True)

    print("ok")


def main() -> None:
    if sys.argv[1:] == ["--self-test"]:
        self_test()
        return

    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--lint", action="store_true", help="validate the entire CHANGELOG.md file")
    ap.add_argument("--check", metavar="VERSION", help="verify that VERSION has valid release notes")
    ap.add_argument("--extract", metavar="VERSION", help="validate and print Markdown release notes for VERSION")
    ap.add_argument("--check-file", metavar="PATH", help="validate a standalone release notes Markdown file")
    ap.add_argument("changelog", nargs="?", default="CHANGELOG.md", help="path to CHANGELOG.md")
    args = ap.parse_args()

    if not any([args.lint, args.check, args.extract, args.check_file]):
        ap.error("choose at least one of --lint, --check, --extract, --check-file or --self-test")

    try:
        if args.check_file:
            path = Path(args.check_file)
            validate_notes_body(path.read_text(encoding="utf-8"), str(path), allow_empty=False)

        if args.lint or args.check or args.extract:
            text = Path(args.changelog).read_text(encoding="utf-8")
            if args.lint:
                lint_changelog(text)
            if args.check:
                extract_version(text, args.check)
            if args.extract:
                sys.stdout.write(extract_version(text, args.extract) + "\n")
    except (ValueError, OSError) as exc:
        sys.exit(f"error: {exc}")


if __name__ == "__main__":
    main()
