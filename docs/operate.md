# Operate Helix

## Back up and recover

Use [Manage PostgreSQL backups](../postgres/README.md#manage-postgresql-backups)
to choose a destination, enable backups, check capacity and stage a
database restore. Use **Backups and storage** in Admin or
`sudo helix backup status` on the server to check recent backup status.

For recovery after losing the host, also preserve:

- The signed release and access to its images by digest.
- PostgreSQL configuration and TLS files, plus the backup repository
  credentials and encryption key.
- Installation configuration and application volumes.
- Auth's signing key and persistent Data Protection key ring.
- Caddy state under `/var/lib/helix/caddy`. Restore it before starting
  Caddy on the replacement host. Keeping the same private HTTPS CA
  means clients can keep trusting it.

PostgreSQL uses its own CA and verifies the certificate and hostname
(`VerifyFull`). Its TLS files and Auth keys are independent of web
certificate renewal. Test recovery of the complete installation in an
isolated environment before relying on the procedure.

The CLI stores installation configuration in `/var/lib/helix/configuration`,
release files in `/var/lib/helix/releases`, and active and pending release
state in `/var/lib/helix/deployment.json`.

## Troubleshoot an installation

Start with the selected release and pending phase. Run these commands
in Bash on the Helix server:

```bash
sudo helix status
sudo docker logs --tail 80 --timestamps helix-core-caddy-1
```

For other logs, use the container name shown by `helix status`. Check the
earliest failed task before checking dependent services. Seeders and the
NATS Stream Manager should complete successfully; APIs, frontends and
workers should keep running.

- **Images:** Check the registry login and the missing digest. For an
  offline installation, the image must already be loaded.
- **HTTPS:** Check DNS, the bind interface and client CA trust. For public
  certificates, check Caddy logs for ACME errors.
- **PostgreSQL:** If managed preparation failed, fix the error and retry
  `sudo helix postgres prepare` with the same release. For a DBA-managed
  cluster, check the listener, client access rules, both role grants and
  certificate hostname. A successful local Unix socket check does not
  prove a container can connect over TLS.
- **NATS:** Check the Stream Manager logs and broker connection before
  investigating Outbox workers.
- **HTTP 401 or 403:** Check the issuer, audience, scopes and user
  permissions. A rejected request alone does not mean Helix is down.

For a pending operation, fix the cause and retry the same signed release.
Before sharing logs with support, remove tokens, keys and environment
values.

## Check observability availability

The signed pilot includes Grafana and Prometheus. It does not include
the separate Capacity Planner data source. `/capacity-metrics/` returns
`404` on this installation.
