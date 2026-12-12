#!/bin/bash

# Starts the k3s image the way balena does (privileged, host network) and
# checks that k3s installs Factory from the generated manifest: the Factory
# pod becomes ready, answers on port 80 through ServiceLB, and seeds the
# Agents' global configuration with the Hub account from the variables.
#
# Usage: test/smoke.sh <image>

set -euo pipefail

image=$1
name=balena-factory-smoke

k() {
    docker exec "$name" kubectl "$@"
}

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
    exit "$status"
}
trap cleanup EXIT

docker run -d --name "$name" \
    --privileged --network host \
    --tmpfs /run --tmpfs /var/run \
    -e BALENA_DEVICE_UUID=0123456789abcdef0123456789abcdef \
    -e BALENA_DEVICE_NAME_AT_INIT=smoke \
    -e FACTORY_HUB_URI=https://hub.invalid \
    -e FACTORY_HUB_KEY=ci-key \
    -e FACTORY_HUB_PRIVATE_KEY=ci-private-key \
    "$image" >/dev/null

echo "Waiting for the Factory Deployment"
for _ in $(seq 1 60); do
    k -n factory get deployment factory >/dev/null 2>&1 && break
    sleep 5
done
k -n factory rollout status deployment/factory --timeout=300s

echo "Factory on port 80"
address=$(hostname -I | awk '{ print $1 }')
for _ in $(seq 1 30); do
    curl -fsS "http://${address}/healthz" >/dev/null && break
    sleep 2
done
curl -fsS "http://${address}/healthz" >/dev/null

echo "Agents' global configuration seeded with the Hub account"
for _ in $(seq 1 30); do
    k -n factory get secret agent-global-config-secret >/dev/null 2>&1 && break
    sleep 2
done
k -n factory get secret agent-global-config-secret -o 'jsonpath={.data._source\.json}' |
    base64 -d | jq -e '.hub_uri == "https://hub.invalid" and .hub_key == "ci-key"' >/dev/null

echo "Login password generated and kept"
docker exec "$name" test -s /var/lib/rancher/k3s/balena-factory/login-password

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
