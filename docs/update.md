# Update Helix

Run these commands in Bash on the Helix server. Updating the CLI and
updating the application are separate operations.

## Update the Helix CLI

Check the installed version and the version announced on the stable channel:

```bash
helix --version
sudo helix self-update --check
```

If a newer release is available, install it and confirm the version:

```bash
sudo helix self-update
helix --version
```

Helix checks the signed manifest and verifies the bootstrap against it
before running it. The CLI refuses downgrades. The application, databases
and installation settings are unchanged.

If your CLI has no `self-update` command or no stable channel URL,
[install the current CLI](install.md#install-the-helix-cli) once.

## Check and apply an application update

The pilot updates only the Web UI and Admin UI images. All other image
digests and packaged configuration must match the installed release.
The update does not run database migrations or change installation settings.

Check the current installation and the version offered by the
[stable channel](https://vaxtor-technologies.github.io/helix-distribution/channels/stable.json):

```bash
sudo helix status
sudo helix update --check
```

`--check` verifies the signed release metadata and prints the target
without changing containers. If there is no stable channel URL, select
an approved [GitHub Release](https://github.com/Vaxtor-Technologies/helix-distribution/releases)
and pass its version to `--check`, for example `sudo helix update --check --version 0.0.9`.
For a downloaded release, pass `--package DIR` at both check and apply time.

Apply the exact version you checked. Replace `0.0.9` with that version;
the CLI accepts it with or without the leading `v`.

```bash
sudo helix update --version 0.0.9
sudo helix status
```

`sudo helix update` without a version reads the stable channel again at
apply time. Helix checks compatibility before changing containers and
uses Docker's registry login when pulling images.

Confirm the expected version is active, no operation is pending and both
web apps work. If the new web images fail their checks, Helix attempts to
restore the previous web images. If interrupted or recovery could not be
verified, `helix status` reports the pending version and phase. Fix the
reported cause and retry the same version or local package. This does
not restore PostgreSQL.
