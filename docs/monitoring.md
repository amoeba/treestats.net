# Monitoring

Prometheus stores metrics and Tempo stores traces, both on the Grafana server.
Alloy, on the production server, sends them there over Tailscale. View them at
<https://stats.treestats.net>. The server setup is in
`runbooks/treestats-monitoring-setup.atrb`.

## Dashboards

Dashboards live in `grafana/`, one file each, named after the dashboard's UID.
To sync them, create a service account with the Editor role in Grafana under
Administration → Users and access → Service accounts, add a token, and set it as
`GRAFANA_TOKEN`.

| Command | What it does |
|---|---|
| `bundle exec rake grafana:status` | Checks whether the files match Grafana |
| `bundle exec rake grafana:pull` | Copies dashboards from Grafana to `grafana/` |
| `bundle exec rake grafana:push` | Copies dashboards from `grafana/` to Grafana |

After editing a dashboard in the browser, run `grafana:pull` and commit the
result. `grafana:push` stops if someone changed the dashboard in Grafana since the
last sync; set `FORCE=1` to overwrite their changes. A push also updates the
`version` in the file, so commit that too.

To start tracking another dashboard, run `grafana:pull` with `UID_ONLY` set to its
UID.
