# Alerting

Two independent layers. Both push to the same secret ntfy.sh topic.

| Layer | Runs on | Covers | Channel |
| :--- | :--- | :--- | :--- |
| Grafana rules (`infrastructure/monitoring-oci/`) | OCI host, outside the cluster | nodes, core, GoTrue/PostgREST, database standby and lag, WAL retained by a slot, disk, off-site backup age | ntfy push |
| External watcher (`terraform/monitoring/`) | AWS | heartbeat from the OCI host missing (~15 min), new messages in DLQs, messages older than 30 min | ntfy push and e-mail |

`critical` alerts arrive with high priority; `warning` alerts with normal priority, repeated once a
day. `daniel-ubuntu` being off is a warning: it is an extra node.

Not covered: certificate expiry (CNPG renews its own), Tailscale keys (expiry disabled) and the
`core-events` queue age (it has no consumer yet).

## Deploy

1. `terraform/monitoring`: fill `terraform.tfvars` (`alert_email`, `ntfy_topic`), `terraform apply`,
   then click the confirmation link AWS sends to that address.
   The provider does not read an `aws login` profile directly; export the session first:
   `eval "$(aws configure export-credentials --profile hb-admin --format env)"`.
2. Monitoring host: copy `infrastructure/monitoring-oci/` to `/opt/hyperbrain/monitoring` (the host
   copy is not a git checkout; keep its `.env` and `prometheus/k8s-scraper.token`), add `NTFY_TOPIC`
   to `.env`, then `docker compose up -d`.
3. Heartbeat: put the `heartbeat_access_key_id` / `heartbeat_secret_access_key` outputs in
   `/etc/hyperbrain/heartbeat.env` (root, mode 600) as `AWS_ACCESS_KEY_ID` /
   `AWS_SECRET_ACCESS_KEY`, install the two units from `heartbeat/` into `/etc/systemd/system/` and
   `systemctl enable --now hyperbrain-heartbeat.timer`.

On the phone: install the ntfy app and subscribe to the topic.

## Rollback

`docker compose stop` in `/opt/hyperbrain/monitoring`,
`systemctl disable --now hyperbrain-heartbeat.timer`, and `terraform destroy` in
`terraform/monitoring` (it only holds the watcher).

## Opening Grafana

Alert links point to `http://100.110.72.116:3000/`, the Tailscale address of
`hyperbrain-oci`: connect the VPN first. Log in as `admin` with
`GRAFANA_ADMIN_PASSWORD` from `/opt/hyperbrain/monitoring/.env`.

The host needs `net.ipv4.ip_nonlocal_bind=1`
(`/etc/sysctl.d/90-hyperbrain-nonlocal-bind.conf`), otherwise Grafana cannot
start on boot before Tailscale is up.
