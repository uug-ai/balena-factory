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
if grep -q 'factory-seed\|FACTORY_CONFIG_SEED_DIR' "$out/hub.yaml"; then
    echo "the manifest still seeds the global configuration" >&2
    exit 1
fi
echo "render ok"
