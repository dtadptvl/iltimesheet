#!/usr/bin/env python3
"""
Permanent Automatic Release Versioning CLI for IL Timesheet.

Policy (D022):
- Single authoritative version config: Config/Default.xcconfig
  (MARKETING_VERSION + CURRENT_PROJECT_VERSION).
- Delivered release provenance registry: Config/releases.json.
- EVERY newly delivered application release MUST increment BOTH:
    1) MARKETING_VERSION / CFBundleShortVersionString (Semantic Versioning:
       PATCH for bug fixes/minor refinements, MINOR for new features/meaningful
       backward-compatible workflow improvements, MAJOR for substantial/breaking changes).
    2) CURRENT_PROJECT_VERSION / CFBundleVersion (strictly monotonic integer,
       NEVER reset on MINOR or MAJOR increments).
- Ordinary development builds, test runs, or packaging retries of the SAME unreleased
  version do NOT consume additional release versions (use `--ensure`).
- Release verification (`verify --for-release`) REJECTS packaging or delivery if:
    - Config/Default.xcconfig, project.pbxproj, and Info.plist disagree.
    - The version or build number was not incremented past the latest delivered release.
    - The version/build collides with an already delivered release containing different code.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

ROOT_DIR = Path(__file__).resolve().parent.parent
DEFAULT_XCCONFIG = ROOT_DIR / "Config" / "Default.xcconfig"
DEFAULT_RELEASES = ROOT_DIR / "Config" / "releases.json"
DEFAULT_PBXPROJ = ROOT_DIR / "ILTimesheet.xcodeproj" / "project.pbxproj"

SEMVER_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")


def parse_semver(version: str) -> Tuple[int, int, int]:
    m = SEMVER_RE.match(version.strip())
    if not m:
        raise ValueError(f"Invalid semantic version '{version}' (expected MAJOR.MINOR.PATCH)")
    return int(m.group(1)), int(m.group(2)), int(m.group(3))


def format_semver(parts: Tuple[int, int, int]) -> str:
    return f"{parts[0]}.{parts[1]}.{parts[2]}"


def increment_semver(version: str, bump_type: str) -> str:
    major, minor, patch = parse_semver(version)
    if bump_type == "major":
        return format_semver((major + 1, 0, 0))
    if bump_type == "minor":
        return format_semver((major, minor + 1, 0))
    if bump_type == "patch":
        return format_semver((major, minor, patch + 1))
    raise ValueError(f"Unsupported bump type: {bump_type}")


def read_xcconfig(path: Path) -> Tuple[str, int]:
    text = path.read_text(encoding="utf-8")
    m_ver = re.search(r"^\s*MARKETING_VERSION\s*=\s*([^\s#]+)\s*$", text, re.MULTILINE)
    m_bld = re.search(r"^\s*CURRENT_PROJECT_VERSION\s*=\s*(\d+)\s*$", text, re.MULTILINE)
    if not m_ver or not m_bld:
        raise ValueError(f"Missing MARKETING_VERSION or CURRENT_PROJECT_VERSION in {path}")
    return m_ver.group(1).strip(), int(m_bld.group(1).strip())


def write_xcconfig(path: Path, marketing_version: str, build_number: int) -> None:
    parse_semver(marketing_version)
    if build_number < 1:
        raise ValueError("build_number must be >= 1")
    text = path.read_text(encoding="utf-8")
    text, n1 = re.subn(
        r"^(\s*MARKETING_VERSION\s*=\s*)[^\s#]+(\s*)$",
        rf"\g<1>{marketing_version}\g<2>",
        text,
        count=1,
        flags=re.MULTILINE,
    )
    text, n2 = re.subn(
        r"^(\s*CURRENT_PROJECT_VERSION\s*=\s*)\d+(\s*)$",
        rf"\g<1>{build_number}\g<2>",
        text,
        count=1,
        flags=re.MULTILINE,
    )
    if n1 != 1 or n2 != 1:
        raise ValueError(f"Failed to update version keys in {path}")
    path.write_text(text, encoding="utf-8")


def load_releases(path: Path) -> Dict[str, Any]:
    if not path.exists():
        return {"policy": "semver-monotonic-build", "bundleIdentifier": "com.dtadptvl.iltimesheet", "releases": []}
    return json.loads(path.read_text(encoding="utf-8"))


def save_releases(path: Path, data: Dict[str, Any]) -> None:
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def latest_delivered_release(data: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    releases: List[Dict[str, Any]] = data.get("releases", [])
    if not releases:
        return None
    return max(releases, key=lambda r: (int(r["buildNumber"]), parse_semver(r["marketingVersion"])))


def infer_bump_type_from_git(root_dir: Path, since_commit: Optional[str]) -> str:
    """Infers patch/minor/major from commit messages since last delivered release."""
    if not since_commit:
        return "patch"
    try:
        out = subprocess.check_output(
            ["git", "log", f"{since_commit}..HEAD", "--pretty=%s%n%b"],
            cwd=str(root_dir),
            stderr=subprocess.DEVNULL,
        ).decode("utf-8", errors="replace")
    except Exception:
        return "patch"
    lower = out.lower()
    if "breaking change" in lower or "feat!:" in lower or "major:" in lower:
        return "major"
    if any(tok in lower for tok in ("feat:", "feat(", "feature", "workflow", "redesign", "simplif")):
        return "minor"
    return "patch"


def read_plist_versions(plist_path: Path) -> Tuple[str, int]:
    short_ver = subprocess.check_output(
        ["/usr/libexec/PlistBuddy", "-c", "Print :CFBundleShortVersionString", str(plist_path)]
    ).decode("utf-8").strip()
    build_ver = int(
        subprocess.check_output(
            ["/usr/libexec/PlistBuddy", "-c", "Print :CFBundleVersion", str(plist_path)]
        ).decode("utf-8").strip()
    )
    return short_ver, build_ver


def check_pbxproj_has_no_version_override(pbxproj_path: Path) -> List[str]:
    if not pbxproj_path.exists():
        return []
    text = pbxproj_path.read_text(encoding="utf-8", errors="replace")
    issues: List[str] = []
    for key in ("MARKETING_VERSION", "CURRENT_PROJECT_VERSION"):
        if re.search(rf"\b{key}\s*=", text):
            issues.append(f"{pbxproj_path.name} contains a hardcoded {key} override instead of inheriting Config/Default.xcconfig")
    return issues


def cmd_status(args: argparse.Namespace) -> int:
    cur_ver, cur_bld = read_xcconfig(Path(args.xcconfig))
    data = load_releases(Path(args.releases))
    latest = latest_delivered_release(data)
    payload = {
        "current": {"marketingVersion": cur_ver, "buildNumber": cur_bld},
        "latestDelivered": latest,
        "readyForNewRelease": (
            latest is None
            or (parse_semver(cur_ver) > parse_semver(latest["marketingVersion"]) and cur_bld > int(latest["buildNumber"]))
        ),
    }
    print(json.dumps(payload, indent=2))
    return 0


def cmd_bump(args: argparse.Namespace) -> int:
    xc_path = Path(args.xcconfig)
    rel_path = Path(args.releases)
    cur_ver, cur_bld = read_xcconfig(xc_path)
    data = load_releases(rel_path)
    latest = latest_delivered_release(data)

    bump_type = args.type
    if bump_type == "auto":
        bump_type = infer_bump_type_from_git(ROOT_DIR, latest.get("gitCommit") if latest else None)

    if args.ensure and latest is not None:
        latest_ver = latest["marketingVersion"]
        latest_bld = int(latest["buildNumber"])
        if parse_semver(cur_ver) > parse_semver(latest_ver) and cur_bld > latest_bld:
            print(
                json.dumps(
                    {
                        "action": "kept_unreleased",
                        "marketingVersion": cur_ver,
                        "buildNumber": cur_bld,
                        "latestDelivered": {"marketingVersion": latest_ver, "buildNumber": latest_bld},
                    }
                )
            )
            return 0

    base_ver = latest["marketingVersion"] if latest else cur_ver
    base_bld = max(int(latest["buildNumber"]) if latest else 0, cur_bld)
    next_ver = args.set_version if args.set_version else increment_semver(base_ver, bump_type)
    next_bld = base_bld + 1

    if latest is not None:
        if parse_semver(next_ver) <= parse_semver(latest["marketingVersion"]):
            raise SystemExit(
                f"ERROR: Next marketing version {next_ver} must be strictly greater than latest delivered {latest['marketingVersion']}"
            )
        if next_bld <= int(latest["buildNumber"]):
            raise SystemExit(
                f"ERROR: Next build number {next_bld} must be strictly greater than latest delivered {latest['buildNumber']}"
            )

    if not args.dry_run:
        write_xcconfig(xc_path, next_ver, next_bld)

    print(
        json.dumps(
            {
                "action": "dry_run" if args.dry_run else "bumped",
                "bumpType": bump_type,
                "previous": {"marketingVersion": cur_ver, "buildNumber": cur_bld},
                "next": {"marketingVersion": next_ver, "buildNumber": next_bld},
            }
        )
    )
    return 0


def cmd_verify(args: argparse.Namespace) -> int:
    xc_path = Path(args.xcconfig)
    rel_path = Path(args.releases)
    pbx_path = Path(args.pbxproj)

    cur_ver, cur_bld = read_xcconfig(xc_path)
    parse_semver(cur_ver)

    errors: List[str] = []
    errors.extend(check_pbxproj_has_no_version_override(pbx_path))

    plist_ver = cur_ver
    plist_bld = cur_bld
    if args.plist:
        plist_ver, plist_bld = read_plist_versions(Path(args.plist))
        if plist_ver != cur_ver:
            errors.append(f"CFBundleShortVersionString ({plist_ver}) != Config/Default.xcconfig MARKETING_VERSION ({cur_ver})")
        if plist_bld != cur_bld:
            errors.append(f"CFBundleVersion ({plist_bld}) != Config/Default.xcconfig CURRENT_PROJECT_VERSION ({cur_bld})")

    data = load_releases(rel_path)
    latest = latest_delivered_release(data)
    if args.for_release and latest is not None:
        latest_ver = latest["marketingVersion"]
        latest_bld = int(latest["buildNumber"])
        if parse_semver(cur_ver) <= parse_semver(latest_ver):
            errors.append(
                f"Release MARKETING_VERSION ({cur_ver}) MUST be strictly greater than latest delivered ({latest_ver}). "
                "Run scripts/release_version.py bump --type <patch|minor|major>."
            )
        if cur_bld <= latest_bld:
            errors.append(
                f"Release CURRENT_PROJECT_VERSION ({cur_bld}) MUST be strictly greater than latest delivered ({latest_bld})."
            )
        for rel in data.get("releases", []):
            if int(rel["buildNumber"]) == cur_bld or rel["marketingVersion"] == cur_ver:
                same_sha = args.ipa_sha256 and rel.get("ipaSha256") == args.ipa_sha256
                if not same_sha:
                    errors.append(
                        f"Version/build conflict: ({cur_ver}, Build {cur_bld}) collides with already delivered release "
                        f"({rel['marketingVersion']}, Build {rel['buildNumber']}, commit {rel.get('gitCommit')})."
                    )

    if errors:
        for e in errors:
            print(f"ERROR: {e}", file=sys.stderr)
        return 1

    print(
        json.dumps(
            {
                "ok": True,
                "marketingVersion": plist_ver,
                "buildNumber": plist_bld,
                "forRelease": bool(args.for_release),
                "latestDelivered": latest and {"marketingVersion": latest["marketingVersion"], "buildNumber": latest["buildNumber"]},
            }
        )
    )
    return 0


def cmd_record(args: argparse.Namespace) -> int:
    xc_path = Path(args.xcconfig)
    rel_path = Path(args.releases)
    cur_ver, cur_bld = read_xcconfig(xc_path)
    data = load_releases(rel_path)
    latest = latest_delivered_release(data)

    if latest is not None:
        if parse_semver(cur_ver) <= parse_semver(latest["marketingVersion"]):
            raise SystemExit(
                f"ERROR: Cannot record {cur_ver} — must exceed latest delivered {latest['marketingVersion']}"
            )
        if cur_bld <= int(latest["buildNumber"]):
            raise SystemExit(
                f"ERROR: Cannot record Build {cur_bld} — must exceed latest delivered Build {latest['buildNumber']}"
            )

    entry = {
        "marketingVersion": cur_ver,
        "buildNumber": cur_bld,
        "releaseType": args.type,
        "date": args.date or dt.date.today().isoformat(),
        "gitCommit": args.commit,
        "ipaSha256": args.ipa_sha256,
        "notes": args.notes or "",
    }
    data.setdefault("releases", []).append(entry)
    save_releases(rel_path, data)
    print(json.dumps({"recorded": entry}, indent=2))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="IL Timesheet automatic semantic & monotonic build versioning")
    parser.add_argument("--xcconfig", default=str(DEFAULT_XCCONFIG))
    parser.add_argument("--releases", default=str(DEFAULT_RELEASES))
    parser.add_argument("--pbxproj", default=str(DEFAULT_PBXPROJ))
    sub = parser.add_subparsers(dest="command", required=True)

    p_status = sub.add_parser("status", help="Show current config vs latest delivered release")
    p_status.set_defaults(func=cmd_status)

    p_bump = sub.add_parser("bump", help="Increment MARKETING_VERSION and CURRENT_PROJECT_VERSION")
    p_bump.add_argument("--type", choices=["patch", "minor", "major", "auto"], default="auto")
    p_bump.add_argument("--set-version", default=None, help="Optional explicit SemVer target (still validated > latest)")
    p_bump.add_argument("--ensure", action="store_true", help="Do not bump again if xcconfig already exceeds latest delivered release")
    p_bump.add_argument("--dry-run", action="store_true")
    p_bump.set_defaults(func=cmd_bump)

    p_verify = sub.add_parser("verify", help="Verify xcconfig, pbxproj, Info.plist, and release uniqueness")
    p_verify.add_argument("--plist", default=None)
    p_verify.add_argument("--for-release", action="store_true")
    p_verify.add_argument("--ipa-sha256", default=None)
    p_verify.set_defaults(func=cmd_verify)

    p_record = sub.add_parser("record", help="Record a newly delivered release into Config/releases.json")
    p_record.add_argument("--type", choices=["patch", "minor", "major"], required=True)
    p_record.add_argument("--commit", required=True)
    p_record.add_argument("--ipa-sha256", required=True)
    p_record.add_argument("--date", default=None)
    p_record.add_argument("--notes", default="")
    p_record.set_defaults(func=cmd_record)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
