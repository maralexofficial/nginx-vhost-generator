# Live test on node1 (release-candidate acceptance)

> **Not part of the automated test suite.** Run this by hand, in
> daylight, with the 0.4.0-dev release candidate before tagging.
> Everything happens
> in **one single SSH session** — the operator gets an ntfy push for every SSH
> login/logout, so batch all steps into one session and do not open a
> second one.
>
> Preconditions: the release candidate is pushed to `main` and
> `VERSION` reads 0.4.0-dev; you have the
> node1 SSH access (WireGuard, then SSH as `eduardo`, `sudo` for root
> commands). Nothing below touches a live VHost until the adopt step,
> and every destructive step has a backup first.

## 0. Open one SSH session

```bash
ssh eduardo@100.75.22.119
```

Stay in this session for all steps below. If the session drops,
that counts as a second login — avoid it.

## 1. Check the open logrotate question

```bash
command -v logrotate || echo "logrotate is MISSING"
ls -l /etc/logrotate.d/nginx-vhosts 2>/dev/null || echo "no managed rule yet"
```

Expected: on a host without logrotate, the first line prints
`logrotate is MISSING`. logrotate is a hard requirement (like
nginx): the installer (step 2) asks whether to
install it from APT (answer yes) and ensures the rule — this closes
the open question from 2026-12-08.

## 2. Install the tool

The stable release does not exist yet at this point, so install the
candidate explicitly through the dev channel (never the default).
The dev channel never downloads a branch archive: it runs inside a
local git clone, pulls it fast-forward through its `origin`
(deploy key / SSH alias) and installs from the local tree. Without
a clone it fails closed with clone instructions. Clone first (the
deploy key for this host must already be registered), then run
the bootstrap inside the clone:

```bash
git clone git@github.com:maralexofficial/nginx-vhost-generator.git
cd nginx-vhost-generator
sudo bash bootstrap.sh install --channel dev
```

Later dev updates run the same way from inside the clone
(`sudo bash bootstrap.sh update --channel dev`); a dev update with
the same version but a new commit is a real update, not a no-op.

Expected output ends with:

```text
[ OK ] Nginx VHost Manager 0.4.0-dev+<short-commit> installed at /opt/nginx-vhost-generator.
```

During the install the installer asks about any missing dependency
(nginx and Certbot should already be present on node1; logrotate is
a hard requirement like nginx,
may be missing — answer yes to install it from APT). Declining
nginx aborts the installation before anything is written;
declining logrotate aborts before any write; declining certbot
only warns.

Check the install:

```bash
nginx-vhost-generator --version
nginx-vhost-generator --list
ls -l /opt/nginx-vhost-generator/.nvm-install /opt/nginx-vhost-generator/.stub-manifest
cat /etc/logrotate.d/nginx-vhosts
```

`--list` prints `No managed VHosts found.` (the live VHosts are not
managed yet — that is correct). The marker must record
`channel=dev`, `ref=main` and the clone's `commit=` hash for the
candidate install. The
logrotate rule must exist and cover `/var/www/*/logs/*.log`.

## 3. Create a test VHost (no DNS needed)

```bash
sudo nginx-vhost-generator --create nvm-test.invalid static
sudo nginx-vhost-generator --enable nvm-test.invalid
```

Expected: the config is created disabled, then enabled; `nginx -t`
passes on every step. Verify:

```bash
ls -l /var/www/nvm_test_invalid/
cat /etc/nginx/sites-available/nvm-test.invalid.conf
sudo nginx -t
printf 'nvm test page\n' | sudo tee /var/www/nvm_test_invalid/htmldocs/index.html
curl -s -H 'Host: nvm-test.invalid' http://127.0.0.1/
```

The last command must print `nvm test page`.

## 4. HTTPS on the test VHost (optional — needs a certificate)

Skip this step when no certificate exists for the test domain. When
a certificate was requested first (`--request-certificate` with
`certonly` — Certbot never edits VHost configs), enable HTTPS:

```bash
sudo nginx-vhost-generator --enable-ssl nvm-test.invalid
sudo nginx -t
curl -sk -H 'Host: nvm-test.invalid' https://127.0.0.1/ | head -1
```

## 5. Regenerate and delete the test VHost

```bash
sudo nginx-vhost-generator --regenerate nvm-test.invalid
sudo nginx-vhost-generator --delete nvm-test.invalid
```

Expected: `--regenerate` reports `already up to date`; `--delete`
asks for confirmation (`yes`), backs up to
`/var/backups/nginx-vhost-generator/nvm-test.invalid-<timestamp>/`,
then removes the config and the site directory. Verify:

```bash
ls /var/backups/nginx-vhost-generator/
sudo nginx -t
```

## 6. Adopt ONE low-risk live VHost

Pick one low-traffic VHost first (for example a redirect VHost such
as `mail.maralexno.de`, or a proxy VHost). Do **not** adopt all 14 at
once. Review the plan and the diff carefully — adopt shows both
before asking for confirmation.

```bash
sudo nginx-vhost-generator --adopt mail.maralexno.de
```

Expected flow:

1. The tool prints the adopt plan (detected type, TLS state, site
   directory move to the underscored name, log path changes).
2. The tool prints the full diff (`diff -u`).
3. Only after you type `yes` does it back up
   (`/var/backups/nginx-vhost-generator/mail.maralexno.de-<timestamp>/`),
   move the directory, replace the config, run `nginx -t` and reload.

Verify after adopt:

```bash
sudo nginx -t
curl -s -o /dev/null -w '%{http_code}\n' https://mail.maralexno.de/
sudo nginx-vhost-generator --show mail.maralexno.de
sudo nginx-vhost-generator --list
```

If anything is wrong, restore from the backup directory printed by
adopt (config file + `site.tar.gz`) and reload Nginx.

Adopt the remaining VHosts one at a time, in later sessions, only
after the first one proves stable.

## 7. Remaining open checks (same session)

```bash
sudo certbot renew --dry-run --no-random-sleep-on-renew
```

This closes the open renewal check for the three manual-SSL VHosts
(`maralex.xyz`, `s.maralex.xyz`, `pixel.maralex.xyz`) from
2026-12-08. Expected: `Congratulations, all simulated renewals
succeeded` (or a clear error to fix — never edit a VHost config to
fix it; only the tool edits configs).

## Rollback

- **Tool update gone wrong:** `update.sh` restores the previous
  installation from `/opt/nginx-vhost-generator/backup/<timestamp>/`
  automatically on verification failure. Manual restore:
  `sudo tar -xzf /opt/nginx-vhost-generator/backup/<timestamp>/install.tar.gz -C /opt/nginx-vhost-generator`.
- **A VHost adopt/regenerate/delete gone wrong:** the backup
  directory printed by the command holds `<domain>.conf` and
  `site.tar.gz`. Copy the config back to
  `/etc/nginx/sites-available/<domain>.conf`, extract the site
  archive into `/var/www/`, then `sudo nginx -t && sudo systemctl reload nginx`.
- **Uninstall the tool:** `sudo nginx-vhost-generator-uninstall`
  (keeps the config in `/etc/nginx-vhost-generator`; VHosts,
  certificates and the logrotate rule are never removed).
