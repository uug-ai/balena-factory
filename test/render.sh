#!/bin/sh

# Renders the Factory manifest with and without Hub variables and validates
# it against the Kubernetes schemas. Needs kubeconform on PATH.

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

env -i PATH="$PATH" \
    FACTORY_LOGIN_PASSWORD=ci \
    sh "$root/k3s/factory/render.sh" >"$out/standalone.yaml"

env -i PATH="$PATH" \
    FACTORY_LOGIN_PASSWORD=ci \
    BALENA_DEVICE_UUID=0123456789abcdef0123456789abcdef \
    BALENA_DEVICE_NAME_AT_INIT='box "one"' \
    FACTORY_HUB_URI=https://hub.invalid \
    FACTORY_HUB_KEY=ci-key \
    FACTORY_HUB_PRIVATE_KEY='ci/private+key\"=' \
    FACTORY_AGENTS_ENCRYPTION_PRIVATE_KEY="$(printf '%s\r\n' '-----BEGIN CI-----' 'a+b/c=' '-----END CI-----')" \
    FACTORY_AGENTS_ENCRYPTION_SYMMETRIC_KEY=ci-symmetric \
    sh "$root/k3s/factory/render.sh" >"$out/hub.yaml"

kubeconform -strict -summary "$out/standalone.yaml" "$out/hub.yaml"

# Factory gets the Agents' Hub account (by default its own) as
# FACTORY_AGENTS_HUB_*, unchanged; without Hub variables there is none.
value() { # file name
    awk -v name="$2:" '$1 == name { print $2 }' "$1" | base64 -d
}
[ "$(value "$out/hub.yaml" FACTORY_AGENTS_HUB_URI)" = "https://hub.invalid" ]
[ "$(value "$out/hub.yaml" FACTORY_AGENTS_HUB_KEY)" = "ci-key" ]
[ "$(value "$out/hub.yaml" FACTORY_AGENTS_HUB_PRIVATE_KEY)" = 'ci/private+key\"=' ]
[ -z "$(value "$out/standalone.yaml" FACTORY_AGENTS_HUB_KEY)" ]
# The encryption keys: a private key on several lines, or already on one, gets
# to Factory on one line with \n in between. Without them there are none.
pem='-----BEGIN CI-----\na+b/c=\n-----END CI-----'
[ "$(value "$out/hub.yaml" FACTORY_AGENTS_ENCRYPTION_PRIVATE_KEY)" = "$pem" ]
[ "$(value "$out/hub.yaml" FACTORY_AGENTS_ENCRYPTION_SYMMETRIC_KEY)" = "ci-symmetric" ]
env -i PATH="$PATH" FACTORY_LOGIN_PASSWORD=ci FACTORY_AGENTS_ENCRYPTION_PRIVATE_KEY="$pem" \
    sh "$root/k3s/factory/render.sh" >"$out/one-line.yaml"
[ "$(value "$out/one-line.yaml" FACTORY_AGENTS_ENCRYPTION_PRIVATE_KEY)" = "$pem" ]
if grep -q FACTORY_AGENTS_ENCRYPTION "$out/standalone.yaml"; then
    echo "the manifest has encryption variables without keys" >&2
    exit 1
fi
if grep -q 'factory-seed\|FACTORY_CONFIG_SEED_DIR' "$out/hub.yaml"; then
    echo "the manifest still seeds the global configuration" >&2
    exit 1
fi
# The Agents' update strategy reaches Factory, and is left out when not set.
env -i PATH="$PATH" FACTORY_LOGIN_PASSWORD=ci FACTORY_AGENT_UPDATE_STRATEGY=Recreate \
    sh "$root/k3s/factory/render.sh" >"$out/recreate.yaml"
[ "$(value "$out/recreate.yaml" KERBEROS_AGENT_UPDATE_STRATEGY)" = "Recreate" ]
[ -z "$(value "$out/standalone.yaml" KERBEROS_AGENT_UPDATE_STRATEGY)" ]
# So does the memory for recordings.
env -i PATH="$PATH" FACTORY_LOGIN_PASSWORD=ci FACTORY_AGENT_RECORDINGS_MEMORY=64Mi \
    sh "$root/k3s/factory/render.sh" >"$out/recordings-memory.yaml"
[ "$(value "$out/recordings-memory.yaml" KERBEROS_AGENT_RECORDINGS_MEMORY)" = "64Mi" ]
[ -z "$(value "$out/standalone.yaml" KERBEROS_AGENT_RECORDINGS_MEMORY)" ]
echo "render ok"
