# Build and publish a release

`images.json` at the repository root pins every Compose service to a digest.
Update it in the release commit when the image digests change. The current inventory
uses the application images from Platform pipeline `265904`, the web
pipelines `265890` and `265891`, and the `0.4.8` solution images for Auth and
NATS Stream Manager. Use one successful pipeline for all four Platform images.

## Tag a new version

The [internal release guide](https://gitlab.vaxtor.com/helix-server-core/helix-core-solution/-/wikis/06.-Delivery-and-upgrades/01.-Release-pipeline)
explains setup, signing, lab checks and publication.
GitHub Actions runs the PR checks, builds and signs each tagged candidate
once, and gives those exact files to the private GitLab lab. After the
private install passes, GitHub publishes the same files as a prerelease.

Replace the contents of `release-notes.md` for each new tag. Put the intended
tag in the heading, summarize what changed since the previous release, and
include any action the operator needs to take. Link to the operator guide
in the release's own tag (for example
`https://github.com/Vaxtor-Technologies/helix-distribution/tree/v0.0.4#operator-guides`,
using the tag being prepared). GitHub Releases retains the notes for
earlier versions. Keep shared procedures in the [operator guides](../README.md#operator-guides).

1. Prepare `release-notes.md` for the intended version and update
   `images.json` if the image digests changed. On GitHub, check
   that the intended commit is on `main` and matches a merged PR with
   successful `helix-pr-evidence`. The evidence artifact is requested for
   90 days, subject to the repository retention policy.
2. In [Releases](https://github.com/Vaxtor-Technologies/helix-distribution/releases),
   check the highest published version, including pre-releases. Choose a
   strictly higher version in `vMAJOR.MINOR.PATCH` form, with no leading
   zeroes except for `0` itself. The publisher also enforces `v0.0.3` as the
   historical floor, so `v0.0.4` is the earliest possible GitHub release.
   The tags already imported did not bring their releases or assets.
3. If the validated commit is the current GitHub `main` tip, run these
   commands from the Distribution checkout, with `origin` pointing to GitHub.
   Replace the example version with the one you selected:

   ```bash
   git fetch origin main
   git log -1 --oneline origin/main
   ```

   Confirm the commit shown is the one you checked, then create and push its tag:

   ```bash
   version=v0.0.4
   git tag "$version" origin/main
   git push origin "refs/tags/$version"
   ```

4. Open **Actions > Build and verify a release candidate**. The private
   install job links to its GitLab run. The prerelease appears after the
   private installation passes. Wait for the public download and upgrade
   checks before editing the release to clear **Set as a pre-release**.
   The Pages job checks the successful run, the current stable baseline
   and the published file hashes before advancing `stable.json`.
   If verification fails before deploy, GitHub restores the prerelease
   mark after confirming the release is unchanged and stable is still older.

Do not move or reuse a pushed tag for different content. Use a newer
version to fix a package that has already been published. An incompatible
upgrade can leave a tested fresh-install prerelease available; it cannot
advance the stable channel.

## Tools

- `gitlab_inventory.py`: resolve GitLab image digests, optionally using the
  four Platform receipts and explicit Web UI and Admin UI digests.
- `compose.py` and `verify_compose.py`: stage the allowlisted files, then
  check the resolved inventory, shared network and published ports.
- `build_cli.py`: package `helix`, its Bash modules and the trusted public key.
  It embeds that archive in `bootstrap.sh` from `bootstrap.sh.in`. The
  bootstrap verifies the archive's SHA-256 digest before installing it.
- `package.py`: take the generated `bootstrap.sh` and build the application
  archive and signed manifest using OpenSSL 3. The manifest includes the
  bootstrap digest for CLI self-updates and the hashes of the PostgreSQL
  scripts published as separate assets.
- `build_release.sh`: build the CLI, verify Compose, then sign the final layout.

For a local build check, from the distribution root with Python 3.11+ and
Docker Compose:

```bash
python3 -B release_build/compose.py --images images.json --output payload
python3 -B release_build/verify_compose.py payload
```
