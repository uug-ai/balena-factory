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

# The seeded global configuration is valid JSON and carries the Agents' Hub
# account, escaped.
seed=$(awk '$1 == "global.json:" { print $2 }' "$out/hub.yaml" | base64 -d)
printf '%s' "$seed" | jq -e '.type == "global" and .hub_key == "ci-key" and .hub_private_key == "ci/private+key\\\"="' >/dev/null
seed=$(awk '$1 == "global.json:" { print $2 }' "$out/standalone.yaml" | base64 -d)
printf '%s' "$seed" | jq -e '.type == "global" and (has("hub_key") | not)' >/dev/null
echo "render ok"
