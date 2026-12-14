# Helix HTTPS ingress

`helix install` configures and starts Caddy automatically. The internal
HTTPS tool documented here is used by the installer and for HTTPS recovery
on the Linux host. It needs Docker Compose,
`flock`, `curl`, `openssl`, the Caddy image listed in `compose.caddy.yaml`, and the
Helix Docker network. Load the image from the installation media when the host
is offline. The network must provide `web-ui`, `web-ui-admin`, `auth-api`,
`platform-api`, `platform-ingestion-api` and, for `/grafana/`, `grafana`.

## Enable HTTPS

Use the stable hostname configured as the Helix public origin, the host's
interface address and the Helix network name. For a private installation:

```bash
sudo bash install-https.sh init helix.plant.internal 192.168.10.20 helix-core_helix private
```

The tool creates the local state, starts Caddy and verifies HTTPS with the
installation's CA. Caddy issues and renews the certificate without Internet
access. To use public ACME, pass `public` instead of `private`. Public DNS must
point at the installation, a certificate authority must be able to reach it
over port 80 or 443, and Caddy needs outbound HTTPS. The tool starts Caddy;
certificate issuance may take additional time in public mode.

In private mode, export only the public CA certificate:

```bash
sudo bash install-https.sh ca > helix-root-ca.crt
```

Distribute it through a trusted channel to browsers, application hosts or
cameras that connect to Helix by HTTPS. Each client trusts it once; routine
certificate renewal requires no client changes.

## Restart and restore

Run `sudo bash install-https.sh up` from the active release to reapply HTTPS.
Back up `/var/lib/helix/caddy` in the protected installation backup, including
hidden files. Restore the directory with its permissions before starting on
a replacement host. Its `data` subdirectory is mounted at `/data`, so replacing
the container does not replace the CA or ACME state. An initialized private
installation with missing CA files refuses to start.

The HTTPS tool manages the web entry point. The application stack owns database
TLS and Auth signing and Data Protection. Protected capacity diagnostics are
not exposed by this ingress.
