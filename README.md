# hardened-alpine

An Ansible playbook that transforms a stock Alpine Linux host into a security-hardened server.

The playbook performs six jobs, in order:

1. **System updates** — refreshes the apk index and upgrades all installed packages.
2. **Kernel hardening** — applies a curated set of sysctl parameters (disables IP forwarding, source routing, redirects; enables SYN cookies, martian logging, symlink/hardlink/fifo protections, kptr/dmesg restriction).
3. **chronyd** — installs and configures chrony against NTP pool servers, enabled at boot.
4. **zsh** — sets zsh as the default shell and deploys a hardened `.zshrc` (`umask 077`, deduplicated shared history, emacs keybindings, tab completion).
5. **OpenSSH** — runs and enables sshd, then prepends a hardened configuration block (public-key-only authentication, no root password login, no X11/agent/TCP forwarding, stricter connection limits, optional modern cipher/MAC/KEX pins).
6. **awall firewall** — installs Alpine Wall on iptables/ip6tables and activates a base policy that accepts only ICMP and configured TCP ports (SSH by default) on the WAN interface; everything else inbound is dropped.

## Requirements

| Requirement | Detail |
| - | - |
| Target OS | Alpine Linux (any recent release) |
| Ansible | 2.14+ recommended (uses FQCN modules throughout) |
| Collection | [`community.general`](https://galaxy.ansible.com/community_general) — provides the `apk` package module |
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

## Repository layout

```
.
├── hardened-alpine.yml    # The playbook
├── README.md              # This file
└── inventory.ini          # Your inventory (create this)
```

## Usage

### 1. Create an inventory

```ini
# inventory.ini
[alpine]
alpine-host ansible_host=192.0.2.10 ansible_user=alpine
```

### 2. Run the playbook

```console
$ ansible-playbook -i inventory.ini hardened-alpine.yml
```

To run only part of the configuration, use the built-in tags:

```console
$ ansible-playbook -i inventory.ini hardened-alpine.yml --tags firewall
```

Available tags: `updates`, `packages`, `sysctl`, `chrony`, `zsh`, `ssh`, `firewall`.

### 3. Verify (optional)

```console
$ ansible alpine-host -i inventory.ini -m shell -a "apk version; rc-status; awall list"
```

## Configuration

All knobs live in the playbook's `vars:` block. The most important ones:

| Variable | Default | Description |
| - | - | - |
| `ssh_port` | `22` | Port sshd listens on; also opened in the firewall |
| `ssh_permit_root_login` | `prohibit-password` | `no` disables root SSH entirely; `prohibit-password` allows key-based root login |
| `zsh_users` | `[root]` | Users who get zsh as their shell and the hardened `.zshrc` |
| `chrony_servers` | `0–3.pool.ntp.org` | NTP pools used by chronyd |
| `awall_wan_iface` | default IPv4 interface | Interface treated as untrusted WAN by the firewall |
| `firewall_allowed_tcp_ports` | `[]` | Extra inbound TCP ports to permit, e.g. `[80, 443]` |
| `hardening_sysctl` | (see playbook) | Dictionary of sysctl parameters written to `/etc/sysctl.d/99-hardening.conf` |

### Pinned cryptographic settings (optional)

By default the playbook relies on modern OpenSSH defaults, which are already conservative. To pin them explicitly, uncomment in the `vars:` block:

```yaml
ssh_ciphers: "chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes256-ctr"
ssh_macs: "hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com"
ssh_kex_algorithms: "curve25519-sha256,curve25519-sha256@libssh.org,diffie-hellman-group16-sha512"
```

## ⚠️ Lockout risks — read before first run

Two settings in this playbook can disconnect you from the machine:

1. **SSH becomes key-only.** The playbook sets `PasswordAuthentication no`. Ensure your public key is present in the target user's `authorized_keys` *before* the playbook runs.
2. **The firewall drops unsolicited inbound traffic.** The playbook runs `awall activate --force`, which skips awall's 5-minute safety-revert timer. On a first deployment to a remote host, consider activating manually once first:
   ```console
   $ ssh alpine-host
   alpine-host$ awall activate      # auto-reverts in 5 min if you're locked out
   ```
   Also confirm `ssh_port` and `firewall_allowed_tcp_ports` are correct before the automated activation.

Always test from a second, already-connected session rather than relying on your current one.

## What gets changed on the target

| Path | Purpose |
| - | - |
| `/etc/sysctl.d/99-hardening.conf` | Kernel hardening parameters |
| `/etc/chrony/chrony.conf` | NTP configuration |
| `~/.zshrc`, `/etc/skel/.zshrc` | Hardened zsh defaults (user + skeleton) |
| `/etc/ssh/sshd_config` | Prepended, validated hardening block (`sshd -t` checked before write) |
| `/etc/awall/optional/00-ansible-base.json` | Awall base policy definition |

The SSH block is inserted at the top of `sshd_config` (first-match-wins semantics guarantee our settings override packaged defaults) and is syntax-validated before being written, with a backup kept alongside.

## Idempotency & re-runs

The playbook is idempotent: re-running produces no changes when the host already matches the desired state. Services are only restarted through handlers, and only when the corresponding config file actually changed.

## Troubleshooting

- **`awall: not found`** — the playbook installs awall, so this only appears if the package task failed; check apk mirrors (`/etc/apk/repositories`).
- **Firewall didn't survive reboot** — ensure the awall OpenRC service is registered: `rc-update add awall default` on the host. Most awall versions restore the active policy at boot from `/etc/awall`.
- **chrony file paths** — configuration assumes the standard Alpine layout (`/etc/chrony/chrony.conf`); verify with `apk info -L chrony` if your release differs.
- **sshd restart fails** — the blockfile is validated with `sshd -t` before writing, so a failed restart usually indicates an unsupported directive for your OpenSSH version; check `journalctl`/`/var/log/messages` and the `.bak` file `blockinfile` leaves behind.

## License

MIT <https://anoduck.mit-license.org>
