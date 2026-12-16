# Distribution smoke tests

Run from the root of this repository using Linux or WSL2 with Docker Compose,
Python 3.11+, OpenSSL 3, `jq` and `curl`:

```bash
bash tests/run Q1                       # Package and PR evidence checks
bash tests/run Q2                       # Backup and restore in a PostgreSQL container
bash tests/run LAB                      # Check systemd, nested Docker and PostgreSQL
bash tests/run A1                       # Build with an ephemeral key and install
bash tests/run A1 /path/to/signed-package
```

`A1` uses the official bootstrap and `helix` commands. It checks the active
manifest, HTTPS and initial Auth sign-in from outside the lab. For the private
GitLab registry, provide `HELIX_REGISTRY_USER` and `HELIX_REGISTRY_PASSWORD`
from the approved secret store. The password is sent to Docker via stdin and
the registry credentials are discarded with the lab. Use a disposable Linux
Docker host for the privileged system container. The outer Docker socket is
never mounted into it.

To check a prerelease with the package directory produced by the signing job:

```bash
bash tests/run Z2 /path/to/signed-package https://example.github.io/distribution \
  https://github.com/owner/distribution/releases/download
bash tests/run Z2 /path/to/signed-package --private owner/distribution
```

The private path uses an authenticated `gh` session, compares the downloaded
assets against the signed package and follows the documented `--package`
installation path. The public path follows the Pages installer. These commands
do not publish or promote releases.

Q2 installs the CLI using its packaged bootstrap, then uses real PostgreSQL
and pgBackRest. It simulates `systemctl`, so it does not yet test a real backup
timer, service updates, migrations or rollback.
