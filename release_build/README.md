# Build and publish a release

`images.json` at the repository root pins every Compose service to a digest.
Change it and `release-notes.md` in the release commit. The current inventory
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

## GitLab

- In **Settings > Repository > Protected tags**, protect `v*` and let only
  the release maintainers create matching tags. Tag a commit reachable
  from the default branch with a version such as `v1.0.0`.
- In **Operate > Environments**, create `distribution-release` if it does
  not exist. Leave the external URL empty; this environment scopes access
  to the signing variables.
- In **Settings > CI/CD > Variables**, create `HELIX_RELEASE_PRIVATE_KEY`
  from `helix-release-private.pem` and `HELIX_RELEASE_PUBLIC_KEY` from
  `helix-release-public.pem`. Use type **File**, enable **Protect variable**,
  set the environment scope to `distribution-release`, and disable variable
  expansion. Set **Visibility** to **Visible**: GitLab masking requires a
  single line without whitespace, and PEM values contain line breaks.
  Paste the complete PEM, including its `BEGIN` and `END` lines,
  into each value. The publication job receives the file paths. It signs
  with the private key and ships only the public key in the CLI.
- Enable Generic Packages and Releases for the project. Disable duplicate
  uploads for generic package versions, and keep published versions and image
  digests available. The job token is used within this project.

Merge requests and default-branch pushes validate the packaged Compose without
starting it. A protected version tag also builds the self-contained bootstrap,
signs the release manifest, verifies the signature with the configured public
key, uploads the application and CLI artifacts plus the three PostgreSQL
scripts, and creates the GitLab Release. Publication is
serialized and rejects a version equal to or below the highest published
`vMAJOR.MINOR.PATCH`, before uploading files. If an earlier run uploaded
files but did not create its Release, a retry can reuse identical files and
fill in missing uploads. A file with different bytes fails.
The job does not deploy to a VM or promote the stable channel.

## Publish Pages and promote a stable release

Enable GitLab Pages for the project and allow clients to read the site
without a GitLab login. The project and its package registry can remain
private. Protect the default branch and the `stable-v*` tag pattern.
Permit only release maintainers to create those tags; keep promotion tags
in the repository as the channel's history.

A push to the protected default branch publishes `/install` and
`/channels/stable.json`. Use the HTTPS URL under **Deploy > Pages**.
If GitLab provides an HTTP `CI_PAGES_URL` but the site is already served
over HTTPS by a proxy or a custom domain, set the project CI/CD variable
`HELIX_PAGES_URL` to that working HTTPS base URL, without `/install` or
`/channels/stable.json`. The Pages job and future CLI builds use the same
override. If the site has no working HTTPS endpoint, ask the instance
administrator to enable HTTPS before publishing the installer.
The installer reads only the version from the channel and downloads the
bootstrap from the private package registry. The channel has no version
until the first promotion; `install --version` works with a published version.

After validating a published release in the lab, create a protected
promotion tag on a commit from the default branch that includes the Pages
pipeline. For example, from a current checkout of the default branch:

```bash
git tag stable-v0.0.3
git push origin refs/tags/stable-v0.0.3
```

This tag selects the already published `v0.0.3`; it does not rebuild or
resign it. The Pages job verifies the corresponding GitLab Release and
bootstrap link. It always reads the highest promotion tag from GitLab in
version order, even when an older job is retried. Never move or delete a
promotion tag. To correct a stable release, publish and validate a higher
version, then promote it.

## Tools

- `gitlab_inventory.py`: resolve GitLab image digests, optionally using the
  four Platform receipts and explicit Web UI and Admin UI digests.
- `compose.py` and `verify_compose.py`: stage the allowlisted files, then
  check the resolved inventory, shared network and published ports.
- `package.py`: create the application archive, release notes and signed
  manifest using OpenSSL 3. It publishes the PostgreSQL scripts separately
  and records their hashes in the signed manifest.
- `build_cli.py`: package `helix`, its Bash modules and the trusted public key.
  It embeds that archive in `bootstrap.sh` from `bootstrap.sh.in`. The
  bootstrap verifies the archive's SHA-256 digest before installing it.
- `publish.sh`: upload the outputs and link them in the GitLab Release using
  the job token.

For a local build check, from the distribution root with Python 3.11+ and
Docker Compose:

```bash
python3 -B release_build/compose.py --images images.json --output payload
python3 -B release_build/verify_compose.py payload
```
