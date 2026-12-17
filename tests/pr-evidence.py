#!/usr/bin/env python3
"""Bind successful PR checks to the tree released by a protected tag."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


WORKFLOW = "pr.yml"
GROUPS = {"package": "passed", "postgres-backup": "passed"}


def command(*args):
    return subprocess.check_output(args, text=True).strip()


def api(endpoint):
    return json.loads(command("gh", "api", "--paginate", "--slurp", endpoint))


def tree():
    return command("git", "rev-parse", "HEAD^{tree}")


def report(repo, number, head, commit_tree, run, attempt):
    return {
        "schema": 1,
        "repository": repo,
        "pull_request": number,
        "head": head,
        "tree": commit_tree,
        "run": run,
        "attempt": attempt,
        "groups": GROUPS,
    }


def write(path):
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
    pr = event["pull_request"]
    if command("git", "rev-parse", "HEAD") != os.environ["GITHUB_SHA"]:
        raise ValueError("The PR job must test GitHub's merge result.")
    evidence = report(os.environ["GITHUB_REPOSITORY"], pr["number"], pr["head"]["sha"],
                      tree(), int(os.environ["GITHUB_RUN_ID"]), int(os.environ["GITHUB_RUN_ATTEMPT"]))
    path.write_text(json.dumps(evidence, sort_keys=True) + "\n", encoding="utf-8")


def verify(repo, default_branch):
    commit = command("git", "rev-parse", "HEAD")
    commit_tree = tree()
    subprocess.run(["git", "merge-base", "--is-ancestor", commit, f"refs/remotes/origin/{default_branch}"],
                   check=True)
    pulls = api(f"repos/{repo}/commits/{commit}/pulls?per_page=100")
    for page in pulls:
        for pr in page:
            if not (pr["merged_at"] and pr["merge_commit_sha"] == commit
                    and pr["base"]["ref"] == default_branch and pr["base"]["repo"]["full_name"] == repo):
                continue
            head = pr["head"]["sha"]
            runs = api(f"repos/{repo}/actions/workflows/{WORKFLOW}/runs"
                       f"?event=pull_request&status=success&head_sha={head}&per_page=100")
            for run_page in runs:
                for run in run_page["workflow_runs"]:
                    if not (run["event"] == "pull_request" and run["conclusion"] == "success"
                            and run["head_sha"] == head):
                        continue
                    run_id, attempt = run["id"], run["run_attempt"]
                    artifacts = api(f"repos/{repo}/actions/runs/{run_id}/artifacts?per_page=100")
                    name = f"helix-pr-evidence-{attempt}"
                    if not any(item["name"] == name and not item["expired"]
                               for artifact_page in artifacts for item in artifact_page["artifacts"]):
                        continue
                    with tempfile.TemporaryDirectory() as directory:
                        command("gh", "run", "download", str(run_id), "--repo", repo, "--name", name,
                                "--dir", directory)
                        actual = json.loads((Path(directory) / "pr-evidence.json").read_text())
                    if actual == report(repo, pr["number"], head, commit_tree, run_id, attempt):
                        print("Reused package and PostgreSQL backup evidence: "
                              f"https://github.com/{repo}/actions/runs/{run_id}")
                        return
    raise ValueError("No matching successful PR evidence for this tag. "
                     "Package and PostgreSQL backup checks only run on PRs.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    subcommands = parser.add_subparsers(dest="action", required=True)
    subcommands.add_parser("write").add_argument("path", type=Path)
    verifier = subcommands.add_parser("verify")
    verifier.add_argument("repo")
    verifier.add_argument("default_branch")
    args = parser.parse_args()
    try:
        if args.action == "write":
            write(args.path)
        else:
            verify(args.repo, args.default_branch)
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Helix PR evidence: {error}")
