# Nightscout server

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Rebuild a self-hosted [Nightscout](https://nightscout.github.io/) site from
nothing in about half an hour: the official Docker image on a small Ubuntu VM,
nginx with Let's Encrypt in front, the data in MongoDB Atlas.

The server holds no data and no hand-made state. Its configuration is copied
into this repository with secrets and personal settings replaced by
placeholders; the real values live in a git-ignored `.env` (see
[`.env.example`](.env.example)). `bin/provision` builds a fresh server from
the repository, and `bin/pull` refreshes the copies from a running server,
redacting on the server and refusing anything that looks like a leak.

> **Disclaimer.** This is documentation of a personal setup, not a product.
> It is **not a medical device** and gives no medical advice. Provided
> **"as is", without warranty of any kind**, under the MIT licence (see
> [`LICENSE`](LICENSE)). Use it at your own risk.

## How it works

```mermaid
flowchart LR
    subgraph clients["Clients"]
        aaps["AAPS<br/>(uploader)"]
        ha["Home Assistant<br/>(read token)"]
        fol["Followers, browsers<br/>(read token)"]
    end
    subgraph vm["Ubuntu 24.04 VM"]
        nginx["nginx<br/>TLS 1.2+, Let's Encrypt<br/>port 80 redirects to 443"]
        app["nightscout container<br/>127.0.0.1:1337"]
    end
    atlas[("MongoDB Atlas")]
    repo["This repository<br/>bin/provision, bin/pull"]

    aaps -->|HTTPS| nginx
    ha -->|HTTPS| nginx
    fol -->|HTTPS| nginx
    nginx -->|"HTTP, localhost only"| app
    app -->|MONGODB_URI| atlas
    repo -.->|SSH| vm
```

| Part | What |
|---|---|
| Server | A small Ubuntu 24.04 LTS VM, arm64 or amd64, for example an AWS EC2 `t4g.micro`; about 7 GB of disk is enough |
| Address | `NS_NAME` from `.env`, for example `ns.example.org` (an A record to the server's public address) |
| Nightscout | Docker container `nightscout`, image `nightscout/cgm-remote-monitor:latest`, started by `docker-compose.yml` in the SSH user's home (`/home/ubuntu`), `restart: always`, listens on `127.0.0.1:1337` only |
| Data | MongoDB Atlas, not on the server. Losing the server loses nothing but the setup, which is in this repository |
| TLS | nginx in front (`nginx/nightscout.conf.template`, filled in with `NS_NAME`); certificate from Let's Encrypt, renewed by the certbot snap timer |
| Access | SSH as `ubuntu` with a key, keys only (passwords off) |
| Daily restart | root's crontab reboots the server at 00:00 server time every day (`cron/root.crontab`); Nightscout is away for about a minute |
| Clients | AAPS uploads; Home Assistant and followers read, with read-only tokens |

## Requirements

- **Your machine:** bash, `ssh`/`scp`, `git`, `sed`, `grep` and `perl`
  (Linux or macOS have them), and [`gitleaks`](https://github.com/gitleaks/gitleaks)
  (`brew install gitleaks`, or a release from GitHub): `bin/pull` and the
  pre-commit hook refuse to run without it.
- **Server:** Ubuntu 24.04 LTS with a public address; inbound 80 and 443,
  and 22 (preferably only from your own addresses); an SSH user with
  passwordless `sudo` (the default `ubuntu` user of the cloud images has it).
- **DNS:** a name you control for `NS_NAME`, with an A record you can change.
- **MongoDB Atlas:** a cluster and its connection string. The free tier
  works, but has no backups of its own (see [Hardening notes](#hardening-notes)).

## Quick start

`bin/provision` was written from a running server's state and has **not yet
been run against a fresh server**. It is about 40 lines; read it first.

1. **Create the server.** Launch an Ubuntu 24.04 instance with inbound 80,
   443 and 22 open (see [Requirements](#requirements)) and the key pair that
   `NS_KEY` belongs to.
2. **Point DNS at it.** Set the A record `NS_NAME` to the server's public
   address, then wait until it resolves: `dig +short ns.example.org` (with
   your `NS_NAME`) must print that address. certbot in step 5 can only get
   the certificate once it does. Without a static address (an Elastic IP on
   AWS) the address survives a reboot but changes on stop/start or with a new
   instance; then both this record and the address allowed in MongoDB Atlas
   (step 3) have to follow it.
3. **Allow the server in MongoDB Atlas** under Network Access: add the
   server's public address. Do this before step 5; until then Nightscout
   cannot reach its database, and the smoke test at the end of
   `bin/provision` shows no running Nightscout.
4. **Configure.**

   ```sh
   git clone https://github.com/markusbaumg/nightscout-server.git
   cd nightscout-server
   git config core.hooksPath .githooks   # commit check, once per clone
   cp .env.example .env && chmod 600 .env
   openssl rand -hex 16                  # prints a 32-character API_SECRET, if you need a new one
   "${EDITOR:-vi}" .env                  # NS_NAME, API_SECRET, MONGODB_URI, AUTH_DEFAULT_ROLES, NS_KEY
   ```

5. **Provision.**

   ```sh
   bin/provision <server-address>              # key from NS_KEY in .env, default ~/.ssh/ns.pem
   bin/provision <server-address> <ssh-key>    # or name the key here
   ```

   `<server-address>` is `NS_NAME` (or the public IP address). The script:
   - installs Docker (`docker.io`, `docker-compose-v2`), nginx,
     unattended-upgrades and the certbot snap;
   - copies `docker-compose.yml` and the server block of `.env`
     (`API_SECRET`, `MONGODB_URI`, `AUTH_DEFAULT_ROLES`, mode 600) into the
     SSH user's home and starts Nightscout;
   - limits nginx to TLS 1.2 and 1.3 (`/etc/nginx/nginx.conf`), gets the
     certificate with certbot's nginx method (registered without an e-mail
     address; reloads nginx after each renewal), then installs the site from
     the template with `NS_NAME` filled in;
   - enables the ordinary `-updates` pocket for unattended-upgrades and
     installs root's crontab (the nightly restart);
   - waits 20 seconds and prints the HTTP status of the local Nightscout and
     the result of `certbot renew --dry-run`. `local Nightscout: 401` is the
     healthy answer with `AUTH_DEFAULT_ROLES=denied` (up, but locked), `200`
     with `readable`. Any other code, or `000`, means it is not answering
     yet; `sudo docker logs nightscout` on the server shows why (often the
     database, see step 3);
   - ends with a reminder about MongoDB Atlas, which step 3 has already done.
6. **Check.** Open `https://<NS_NAME>`; with `denied` it asks for
   `API_SECRET` (or a token) first.
   - **First setup:** create the tokens in Nightscout's Admin Tools
     (`https://<NS_NAME>/admin`) as one subject per client: role `admin` for
     AAPS (its NSClientV3 asks for an admin token), role `readable` for Home
     Assistant and for each follower. The subject list shows each token. In
     AAPS, enter the URL and the AAPS token in the NSClientV3 settings
     (Nightscout URL and NS access token, not `API_SECRET`).
   - **Rebuild with the old `API_SECRET` and database:** the tokens are
     unchanged; check that AAPS uploads again.

## Configuration

All settings come from `.env` (copy of [`.env.example`](.env.example), mode
600, never committed). One `KEY=value` per line, without quotes: the scripts
read single keys with `sed` and never source the file, because a MongoDB URI
contains `&` and `?`.

| Key | Used by | Meaning |
|---|---|---|
| `API_SECRET` | server | Nightscout's admin secret, at least 12 characters. AAPS and Home Assistant use tokens created in Nightscout, not this |
| `MONGODB_URI` | server | Connection string of the MongoDB Atlas cluster that holds the Nightscout data |
| `AUTH_DEFAULT_ROLES` | server | `denied` (default, recommended): nothing can be read without a token. `readable`: anyone who knows the address can read all glucose, treatment and pump data |
| `NS_NAME` | this machine | DNS name of the site, for example `ns.example.org` |
| `NS_KEY` | this machine | SSH private key for the server, default `~/.ssh/ns.pem` |
| `NS_SSH_USER` | this machine | SSH user, default `ubuntu` |

`bin/provision` copies only the three server keys to the server. `bin/pull`
also takes `NS_NAME`, `NS_KEY` and `NS_SSH_USER` from the environment, which
wins over `.env`.

Settings that are not secret are in [`docker-compose.yml`](docker-compose.yml):
units mmol/L (`DISPLAY_UNITS`), the enabled plugins (`ENABLE`), `DISPLAY`,
`SHOW_RAWBG` and the time zone (`TZ`). `INSECURE_USE_HTTP=true` because TLS
ends at nginx. With `AUTH_DEFAULT_ROLES=denied`, give followers and Home
Assistant read-only tokens from Nightscout's Admin Tools (see
[Quick start](#quick-start), step 6).

To change a setting on a running server, edit `~/docker-compose.yml` there,
run `sudo docker compose up -d`, then [`bin/pull`](#keeping-secrets-out-of-git)
here. A new variable whose name looks secret or personal becomes a
placeholder named after itself in the copy: `- CUSTOM_TITLE=Foo` becomes
`- CUSTOM_TITLE=${CUSTOM_TITLE}`. For a rebuild, add it to `.env` and to the
keys `bin/provision` copies.

## Rebuild from nothing

Nothing of value lives on the server: the data is in MongoDB Atlas, the setup
is in this repository. Three things are **not** here and must be at hand:

- the two secrets `API_SECRET` and `MONGODB_URI`. If they are lost, both are
  set anew (a new database password in Atlas, a new `API_SECRET`). Every
  Nightscout access token changes with a new `API_SECRET`, so AAPS, Home
  Assistant and followers then get new tokens;
- the SSH key (`NS_KEY`);
- access to the cloud account (server and DNS zone) and to MongoDB Atlas.

With those, follow the [Quick start](#quick-start). Without a snapshot or
image of the server, this is the way back.

A new server has a new SSH host key. If `NS_NAME` is still in
`~/.ssh/known_hosts` from the old server, `ssh`, `bin/provision` and
`bin/pull` stop with `REMOTE HOST IDENTIFICATION HAS CHANGED`. Remove the old
entry first: `ssh-keygen -R ns.example.org` (with your `NS_NAME`), and
`ssh-keygen -R <address>` too if you connected to the address before.

## Operations

Log in with the values from `.env`, for example
`ssh -i ~/.ssh/ns.pem ubuntu@ns.example.org`.

### What the server does by itself

| Job | How | When |
|---|---|---|
| All Ubuntu updates (security and ordinary) | `unattended-upgrades` (apt timers); the `-updates` pocket is enabled in `/etc/apt/apt.conf.d/50unattended-upgrades` | daily |
| Certificate renewal | certbot snap timer, nginx method, then reloads nginx (`renew_hook`) | twice a day; renews about 30 days before expiry |
| Restart | root's crontab (`cron/root.crontab`); also activates new kernels | 00:00 every day |
| Log rotation | logrotate | daily |

Certificates renew through the nginx method; the `standalone` method cannot
work while nginx holds port 80.

### Updating Nightscout

Deliberately not automatic, because AAPS depends on Nightscout's API. The
`latest` image is only fetched when asked. Read the release notes first, then
on the server:

```sh
cd ~ && sudo docker compose pull && sudo docker compose up -d
```

That is about 20 seconds without Nightscout. On a server that has the
standalone binary, the command is `docker-compose`.

### Monthly checklist

1. **Ubuntu:** nothing to do; updates install by themselves and the nightly
   restart activates them. `sudo apt update && apt list --upgradable` shows
   what is held back.
2. **Nightscout:** update as above, after reading the release notes.
3. **Health check** on the server:

   ```sh
   sudo docker ps                   # container nightscout up, port 127.0.0.1:1337
   df -h /                          # below 85 %
   sudo certbot renew --dry-run     # must end with "all simulated renewals succeeded"
   ```

   If the disk is fuller: `sudo journalctl --vacuum-size=100M`,
   `sudo docker image prune -f`, `sudo apt clean`. From anywhere, with your
   `NS_NAME` and a read-only token:

   ```sh
   curl -s -o /dev/null -w '%{http_code}\n' https://ns.example.org/api/v1/status.json
   # 401 with AUTH_DEFAULT_ROLES=denied: up, but locked (200 with readable)
   curl -s 'https://ns.example.org/api/v1/status.json?token=<read-only token>'
   # must report "status":"ok"
   ```

4. **After any change** to the compose file, the nginx site or the crontab:
   run `bin/pull` here (next section).

## Keeping secrets out of git

The repository is meant to be public, so two guards keep the real values on
the server and in `.env`.

**`bin/pull`** (needs `gitleaks`) refreshes `docker-compose.yml`,
`nginx/nightscout.conf.template` and `cron/root.crontab` from the server:

- Before the compose file and the crontab leave the server, their comment
  lines are dropped and `bin/redact.sed` runs there (the compose file's
  three header lines come from this repository). `AUTH_DEFAULT_ROLES` becomes
  `${AUTH_DEFAULT_ROLES:-denied}`, and the value of every variable whose name
  contains `SECRET`, `PASS`, `TOKEN`, `KEY`, `USER`, `URI`, `URL`,
  `CONNECTION`, `LOGIN`, `ACCOUNT`, `MAIL`, `PHONE`, `TITLE`, `NAME` or
  `HOST` becomes a placeholder named after the variable
  (`- CUSTOM_TITLE=Foo` becomes `- CUSTOM_TITLE=${CUSTOM_TITLE}`). It handles
  `- KEY=value`, `- "KEY=value"` and `KEY: value`, and lower-case names in
  list items (`- custom_title=Foo`).
- The server's name, in any letter case, is written back as `${NS_NAME}` in
  all three files.
- The pulled files land in a temporary folder and are checked there, case
  insensitively. `bin/pull` stops if they still hold:
  - a URL, unless its host is `localhost`, `127.0.0.1` or a placeholder
    such as nginx's `$server_name`;
  - a MongoDB connection string (`mongodb:` or `mongodb+srv:`);
  - an e-mail address;
  - an IPv4 address other than `127.0.0.1`, or an IPv6 address;
  - a host name with two or more dots, such as `ns.example.org`;
  - `token=`, `api-secret`, `authorization` or `bearer`;
  - a value glued to a placeholder (`${API_SECRET}abc`), the trace of a
    redaction that missed part of a value;
  - the server's name or its zone (`NS_NAME` without its first label); this
    check also covers every tracked file;
  - anything `gitleaks` finds.

  It reports only where (file and line, or just "the pulled files" for
  gitleaks), never the value, and says "Nothing was changed": the tracked
  files are only overwritten when every check passes.
- It ends with `git status --short`. Look at `git diff`, then commit and push.

**`.githooks/pre-commit`** (enable once per clone with
`git config core.hooksPath .githooks`) needs `gitleaks` and refuses every
commit while it is missing. It refuses a commit when:

- the author or the committer e-mail is not a GitHub noreply address
  (`...@users.noreply.github.com`); `GIT_AUTHOR_EMAIL` and
  `GIT_COMMITTER_EMAIL` win over `git config user.email`;
- `gitleaks` finds a secret in the staged changes;
- the staged diff contains `NS_NAME` from `.env` or its zone, in any letter
  case.

## Hardening notes

- SSH: keys only; restrict port 22 in the security group to known addresses
  if you can.
- Keep Nightscout's port on `127.0.0.1` so only nginx reaches it, and keep
  TLS 1.2+ only (`bin/provision` sets this in `/etc/nginx/nginx.conf`).
- Keep the secrets in `.env` (mode 600) next to the compose file, not inline.
- Use `AUTH_DEFAULT_ROLES=denied`, and `readable` tokens for every client
  except AAPS.
- Free MongoDB Atlas clusters have no backups of their own; export the data
  regularly if it matters to you.
- On AWS: require tokens for instance metadata (IMDSv2) and attach no
  instance role.

## Testing

There is no automated test suite. What exists:

- `bin/provision` ends with a smoke test: the local Nightscout status code
  (`401` with `AUTH_DEFAULT_ROLES=denied`, `200` with `readable`) and a
  certbot dry run.
- The [health check](#monthly-checklist) above, for a running server.
- The leak checks in `bin/pull` and the pre-commit hook, for the repository.
- Lint for the scripts:

  ```sh
  shellcheck -S warning bin/provision bin/pull .githooks/pre-commit
  ```

- A throwaway local Nightscout for tests, with its own MongoDB and an https
  name that points to `127.0.0.1`: [`test-rig/`](https://github.com/markusbaumg/aaps-client-control/tree/main/test-rig)
  in the repository `aaps-client-control`.

## Project structure

```text
.
├── .env.example                    settings template; copy to .env (git-ignored)
├── docker-compose.yml              the Nightscout service, placeholders only
├── nginx/nightscout.conf.template  nginx site; ${NS_NAME} is filled in by bin/provision
├── cron/root.crontab               root's crontab: restart at 00:00 every day
├── bin/
│   ├── provision                   set up a fresh Ubuntu 24.04 server from this repository
│   ├── pull                        refresh the copies from the server, with leak checks
│   └── redact.sed                  redaction rules that bin/pull runs on the server
├── .githooks/pre-commit            refuses commits with secrets, the real site name or a non-noreply e-mail
└── LICENSE                         MIT
```

## Licence and credits

The scripts and documentation here are MIT, see [`LICENSE`](LICENSE).

[Nightscout](https://github.com/nightscout/cgm-remote-monitor)
(`nightscout/cgm-remote-monitor`) is the work of the Nightscout project and
its contributors, published under the GNU Affero General Public License v3;
it is only used here as its unmodified Docker image. Thanks also to
[AAPS](https://github.com/nightscout/AndroidAPS),
[Let's Encrypt](https://letsencrypt.org/) and
[certbot](https://certbot.eff.org/).
