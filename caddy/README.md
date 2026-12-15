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
