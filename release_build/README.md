# Build and publish a release

`images.json` at the repository root pins every Compose service to a digest.
Update it in the release commit when the image digests change. The current inventory
uses the application images from Platform pipeline `265904`, the web
pipelines `265890` and `265891`, and the `0.4.8` solution images for Auth and
NATS Stream Manager. Use one successful pipeline for all four Platform images.

## Create the release signing key once

Use the same Ed25519 key pair for pilot and production releases in this
distribution. Existing installations trust the public key shipped with their
CLI. Reuse an existing authorized pair; changing it requires a planned
rotation. Keep a recoverable copy of the private key in the approved secret
store. This key is independent of each installation's HTTPS CA.

To create the first pair, use **Windows PowerShell** on an authorized
workstation with OpenSSL on `PATH`. Open the terminal in a private folder
outside the repository. OpenSSL writes both PEM files to that folder.

```powershell
if ((Test-Path helix-release-private.pem) -or (Test-Path helix-release-public.pem)) {
    throw 'A signing key file already exists in this folder.'
}
openssl genpkey -algorithm ED25519 -out helix-release-private.pem
if ($LASTEXITCODE -ne 0) { throw 'Private key generation failed.' }
openssl pkey -in helix-release-private.pem -pubout -out helix-release-public.pem
if ($LASTEXITCODE -ne 0) { throw 'Public key generation failed.' }
```

## Configure the GitHub repository

- Enable GitHub Actions and protect `main` with a branch ruleset requiring
  pull requests, current branches and the GitHub Actions check
  `helix-pr-evidence`. Do not allow direct pushes, force pushes or bypasses.
  Run the first CI PR before selecting the new check, then make it required
  before merging. Review changes to CI and evidence code before merging them.
- In **Settings > Rules > Rulesets**,
  create two **New tag ruleset** entries. Set both to **Active** and set
  **Target tags > Include by pattern** to `v*`:
  - **Release tag creation**: enable only **Restrict creations**. Add the
    release maintainers' team to the bypass list with mode **Always**.
  - **Release tag immutability**: enable **Restrict updates** and **Restrict
    deletions**. Leave the bypass list empty.

  Keeping these rules separate allows maintainers to create release tags
  while preventing them from moving or deleting tags already pushed.
- In **Settings > Environments**, create `distribution-release` and restrict
  deployments to the version tag pattern `v*`. Add environment secrets
  `HELIX_RELEASE_PRIVATE_KEY` and `HELIX_RELEASE_PUBLIC_KEY` from the
  corresponding PEM files, including their `BEGIN` and `END` lines.
  The workflow uses files for signing and ships only the public key.
- Create the `distribution-lab` environment restricted to version tags.
  Add `HELIX_REGISTRY_USER` and `HELIX_REGISTRY_PASSWORD` with read-only
  access to the private GitLab images in `images.json`. Start with the GitHub
  Ubuntu runner. Set the repository variable `HELIX_LAB_RUNNER` to a
  dedicated ephemeral Linux runner label if GitHub-hosted runners cannot
  reach the registry or run the system lab. Run PRs on the ordinary runner.
- The PR evidence artifact is requested for 90 days, subject to the
  repository retention policy. The release workflow stops before signing
  if evidence is missing, expired or for a different tree.

Tag rules protect Git refs. GitHub's separate **immutable releases** setting
can affect whether a published pre-release can be edited. Leave it off unless
your GitHub settings allow promotion without changing the release assets.

## Publish a new version

Replace the contents of `release-notes.md` for each new tag. Put the intended
tag in the heading, summarize what changed since the previous release, and
include any action the operator needs to take. GitHub Releases and the Git
tags retain the notes for earlier versions. Keep general installation and
pilot guidance in the repository README and operator wiki.

1. Prepare `release-notes.md` for the intended version and update
   `images.json` if the image digests changed. On GitHub, check
   that the intended commit is on `main`, contains the release workflow and
   matches a merged PR with successful evidence.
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

4. In **Actions**, wait for the signed package installation (A1) and the
   **Publish prerelease** job. Its summary links to the candidate so it can
   be tested while Z2 installs the published copy in a new lab.

The tag rulesets select `v*`; Actions checks the exact format. A tag such as
`v1.2` or `stable-v1.2.3`, or a valid version tag without protection, fails
validation when it triggers the workflow. A version at or below the highest
already published fails before uploading files, except to resume an identical
prerelease. These checks can reject the
release even if GitHub accepted the tag push. Do not move or reuse a pushed
tag. If the commit or version was wrong, use a new, higher version. If only
the upload was interrupted, rerun the workflow for the same tag; it reuses
identical draft assets and uploads missing files.

While the repository is private, Z2 downloads with GitHub authentication
and tests `--package`. For a public repository Z2 uses the existing public
Pages `/install` with an explicit version. Image downloads use the registries
recorded in `images.json`.

## Publish Pages and promote a stable release

Choose **GitHub Actions** under **Settings > Pages > Source**. If the
`github-pages` environment uses **Selected branches and tags**, allow
`v*` as a **Tag** rule. A branch rule does not allow tags.
GitHub controls the site's visibility independently of
the repository. If the site is public but the repository is private, the
site can announce a stable version, but downloading its release assets
still requires repository access.

In **Settings > Secrets and variables > Actions > Variables**, set
`HELIX_PAGES_URL` to the HTTPS base URL for the site, without `/install` or
`/channels/stable.json`. New CLI builds use it to find the stable channel.
The Pages deployment reports its URL after the first stable release.

Leave `HELIX_ENABLE_STABLE_PROMOTION` unset in the customer repository while
the full acceptance matrix is incomplete. Set it to `true` in an isolated
test repository to exercise the promotion job. Promotion requires Z2 and
compares the hosted assets again before marking the same prerelease stable.
It then calls Pages with the exact promoted tag. Manually editing a release
does not deploy Pages. Pages refuses to announce a lower version than the one
already served and verifies the channel after deployment. To retry a failed
deployment, rerun the failed jobs for that tag.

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
- `publish.sh`: publish the outputs as GitHub Release assets using `GITHUB_TOKEN`.

For a local build check, from the distribution root with Python 3.11+ and
Docker Compose:

```bash
python3 -B release_build/compose.py --images images.json --output payload
python3 -B release_build/verify_compose.py payload
```
