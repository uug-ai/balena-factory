#!/bin/sh

# Starts k3s on a balena device. On the server it first writes the Factory
# manifest into k3s's auto-deploy folder, so Factory is installed (and kept in
# step with the device variables) on every start.
#
# https://docs.k3s.io/cli/server
# https://docs.k3s.io/cli/agent
# https://docs.k3s.io/installation/packaged-components#auto-deploying-manifests-addons

set -eu

die() {
    echo "$*" >&2
    exit 1
}

# A box runs alone, so the default role is server. Extra devices in the same
# fleet join it as agents.
case "${K3S_ROLE:=server}" in
server)
    # k3s server also reads K3S_URL and joins it as a second server. Unset it.
    unset K3S_URL
    ;;
agent)
    [ -n "${K3S_URL:-}" ] || die "K3S_URL is not set. Set it as a fleet variable, e.g. https://192.168.1.10:6443"
    [ -n "${K3S_TOKEN:-}" ] || die "K3S_TOKEN is not set. Set it as a fleet variable."
    ;;
*)
    die "K3S_ROLE must be 'server' or 'agent', got '${K3S_ROLE}'."
    ;;
esac

memory_mb=$(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo)

server_args=""
if [ "$K3S_ROLE" = server ]; then
    state=/var/lib/rancher/k3s/balena-factory
    manifests=/var/lib/rancher/k3s/server/manifests
    mkdir -p "$state" "$manifests"
    chmod 700 "$state"

    # The Factory UI login. Without a variable, each device gets its own random
    # password, generated once and kept in the k3s-data volume.
    if [ -z "${FACTORY_LOGIN_PASSWORD:-}" ]; then
        if [ ! -s "$state/login-password" ]; then
            head -c 512 /dev/urandom | tr -dc 'A-Za-z0-9' | head -c 24 >"$state/login-password.tmp"
            mv "$state/login-password.tmp" "$state/login-password"
        fi
        FACTORY_LOGIN_PASSWORD=$(cat "$state/login-password")
        export FACTORY_LOGIN_PASSWORD
    fi

    # A 1 GB board has no memory to run an Agent twice during an update: stop
    # the old one first.
    if [ -z "${FACTORY_AGENT_UPDATE_STRATEGY:-}" ] && [ "$memory_mb" -lt 1500 ]; then
        export FACTORY_AGENT_UPDATE_STRATEGY=Recreate
    fi

    # Write the manifest under another name first: k3s only applies *.yaml,
    # so it never reads a half-written file.
    /factory/render.sh >"$manifests/balena-factory.yaml.tmp"
    mv "$manifests/balena-factory.yaml.tmp" "$manifests/balena-factory.yaml"
    echo "Factory manifest written to $manifests/balena-factory.yaml"

    # Only what Factory and its Agents use, to leave memory for Agents on
    # small boards:
    # - Traefik: Factory's Service takes port 80 through ServiceLB instead.
    # - local-storage: nothing uses persistent volumes.
    # - Helm controller: nothing is installed as a HelmChart.
    # - network policy controller: there are no NetworkPolicies.
    # Kept: CoreDNS, ServiceLB (port 80) and metrics-server (the Factory UI
    # shows the Agents' CPU and memory).
    server_args="--disable=traefik --disable=local-storage --disable-helm-controller --disable-network-policy"
fi

# k3s on a board with 1 GB, such as a Raspberry Pi 3 (a 2 GB board reports a
# little less than 2048 MB): clean up memory more often
# than Go does by default (100), for a little more CPU. This keeps about 100 MB
# free. A memory limit (GOMEMLIMIT) is no option: once k3s needs more than the
# limit, the clean-up takes all CPU cores.
# https://pkg.go.dev/runtime#hdr-Environment_Variables
if [ -z "${GOGC:-}" ] && [ "$memory_mb" -lt 1500 ]; then
    export GOGC=25
    echo "k3s runs with GOGC=$GOGC on ${memory_mb} MB of memory"
fi

# balenaOS runs cgroup v1. Kubernetes 1.35+ kubelets refuse cgroup v1 by default.
# https://kubernetes.io/docs/concepts/architecture/cgroups/
# shellcheck disable=SC2086
exec /bin/k3s "${K3S_ROLE}" --kubelet-arg=fail-cgroupv1=false ${server_args} ${EXTRA_K3S_ARGS:-}
