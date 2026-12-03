#!/usr/bin/env bash
# Boot the Weftplane T0 local topology on kind (docs/design-platform.md §11).
#
# Dev-only interpretation of T0 for the initial skeleton: per-repo charts +
# hermetic dev manifests instead of the umbrella chart (which installs
# nothing until T1+). Teardown: make local-down (deploy/local/down.sh).
#
# Tilt optional later: this script is the initial shape; a Tiltfile can wrap
# the same steps if adopted.
#
# Prereqs: docker (daemon running), kind, helm, kubectl, and the sibling
# service repos checked out next to this repo:
#   ../weftplane-core  ../weftplane-registry  ../weftplane-operator
set -euo pipefail

# DOCKER_DEFAULT_PLATFORM=linux/amd64 in the user's shell profile forces
# amd64 images on arm64 Macs; the amd64 kind node runs under Rosetta, where
# seccomp and systemd are broken. Scope the override to this script only.
unset DOCKER_DEFAULT_PLATFORM

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKSPACE="$(cd "$REPO_ROOT/.." && pwd)"

CLUSTER="weftplane-dev"
NS="weftplane"

CORE_SRC="$WORKSPACE/weftplane-core"
REGISTRY_SRC="$WORKSPACE/weftplane-registry"
OPERATOR_SRC="$WORKSPACE/weftplane-operator"

log()  { printf '\033[1;32m==>\033[0m %s\n' "$1"; }
die()  { printf '\033[0;31merror:\033[0m %s\n' "$1" >&2; exit 1; }

for tool in docker kind helm kubectl; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found in PATH (see README prereqs)"
done
docker info >/dev/null 2>&1 || die "docker daemon not running"

for src in "$CORE_SRC" "$REGISTRY_SRC" "$OPERATOR_SRC"; do
  [ -d "$src" ] || die "missing sibling repo: $src (clone it next to the umbrella repo)"
done

# 1. kind cluster (skip if it already exists)
if kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
  log "kind cluster '$CLUSTER' already exists — reusing"
else
  # kind resolves its node image by digest and reuses any local copy; a
  # stale copy with the wrong architecture (e.g. linux/amd64 pulled under a
  # shell exporting DOCKER_DEFAULT_PLATFORM) would otherwise be reused and
  # break under Rosetta on arm64 Macs (no seccomp, systemd children die).
  # Purge kind node images whose architecture mismatches the daemon.
  server_arch="$(docker version --format '{{.Server.Arch}}')"
  for id in $(docker images -aq); do
    [ "$(docker inspect --format '{{.Architecture}}' "$id" 2>/dev/null)" = "$server_arch" ] && continue
    refs="$(docker inspect --format '{{.RepoTags}} {{.RepoDigests}}' "$id" 2>/dev/null)"
    case "$refs" in
      *kindest/node*)
        log "removing wrong-arch kindest/node image $id ($refs)"
        docker rmi -f "$id" >/dev/null 2>&1 || true
        ;;
    esac
  done
  log "creating kind cluster '$CLUSTER'"
  kind create cluster --name "$CLUSTER" --config "$SCRIPT_DIR/kind-config.yaml"
fi

# Pin kubectl to the dev cluster — never apply to an unrelated active context.
want_ctx="kind-$CLUSTER"
cur_ctx="$(kubectl config current-context 2>/dev/null || true)"
[ "$cur_ctx" = "$want_ctx" ] || kubectl config use-context "$want_ctx" 2>/dev/null \
  || die "kubectl context '$want_ctx' not found — is cluster '$CLUSTER' up?"

# 2. build the three service images from the sibling repos
build() {
  local name="$1" src="$2"
  log "building $name:dev from $src"
  docker build -t "weftplane-dev/$name:dev" "$src"
}
build weftplane-core "$CORE_SRC"
build weftplane-registry "$REGISTRY_SRC"
build weftplane-operator "$OPERATOR_SRC"

# 3. load images into the cluster
for image in weftplane-core weftplane-registry weftplane-operator; do
  log "kind load docker-image weftplane-dev/$image:dev"
  kind load docker-image --name "$CLUSTER" "weftplane-dev/$image:dev"
done

# 4. hermetic dev manifests (datastores + local OCI backend)
kubectl get namespace "$NS" >/dev/null 2>&1 || kubectl create namespace "$NS"
log "applying dev manifests to namespace $NS"
kubectl apply -f "$SCRIPT_DIR/manifests"

