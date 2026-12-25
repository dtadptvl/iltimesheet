#!/usr/bin/env python3
"""Automated regression tests for scripts/release_version.py (D022 Permanent Versioning Policy)."""

import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "release_version.py"


def run_cli(tmp: Path, *args: str, expect_ok: bool = True):
    cmd = [
        sys.executable,
        str(SCRIPT),
        "--xcconfig",
        str(tmp / "Default.xcconfig"),
        "--releases",
        str(tmp / "releases.json"),
        "--pbxproj",
        str(tmp / "project.pbxproj"),
        *args,
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if expect_ok and proc.returncode != 0:
        raise AssertionError(f"Expected success for {args}, got {proc.returncode}:\n{proc.stderr}")
    if not expect_ok and proc.returncode == 0:
        raise AssertionError(f"Expected failure for {args}, but succeeded:\n{proc.stdout}")
    return proc


def main():
    with tempfile.TemporaryDirectory(prefix="il-ver-test-") as td:
        tmp = Path(td)
        (tmp / "Default.xcconfig").write_text(
            "PRODUCT_BUNDLE_IDENTIFIER = com.dtadptvl.iltimesheet\n"
            "MARKETING_VERSION = 2.0.0\n"
            "CURRENT_PROJECT_VERSION = 11\n",
            encoding="utf-8",
        )
        (tmp / "project.pbxproj").write_text("// clean pbxproj without hardcoded version overrides\n", encoding="utf-8")
        (tmp / "releases.json").write_text(
            json.dumps(
                {
                    "policy": "semver-monotonic-build",
                    "releases": [
                        {
                            "marketingVersion": "2.0.0",
                            "buildNumber": 11,
                            "releaseType": "patch",
                            "date": "2026-12-25",
                            "gitCommit": "bdce4d6",
                            "ipaSha256": "aaa111",
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )

        # 1. Verify --for-release MUST reject stale 2.0.0 / 11
        run_cli(tmp, "verify", "--for-release", expect_ok=False)

        # 2. Minor bump: 2.0.0 (11) -> 2.1.0 (12)
        out = json.loads(run_cli(tmp, "bump", "--type", "minor", "--ensure").stdout)
        assert out["next"] == {"marketingVersion": "2.1.0", "buildNumber": 12}, out

        # 3. Repeated --ensure dev/retry builds MUST NOT burn 2.1.1 (13)!
        out2 = json.loads(run_cli(tmp, "bump", "--type", "minor", "--ensure").stdout)
        assert out2["action"] == "kept_unreleased"
        assert out2["marketingVersion"] == "2.1.0" and out2["buildNumber"] == 12

        # 4. Verify --for-release now PASSES and record 2.1.0 (12)
        run_cli(tmp, "verify", "--for-release", expect_ok=True)
        run_cli(tmp, "record", "--type", "minor", "--commit", "c12", "--ipa-sha256", "bbb222")

        # 5. Subsequent patch releases: 2.1.1 (13) -> 2.1.2 (14) -> minor 2.2.0 (15) -> major 3.0.0 (16)
        expected_seq = [
            ("patch", "2.1.1", 13),
            ("patch", "2.1.2", 14),
            ("minor", "2.2.0", 15),
            ("major", "3.0.0", 16),
        ]
        for idx, (btype, exp_ver, exp_bld) in enumerate(expected_seq):
            res = json.loads(run_cli(tmp, "bump", "--type", btype, "--ensure").stdout)
            assert res["next"] == {"marketingVersion": exp_ver, "buildNumber": exp_bld}, res
            run_cli(tmp, "verify", "--for-release", expect_ok=True)
            run_cli(tmp, "record", "--type", btype, "--commit", f"c{exp_bld}", "--ipa-sha256", f"sha{idx}")

        # 6. Hardcoded pbxproj override MUST be rejected by verify
        (tmp / "project.pbxproj").write_text("MARKETING_VERSION = 1.0.0;\n", encoding="utf-8")
        run_cli(tmp, "verify", expect_ok=False)

    print("PASS: release_version.py tests (7/7 assertions passed)")


if __name__ == "__main__":
    main()
