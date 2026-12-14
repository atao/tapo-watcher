# tapo-watcher

[![CI](../../actions/workflows/ci.yml/badge.svg)](../../actions/workflows/ci.yml)
![Python](https://img.shields.io/badge/python-3.11%2B-blue)
![Platform](https://img.shields.io/badge/platform-Linux-lightgrey)
![uv](https://img.shields.io/badge/deps-uv-purple)

**Turn your TP-Link Tapo C210 cameras away when you are home and back to the
door when you leave — automatically, based on your phones being on the Wi-Fi.**

| Someone is home | Everybody left |
| --- | --- |
| Cameras run `ACTION_HOME` — e.g. a preset facing a wall, or privacy mode on | Cameras run `ACTION_AWAY` — e.g. a preset facing the entrance |

```mermaid
flowchart LR
    P["📱 Phones on the Wi-Fi<br/>(mDNS poke, ping, ARP)"] --> D{"Anyone home?<br/>(adaptive away delay)"}
    D -- "state changed: home" --> H["🎥 ACTION_HOME<br/>on every camera"]
    D -- "state changed: away" --> A["🎥 ACTION_AWAY<br/>on every camera"]
```

## Features

- **Local only, no root** — runs on any Linux box on the same LAN
  (Raspberry Pi, NAS, home server) and talks to the cameras locally through
  [pytapo](https://github.com/JurajNyiri/pytapo).
- **Several phones**: one phone at home is enough to count as "home".
- **Several cameras**, each with its own account and actions
  ([details](#several-cameras)).
- **Sleeping iPhones handled**: Wi-Fi wake-up poke + ARP check, and an away
  delay **learned per phone** to avoid false departures
  ([details](#adaptive-away-delay)).
- **The IP follows the MAC**: a phone that gets a new DHCP lease is found
  again, and its new IP is saved in `tapo.env`.
- **Synology Surveillance Station** (optional): its Home Mode follows the
  phones ([details](#synology-surveillance-station)).
- **Moves only on change**, and a camera whose action failed is retried alone.
- **One-command install** with an interactive script ([details](#2-easy-way-installsh)).

## Contents

- [Installation](#installation)
  - [Before you start](#1-before-you-start)
  - [Easy way: `install.sh`](#2-easy-way-installsh) (recommended)
  - [Manual way](#3-manual-way)
  - [Docker](#4-docker)
- [Configuration](#configuration) · [Several cameras](#several-cameras) · [Actions](#actions)
- [Usage](#usage)
- [How detection works](#how-detection-works)
- [Troubleshooting](#troubleshooting)
- [Development](#development)

## Installation

**Requirements:** Linux on the same LAN as the phones (ARP does not cross
routers or guest networks), `ping` and `ip` (iproute2), and
[uv](https://docs.astral.sh/uv/), which installs Python 3.11+ and
[pytapo](https://github.com/JurajNyiri/pytapo) for you.

```bash
git clone https://github.com/atao/tapo-watcher.git ~/tapo-watcher
cd ~/tapo-watcher
```

### 1. Before you start

Gather this first — the installer will ask for it.

**Cameras** — in the Tapo app, for each camera:

- Create a **camera account**: Camera → Settings → Advanced Settings → Camera
  Account (not your TP-Link cloud email). Note the username and password.
- Note the camera **IP address** (a static DHCP lease is recommended).
- Save the positions you want as **presets** (Pan/Tilt → Saved positions), e.g.
  `Home` (facing a wall) and `Away` (facing the entrance). You can also do it
  later from the command line, see [Usage](#usage).

**Phones** — for each phone:

- **iPhone**: Settings → Wi-Fi → (i) → *Private Wi-Fi Address* = **Off** or
  **Fixed** (never *Rotating*). Note the **MAC address** shown there.
- The IP is optional: it is resolved from the MAC. A static DHCP lease (e.g.
  Pi-hole → Settings → DHCP → Static DHCP leases) just avoids a subnet ping
  sweep when a phone changes IP.

### 2. Easy way: `install.sh`

```bash
./install.sh
```

Run it as your normal user (not root). It asks its questions, then sets
everything up:

1. **Checks** that `systemctl`, `uv`, `ping` and `ip` are available.
2. **Asks** for the cameras (how many, shared account or not, then name, IP,
   username / password and home / away actions of each), the phones (MAC and
   optional IP) and the timing (`INTERVAL`, `AWAY_AFTER_MISSES`,
   `ADAPTIVE_DELAY`). Answers are validated; passwords are typed hidden, asked
   twice and never displayed (they cannot contain a single quote `'`).
3. **Writes `tapo.env`** at mode 600 after showing a summary.
4. **Tests** phone detection (`--check`) and, if you accept, the camera
   connection (`--presets`, read-only).
5. **Installs the systemd user service** with the right paths and starts it if
   you accept — the cameras then move to the current state.
6. **Offers `loginctl enable-linger`** (sudo) so the service keeps running when
   you are logged out.

Then follow it with `journalctl --user -u tapo-watcher -f`.

**Reconfigure:** run `./install.sh` again. The current values are offered as
defaults, the previous file is kept as `tapo.env.bak`, and advanced settings
(`AWAY_MIN`, `AWAY_MAX`, `ADAPTIVE_MARGIN`, `ADAPTIVE_EXTRA_CHECKS`,
`ADAPTIVE_MIN_SAMPLES`, `STATE_FILE`) are preserved.

**Update:**

```bash
./install.sh update
```

Pulls the latest version (`git pull --ff-only`, refused if tracked files were
edited locally), lists the new commits, syncs the dependencies, rewrites the
systemd unit if it changed, restarts the service and shows its first log
lines. `tapo.env` and the learned delays are kept. Nothing is restarted when
already up to date.

**Uninstall:**

```bash
./install.sh uninstall
```

Stops and removes the service, then asks (default: no) before deleting
`tapo.env`, the learned delays (`tapo-watcher.state.json`), `.venv` and before
disabling linger. The project folder itself is kept; to remove everything,
including the code and a kept `tapo.env` (camera passwords), delete it
afterwards:

```bash
rm -rf ~/tapo-watcher
```

### 3. Manual way

```bash
uv sync                          # creates .venv from uv.lock
cp tapo.env.example tapo.env
chmod 600 tapo.env               # it contains camera passwords
$EDITOR tapo.env                 # see Configuration below
uv run tapo_watcher.py --check   # phone detection test
uv run tapo_watcher.py --presets # camera test (read-only)
```

Run it as a service: `tapo-watcher.service` is a systemd user unit running
`uv run --frozen` (edit the paths if the project is not in `~/tapo-watcher` or
uv is not in `~/.local/bin`):

```bash
mkdir -p ~/.config/systemd/user
cp tapo-watcher.service ~/.config/systemd/user/
systemctl --user enable --now tapo-watcher
journalctl --user -u tapo-watcher -f
sudo loginctl enable-linger "$USER"   # keep running when logged out
```

### 4. Docker

The image runs the same script as a non-root user (uid 1000 by default, see
below to use your own account). It **must use
the host network** (`network_mode: host`): phones are detected through the
host's ARP table and pings on the LAN, which a bridged container cannot see.
So it only works on a Linux host (not Docker Desktop on macOS / Windows).

Connection settings (phones, camera IP, user, password…) are the same
variables as in [Configuration](#configuration). Give them either way —
environment variables win over the file:

- **File** (recommended): `data/tapo.env`, mounted at `/data/tapo.env`.
  `--save-home`, `--save-away` and `--rename-presets` can update it.
- **Environment variables**: `environment:` / `env_file:` in `compose.yaml`,
  or `docker run -e` / `--env-file`. Note that `docker run --env-file` keeps
  quotes as part of the value: write `CAMERA_PASSWORD=pa$$word` there, not
  `CAMERA_PASSWORD='pa$$word'`.

`/data` also holds the learned away delays (`tapo-watcher.state.json`), so
keep it on a volume.

The container user must be able to write `data/`. If your uid is not 1000,
either give it the folder (`sudo chown -R 1000 data`) or run the container as
yourself by adding `user: "<uid>:<gid>"` to the service in `compose.yaml`
(numbers from `id`, names do not work), and skip the `chown` below.

```bash
mkdir -p data
cp tapo.env.example data/tapo.env
chmod 600 data/tapo.env && sudo chown 1000 data data/tapo.env
$EDITOR data/tapo.env
docker compose build
docker compose run --rm tapo-watcher --check     # phone detection test
docker compose run --rm tapo-watcher --presets   # camera test (read-only)
docker compose up -d
docker compose logs -f
```

Without compose, using only environment variables:

```bash
docker build -t tapo-watcher .
docker run -d --name tapo-watcher --restart unless-stopped --network host \
  -v tapo-watcher-data:/data \
  -e PHONES=192.168.1.50=aa:bb:cc:dd:ee:01 \
  -e CAMERA_IP=192.168.1.100 -e CAMERA_USER=camera_user \
  -e CAMERA_PASSWORD='change-me' \
  tapo-watcher
```

#### On a NAS or any host without the repo

No need to clone: Docker builds the image straight from the GitHub URL
(needs Compose v2 with BuildKit). On the NAS, you only need a folder holding
`compose.yaml` and `data/tapo.env` — e.g. `/volume1/docker/tapo-watcher` on a
Synology. The `docker` commands below use `sudo`: on a Synology, only root
can talk to Docker (drop it if your user is in the `docker` group).

The container runs as your account (`user:`), so `data/` keeps its default
ownership and permissions: no `chown` needed. Without it, the container runs
as uid 1000, cannot write there (`Permission denied` on
`tapo-watcher.state.json`) and loses the learned delays on restart.

The build uses the host network (`network: host`): on some NAS (Synology
especially) the Docker bridge has no Internet access, and `apt-get` fails
with `Unable to connect to deb.debian.org`.

```bash
mkdir -p /volume1/docker/tapo-watcher/data && cd /volume1/docker/tapo-watcher
curl -fsSL https://raw.githubusercontent.com/atao/tapo-watcher/main/tapo.env.example \
  -o data/tapo.env
$EDITOR data/tapo.env            # or scp a tapo.env filled in elsewhere
chmod 600 data/tapo.env

# unquoted EOF: $(id -u):$(id -g) is replaced by your own uid and gid
cat > compose.yaml <<EOF
services:
  tapo-watcher:
    build:
      context: https://github.com/atao/tapo-watcher.git#main
      network: host
    image: tapo-watcher
    container_name: tapo-watcher
    user: "$(id -u):$(id -g)"
    restart: unless-stopped
    network_mode: host
    volumes:
      - ./data:/data
      - /etc/localtime:/etc/localtime:ro
EOF

sudo docker compose build
sudo docker compose run --rm tapo-watcher --check     # phone detection test
sudo docker compose run --rm tapo-watcher --presets   # camera test (read-only)
sudo docker compose up -d
sudo docker compose logs -f
```

**Update:** `sudo docker compose build --pull && sudo docker compose up -d`.
The build still fetches the latest `main` commit, and only the changed steps
are rebuilt. Avoid `--no-cache`: it reruns `uv sync`, which can take minutes
on a NAS short of entropy (`RNDGETENTCNT on /dev/urandom…` in the build log).

If the NAS cannot build from a git URL, build the image on another machine
of the same CPU architecture and copy it over:
`docker save tapo-watcher | ssh nas sudo docker load`.

#### Moving from `install.sh` to Docker

Only one instance may drive the cameras: stop the old one, and bring its
learned away delays along so the container does not start learning from
scratch. On the Docker host, in the folder holding `compose.yaml`:

```bash
docker compose stop
scp user@old-host:tapo-watcher/tapo-watcher.state.json .
sudo mv tapo-watcher.state.json data/
sudo chown "$(stat -c %u:%g data)" data/tapo-watcher.state.json   # same owner as data/
docker compose start
```

Then, on the old host, [uninstall](#2-easy-way-installsh) it
(`./install.sh uninstall`, then `rm -rf ~/tapo-watcher`).

#### Uninstall (Docker)

In the folder holding `compose.yaml`:

```bash
docker compose down --rmi all    # stop and remove the container and image
sudo rm -rf data                 # tapo.env (camera passwords) + learned delays
```

On a host without the repo, then delete the folder itself (e.g.
`/volume1/docker/tapo-watcher`). With `docker run` instead of compose:
`docker rm -f tapo-watcher && docker rmi tapo-watcher && docker volume rm tapo-watcher-data`.

## Configuration

Everything lives in `tapo.env` (written by `install.sh`, or copied from
[`tapo.env.example`](tapo.env.example)). It is loaded automatically from the
script's directory; variables already set in the environment take precedence,
and `TAPO_ENV_FILE=/path/to/file` loads another file.

| Variable | Description | Default |
| --- | --- | --- |
| `PHONES` | Comma-separated `ip=mac` list. IP or MAC may be omitted (`=mac`, `ip=`). | required |
| `CAMERA_IP` | Camera IP address (single camera, ignored when `CAMERAS` is set) | required |
| `CAMERA_USER` | Camera account username (default for every camera) | `admin` |
| `CAMERA_PASSWORD` | Camera account password (default for every camera). Wrap in single quotes if it contains `$`. | |
| `ACTION_HOME` | Action when a phone is home (default for every camera) | `preset:Home` |
| `ACTION_AWAY` | Action when all phones are away (default for every camera) | `preset:Away` |
| `CAMERAS` | Comma-separated camera names, for several cameras (see below) | |
| `DSM_URL` | Synology DSM address, e.g. `https://192.168.1.10:5001`; enables Surveillance Station Home Mode ([details](#synology-surveillance-station)) | |
| `DSM_USER` | DSM account (no 2-step verification) | required with `DSM_URL` |
| `DSM_PASSWORD` | DSM account password. Wrap in single quotes if it contains `$` | required with `DSM_URL` |
| `DSM_VERIFY_SSL` | Check the NAS HTTPS certificate (`0` for DSM's self-signed one) | `1` |
| `INTERVAL` | Seconds between checks | `30` |
| `AWAY_AFTER_MISSES` | Failed checks before "away" (fixed delay, or until enough silences are learned) | `6` |
| `ADAPTIVE_DELAY` | Learn the away delay per phone (`1`/`0`) | `1` |
| `AWAY_MIN` | Minimum away delay (s), learned or not; a sleeping iPhone can stay silent for minutes | `300` |
| `AWAY_MAX` | Maximum away delay (s); longer silences are real absences | `1200` |
| `ADAPTIVE_MARGIN` | Safety factor applied to the 95th percentile | `1.2` |
| `ADAPTIVE_EXTRA_CHECKS` | Missed checks tolerated on top of the 95th percentile | `2` |
| `ADAPTIVE_MIN_SAMPLES` | Silences needed before using the learned delay | `5` |
| `STATE_FILE` | Where learned silences are stored | `tapo-watcher.state.json` |
| `LOG_LEVEL` | `INFO`, or `DEBUG` to log every phone check (ping result, ARP entry) | `INFO` |

`PHONE_IP` / `PHONE_MAC` are still accepted for a single phone.

### Several cameras

List the camera names in `CAMERAS`, then configure each one with variables
named after it (`<NAME>` = name in upper case, non-alphanumerics replaced by
`_`, so `living-room` → `LIVING_ROOM`):

| Variable | Description | Default |
| --- | --- | --- |
| `CAMERA_<NAME>_IP` | Camera IP address | required |
| `CAMERA_<NAME>_USER` | Camera account username | `CAMERA_USER` |
| `CAMERA_<NAME>_PASSWORD` | Camera account password | `CAMERA_PASSWORD` |
| `CAMERA_<NAME>_ACTION_HOME` | Action when a phone is home | `ACTION_HOME` |
| `CAMERA_<NAME>_ACTION_AWAY` | Action when all phones are away | `ACTION_AWAY` |

```bash
CAMERAS=salon,entrance
CAMERA_PASSWORD='shared-password'
CAMERA_SALON_IP=192.168.1.100
CAMERA_ENTRANCE_IP=192.168.1.101
CAMERA_ENTRANCE_ACTION_HOME=privacy:on
CAMERA_ENTRANCE_ACTION_AWAY=privacy:off
```

Phones are checked once per loop for all cameras. Every camera is tried on
each state change; if one fails (unreachable, wrong password…), only that one
is retried on the next check — the others are not moved again.

### Synology Surveillance Station

Set `DSM_URL` to have the **Home Mode** of Surveillance Station follow the
phones: **on** when a phone is home, **off** when all phones are away. What
Home Mode does (stop recording, mute notifications, switch camera
schedules…) is set in Surveillance Station > Home Mode.

```bash
DSM_URL=https://192.168.1.10:5001
DSM_USER=tapo-watcher
DSM_PASSWORD='change-me'
# 0 = accept DSM's default self-signed certificate.
# Comments must stay on their own line: "=0  # note" is read as the value.
DSM_VERIFY_SSL=0
```

Use a dedicated DSM account:

1. DSM > Control Panel > User: create `tapo-watcher`, **without** 2-step
   verification (the watcher cannot type a code).
2. Surveillance Station > Privilege Settings: give it the **manager** profile
   (switching Home Mode needs it).

Like a camera, it is only switched on state changes and retried on every
check if it fails (NAS asleep, wrong password…). Check the connection
without changing anything:

```bash
uv run tapo_watcher.py --dsm      # prints "Home Mode on" or "Home Mode off"
```

`--once` switches it too, except with `--camera NAME`.

### Actions

| Action | Effect |
| --- | --- |
| `preset:<name or id>` | Go to a saved position (disables privacy mode first) |
| `move:<x>,<y>` | Relative motor move — drifts over time, prefer presets |
| `privacy:on` / `privacy:off` | Toggle privacy mode (lens cover) |
| `none` | Do nothing |

## Usage

```bash
uv run tapo_watcher.py --check     # print whether a phone is connected
uv run tapo_watcher.py --presets   # list camera presets (every camera)
uv run tapo_watcher.py --presets --camera salon   # one camera only
uv run tapo_watcher.py --once      # one check + action (add --camera NAME for one camera)
uv run tapo_watcher.py --stats     # learned away delay per phone
uv run tapo_watcher.py --dsm       # Surveillance Station Home Mode (read-only)
uv run tapo_watcher.py --save-home # current position becomes the home preset
uv run tapo_watcher.py --save-away # current position becomes the away preset
uv run tapo_watcher.py --rename-presets   # home/away presets -> HOME / AWAY (camera moves)
uv run tapo_watcher.py             # run forever (what the service does)
```

### Set the home and away positions

Point the camera where you want it (Tapo app), then save that position:

```bash
uv run tapo_watcher.py --save-home          # replaces the home preset
uv run tapo_watcher.py --save-away          # replaces the away preset
uv run tapo_watcher.py --save-away Door     # under a new name: tapo.env follows
uv run tapo_watcher.py --save-home --camera salon   # required with several cameras
```

The camera does not move. The preset keeps the name already configured
(`ACTION_HOME=preset:<name>`, or `Home` / `Away` when the action is not a
preset); presets with that name are replaced, the new one being saved before
the old one is deleted. With a new name, `ACTION_HOME` / `ACTION_AWAY` (or
`CAMERA_<NAME>_ACTION_*`) is rewritten in `tapo.env`: restart the service
afterwards. A camera holds 8 presets at most.

To rename the two presets without re-aiming the camera:

```bash
uv run tapo_watcher.py --rename-presets             # -> HOME and AWAY
uv run tapo_watcher.py --rename-presets Wall,Door   # home name, away name
```

The roles come from the config: the preset `ACTION_HOME` points to gets the
first name, the `ACTION_AWAY` one the second, and `tapo.env` is updated.
The Tapo API has no rename, so the camera **moves** to each preset, saves it
under the new name and deletes the old one (about 10 s each), then goes back
to the preset matching the phones. Restart the service afterwards.

## How detection works

Every `INTERVAL` seconds, for each phone in `PHONES`:

1. Send a few UDP packets to port 5353 (mDNS) to wake a sleeping iPhone's Wi-Fi.
2. Ping it.
3. Check the kernel ARP table (`ip neigh`): a fresh `REACHABLE`/`DELAY`/`PROBE`
   entry counts as present, since iPhones often ignore ping but still answer ARP.
4. If a MAC is configured, the ARP entry must match it.

**The IP follows the MAC.** A phone is identified by its MAC; the IP in
`PHONES` is only a starting hint. If the phone is not found at its last known
IP (DHCP gave it a new one, or no IP was configured), the script looks the MAC
up in the ARP table — pinging the cameras' /24 first if needed — and remembers
the new IP (logged as `new IP`). Once the phone answers there, the new IP
is also written into its `PHONES` entry in `tapo.env` (logged as `saved to`),
so the next start goes straight to it. Nothing else in the file changes; if
the file is not writable, a warning is logged and detection carries on.

### Adaptive away delay

A sleeping iPhone can stay silent on the network for minutes, so a phone is
not declared **away** as soon as it stops answering. Each phone has its own
away delay, learned automatically:

1. When a phone misses at least one check and then answers again within
   `AWAY_MAX` (20 min by default), that silence is recorded in
   `tapo-watcher.state.json`. Longer silences are real absences and are ignored.
2. Once `ADAPTIVE_MIN_SAMPLES` silences are recorded, the away delay is the
   95th percentile of the last 200 silences × `ADAPTIVE_MARGIN`, or that
   percentile + `ADAPTIVE_EXTRA_CHECKS` × `INTERVAL` if longer, clamped to
   [`AWAY_MIN`, `AWAY_MAX`]. The extra checks matter for short silences: a
   phone that usually misses one check (~65 s) gets ~125 s instead of ~78 s,
   so missing two checks in a row does not turn the camera.
3. Before that, `AWAY_AFTER_MISSES` × `INTERVAL` is used (at least
   `AWAY_MIN`).

The learned data survives restarts. Check it with:

```bash
uv run tapo_watcher.py --stats
```

Delete `tapo-watcher.state.json` to start learning again (e.g. after
changing phone). Set `ADAPTIVE_DELAY=0` to always use the fixed delay.

## Troubleshooting

- **Phone always "absent"**: check that its MAC appears in `ip neigh` while it is
  on Wi-Fi, that the private address is not *Rotating*, and that it is not on a
  guest network.
- **`PermissionError: '/data/tapo.env'` or `Cannot save /data/…` (Docker)**:
  the container user cannot use `data/`. Check that `user:` in `compose.yaml`
  (numbers from `id`) matches the owner shown by `ls -ln data`. On a
  Synology, editing a file with `sudo` tools such as `sed -i` can drop its ACL
  and leave no permission at all (`----------`): `sudo chmod 600 data/tapo.env`.
- **"new IP" in the logs**: the phone changed IP; detection followed it via
  its MAC. Set a static DHCP lease if it happens often.
- **Camera auth error**: use the camera account from the Tapo app, not your
  TP-Link cloud email.
- **Camera does not move**: privacy mode blocks motion; `preset:` and `move:`
  turn it off automatically.
- **One camera out of several does not move**: the logs show
  `Camera <name>: action failed`; it is retried on every check. Test it alone
  with `uv run tapo_watcher.py --presets --camera <name>`.
- **Surveillance Station Home Mode does not switch**: the logs show
  `Surveillance Station: Home Mode switch failed: <reason>`. Error 400 = wrong
  username or password, 403 = the account has 2-step verification, 105 = the
  account lacks the Surveillance Station manager profile, `CERTIFICATE_VERIFY_FAILED`
  = set `DSM_VERIFY_SSL=0` (self-signed certificate). Test with
  `uv run tapo_watcher.py --dsm`.

## Development

```bash
uv sync                 # installs dev tools too (pytest, ruff)
uv run pytest           # tests (no network, camera or tapo.env needed)
uv run ruff check .     # lint
uv run ruff format .    # format
```

GitHub Actions (`.github/workflows/ci.yml`) runs ruff and the tests on Python
3.11, 3.12 and 3.13 for every push to `main` and every pull request.

Managing dependencies:

```bash
uv add <package>        # add a dependency (updates pyproject.toml + uv.lock)
uv lock --upgrade       # upgrade pinned versions
uv sync                 # install exactly what uv.lock says
```