# 5. all eight agents.weftplane.io CRDs (schema frozen at operator 608644f,
# additive-only since; ships via config/crd/bases)
CRD_DIR="$OPERATOR_SRC/config/crd/bases"
[ -d "$CRD_DIR" ] || die "CRD directory not found: $CRD_DIR"
log "applying 8-kind CRD set from operator config/crd/bases"
kubectl apply -f "$CRD_DIR"

# 6. install the per-service charts with the locally built images
install_chart() {
  local release="$1" chart="$2"
  shift 2
  log "helm upgrade --install $release"
  helm upgrade --install "$release" "$chart" \
    --namespace "$NS" \
    --set image.repository="weftplane-dev/$release" \
    --set image.tag=dev \
    "$@"
}
install_chart weftplane-core "$CORE_SRC/chart"
install_chart weftplane-registry "$REGISTRY_SRC/chart"
# registry.caSecret (chart 2e49a64) keeps the operator's SSL_CERT_FILE CA
# trust to weftplane-oci across re-rolls — without it a plain upgrade drops
# the mount and every private-registry bundle pull fails TLS verification.
# The secret is live-cluster state (the dev CA); a HERMETIC fresh
# up.sh run would need it
# seeded in deploy/local/manifests first (the dev registry manifest is
# plain-http, so TLS'd weftplane-oci only exists in the live cluster).
install_chart weftplane-operator "$OPERATOR_SRC/chart" \
  --set registry.caSecret=weftplane-operator-registry-ca

# 7. wait for rollouts
# Deployment names come from each chart's fullname helper: the core/registry
# charts render "<release>-<chart>" (release==chart here), while the operator
# chart uses the bare chart name.
CORE_DEPLOY="weftplane-core-weftplane-core"
REGISTRY_DEPLOY="weftplane-registry-weftplane-registry"
OPERATOR_DEPLOY="weftplane-operator"
for deploy in "$CORE_DEPLOY" "$REGISTRY_DEPLOY" "$OPERATOR_DEPLOY"; do
  log "waiting for deployment/$deploy"
  kubectl -n "$NS" rollout status "deployment/$deploy" --timeout=300s
done

# 7b. pin the hub NodePort (T2 fleet agents): the core chart has no nodePort
# knob, so every helm upgrade re-renders the internal svc ClusterIP and
# DROPS the pin — re-apply it after each install. TLS-PASSTHROUGH: raw TCP
# to pod :9443 (core terminates; nothing re-terminates). The core serving
# cert (weftplane-core-tls) carries SANs for 172.19.0.5 (T1 node on the
# shared kind bridge) — if the node IP ever changes, re-mint the leaf and
# update this port.
CORE_SVC="$CORE_DEPLOY"
log "pinning hub NodePort 30944 on svc/$CORE_SVC"
kubectl -n "$NS" patch svc "$CORE_SVC" --type merge -p \
  '{"spec":{"type":"NodePort","ports":[{"port":9443,"nodePort":30944}]}}'

# 8. exit criteria checks
kubectl get crd agentreleases.agents.weftplane.io >/dev/null 2>&1 \
  || die "agentreleases.agents.weftplane.io CRD missing"
kubectl -n "$NS" get svc weftplane-oci -o name >/dev/null 2>&1 \
  || die "svc/weftplane-oci missing"

# 9. summary
PODS="$(kubectl -n "$NS" get pods -o wide 2>/dev/null || true)"
CRD_STATE="$(kubectl get crd agentreleases.agents.weftplane.io -o jsonpath='{.status.conditions[?(@.type=="Established")].status}' 2>/dev/null || echo unknown)"

cat <<EOF

Weftplane T0 dev environment is up.

Pods in namespace $NS:
$PODS

Component        Endpoint (port-forward, then curl)
---------------  --------------------------------------------------------------
core             kubectl -n $NS port-forward svc/$CORE_DEPLOY 18080:8081
                 curl localhost:18080/healthz  (also /readyz)
registry         kubectl -n $NS port-forward svc/$REGISTRY_DEPLOY 18081:8080
                 curl localhost:18081/healthz  (also /readyz)
operator         kubectl -n $NS port-forward svc/weftplane-operator-metrics 18082:8080
                 (metrics; healthz/readyz on the pod at :8081)
oci registry     kubectl -n $NS port-forward svc/weftplane-oci 5000:5000
                 curl localhost:5000/v2/_catalog
postgres         kubectl -n $NS port-forward svc/postgres-dev 5432:5432
clickhouse       kubectl -n $NS port-forward svc/clickhouse-dev 8123:8123 9000:9000

agentreleases.agents.weftplane.io CRD established: $CRD_STATE

Teardown: make local-down (from the weftplane/ repo)
EOF
