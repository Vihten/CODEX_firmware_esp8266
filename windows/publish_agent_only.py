"""Stage a trusted builder output locally, or publish that exact commit on explicit GO."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from zipfile import ZipFile

REMOTE = "https://github.com/Vihten/CODEX_firmware_esp8266.git"
CHANNEL = Path("windows/agent-v2")
FILES = ("manifest.json", "package.zip", "bootstrap.zip")


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args], text=True).strip()


def verify(tree, release, installed):
    trust = tree / "esp32-s3/agent"
    command = """
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSHOME 'Modules/Microsoft.PowerShell.Utility/Microsoft.PowerShell.Utility.psd1')
. './esp32-s3/agent/source/agent_update.ps1'
[void](Test-AgentPackage './esp32-s3/agent' $env:LF_CANDIDATE ([long]$env:LF_INSTALLED))
"""
    subprocess.run(["powershell", "-ExecutionPolicy", "RemoteSigned", "-NoProfile", "-NonInteractive", "-Command", command],
                   cwd=tree, env=dict(os.environ, LF_CANDIDATE=str(release), LF_INSTALLED=str(installed)), check=True)
    with ZipFile(tree / CHANNEL / "bootstrap.zip") as prior, ZipFile(release / "package.zip") as pkg, ZipFile(release / "bootstrap.zip") as boot:
        names = boot.namelist()
        if len(set(names)) != len(names) or set(names) != set(prior.namelist()):
            raise ValueError("Bootstrap file list differs from published layout")
        for name in names:
            if name in pkg.namelist():
                expected = pkg.read(name)
            elif name == "agent-update-public.xml":
                expected = (trust / name).read_bytes().strip()
            elif name in {"install_codex_lan_agent.ps1", "start_codex_lan_agent.cmd", "README.txt",
                          "install_codex_lan_agent.cmd", "update_codex_lan_agent.cmd",
                          "configure_peer_firewall.ps1", "configure_peer_firewall.cmd"}:
                # A setup change must already be committed in the trusted source
                # tree. Compare the actual Git blob, never a local working copy.
                committed = subprocess.check_output(
                    ["git", "-C", str(tree), "show", f"HEAD:esp32-s3/agent/source/{name}"]
                )
                expected = committed.replace(b"\r\n", b"\n")
                if boot.read(name) == expected.replace(b"\n", b"\r\n"):
                    continue
            else:
                expected = prior.read(name)
                if name.endswith(".md") and boot.read(name) != expected:
                    source = (trust / "source" / name).read_bytes()
                    if boot.read(name).replace(b"\r\n", b"\n") == source.replace(b"\r\n", b"\n"):
                        continue
            if boot.read(name) != expected:
                raise ValueError(f"Unexpected bootstrap content in {name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parent,
                        help="Path inside the publication checkout (defaults to this script's checkout)")
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--prepare", type=Path, metavar="SIGNED_DIRECTORY")
    action.add_argument("--go", metavar="FULL_COMMIT")
    parser.add_argument("--rehearse-base", help="Historical parent for an offline rehearsal")
    args = parser.parse_args()
    repo = Path(git(args.repo.resolve(), "rev-parse", "--show-toplevel"))
    if git(repo, "remote", "get-url", "origin") != REMOTE:
        raise ValueError("Unexpected publication remote")
    if args.go and args.rehearse_base:
        parser.error("Historical rehearsal is prepare-only")
    if args.rehearse_base:
        base = git(repo, "rev-parse", "--verify", args.rehearse_base + "^{commit}")
    else:
        git(repo, "fetch", "--no-tags", REMOTE, "refs/heads/main")
        base = git(repo, "rev-parse", "FETCH_HEAD")
    paths = sorted((CHANNEL / name).as_posix() for name in FILES)
    if args.go:
        commit = git(repo, "rev-parse", "--verify", args.go + "^{commit}")
        if args.go != commit or git(repo, "show", "-s", "--format=%P", commit) != base:
            raise ValueError("Candidate must be an exact single child of current GitHub main")
        if sorted(git(repo, "diff", "--name-only", base, commit).splitlines()) != paths:
            raise ValueError("Candidate changes unexpected paths")
    with tempfile.TemporaryDirectory() as temp:
        tree = Path(temp) / "candidate"
        git(repo, "worktree", "add", "--detach", str(tree), base)
        try:
            channel = tree / CHANNEL
            installed = json.loads((channel / "manifest.json").read_bytes())["version"]
            release = args.prepare.resolve() if args.prepare else Path(temp) / "signed"
            if args.go:
                release.mkdir()
                for name in FILES:
                    blob = subprocess.check_output(["git", "-C", str(repo), "show", f"{commit}:{(CHANNEL / name).as_posix()}"])
                    (release / name).write_bytes(blob)
            # Verify the exact bytes copied into isolation, before staging.
            frozen = Path(temp) / "verified"
            frozen.mkdir()
            for name in FILES:
                shutil.copyfile(release / name, frozen / name)
            verify(tree, frozen, installed)
            if args.go:
                git(repo, "push", REMOTE, commit + ":refs/heads/main")
                print("Published", commit)
                return
            for name in FILES:
                shutil.copyfile(frozen / name, channel / name)
            git(tree, "add", "--", *paths)
            if sorted(git(tree, "diff", "--cached", "--name-only").splitlines()) != paths:
                raise ValueError("Expected exactly three channel files")
            version = json.loads((channel / "manifest.json").read_bytes())["version"]
            git(tree, "commit", "-m", f"Release Windows agent {version}")
            commit = git(tree, "rev-parse", "HEAD")
            git(repo, "update-ref", f"refs/agent-candidates/{commit}", commit)
            print("Local candidate", commit, "based on", base, flush=True)
        finally:
            git(repo, "worktree", "remove", "--force", str(tree))


if __name__ == "__main__":
    main()
