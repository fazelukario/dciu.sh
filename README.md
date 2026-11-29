# dciu.sh

dciu.sh (Docker Container Image Updater) keeps your Docker containers up to date. It is a single POSIX shell script,
in the style of [acme.sh](https://github.com/acmesh-official/acme.sh): run it from cron and it checks every container
for a newer image of its tag, without pulling. Then, as each container's mode says, it updates the container, only
tells you about the update, or leaves the container alone.

- Checks Docker Hub, ghcr.io and other registries without pulling anything.
- Three modes per container: `autoupdate`, `monitor` (the default) and `none`.
- Updates Docker Compose services (`docker compose pull` and `up`) and other containers (through a script of yours
  that creates the container again).
- Notifications by Discord, Telegram and email; Discord and Telegram messages have a button that opens the image's
  page.
- Most settings can also be set per container with a label, which overrides the global value in `dciu.conf`.
- Leaves alone what it can't update safely: images pinned to a digest, containers created from an image ID, images
  built on the host, Docker Swarm services, and re-published tags whose image didn't change.
- Runs with dash, busybox ash, bash or any other POSIX `sh`; one run at a time; an exit code for cron.

## How it works

Each run (for example once a day from cron):

1. dciu lists every container, running or stopped (`docker ps -a`).
2. It reads the container's settings: the container's label, else `dciu.conf`, else the default (see
   [Configuration](#configuration)). The mode decides what happens next:
   - `autoupdate`: check for a newer image and update the container;
   - `monitor`: check and report, never touch the container;
   - `none`: skip the container.
3. It checks for a newer image of the container's tag: the digest the registry has for the tag is compared with the
   digests of the image the container runs. Nothing is pulled for this.
   - Docker Hub: the Docker Hub tags API.
   - ghcr.io: the registry API (an anonymous pull token, or one for `GITHUB_TOKEN`).
   - Any other registry, and Docker Hub with `PRIVATE_REPO`: `docker manifest inspect`, with the credentials of
     `docker login`.
4. When there is a newer image, it reports it (`update_available`). In `autoupdate` mode it then updates the
   container:
   - A container of a Docker Compose project (when `UPDATE_COMPOSE` is on): `docker compose pull <service>`, then
     `docker compose up` for that service (`COMPOSE_RECREATE='service'`) or for every service of the project
     (`'stack'`).
   - Any other container: `docker pull`, `docker stop`, `docker rm`, then your script `cmds/<container name>.sh`
     creates the container again, and dciu starts it when it was running (or when `START_STOPPED` is on).
   - When the pulled image is identical to the running one (the registry re-published the tag without changes), the
     container is left alone (`SKIP_IDENTICAL_IMAGES`).
   - With `PRUNE_DANGLING`, `docker image prune -f` runs after the update.
5. Notifications go out for the events you choose (see [Notifications](#notifications)).

Containers dciu skips, with a line that says why:

- an image pinned to a digest (`nginx@sha256:...`) or a container created from an image ID: there is no newer image
  for them;
- an image built or loaded on this host (`docker build`, `load`, `import`, `commit`): there is nothing on a registry
  to compare it with (`SKIP_LOCAL_IMAGES`);
- in `autoupdate` mode: a stopped container (unless `UPDATE_STOPPED`), a Compose container (unless
  `UPDATE_COMPOSE`), a one-off container of `docker compose run`, and a container of a Docker Swarm stack. These send
  an `update_skipped` notification.

## Requirements

- A POSIX shell (`sh`): dash, busybox ash, bash, ...
- The docker CLI, run by a user that may use the Docker daemon (root or a member of the `docker` group).
  `docker manifest inspect` (part of the docker CLI since 20.10) is used for registries other than Docker Hub and
  ghcr.io.
- `curl`: Docker Hub and ghcr.io lookups, Discord and Telegram notifications.
- `jq`: Docker Hub and ghcr.io lookups.
- `base64` or `openssl`, `sha256sum`, `realpath`, `mktemp` and the usual `awk`, `sed`, `grep`, `tr`, `fold`, `date`.
- Optional:
  - `timeout` (coreutils or busybox): the `HTTP_TIMEOUT` limit for `docker manifest inspect` (curl requests have
    their own);
  - Docker Compose v2 (`docker compose`) or `docker-compose`: updates of Compose services;
  - Python 3 (or 2.7) or curl: email notifications;
  - Docker 29.2 or later (API 1.53, CLI and daemon): telling local images apart on the containerd image store
    (`SKIP_LOCAL_IMAGES`).

## Installation

```sh
git clone https://github.com/fazelukario/dciu.sh.git /opt/dciu.sh
cd /opt/dciu.sh
cp dciu.conf.example dciu.conf
chmod 600 dciu.conf
```

Then edit `dciu.conf`: [dciu.conf.example](dciu.conf.example) explains every setting, and
[Configuration](#configuration) below has an overview. dciu.sh reads `dciu.conf` from its own directory (links
resolved), wherever you run it from. `chmod 600` because the file can hold tokens and passwords.

For containers that are not part of a Compose project, put the scripts that create them again in `cmds/` (see
[Examples](#examples)).

To update dciu.sh later: `git pull` in that directory. Your `dciu.conf` and `cmds/` scripts are not tracked by git;
new settings show up in `dciu.conf.example` and all of them have defaults, so an older `dciu.conf` keeps working.

## Quick start

1. Keep `MODE='monitor'` (the default): dciu only reports, it changes nothing.
2. Notifications: `dciu.conf.example` enables Discord and Telegram (`NOTIFY_MODULE='discord,telegram'`). Fill in
   their settings (see [Notifications](#notifications)), or set `NOTIFY_MODULE=''` until you do: without them every
   notification ends in an error.
3. Run it and read the output: which containers have a newer image, which are skipped and why.

   ```sh
   cd /opt/dciu.sh && ./dciu.sh
   ```

4. Give the containers you want updated automatically the label `dciu.mode=autoupdate`. Docker can't change the
   labels of an existing container: add the label where the container is defined (its Compose file, its `docker run`
   command or its `cmds/` script) and create it again. A Compose container also needs `UPDATE_COMPOSE` (or the label
   `dciu.update-compose=true`); any other container needs its script `cmds/<container name>.sh`.
5. Add a cron job (see [Usage](#usage)).

## Usage

```text
dciu.sh [-h | --help | -v | --version]
```

Without an option dciu.sh does a run. `-h`/`--help` shows the usage, `-v`/`--version` the version; both work without
a `dciu.conf`. Any other argument is an error: nothing runs and the exit code is 1.

A cron job, every day at 04:00 (the info lines go to `/dev/null`, errors still reach cron's mail, and everything is
in the log file; Docker Compose writes its progress to stderr, so an update of a Compose service sends a mail too).
cron runs jobs with a short `PATH` (often only `/usr/bin:/bin`): set it in the crontab when docker, jq or curl live
elsewhere, e.g. in `/usr/local/bin`:

```text
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
0 4 * * * /opt/dciu.sh/dciu.sh > /dev/null
```

Exit codes:

| Exit code | Meaning |
|---|---|
| `0` | The run finished: every container was checked (and updated) or skipped. Also after `--help` and `--version` |
| `1` | A container's check or update failed, a container couldn't be read, a setting or label was invalid, `docker ps` failed, another run holds the lock or the lock can't be created, `dciu.conf` is missing, or an unknown option was given |
| `2` | The shell couldn't read `dciu.conf` (a syntax error, reported by the shell itself; dash and busybox ash end with 2) |
| `129`-`143` | The run was stopped by a signal: 128 + the signal's number (HUP 129, INT 130, QUIT 131, PIPE 141, TERM 143) |

Skipped containers and failed notifications don't change the exit code.

One run at a time: a run takes the lock `LOCK_FILE` (a directory holding its PID, `/tmp/dciu.sh.lock` by default).
A run started while another one is going on ends with exit code 1 and an error naming the lock; a lock left behind
by a run that was killed is taken over. A second installation on the same host sets its own `LOCK_FILE`.

Log rotation: dciu appends to its log file. [misc/logrotate/dciush](misc/logrotate/dciush) is an example for
logrotate (copy it to `/etc/logrotate.d/`); it rotates `/var/log/dciu.log`, so set `LOG_FILE='/var/log/dciu.log'`
or change the path in it.

## Configuration

Where a container's setting comes from, first match wins:

1. the container's label (for the settings that have one);
2. `dciu.conf`;
3. the default.

Values: the on/off settings take `true` or `false` (`yes`/`no` and `1`/`0` work too), in any case; spaces around a
value are ignored. An invalid value in `dciu.conf` is reported once per run, its default is used and the run ends
with exit code 1 (the notify modules check their own settings when they send: a failed notification doesn't change
the exit code). An invalid label fails that container's check (a `check_failed` notification, exit code 1) and dciu
leaves the container alone, because the label was meant to override the global value.

The label names are settings too: `LABEL_MODE` (default `dciu.mode`), `LABEL_UPDATE_STOPPED`, and so on (one
`LABEL_*` per label in [dciu.conf.example](dciu.conf.example)). Set one to another name to use your own labels, or to
`''` to not read that label at all.

| Setting | Label | Values | Default | What it does |
|---|---|---|---|---|
| `MODE` | `dciu.mode` | `autoupdate`, `monitor`, `none` | `monitor` | Update the container, only report updates, or skip it |
| `UPDATE_STOPPED` | `dciu.update-stopped` | `true`, `false` | `false` | Update stopped containers too |
| `START_STOPPED` | `dciu.start-stopped` | `true`, `false` | `false` | Start a stopped container after its update |
| `PRUNE_DANGLING` | `dciu.prune-dangling` | `true`, `false` | `false` | Run `docker image prune -f` after an update (it removes every dangling image on the host) |
| `UPDATE_COMPOSE` | `dciu.update-compose` | `true`, `false` | `false` | Update containers of Docker Compose projects |
| `COMPOSE_RECREATE` | `dciu.compose-recreate` | `service`, `stack` | `service` | What `docker compose up` recreates: the updated service, or every service of its project |
| `COMPOSE_BUILD` | `dciu.compose-build` | `true`, `false` | `false` | Rebuild services that have a `build:` section (`up --build`) |
| `SKIP_IDENTICAL_IMAGES` | `dciu.skip-identical-images` | `true`, `false` | `true` | Leave the container alone when the pulled image is identical to the running one |
| `SKIP_LOCAL_IMAGES` | `dciu.skip-local-images` | `true`, `false` | `true` | Skip containers whose image was built or loaded on this host |
| `PRIVATE_REPO` | `dciu.private-repo` | `true`, `false` | `false` | The image is private: look it up with your credentials (prefer the label) |
| `HTTP_TIMEOUT` | `dciu.http-timeout` | seconds, `0` = no limit | `30` | Time limit for each registry lookup and Discord or Telegram request (email has `SMTP_TIMEOUT`; pulls and Compose commands have none) |
| – | `dciu.image-url` | an `http://` or `https://` URL, `none` | the image's page, for known registries | The link of the container's notification button, or `none` for no button (a label only) |
| `NOTIFY_MODULE` | – | `discord`, `telegram`, `smtp`, comma-separated | not set: no notifications | Where notifications go |
| `NOTIFY_EVENT` | – | event names, `all` or `none`, comma- or space-separated | not set: no notifications | Which events are sent |
| `NOTIFY_SOURCE` | – | any text | the host's name | The host named in notifications |
| `GITHUB_TOKEN` | – | a token with the `read:packages` scope | not set | ghcr.io lookups with your account; required for private ghcr.io images |
| `LOG_FILE` | – | a path, `''` = no log file | `dciu.sh.log` next to dciu.sh | Where everything is logged too |
| `LOCK_FILE` | – | a path, `''` = no lock | `/tmp/dciu.sh.lock` | The lock that keeps runs from overlapping |
| `DEBUG` | – | `0` to `3` | `0` | Debug output on stderr |
| `LOG_LEVEL` | – | `0` to `3` | the value of `DEBUG` | Which debug levels also go to `LOG_FILE` |
| `OUTPUT_INSECURE` | – | `true`, `false` | `false` | Show secrets in debug output and the log instead of `[hidden]` |
| `NO_TIMESTAMP` | – | `true`, `false` | `false` | Log lines without a timestamp |

Each container is checked with its own labels: to set `COMPOSE_RECREATE`, `COMPOSE_BUILD` or `SKIP_IDENTICAL_IMAGES`
for a whole Compose project, put the label on each of its services. [dciu.conf.example](dciu.conf.example) has the
details of every setting; the settings of the notify modules are in [Notifications](#notifications).

## Examples

A container that dciu keeps up to date, and the script that creates it again after dciu removed it
(`cmds/whoami.sh`, executable). The script creates the container with the same name; dciu starts it when it was
running before, so `docker create` is enough (its output goes to the log file):

```sh
docker run -d --name whoami --label dciu.mode=autoupdate traefik/whoami:latest
```

```sh
#!/bin/sh
docker create --name whoami --label dciu.mode=autoupdate traefik/whoami:latest
```

```sh
chmod +x /opt/dciu.sh/cmds/whoami.sh
```

A Compose service that dciu updates (`docker compose pull web` and `up` for the service), whatever
`UPDATE_COMPOSE` says in `dciu.conf`:

```yaml
services:
  web:
    image: nginx:1.27
    labels:
      dciu.mode: autoupdate
      dciu.update-compose: "true"
```

Watch everything but update nothing (the default `MODE='monitor'`), and leave one container out completely:

```sh
docker run -d --name cache --label dciu.mode=none redis:7
```

A private image on ghcr.io: set `GITHUB_TOKEN` in `dciu.conf` (a token with the `read:packages` scope) and mark the
container:

```sh
docker run -d --name app --label dciu.mode=autoupdate --label dciu.private-repo=true ghcr.io/me/app:latest
```

An image on a self-hosted registry: dciu uses the login of `docker login` and has no page to link to, so the
notification gets its button from the label:

```sh
docker login registry.example.com:5000
docker run -d --name app --label dciu.mode=monitor \
  --label dciu.image-url=https://git.example.com/me/app/packages \
  registry.example.com:5000/me/app:latest
```

A registry that answers slowly: a longer time limit for this container's registry lookups (and its Discord or
Telegram notifications):

```sh
docker run -d --name slow --label dciu.http-timeout=120 registry.example.com/team/slow:latest
```

## Notifications

Events:

| Event | Sent when |
|---|---|
| `update_available` | A newer image is available (every mode except `none`; `monitor` reports it on every run until the image is pulled) |
| `updated` | A container was updated |
| `update_failed` | An update failed (pull, stop, remove, script, `docker compose up`, ...) |
| `update_skipped` | An update was skipped: a stopped container, a Compose container without `UPDATE_COMPOSE`, a one-off container, a Swarm container, or an identical image after the pull |
| `check_failed` | The check itself failed: the registry can't be reached, the tag is unknown, a label is invalid, ... |

`NOTIFY_MODULE` lists the modules (comma-separated), `NOTIFY_EVENT` the events (comma- or space-separated, or `all`
or `none`). If either is empty, nothing is sent. `NOTIFY_SOURCE` is the host named in them (default: the host's
name).
A failed notification is logged; it doesn't change the exit code.

Discord:

| Setting | |
|---|---|
| `DISCORD_WEBHOOK_URL` | required: the channel's webhook URL |
| `DISCORD_USERNAME` | the name shown for the webhook |
| `DISCORD_AVATAR_URL` | the picture shown for the webhook |

Telegram:

| Setting | |
|---|---|
| `TELEGRAM_BOT_APITOKEN` | required: the bot's token |
| `TELEGRAM_BOT_CHATID` | required: the chat to send to |
| `TELEGRAM_BOT_URLBASE` | the Bot API's address, default `https://api.telegram.org` |

Email (sent with Python or curl):

| Setting | |
|---|---|
| `SMTP_FROM` | required: the sender address (no display name) |
| `SMTP_TO` | required: the recipients, comma-separated (no display names) |
| `SMTP_HOST` | required: the SMTP server |
| `SMTP_SECURE` | `tls` (STARTTLS, default), `ssl` (implicit TLS) or `none` |
| `SMTP_PORT` | default 587 for `tls`, 465 for `ssl`, 25 for `none` |
| `SMTP_USERNAME`, `SMTP_PASSWORD` | the login, when the server requires one |
| `SMTP_TIMEOUT` | seconds for the SMTP operations, `0` = no limit (default 30) |
| `SMTP_BIN` | the program that sends: default the first of `python3`, `python2.7`, `python`, `pypy3`, `pypy`, `curl` found |

The button: Discord and Telegram messages get a button that opens the image's page, named "View on Docker Hub 🐳"
or "View on" and the page's site, e.g. "View on quay.io". dciu knows the page for Docker Hub, ghcr.io, lscr.io
(its ghcr.io page), quay.io, mcr.microsoft.com, gcr.io and its regional hosts, pkg.dev, cgr.dev, public.ecr.aws,
docker.elastic.co and registry.gitlab.com (for an image named after its project,
`registry.gitlab.com/group/project`). Images on other registries get no button (a wrong link would be worse), and
neither do containers created from an image ID. The label `dciu.image-url` sets the
link of a container's button, or removes the button with `none`. Discord refuses a button name over 80 characters:
such a button is called "View image". Discord and Telegram both refuse a link whose host has no dot (like
`http://nas:8080/...`; a name with a dot or an IP address works): dciu then sends the message again without the
button.

### Writing a notify module

A module is a file `notify/<name>.sh` with a function `<name>_send`, enabled by adding `<name>` to `NOTIFY_MODULE`.
dciu sources the file for each notification, in a subshell, so the module sees every setting of `dciu.conf` (no
`export` needed) and can't change dciu's own variables. The function gets eight arguments: the event, the container's
name, its image, the old digest, the new digest (both can be empty), the mode, whether it was running (`true` or
`false`) and the message. It returns 0 when the notification was sent; otherwise it logs why with `_err` and returns
1.

Also available: `IMAGE_REGISTRY` (`hub.docker.com` for Docker Hub), `IMAGE_REGISTRY_URL` (the button's link, empty
for none), `IMAGE_PATH`, `IMAGE_NAMESPACE`, `IMAGE_REPOSITORY` and `IMAGE_TAG`, `NOTIFY_SOURCE`, and dciu's helpers:
`_post body url "" POST content-type` (prints the response; `_http_status` gives its HTTP status), `_escape_json`,
`_info`, `_err`, `_debug`/`_debug2`, and `_secure_debug` for values that must stay hidden. [notify/](notify/) has
the three modules as examples.

## Logging and debugging

Info lines go to stdout, errors and debug lines to stderr, and all of them to `LOG_FILE` as well (`dciu.sh.log` next
to dciu.sh unless set; `''` = no log file). The output of a `cmds/` script goes to `LOG_FILE`, or to the console
when there is no log file. An unwritable `LOG_FILE` is reported once and the run logs to the console only.

`DEBUG` shows more on stderr:

- `0`: off (default);
- `1`: what dciu does and the key values (resolved settings, digests, the notify module, HTTP status codes);
- `2`: level 1 and notification payloads, API responses and the SMTP transcript (which may include
  `SMTP_PASSWORD`);
- `3`: everything.

`LOG_LEVEL` says which debug levels also go to `LOG_FILE` (default: the value of `DEBUG`). Tokens, webhook URLs and
passwords are shown as `[hidden]` in debug output and the log unless `OUTPUT_INSECURE` is on. `NO_TIMESTAMP` drops
the timestamp from each line.

When `dciu.conf` doesn't set `DEBUG`, it can be given for one run:

```sh
DEBUG=1 ./dciu.sh
```

## Known limitations

- Registries other than Docker Hub and ghcr.io (and Docker Hub with `PRIVATE_REPO`) are checked with
  `docker manifest inspect`. It compares a single-platform image exactly, but for a multi-platform image it doesn't
  show the digest of the image list: dciu hashes its output instead, which matches only for lists pushed with
  `docker manifest push`. Other multi-platform images on these registries show an update on every run.
- `monitor` mode never pulls, so it keeps reporting a tag that was re-published without changes for this platform,
  until the image is pulled.
- `COMPOSE_RECREATE='stack'` recreates every container of the project, so with several pending updates in one
  project dciu updates one of them per run.
- Docker Swarm containers are skipped; Kubernetes is not supported.
- Insecure registries are recognised by name: localhost, 127.0.0.0/8 as an IP address, ::1 and the names in the
  daemon's `insecure-registries`. One that is insecure only through a CIDR there (or a name that resolves to
  127.x) isn't: list it by name.
- An image without a registry digest (built or loaded on the host) can't be checked: it is skipped by default
  (`SKIP_LOCAL_IMAGES`).

## TODO

- Registry API lookups for Docker Hub private repositories and other registries (lscr.io, quay.io, GitLab, ACR, ECR,
  self-hosted, ...), with credentials (the login of `docker login`, or a registry user and password): exact checks of
  multi-platform images, which show an update on every run today; this also lets `monitor` mode recognise a
  re-published tag whose image for this platform is unchanged.
- Recreate containers created in Portainer with Portainer webhooks and/or its API.
- Update only after an image has been out for a while (e.g. 1 day, 1 week).
- Replace jq with POSIX tools (Docker Hub and ghcr.io lookups).
- (Probably in far future) syslog support (SYS_LOG with syslog levels, like acme.sh).
- (Probably in future) Colored output (like acme.sh's `__red`/`__green`).
- (Probably in very far future) Docker Swarm and Kubernetes (k8s) support (currently only Docker Compose).

## Contributing

Bug reports and pull requests are welcome at [github.com/fazelukario/dciu.sh](https://github.com/fazelukario/dciu.sh).
For a bug, include the output of a run with `DEBUG=1` (secrets are hidden unless `OUTPUT_INSECURE` is on; check it
anyway before posting).

Code: POSIX `sh` only (no bash features; test with dash and busybox ash), in acme.sh's style (`_info`, `_err`,
`_debug`, `_post`, ...), clean under `shellcheck -s sh`. The last line of dciu.sh stays `main`.

## License

dciu.sh is licensed under the GNU General Public License v3.0, see [LICENSE.md](LICENSE.md).
