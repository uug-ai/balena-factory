#!/bin/bash

# Starts the k3s image the way balena does (privileged, host network, named
# volumes) and checks that k3s installs Factory from the generated manifest:
#
# 1. A first boot without Hub keys, as a box has before balena delivers its
#    device variables: Factory runs and answers on port 80 (ServiceLB), and
#    the Agents' global configuration has no Hub account.
# 2. The keys arrive: balena recreates the container with them on the same
#    volumes. Factory restarts and fills the Agents' Hub account in, and the
#    login password is the one from the first boot.
#
# Usage: test/smoke.sh <image>

set -euo pipefail

image=$1
name=balena-factory-smoke

k() {
    docker exec "$name" kubectl "$@"
}

volumes=(k3s-data:/var/lib/rancher/k3s k3s-node:/etc/rancher/node k3s-kubelet:/var/lib/kubelet k3s-cni:/var/lib/cni k3s-log:/var/log)

cleanup() {
    status=$?
    if [ "$status" -ne 0 ]; then
        echo "--- k3s logs (last 80 lines)"
        docker logs "$name" 2>&1 | tail -80 || true
        echo "--- pods"
        k get pods -A -o wide || true
        echo "--- factory logs"
        k -n factory logs deploy/factory --tail=80 || true
    fi
    docker rm -f "$name" >/dev/null 2>&1 || true
    for volume in "${volumes[@]}"; do
        docker volume rm -f "smoke-${volume%%:*}" >/dev/null 2>&1 || true
    done
    exit "$status"
}
trap cleanup EXIT

start() { # extra docker run arguments
    local mounts=()
    for volume in "${volumes[@]}"; do
        mounts+=(-v "smoke-$volume")
    done
    docker run -d --name "$name" \
        --privileged --network host \
        --tmpfs /run --tmpfs /var/run \
        "${mounts[@]}" \
        -e BALENA_DEVICE_UUID=0123456789abcdef0123456789abcdef \
        -e BALENA_DEVICE_NAME_AT_INIT=smoke \
        -e FACTORY_HUB_URI=https://hub.invalid \
        "$@" "$image" >/dev/null
}

# Factory answers on port 80 (ServiceLB). ServiceLB needs a few seconds
# after k3s starts, also after a restart.
on_port_80() {
    local address
    address=$(hostname -I | awk '{ print $1 }')
    for _ in $(seq 1 60); do
        curl -fsS "http://${address}/healthz" >/dev/null 2>&1 && return 0
        sleep 2
    done
    curl -fsS "http://${address}/healthz" >/dev/null
}

# The Agents' global configuration (its source JSON), or nothing yet.
global_config() {
    k -n factory get secret agent-global-config-secret -o 'jsonpath={.data._source\.json}' 2>/dev/null | base64 -d
}

echo "== First boot, no Hub keys yet"
start

echo "Waiting for the Factory Deployment"
for _ in $(seq 1 60); do
    k -n factory get deployment factory >/dev/null 2>&1 && break
    sleep 5
done
k -n factory rollout status deployment/factory --timeout=300s

echo "Factory on port 80"
on_port_80

echo "Agents' global configuration without a Hub account"
for _ in $(seq 1 30); do
    [ -n "$(global_config)" ] && break
    sleep 2
done
global_config | jq -e '(.hub_key // "") == ""' >/dev/null

docker exec "$name" test -s /var/lib/rancher/k3s/balena-factory/login-password
password=$(docker exec "$name" cat /var/lib/rancher/k3s/balena-factory/login-password)

echo "== The Hub keys arrive: the container is recreated with them"
docker rm -f "$name" >/dev/null
encryption_key=$(openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 2>/dev/null)
start -e FACTORY_HUB_KEY=ci-key -e FACTORY_HUB_PRIVATE_KEY=ci-private-key \
    -e FACTORY_AGENTS_ENCRYPTION_PRIVATE_KEY="$encryption_key" -e FACTORY_AGENTS_ENCRYPTION_SYMMETRIC_KEY=ci-symmetric

echo "Factory fills in the Agents' Hub account and encryption keys"
for _ in $(seq 1 90); do
    global_config | jq -e '.hub_key == "ci-key" and .encryption.symmetric_key == "ci-symmetric"' >/dev/null 2>&1 && break
    sleep 5
done
global_config | jq -e '.hub_uri == "https://hub.invalid" and .hub_key == "ci-key" and .hub_private_key == "ci-private-key"' >/dev/null
global_config | jq -e --arg key "$encryption_key" '.encryption | .enabled == "true" and .private_key == $key and .symmetric_key == "ci-symmetric"' >/dev/null
k -n factory rollout status deployment/factory --timeout=120s
on_port_80

echo "Login password kept"
[ "$(docker exec "$name" cat /var/lib/rancher/k3s/balena-factory/login-password)" = "$password" ]

echo "smoke ok"

# How much memory k3s and its pods take, for sizing boxes. Not a check.
sleep 30
echo "--- memory: biggest processes (RSS MiB)"
ps -eo rss=,comm= --sort=-rss | head -12 | awk '{ printf "%6d  %s\n", $1 / 1024, $2 }'
echo "--- memory: k3s container (k3s, containerd and all pods)"
docker stats --no-stream --format '{{.MemUsage}}' "$name"
echo "--- memory: what the pods reserve on the node"
k describe node | sed -n '/Allocated resources/,/Events/p'
k get pods -A --no-headers -o custom-columns='NS:.metadata.namespace,POD:.metadata.name,REQ:.spec.containers[*].resources.requests.memory,LIM:.spec.containers[*].resources.limits.memory'
