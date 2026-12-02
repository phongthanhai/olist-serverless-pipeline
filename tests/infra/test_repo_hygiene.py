"""Checks that nothing environment-specific or secret is committed under infra/.

Run from the repo root:
    pytest tests/infra -q

Only the standard library and git are needed.
"""
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
INFRA = ROOT / "infra"
# Letters count as boundaries too, so a 12-digit run inside a hex or base64 hash
# (provider hashes in .terraform.lock.hcl) isn't flagged. In an ARN an account ID
# sits between colons, so it still matches.
ACCOUNT_ID = re.compile(r"(?<![0-9A-Za-z])[0-9]{12}(?![0-9A-Za-z])")
FORBIDDEN_SUFFIXES = (".tfstate", ".tfvars", ".tfstate.backup")
FORBIDDEN_NAMES = {"backend.hcl", ".env"}
# The test fixture uses an all-zero account ID on purpose.
ALLOWED_IDS = {"000000000000"}


def git_files(*extra):
    out = subprocess.run(
        ["git", "ls-files", *extra, "--", "infra"], cwd=ROOT, capture_output=True, text=True, check=True
    ).stdout
    return [ROOT / line for line in out.splitlines() if line]


def tracked_files():
    return git_files()


def committable_files():
    """Tracked files plus untracked files git would pick up. Gitignored local files
    (terraform.tfstate, terraform.tfvars, backend.hcl, .terraform/) hold my real
    account details on purpose and are skipped: they can't be committed by accident."""
    return git_files("--cached", "--others", "--exclude-standard")


def test_no_account_ids_in_infra():
    hits = []
    for path in committable_files():
        if not path.is_file():
            continue
        for n, line in enumerate(path.read_text(encoding="utf-8", errors="ignore").splitlines(), 1):
            for m in ACCOUNT_ID.findall(line):
                if m not in ALLOWED_IDS:
                    hits.append(f"{path.relative_to(ROOT)}:{n}: {m}")
    assert hits == [], "Possible AWS account IDs:\n" + "\n".join(hits)


def test_no_state_tfvars_or_backend_config_tracked():
    bad = [
        str(p.relative_to(ROOT))
        for p in tracked_files()
        if p.name.endswith(FORBIDDEN_SUFFIXES) or p.name in FORBIDDEN_NAMES
    ]
    assert bad == [], f"These must stay local: {bad}"


def test_gitignore_covers_terraform_local_files():
    ignore = (ROOT / ".gitignore").read_text(encoding="utf-8")
    for pattern in ("*.tfstate", "*.tfvars", ".terraform/", "backend.hcl"):
        assert pattern in ignore, f".gitignore is missing {pattern}"
