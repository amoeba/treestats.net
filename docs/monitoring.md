# Monitoring

Prometheus stores metrics and Tempo stores traces, both on the Grafana server.
Alloy, on the production server, sends them there over Tailscale. View them at
<https://stats.treestats.net>. The server setup is in
`runbooks/treestats-monitoring-setup.atrb`.

## Dashboards and alerts

Dashboards live in `grafana/`, one file each, named after the dashboard's UID.
Alert rules live in `grafana/alerts/`, one file per rule group.
To sync them, create a service account with the Editor role in Grafana under
Administration → Users and access → Service accounts, add a token, and set it as
`GRAFANA_TOKEN`.

| Command | What it does |
|---|---|
| `bundle exec rake grafana:status` | Checks whether the files match Grafana |
| `bundle exec rake grafana:pull` | Copies dashboards and alerts from Grafana to `grafana/` |
| `bundle exec rake grafana:push` | Copies dashboards and alerts from `grafana/` to Grafana |

After editing a dashboard or alert in the browser, run `grafana:pull` and commit the
result. `grafana:push` stops if something was changed in Grafana since the last
sync; set `FORCE=1` to overwrite those changes. A push also updates the dashboard's
`version` and the rules' `updated` times in the files, so commit those too.

To start tracking another dashboard, run `grafana:pull` with `UID_ONLY` set to its
UID.

### Alerts

Every rule sends to the Grafana contact point named `Discord`, which must exist
before you push. Its webhook URL is a secret, so it is set in Grafana and not kept
here.

| Alert | Fires when |
|---|---|
| App not reporting | No metrics from the web process for 5 minutes |
| Server errors | Above 5% of requests for 5 minutes |
| Slow responses | Average above 1 second for 10 minutes |
| Low memory | Below 5% available on either server for 10 minutes |
| Low disk space | Below 15% free on either server for 5 minutes |

Grafana cannot report that its own server is down. Use an outside uptime checker
for that.
