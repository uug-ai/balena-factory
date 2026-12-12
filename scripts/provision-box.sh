#!/usr/bin/env bash

# Makes a ready-to-flash image for one box. It registers the device in the
# fleet, sets its Hub keys as device variables, and writes a balenaOS image
# configured as that device with the current release preloaded. Once the box
# is online, balena gives it its keys: Factory and its Agents connect to the
# right Hub account without anything to set afterwards. (Device variables are
# not in the image; Factory fills in its Agents' Hub account on the start
# that has them.)
#
# Needs the balena CLI (logged in with `balena login`) and Docker (for the
# preload). Run it on the machine you flash from.
#
# Usage:
#   FACTORY_HUB_KEY=... FACTORY_HUB_PRIVATE_KEY=... \
#     scripts/provision-box.sh --name "Acme - shop 1" [options]
#
# The keys come from the environment, or are asked for when missing, so they
# do not end up in your shell history. See --help for the options.

set -euo pipefail

fleet=${BALENA_FLEET:-uug_ai/factory}
device_type=raspberrypi4-64
os_version=latest
network=ethernet
wifi_ssid=""
wifi_key=""
name=""
uuid=""
output=""
preload=true
cache_dir=${XDG_CACHE_HOME:-$HOME/.cache}/balena-factory

usage() {
    cat <<'EOF'
Usage: scripts/provision-box.sh --name NAME [options]

Hub keys (from the environment, else asked for):
  FACTORY_HUB_KEY           the customer's (project) Hub key
  FACTORY_HUB_PRIVATE_KEY   its private key

Options:
  --name NAME               name of the box in balena and in Hub (required)
  --fleet FLEET             balena fleet slug (default: uug_ai/factory, or $BALENA_FLEET)
  --device-type TYPE        balena device type (default: raspberrypi4-64;
                            e.g. generic-aarch64; see `balena device-type list`)
  --os-version VERSION      balenaOS version (default: latest)
  --wifi SSID               connect over WiFi instead of Ethernet; the WiFi
                            password comes from $WIFI_KEY or is asked for
  --uuid UUID               reuse a device registered by an earlier run that
                            failed, instead of registering a new one
  --output FILE             image to write (default: box-<uuid>.img)
  --no-preload              do not preload the release (no Docker needed; the
                            box downloads it on first boot)
  -h, --help                this help
EOF
}

die() {
    echo "provision-box: $*" >&2
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
    --name) name=${2:?--name needs a value}; shift 2 ;;
    --fleet) fleet=${2:?--fleet needs a value}; shift 2 ;;
    --device-type) device_type=${2:?--device-type needs a value}; shift 2 ;;
    --os-version) os_version=${2:?--os-version needs a value}; shift 2 ;;
    --wifi) network=wifi; wifi_ssid=${2:?--wifi needs an SSID}; shift 2 ;;
    --uuid) uuid=${2:?--uuid needs a value}; shift 2 ;;
    --output) output=${2:?--output needs a value}; shift 2 ;;
    --no-preload) preload=false; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
    esac
done

[ -n "$name" ] || { usage >&2; die "--name is required"; }

# --- Checks before anything is registered -------------------------------------

command -v balena >/dev/null || die "the balena CLI is not installed: https://github.com/balena-io/balena-cli/blob/master/INSTALL.md"
balena whoami >/dev/null 2>&1 || die "the balena CLI is not logged in: run 'balena login'"
if $preload; then
    docker info >/dev/null 2>&1 || die "Docker is not running; it is needed to preload the release (or use --no-preload)"
fi

ask_secret() { # name prompt
    local value=${!1:-}
    if [ -z "$value" ]; then
        read -r -s -p "$2: " value
        echo >&2
    fi
    [ -n "$value" ] || die "$1 is empty"
    printf '%s' "$value"
}

hub_key=$(ask_secret FACTORY_HUB_KEY "Hub key")
hub_private_key=$(ask_secret FACTORY_HUB_PRIVATE_KEY "Hub private key")
if [ "$network" = wifi ]; then
    wifi_key=$(ask_secret WIFI_KEY "WiFi password for $wifi_ssid")
fi

# --- Register the device and set its variables --------------------------------

if [ -z "$uuid" ]; then
    # Our own UUID, so we know it without parsing the CLI's output. It is
    # also the Factory's identity in Hub (FACTORY_KEY).
    uuid=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
    echo "Registering $uuid in $fleet ($device_type)"
    balena device register "$fleet" --uuid "$uuid" --deviceType "$device_type"
    registered_now=true
else
    echo "Using the registered device $uuid"
    registered_now=false
fi

on_error() {
    if $registered_now; then
        echo >&2
        echo "provision-box: failed after registering $uuid. Retry with --uuid $uuid," >&2
        echo "or remove it with: balena device rm $uuid --yes" >&2
    fi
}
trap on_error ERR

balena device rename "$uuid" "$name"

# The values come from this process's environment, not the command line.
FACTORY_HUB_KEY=$hub_key balena env set FACTORY_HUB_KEY --device "$uuid" --quiet
FACTORY_HUB_PRIVATE_KEY=$hub_private_key balena env set FACTORY_HUB_PRIVATE_KEY --device "$uuid" --quiet
FACTORY_NAME=$name balena env set FACTORY_NAME --device "$uuid" --quiet

# --- The image ----------------------------------------------------------------

output=${output:-box-$uuid.img}
mkdir -p "$cache_dir"
base="$cache_dir/$device_type-$os_version.img"
# "latest" moves: download it again each time; a fixed version is reused.
if [ ! -s "$base" ] || [ "$os_version" = latest ]; then
    echo "Downloading balenaOS $os_version for $device_type"
    balena os download "$device_type" -o "$base.part" --version "$os_version"
    mv "$base.part" "$base"
fi
cp "$base" "$output"

echo "Configuring $output as device $uuid"
configure=(balena os configure "$output" --device "$uuid" --config-network "$network")
if [ "$network" = wifi ]; then
    configure+=(--config-wifi-ssid "$wifi_ssid" --config-wifi-key "$wifi_key")
fi
"${configure[@]}"

if $preload; then
    echo "Preloading the current release of $fleet"
    balena preload "$output" --fleet "$fleet" --commit current
fi

trap - ERR
cat <<EOF

Ready: $output
  device  $uuid
  name    $name
  fleet   $fleet

Flash it with 'balena local flash $output' or balenaEtcher. The device is in
the balena dashboard already (offline until first boot), with its Hub keys.
Once it is online it shows up on Hub's Factories page as "$name".
EOF
