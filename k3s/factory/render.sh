#!/bin/sh

# Prints the Factory manifest for this device, built from its balena device
# and fleet variables. entrypoint.sh writes it into k3s's auto-deploy folder.
# Secrets carry base64 data, so no value needs YAML or shell escaping in the
# output.
#
# Factory's own Hub connection: uug-ai/factory docs/hub-connection.md.

set -eu

warn() {
    echo "balena-factory: $*" >&2
}

# --- Settings ----------------------------------------------------------------

namespace=factory
factory_image=${FACTORY_IMAGE:-ghcr.io/uug-ai/factory:v2.13.18}
agent_image=${FACTORY_AGENT_IMAGE:-kerberos/agent:v3.17.3}
agent_memory=${FACTORY_AGENT_MEMORY_LIMIT:-256Mi}
# What the scheduler reserves per Agent. Without it Kubernetes reserves the
# whole limit, and a 1 GB board fits only a few Agents. Factory releases
# before KERBEROS_AGENT_MEMORY_REQUEST (uug-ai/factory#57) ignore it.
agent_memory_request=${FACTORY_AGENT_MEMORY_REQUEST:-32Mi}
# How an Agent is replaced on an update. RollingUpdate runs the old and the new
# one side by side, which a 1 GB board has no memory for; entrypoint.sh sets
# Recreate there. Empty: Factory's own default. Factory releases before
# v2.13.15 ignore it.
agent_update_strategy=${FACTORY_AGENT_UPDATE_STRATEGY:-}
# Memory in which each Agent keeps its recordings until they are uploaded, such
# as 64Mi. Empty: on the disk. Factory releases without this setting ignore it.
agent_recordings_memory=${FACTORY_AGENT_RECORDINGS_MEMORY:-}

# The Factory's identity in Hub: the balena device UUID unless set. It labels
# the Agents this Factory manages, so it must never change on a device.
factory_key=${FACTORY_KEY:-${BALENA_DEVICE_UUID:-}}
factory_name=${FACTORY_NAME:-${BALENA_DEVICE_NAME_AT_INIT:-}}

[ -n "${FACTORY_LOGIN_PASSWORD:-}" ] || {
    warn "FACTORY_LOGIN_PASSWORD is empty"
    exit 1
}
[ -n "$factory_key" ] || warn "no FACTORY_KEY and no BALENA_DEVICE_UUID: Factory does not connect to Hub"

if [ -z "${FACTORY_HUB_URI:-}${FACTORY_HUB_KEY:-}${FACTORY_HUB_PRIVATE_KEY:-}" ]; then
    warn "no FACTORY_HUB_* variables: Factory runs without Hub"
elif [ -z "${FACTORY_HUB_URI:-}" ] || [ -z "${FACTORY_HUB_KEY:-}" ] || [ -z "${FACTORY_HUB_PRIVATE_KEY:-}" ]; then
    warn "set all of FACTORY_HUB_URI, FACTORY_HUB_KEY and FACTORY_HUB_PRIVATE_KEY to connect Factory to Hub"
fi

# The Agents' Hub account, by default the Factory's own. Factory writes it
# into its Agents' global configuration at every start while that has no Hub
# key pair (FACTORY_AGENTS_HUB_*, Factory v2.11.0+), so keys that arrive after
# the first boot still reach the Agents, and keys changed later in Hub stay.
agents_hub_uri=${AGENTS_HUB_URI:-${FACTORY_HUB_URI:-}}
agents_hub_key=${AGENTS_HUB_KEY:-${FACTORY_HUB_KEY:-}}
agents_hub_private_key=${AGENTS_HUB_PRIVATE_KEY:-${FACTORY_HUB_PRIVATE_KEY:-}}

# --- Helpers -----------------------------------------------------------------

