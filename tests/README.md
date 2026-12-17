# Public distribution checks

Run the same two checks as the `helix-pr-evidence` GitHub check from the
distribution root on Linux or WSL2. Requirements: Docker Compose, Python
3.11+, OpenSSL 3 and `jq`.

```bash
bash tests/run Q1    # Package, signature and PR evidence checks
bash tests/run Q2    # Backup and restore with PostgreSQL and pgBackRest
```

Q2 uses public PostgreSQL and pgBackRest dependencies and simulates `systemctl`.
Neither check pulls private Helix images. The [private release pipeline](https://gitlab.vaxtor.com/helix-server-core/helix-core-solution/-/wikis/06.-Delivery-and-upgrades/01.-Release-pipeline)
owns the real server lab, update and browser checks, and publication.
