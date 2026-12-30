# balena-factory

A balena fleet that turns a small computer into a Factory box. The box runs
[k3s](https://docs.k3s.io/), and k3s installs Factory. Once the box is
online, Factory connects to the Hub account in its device variables. You make
the box's image with `scripts/provision-box.sh`, flash it, ship it, and the
customer plugs it into their camera network. It then appears on
the Factories page in Hub, where you add Agents for the cameras.

Based on [balena-io-experimental/balena-k3s](https://github.com/balena-io-experimental/balena-k3s)
(Apache-2.0).

## How it works

```
balenaOS
└── k3s container (privileged, host network)
    ├── entrypoint.sh: writes the Factory manifest from the device variables
    │   into /var/lib/rancher/k3s/server/manifests/, then starts k3s
    └── k3s applies it: namespace factory
        ├── Factory (ghcr.io/uug-ai/factory), reports to Hub, takes commands over MQTT
        └── the Agents Factory creates, one per camera
```

- The manifest is written again on every start of the container. When you
  change a device or fleet variable, balena restarts the container, k3s
  applies the new manifest, and the Factory pod restarts with the new
  values.
- Factory stores its settings in Kubernetes Secrets
  (`FACTORY_CONFIGURATION=secret`) in the `k3s-data` volume, so they survive
  restarts and updates.
- Factory's identity in Hub (`FACTORY_KEY`) is the balena device UUID. It
  stays the same for the life of the device. A reflashed box that registers
  as a new device shows up in Hub as a new Factory.

## Ship a box

Make every box with `scripts/provision-box.sh` rather than "Add device" in
the balena dashboard. One command per box registers the device, sets its Hub
keys and name as device variables, and writes an image with the release
preloaded, so the box needs no download on site and connects to its Hub
account by itself.

A box added in the dashboard ends up the same, just with more manual steps:
once you set its Hub keys as device variables, Factory connects and fills in
its Agents' Hub account on the restart that follows (see "The Agents' Hub
account"). The keys are optional either way.

**Once, for each fleet** (`uug_ai/factory`, `uug_ai/raspberry-pi-4` for
Raspberry Pi 4 boxes and `uug_ai/raspberry-pi-3` for Raspberry Pi 3 boxes):

- Fleet variable `FACTORY_HUB_URI`: the Hub API URL the boxes report to.
- Releases: every merge to `main` builds a release of every fleet listed in
  `.github/workflows/deploy.yml` (with the balenaCloud API key in the
  repository secret `BALENA_TOKEN`), and the fleets' devices update to it.
  To release without a merge: Actions → Deploy to balena → Run workflow.
  To add a fleet, add it to the workflow's `fleet` list.

**Per box**, on the machine you flash from (balena CLI logged in with
`balena login`, and Docker for the preload):

```bash
export FACTORY_HUB_KEY=...            # the customer's Hub key pair; asked
export FACTORY_HUB_PRIVATE_KEY=...    # for when not set
scripts/provision-box.sh --name "Acme - shop 1" --device-type raspberrypi4-64 \
  --fleet uug_ai/raspberry-pi-4
balena local flash box-<uuid>.img     # or balenaEtcher
```

The script:

1. registers a new device in the fleet and names it,
2. sets `FACTORY_HUB_KEY`, `FACTORY_HUB_PRIVATE_KEY` and `FACTORY_NAME` on it,
3. downloads balenaOS (cached per device type and version), configures the
   image as that device, and preloads the current release, so the box does
   not download it on site.

Options: `--wifi SSID` (password from `$WIFI_KEY` or asked) instead of
Ethernet, `--os-version`, `--fleet`, `--no-preload`, and `--uuid` to finish
a run that failed after registering. See `scripts/provision-box.sh --help`.
Each image belongs to one device: make a new one for every box.

A user key pair places the Factory in the owner's default project; a
project key pair places it in that project.

**Ship it.** On site the box needs a DHCP address on the camera network and
outbound internet access: balenaCloud, Hub (HTTPS) and the MQTT broker
(TCP 1883). Within a few minutes of power-on it shows up on the Factories
page in Hub under its name. Add Agents there, or in the Factory UI.

> Hub needs hub-api v1.11.122 or later, with the Factories feature switched
> on (`FEATURE_FACTORIES_ENABLED`), to accept Factory heartbeats and show the
> Factories page.

## Variables

Set these in the balena dashboard, on the fleet or on a single device (a device
variable wins).

| Variable | Default | Meaning |
| --- | --- | --- |
| `FACTORY_HUB_URI` | | Hub API URL Factory reports to, e.g. `https://api.cloud.kerberos.io`. |
| `FACTORY_HUB_KEY`, `FACTORY_HUB_PRIVATE_KEY` | | Factory's Hub key pair. Without all three Hub variables Factory works on its own, without Hub. |
| `FACTORY_MQTT_URI` | `tcp://mqtt.kerberos.io:1883` | Broker for commands from Hub (edit, restart, logs). |
| `FACTORY_MQTT_USERNAME`, `FACTORY_MQTT_PASSWORD` | | Broker credentials, if it needs them. |
| `FACTORY_HUB_CONTROL` | `true` | `false`: Hub shows the box read-only and sends it no commands. |
| `FACTORY_NAME` | the device name | Name in Hub. |
| `FACTORY_KEY` | the device UUID | Factory's identity in Hub. Do not change it on a running box: Factory would no longer recognise its Agents. |
| `AGENTS_HUB_URI`, `AGENTS_HUB_KEY`, `AGENTS_HUB_PRIVATE_KEY` | the `FACTORY_HUB_*` values | Hub account the Agents report to, filled in while they have none (Factory v2.11.0+), see below. |
| `FACTORY_AGENTS_ENCRYPTION_PRIVATE_KEY`, `FACTORY_AGENTS_ENCRYPTION_SYMMETRIC_KEY`, `FACTORY_AGENTS_ENCRYPTION_FINGERPRINT` | | End-to-end encryption keys for the Agents (Factory v2.13.12+), the same values as `AGENT_ENCRYPTION_*` on an Agent, see below. |
| `FACTORY_AGENTS_ENCRYPTION` | on with both keys | `false`: store the keys, but leave the encryption off. |
| `FACTORY_AGENTS_ENCRYPTION_RECORDINGS` | | `true`: also encrypt recordings, while the encryption is on. |
| `FACTORY_LOGIN_PASSWORD` | random per device | Password of the Factory UI. |
| `FACTORY_LOGIN_USERNAME` | `root` | User name of the Factory UI. |
| `FACTORY_IMAGE` | `ghcr.io/uug-ai/factory:v2.13.18` | Factory image. |
| `FACTORY_AGENT_IMAGE` | `kerberos/agent:v3.17.3` | Image for new Agents. |
| `FACTORY_AGENT_MEMORY_LIMIT` | `256Mi` | Memory limit of each new Agent. |
| `FACTORY_AGENT_MEMORY_REQUEST` | `32Mi` | Memory reserved for each new Agent on the node. Without it Kubernetes reserves the whole limit, and a 1 GB board fits only a few Agents. Needs Factory v2.10.0 or later. |
| `FACTORY_AGENT_UPDATE_STRATEGY` | `Recreate` on a 1 GB board | `Recreate`: stop an Agent before its new version starts, so its camera is not recorded in between (the download of the new image included). `RollingUpdate`: run both for a while, which takes twice the memory. |
| `FACTORY_AGENT_RECORDINGS_MEMORY` | | Keep each Agent's recordings in this much memory until they are uploaded, such as `64Mi`, instead of on the SD card. When uploads stop for longer, the oldest recordings are lost. An Agent switches when you save its settings in Factory, so you can try one camera first. At most half of `FACTORY_AGENT_MEMORY_LIMIT`. |
| `K3S_ROLE` | `server` | `agent` on extra devices that join a box, see below. |
| `K3S_URL`, `K3S_TOKEN` | | For extra devices, see below. |
| `EXTRA_K3S_ARGS` | | Extra `k3s` arguments, such as `--disable=metrics-server`: a little more free memory, but the Factory UI no longer shows CPU and memory. |
| `GOGC` | `25` on a 1 GB board | How often k3s cleans up its memory: lower takes less memory and more CPU. |

### The Agents' Hub account

Factory's own key pair is only for Factory itself. Agents report to Hub with
the keys in Factory's global Agent configuration. The box passes the
`AGENTS_HUB_*` values (by default Factory's own keys) to Factory, which
writes them into that configuration at every start **while it has no Hub
key pair yet**. New Agents then report to the same account without any
setup.

- **The keys are optional.** Without them Factory runs on its own, without
  Hub.
- **Keys that arrive later still count.** A box gets its device variables
  from balenaCloud once it is online, after the preloaded release has
  already started. When they arrive, balena restarts the container, and
  Factory fills in the Agents' Hub account on that start.
- **A configured account is never overwritten.** Once the Agents have a Hub
  key pair, change it in Hub (the Factory's Settings tab) or in the Factory
  UI (Settings); changing the variables does not change it.

Agents read the global configuration when they start: Agents that already
ran without Hub pick it up on their next restart.

### End-to-end encryption

The `FACTORY_AGENTS_ENCRYPTION_*` keys work like the Hub account above:
Factory fills them in at a start while it has no encryption key yet, and never
overwrites one that is there. The private key may be on several lines, or on
one line with `\n` between its lines. Agents that already run need a restart.

## The Factory UI

Factory listens on port 80 of the box: `http://<box-address>/`. To reach it
from anywhere, turn on the device's **Public device URL** in balena.

Log in as `root` with the device's password. If `FACTORY_LOGIN_PASSWORD` is
not set, each box generates its own. To read it, open a terminal on the host
OS in the balena dashboard (or `balena device ssh <uuid>`) and run:

```bash
balena-engine exec $(balena-engine ps -qf name=k3s_) cat /var/lib/rancher/k3s/balena-factory/login-password
```

## kubectl

For troubleshooting on the box, from a host OS terminal:

```bash
balena-engine exec -it $(balena-engine ps -qf name=k3s_) sh
kubectl -n factory get pods
kubectl -n factory logs deploy/factory
```

To use `kubectl` from your workstation, copy the kubeconfig as the
[balena-k3s README](https://github.com/balena-io-experimental/balena-k3s#connect-from-your-workstation)
describes. It has cluster-admin rights: treat it like a password.

## More than one device per site

A box can take more cameras with extra devices: Factory spreads the Agents
over all nodes.

1. Give the box a fixed address (a DHCP reservation).
2. Set `K3S_TOKEN` on the box to a long random secret (`openssl rand -hex 32`)
   before the extra devices join. Without it, the box generates its own
   token.
3. On each extra device set `K3S_ROLE=agent`, `K3S_URL=https://<box-address>:6443`
   and the same `K3S_TOKEN`.

The box stays the only server. If it goes down, so does the cluster.

## Limits

- **balenaOS uses cgroup v1.** k3s is pinned to v1.36, whose kubelet still
  accepts it with `--kubelet-arg=fail-cgroupv1=false`. Check this before
  moving to a newer k3s.
- **Slimmed k3s:** Traefik, local-path storage, the Helm controller and the
  network policy controller are off. Factory's Service takes port 80 through
  ServiceLB instead of Traefik, and nothing uses persistent volumes.
- **Camera discovery:** ONVIF multicast does not cross the pod network, so
  Factory finds cameras with its background range scan instead (Cameras
  page): it probes the node's network, which on a box is the camera LAN.
  Cameras can also be added by their RTSP address.
- **Device types:** Generic x86-64, Generic AArch64, Raspberry Pi 4 and
  Raspberry Pi 3 (both 64-bit). The Factory and Agent images are amd64 and
  arm64 only. A Pi 3 has 1 GB of memory, of which k3s itself takes about
  half, so it runs only a few Agents. On such a board k3s cleans up its
  memory more often (`GOGC`).

## Development

```bash
FACTORY_LOGIN_PASSWORD=dev sh k3s/factory/render.sh   # print the manifest
sh test/render.sh                                     # needs kubeconform and jq
bash test/smoke.sh "$(docker build -q k3s)"           # k3s + Factory in Docker
```

CI (`.github/workflows/check.yml`) runs shellcheck and the render test. It
also builds the image, starts it as balena does (privileged, host network)
on amd64 and arm64: a first boot without Hub keys (Factory comes up and
answers on port 80), then the keys arriving later (Factory fills in the
Agents' Hub account, and the login password stays).