# One line, no surrounding blanks: device variables pasted with a newline or a
# space would otherwise end up in a key.
clean() {
    printf '%s' "$1" | tr -d '\r\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

# A PEM key on one line, with a literal \n between its lines, which Factory
# reads as well as a key on several lines.
one_line() {
    printf '%s\n' "$1" | tr -d '\r' | sed 's/$/\\n/' | tr -d '\n' | sed 's/\(\\n\)*$//'
}

b64() {
    printf '%s' "$1" | base64 -w 0
}

# Prints "  NAME: <base64>" for a non-empty value. An empty one is left out,
# so Factory sees the variable as unset.
data_line() {
    value=$(clean "$2")
    [ -n "$value" ] || return 0
    printf '  %s: %s\n' "$1" "$(b64 "$value")"
}

# --- Secrets -----------------------------------------------------------------

env_data=$(
    data_line KERBEROS_LOGIN_USERNAME "${FACTORY_LOGIN_USERNAME:-root}"
    data_line KERBEROS_LOGIN_PASSWORD "$FACTORY_LOGIN_PASSWORD"
    data_line KERBEROS_AGENT_UPDATE_STRATEGY "$agent_update_strategy"
    data_line KERBEROS_AGENT_RECORDINGS_MEMORY "$agent_recordings_memory"
    data_line FACTORY_KEY "$factory_key"
    data_line FACTORY_NAME "$factory_name"
    data_line FACTORY_HUB_URI "${FACTORY_HUB_URI:-}"
    data_line FACTORY_HUB_KEY "${FACTORY_HUB_KEY:-}"
    data_line FACTORY_HUB_PRIVATE_KEY "${FACTORY_HUB_PRIVATE_KEY:-}"
    data_line FACTORY_HUB_CONTROL "${FACTORY_HUB_CONTROL:-true}"
    data_line FACTORY_MQTT_URI "${FACTORY_MQTT_URI:-tcp://mqtt.kerberos.io:1883}"
    data_line FACTORY_MQTT_USERNAME "${FACTORY_MQTT_USERNAME:-}"
    data_line FACTORY_MQTT_PASSWORD "${FACTORY_MQTT_PASSWORD:-}"
    data_line FACTORY_AGENTS_HUB_URI "$agents_hub_uri"
    data_line FACTORY_AGENTS_HUB_KEY "$agents_hub_key"
    data_line FACTORY_AGENTS_HUB_PRIVATE_KEY "$agents_hub_private_key"
    data_line FACTORY_AGENTS_ENCRYPTION "${FACTORY_AGENTS_ENCRYPTION:-}"
    data_line FACTORY_AGENTS_ENCRYPTION_RECORDINGS "${FACTORY_AGENTS_ENCRYPTION_RECORDINGS:-}"
    data_line FACTORY_AGENTS_ENCRYPTION_FINGERPRINT "${FACTORY_AGENTS_ENCRYPTION_FINGERPRINT:-}"
    data_line FACTORY_AGENTS_ENCRYPTION_PRIVATE_KEY "$(one_line "${FACTORY_AGENTS_ENCRYPTION_PRIVATE_KEY:-}")"
    data_line FACTORY_AGENTS_ENCRYPTION_SYMMETRIC_KEY "${FACTORY_AGENTS_ENCRYPTION_SYMMETRIC_KEY:-}"
)

# Restarts the Factory pod when a variable changes: envFrom is read only when
# a container starts.
checksum=$(printf '%s\n%s\n%s\n%s\n%s\n' "$env_data" "$factory_image" "$agent_image" "$agent_memory" "$agent_memory_request" | sha256sum | cut -d' ' -f1)

# --- Manifest ----------------------------------------------------------------

cat <<EOF
# Generated by balena-factory (k3s/factory/render.sh) on every start of the
# k3s container. Edits here are overwritten: change the device variables.
apiVersion: v1
kind: Namespace
metadata:
  name: ${namespace}
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: factory
  namespace: ${namespace}
---
# Factory manages Agent Deployments, Services, ConfigMaps and Secrets, reads
# nodes, events and metrics, and opens logs and shells in Agent pods.
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: balena-factory
rules:
  - apiGroups: ["", "apps"]
    resources: ["configmaps", "pods", "pods/log", "deployments", "services", "services/proxy", "endpoints", "nodes"]
    verbs: ["get", "list", "create", "update", "delete", "watch"]
  - apiGroups: ["", "apps"]
    resources: ["configmaps", "services", "deployments"]
    verbs: ["patch"]
  # FACTORY_CONFIGURATION=secret: the global and per-Agent configuration,
  # Hub private keys included, live in Secrets.
  - apiGroups: [""]
    resources: ["secrets"]
    verbs: ["get", "create", "update", "patch", "delete"]
  # Tells why an Agent's upgrade waits or fails.
  - apiGroups: [""]
    resources: ["events"]
    verbs: ["get", "list"]
  - apiGroups: ["metrics.k8s.io"]
    resources: ["nodes", "pods"]
    verbs: ["get", "list"]
  - apiGroups: [""]
    resources: ["pods/exec"]
    verbs: ["get", "create"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: balena-factory
subjects:
  - kind: ServiceAccount
    name: factory
    namespace: ${namespace}
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: balena-factory
---
# The Factory's login and its own Hub connection.
apiVersion: v1
kind: Secret
metadata:
  name: factory-env
  namespace: ${namespace}
type: Opaque
data:
${env_data}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: factory
  namespace: ${namespace}
  labels:
    app: factory
spec:
  replicas: 1
  # Never two Factories at once: both would manage the same Agents.
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: factory
  template:
    metadata:
      labels:
        app: factory
      annotations:
        balena-factory/checksum: "${checksum}"
    spec:
      serviceAccountName: factory
      # Hardened image: 65532:65532, read-only root filesystem.
      # uug-ai/factory docs/hardened-runtime.md
      securityContext:
        fsGroup: 65532
      containers:
        - name: factory
          image: ${factory_image}
          ports:
            - name: http
              containerPort: 8080
          envFrom:
            - secretRef:
                name: factory-env
          env:
            - name: PORT
              value: "8080"
            - name: GIN_MODE
              value: release
            - name: NAMESPACE
              value: ${namespace}
            - name: FACTORY_CONFIGURATION
              value: secret
            - name: FACTORY_ENGINE
              value: kubernetes
            - name: KERBEROS_AGENT_IMAGE
              value: ${agent_image}
            - name: KERBEROS_AGENT_MEMORY_LIMIT
              value: ${agent_memory}
            - name: KERBEROS_AGENT_MEMORY_REQUEST
              value: ${agent_memory_request}
          resources:
            requests:
              cpu: 50m
              memory: 32Mi
            limits:
              memory: 256Mi
          securityContext:
            runAsNonRoot: true
            runAsUser: 65532
            runAsGroup: 65532
            readOnlyRootFilesystem: true
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
            seccompProfile:
              type: RuntimeDefault
          # A small board can be slow to answer, for example while it downloads
          # an image. With the default of 3 times 1 second Kubernetes would
          # restart a working Factory, and wait up to 5 minutes to do so.
          readinessProbe:
            httpGet:
              path: /healthz
              port: http
            timeoutSeconds: 5
          livenessProbe:
            httpGet:
              path: /healthz
              port: http
            timeoutSeconds: 10
            periodSeconds: 20
            failureThreshold: 6
          volumeMounts:
            - name: config
              mountPath: /home/factory/config
            - name: tmp
              mountPath: /tmp
      volumes:
        # Local copies only: the stored configuration lives in Secrets.
        - name: config
          emptyDir: {}
        - name: tmp
          emptyDir: {}
---
# The Factory UI on port 80 of every node (k3s ServiceLB), and so on the
# balena public device URL.
apiVersion: v1
kind: Service
metadata:
  name: factory
  namespace: ${namespace}
  labels:
    app: factory
spec:
  type: LoadBalancer
  selector:
    app: factory
  ports:
    - name: http
      port: 80
      targetPort: http
EOF
