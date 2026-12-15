# HTTPS entry point

Caddy is the only service that publishes host ports. It shares the application
Compose network and routes requests to both web apps, Auth, Platform, Ingestion
and Grafana. Route definitions are in `routes.caddy`.

The installer starts Caddy before the other services so private mode can
export its CA into the application trust directory. Use `sudo helix ca`
to export the public certificate for client trust. Public mode uses ACME
and needs a reachable public hostname. Both modes keep persistent state
under `/var/lib/helix/caddy`, outside the release. Preserve this state across
container recreation and upgrades.

## Ingestion replicas

The default is one `platform-ingestion-api` container and one `platform-api`
container. Firmware keeps using the same public `/ingestion/` URL. Caddy
checks `/startup` on each ingestion container separately and stops selecting
unhealthy containers once detected. It can try another backend when the
connection fails before dispatch; it does not automatically replay a
recognition `POST` after dispatch. A camera may still have to resend if its
connection is interrupted.

For a fresh, directly managed Compose lab, set `HELIX_INGESTION_REPLICAS=2`
in the Compose environment before starting the stack. The setting controls
both the container count and Caddy's upstream list; do not use `--scale`
alone. Caddy uses Compose's default container names on the private network.
The replicas share PostgreSQL and the `platform-media` volume. Each adds its
own connection pool and memory use, so verify database connection headroom
and that one replica can handle the required load before relying on failover.

The signed pilot installer keeps one replica by default and currently updates
only web images. Its installation settings are protected; manual edits are
not a supported way to scale an installed release.

### TODO: rolling ingestion updates

Teach the signed updater to start and verify one replacement at a time,
admit traffic gradually, and let the old replica finish in-flight requests
before stopping it. Test replay across replicas, purge during an upload,
capacity with one replica and compatibility between both image versions
before allowing backend rollouts. Replicas on the same host still share that
host and its storage and database failure modes.
