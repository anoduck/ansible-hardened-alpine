# hardened-alpine

Ansible playbooks that transform stock Alpine Linux hosts into hardened servers.

The repository contains two playbooks:

| Playbook | Purpose |
|---|---|
| [`hardened-alpine.yml`](#playbook-1-hardened-alpineyml) | Security hardening baseline only |
| [`hardened-alpine-monitoring.yml`](#playbook-2-hardened-alpine-monitoringyml) | The same hardening baseline **plus** a full monitoring & alerting stack |

Both playbooks apply the same hardening core (see [Shared hardening baseline](#shared-hardening-baseline)); the monitoring playbook is a superset — everything documented for the first applies to the second, plus the additions described in its own section. Choose based on whether the host should also serve as a monitoring station.

---

## Playbook 1: `hardened-alpine.yml`

Performs six jobs, in order:

1. **System updates** — refreshes the apk index and upgrades all installed packages.
2. **Kernel hardening** — applies a curated set of sysctl parameters (disables IP forwarding, source routing, redirects; enables SYN cookies, martian logging, symlink/hardlink/fifo protections, kptr/dmesg restriction).
3. **chronyd** — installs and configures chrony against NTP pool servers, enabled at boot.
4. **zsh** — sets zsh as the default shell and deploys a hardened `.zshrc` (`umask 077`, deduplicated shared history, emacs keybindings, tab completion).
5. **OpenSSH** — runs and enables sshd, then prepends a hardened configuration block (public-key-only authentication, no root password login, no X11/agent/TCP forwarding, stricter connection limits, optional modern cipher/MAC/KEX pins).
6. **awall firewall** — installs Alpine Wall on iptables/ip6tables and activates a base policy that accepts only ICMP and configured TCP ports (SSH by default) on the WAN interface; everything else inbound is dropped.

### Requirements

| Requirement | Detail |
|---|---|
| Target OS | Alpine Linux (any recent release) |
| Ansible | 2.14+ recommended (uses FQCN modules throughout) |
| Collection | [`community.general`](https://galaxy.ansible.com/community/general) — provides the `apk` package module |
| Access | SSH with a public key **already** in `authorized_keys` |
| Privileges | The remote user needs passwordless `sudo`/`doas` (playbook runs with `become: true`) |

Install the collection dependency:

```console
$ ansible-galaxy collection install community.general
```

> If you keep dependencies in a `requirements.yml`, add:
>
> ```yaml
> collections:
>   - name: community.general
> ```

### Usage

#### 1. Create an inventory

```ini
# inventory.ini
[alpine]
alpine-host ansible_host=192.0.2.10 ansible_user=alpine
```

#### 2. Run the playbook

```console
$ ansible-playbook -i inventory.ini hardened-alpine.yml
```

To run only part of the configuration, use the built-in tags:

```console
$ ansible-playbook -i inventory.ini hardened-alpine.yml --tags firewall
```

Available tags: `updates`, `packages`, `sysctl`, `chrony`, `zsh`, `ssh`, `firewall`.

### Configuration

All knobs live in the playbook's `vars:` block. The most important ones:

| Variable | Default | Description |
|---|---|---|
| `ssh_port` | `22` | Port sshd listens on; also opened in the firewall |
| `ssh_permit_root_login` | `prohibit-password` | `no` disables root SSH entirely; `prohibit-password` allows key-based root login |
| `zsh_users` | `[root]` | Users who get zsh as their shell and the hardened `.zshrc` |
| `chrony_servers` | `0–3.pool.ntp.org` | NTP pools used by chronyd |
| `awall_wan_iface` | default IPv4 interface | Interface treated as untrusted WAN by the firewall |
| `firewall_allowed_tcp_ports` | `[]` | Extra inbound TCP ports to permit, e.g. `[80, 443]` |
| `hardening_sysctl` | (see playbook) | Dictionary of sysctl parameters written to `/etc/sysctl.d/99-hardening.conf` |

#### Pinned cryptographic settings (optional)

By default the playbook relies on modern OpenSSH defaults, which are already conservative. To pin them explicitly, uncomment in the `vars:` block:

```yaml
ssh_ciphers: "chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes256-ctr"
ssh_macs: "hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com"
ssh_kex_algorithms: "curve25519-sha256,curve25519-sha256@libssh.org,diffie-hellman-group16-sha512"
```

### What gets changed on the target

| Path | Purpose |
|---|---|
| `/etc/sysctl.d/99-hardening.conf` | Kernel hardening parameters |
| `/etc/chrony/chrony.conf` | NTP configuration |
| `~/.zshrc`, `/etc/skel/.zshrc` | Hardened zsh defaults (user + skeleton) |
| `/etc/ssh/sshd_config` | Prepended, validated hardening block (`sshd -t` checked before write) |
| `/etc/awall/optional/00-ansible-base.json` | Awall base policy definition |

The SSH block is inserted at the top of `sshd_config` (first-match-wins semantics guarantee our settings override packaged defaults) and is syntax-validated before being written, with a backup kept alongside.

---

## Playbook 2: `hardened-alpine-monitoring.yml`

Everything from `hardened-alpine.yml`, **plus**:

- **community repository enablement** — Grafana lives in Alpine's `community` repo, which ships commented out. Section 1 enables it first (before any cache/upgrade/package task) using `community.general.apk_repository`, constructing the URL from the detected Alpine release.
- **Prometheus** (`:9090`, internal-only) — scrapes four local jobs: itself, node_exporter, Grafana's `/metrics`, and Alertmanager.
- **node_exporter** (`:9100`, bound to loopback) — host metrics; Prometheus scrapes it locally, so the firewall never needs to open the port.
- **Alertmanager** (`:9093`, internal-only) — routes `up == 0` (InstanceDown) alerts to **both an email receiver (SMTP) and a webhook receiver** (works with Slack, Discord, Mattermost, PagerDuty-compatible gateways, or your own endpoint), with `send_resolved` enabled. Includes group/routing timers and an inhibition rule so one dead instance doesn't trigger three duplicate per-job alerts.
- **Grafana** (`:3000`, externally exposed) — Prometheus datasource and **three dashboards** provisioned declaratively under `/etc/grafana/provisioning` and `/var/lib/grafana/dashboards` (no manual UI setup):
  1. **CPU / Memory / Disk** — CPU %, memory %, load averages, per-mount filesystem usage (tmpfs/overlay excluded), disk read/write throughput.
  2. **Network** — inbound/outbound bits/s per interface, errors+drops, established TCP connections.
  3. **Services** — `up` health per scrape target, availability over time, scrape duration, healthy-target count.
- **Alert rules** — `/etc/prometheus/alert_rules.yml` defines `InstanceDown` (critical, `up == 0` for 2 minutes) and `ScrapeErrorsIncreasing` (warning for targets that respond but export no samples).

> **Note on Alpine services:** Alpine uses OpenRC rather than systemd, so systemd-style unit states are not available to node_exporter; the "Services" dashboard's health checks are local scrape targets (prometheus, node_exporter, grafana, alertmanager).

### Additional requirements

Same as playbook 1, plus:

- Package names `node-exporter` and `alertmanager` may vary between Alpine releases — verify with `apk search node-exporter` / `apk search alertmanager` and adjust `node_exporter_package` / `alertmanager_package` if needed.
- Grafana lives in the `community` repository; the playbook enables it automatically (see below), but nothing else is required from you for that step.

### Usage

Same inventory and invocation pattern as playbook 1, pointing at the second file:

```console
$ ansible-playbook -i inventory.ini hardened-alpine-monitoring.yml
```

Additional tags: `repos`, `prometheus`, `alerting`, `node_exporter`, `grafana`, `dashboards`. For example, to rerun only the dashboard and Grafana parts:

```console
$ ansible-playbook -i inventory.ini hardened-alpine-monitoring.yml --tags grafana,dashboards
```

### Additional configuration

In addition to the shared variables, the monitoring playbook's `vars:` block defines:

| Variable | Default | Description |
|---|---|---|
| `alpine_mirror` | `https://dl-cdn.alpinelinux.org/alpine` | Mirror used when constructing the community repo URL. Override if your host pins a regional/private mirror |
| `alpine_release` | derived from gathered facts, e.g. `v3.22` | Release path appended to the mirror. Override with `edge` for Alpine edge installs |
| `node_exporter_package` | `node-exporter` | Apk package name — verify on your release |
| `alertmanager_package` | `alertmanager` | Apk package name — verify on your release |
| `prometheus_port` | `9090` | Prometheus listen port (internal-only) |
| `alertmanager_port` | `9093` | Alertmanager listen port (internal-only) |
| `grafana_port` | `3000` | Grafana UI port (opened in the firewall) |
| `node_exporter_web_listen` | `127.0.0.1:9100` | node_exporter bind address; loopback by default |
| `grafana_admin_password` | *(placeholder)* | Set on Grafana's first DB initialisation only; afterwards change via the UI. Use Ansible Vault |
| `smtp_smarthost` | `smtp.example.org:587` | SMTP relay Alertmanager sends alert email through |
| `smtp_from` / `smtp_auth_username` / `smtp_auth_password` | *(placeholders)* | Email sender/auth; put the password in Ansible Vault |
| `alert_email_to` | `ops@example.com` | InstanceDown email recipient(s) |
| `webhook_url` | *(placeholder)* | Webhook endpoint for alerts (Slack/Discord/custom) |
| `alert_group_wait` | `30s` | Time collected alerts are held before first notification |
| `alert_group_interval` | `5m` | Minimum delay between grouped notifications |
| `alert_repeat_interval` | `4h` | Interval for re-notifying on ongoing alerts |
| `alert_for_duration` | `2m` | Down-time before `InstanceDown` fires (anti-flap grace) |

Secrets should be supplied via Ansible Vault rather than plaintext vars:

```console
$ ansible-vault encrypt_string 's3cret' --name 'grafana_admin_password'
$ ansible-vault encrypt_string 's3cret' --name 'smtp_auth_password'
```

### Testing alerts end-to-end

Once the stack is deployed:

1. Stop a monitored service, e.g. `rc-service node-exporter stop`.
2. Wait roughly 2.5 minutes (`alert_for_duration` + `alert_group_wait`).
3. The `InstanceDown` alert fires and is delivered to **both** the email and webhook receivers.
4. Restart the service; a `resolved` notification follows (`send_resolved: true`).

Manual config validation on the host:

```console
$ amtool check-config /etc/alertmanager/alertmanager.yml
$ promtool check rules /etc/prometheus/alert_rules.yml
```

### Firewall exposure summary

| Port | Service | Exposure |
|---|---|---|
| 22 (or `ssh_port`) | sshd | WAN-open |
| 3000 | Grafana UI | WAN-open |
| 9090 | Prometheus | localhost-only |
| 9100 | node_exporter | loopback-only |
| 9093 | Alertmanager | localhost-only |

Alert email and webhook delivery happen **outbound**, which the awall policy allows by default.

### What gets changed on the target (in addition to playbook 1)

| Path | Purpose |
|---|---|
| `/etc/apk/repositories` | Community repo line enabled (idempotent, validated) |
| `/etc/alertmanager/alertmanager.yml` | Email + webhook routing configuration |
| `/etc/prometheus/prometheus.yml` | Scrape jobs, rule file, Alertmanager connection |
| `/etc/prometheus/alert_rules.yml` | InstanceDown + scrape-health alert rules |
| `/etc/grafana/provisioning/datasources/prometheus.yaml` | Prometheus datasource |
| `/etc/grafana/provisioning/dashboards/ansible.yaml` | Dashboard file provider |
| `/var/lib/grafana/dashboards/*.json` | The three provisioned dashboards |

---

## Shared notes

### ⚠️ Lockout risks — read before first run

These apply to **both** playbooks:

1. **SSH becomes key-only.** The playbooks set `PasswordAuthentication no`. Ensure your public key is present in the target user's `authorized_keys` *before* the playbook runs.
2. **The firewall drops unsolicited inbound traffic.** The playbooks run `awall activate --force`, which skips awall's 5-minute safety-revert timer. On a first deployment to a remote host, consider activating manually once first:

   ```console
   $ ssh alpine-host
   alpine-host$ awall activate      # auto-reverts in 5 min if you're locked out
   ```

   Also confirm `ssh_port` and `firewall_allowed_tcp_ports` are correct before the automated activation.

Always test from a second, already-connected session rather than relying on your current one.

### Jinja / Go-template collision

Prometheus rule files and Alertmanager config templates use Go text/template syntax (`{{ $labels.job }}`) that collides with Ansible/Jinja. The affected blocks in `hardened-alpine-monitoring.yml` are wrapped in `{% raw %}` — keep them that way if you edit, and keep variable-only lines (like the `for:` durations) *outside* the raw block so Ansible still expands them.

### Repository layout

```
.
├── hardened-alpine.yml                 # Hardening baseline playbook
├── hardened-alpine-monitoring.yml      # Baseline + monitoring/alerting stack
├── README.md                           # This file
└── inventory.ini                       # Your inventory (create this)
```

### Idempotency & re-runs

Both playbooks are idempotent: re-running produces no changes when the host already matches the desired state. Services are only restarted through handlers, and only when the corresponding config file actually changed. The monitoring playbook's Grafana admin-password task only takes effect on Grafana's first database initialisation.

### Troubleshooting

- **`awall: not found`** — the playbooks install awall, so this only appears if the package task failed; check apk mirrors (`/etc/apk/repositories`).
- **Community repo not picked up / package not found** — confirm the line was enabled (`grep community /etc/apk/repositories`) and that the derived `alpine_release` matches your install (override it for edge). Then run `apk update` manually to see any mirror errors.
- **Firewall didn't survive reboot** — ensure the awall OpenRC service is registered: `rc-update add awall default` on the host. Most awall versions restore the active policy at boot from `/etc/awall`.
- **Package names differ between releases** — `node-exporter`, `alertmanager` and friends occasionally get renamed; verify with `apk search` and adjust the `*_package` vars.
- **chrony file paths** — configuration assumes the standard Alpine layout (`/etc/chrony/chrony.conf`); verify with `apk info -L chrony` if your release differs.
- **sshd restart fails** — the blockfile is validated with `sshd -t` before writing, so a failed restart usually indicates an unsupported directive for your OpenSSH version; check `journalctl`/`/var/log/messages` and the `.bak` file `blockinfile` leaves behind.
- **Alerts not arriving** — validate both configs with `amtool`/`promtool` (above), confirm the SMTP credentials work from the host, and remember Alertmanager/port 9093 stays internal by design; watch `/var/log/messages` for Alertmanager send failures.

## License

MIT <https://anoduck.mit-license.org>
