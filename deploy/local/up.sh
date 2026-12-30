#!/usr/bin/env bash
# Boot the Weftplane T0 local topology on kind (docs/design/design-platform.md §7).
#
# Dev-only interpretation of T0 for the initial skeleton: per-repo charts +
# hermetic dev manifests instead of the umbrella chart (which installs
# nothing until T1+). Teardown: make local-down (deploy/local/down.sh).
#
# Hermetic: the core datastore (role/database), the DB-DSN/ES256-signing/
# TLS secrets, and the bootstrap checklist are provisioned by this script —
# secrets are created only if absent, so they survive re-runs.
#
# Tilt optional later: this script is the initial shape; a Tiltfile can wrap
# the same steps if adopted.
#
# Prereqs: docker (daemon running), kind, helm, kubectl, openssl (macOS
# LibreSSL is fine — only default named-curve EC generation is used), and
# the sibling service repos checked out next to this repo:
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
SYS_NS="weftplane-system"

CORE_SRC="$WORKSPACE/weftplane-core"
REGISTRY_SRC="$WORKSPACE/weftplane-registry"
OPERATOR_SRC="$WORKSPACE/weftplane-operator"

log()  { printf '\033[1;32m==>\033[0m %s\n' "$1"; }
die()  { printf '\033[0;31merror:\033[0m %s\n' "$1" >&2; exit 1; }

for tool in docker kind helm kubectl openssl; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found in PATH (see README prereqs)"
done
docker info >/dev/null 2>&1 || die "docker daemon not running"

for src in "$CORE_SRC" "$REGISTRY_SRC" "$OPERATOR_SRC"; do
  [ -d "$src" ] || die "missing sibling repo: $src (clone it next to the umbrella repo)"
done

# Scratch dir for throwaway key material; wiped on exit, never echoed.
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT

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
# Sandbox system namespace: sandbox RBAC lives here and the operator watches
# it as the SandboxRun substrate (kube.SandboxSystemNamespace is hardcoded).
kubectl get namespace "$SYS_NS" >/dev/null 2>&1 || kubectl create namespace "$SYS_NS"
log "applying dev manifests to namespace $NS"
kubectl apply -f "$SCRIPT_DIR/manifests"

# 5. provision the core datastore + secrets (postgres-dev must be ready
# first; the generated password is never echoed — it lands in the Secret).
log "waiting for postgres-dev"
kubectl -n "$NS" rollout status deployment/postgres-dev --timeout=300s
if ! kubectl -n "$NS" exec deploy/postgres-dev -- psql -U postgres -tAc \
  "SELECT 1 FROM pg_roles WHERE usename='wp_core'" | grep -q 1; then
  log "creating postgres role wp_core"
  wp_db_pass="$(openssl rand -hex 24)"
  kubectl -n "$NS" exec deploy/postgres-dev -- psql -U postgres -c \
    "CREATE USER wp_core PASSWORD '$wp_db_pass'"
else
  wp_db_pass=""
fi
if ! kubectl -n "$NS" exec deploy/postgres-dev -- psql -U postgres -tAc \
  "SELECT 1 FROM pg_database WHERE datname='weftplane_core'" | grep -q 1; then
  log "creating database weftplane_core (owner wp_core)"
  kubectl -n "$NS" exec deploy/postgres-dev -- psql -U postgres -c \
    "CREATE DATABASE weftplane_core OWNER wp_core"
fi
if ! kubectl -n "$NS" get secret weftplane-core-db >/dev/null 2>&1; then
  # Secret lost while the role survived (partial teardown): rotate the
  # password so the DSN written below is authoritative again.
  if [ -z "$wp_db_pass" ]; then
    wp_db_pass="$(openssl rand -hex 24)"
    kubectl -n "$NS" exec deploy/postgres-dev -- psql -U postgres -c \
      "ALTER USER wp_core PASSWORD '$wp_db_pass'"
  fi
  log "creating secret weftplane-core-db"
  kubectl -n "$NS" create secret generic weftplane-core-db \
    --from-literal=url="postgres://wp_core:${wp_db_pass}@postgres-dev.weftplane.svc.cluster.local:5432/weftplane_core?sslmode=disable"
fi

# 5b. ES256 signing key (§7.2): -noout keeps only the EC PRIVATE KEY block —
# ecparam's EC PARAMETERS preamble would be the first PEM block and core's
# parser (single pem.Decode) would reject it. kid = 12 hex of the pubkey DER
# sha256, so the id is derived from the key, not invented.
if ! kubectl -n "$NS" get secret weftplane-core-signing >/dev/null 2>&1; then
  log "minting ES256 signing key (secret weftplane-core-signing)"
  openssl ecparam -name prime256v1 -genkey -noout -out "$SCRATCH/signing.pem"
  kid="$(openssl pkey -pubout -outform DER < "$SCRATCH/signing.pem" | openssl sha256 | awk '{print $NF}')"
  kubectl -n "$NS" create secret generic weftplane-core-signing \
    --from-file=pem="$SCRATCH/signing.pem" \
    --from-literal=kid="${kid:0:12}"
fi

# 5c. dev TLS: self-signed CA (CN weftplane-dev-ca) signing a leaf for the
# core service SANs (incl. the kind node InternalIP, for NodePort access).
# Only minted when absent — the secret must survive re-runs so sessions and
# served certs stay stable across helm upgrades.
if ! kubectl -n "$NS" get secret weftplane-core-tls >/dev/null 2>&1; then
  log "minting dev CA + core TLS leaf (secret weftplane-core-tls)"
  node="$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')"
  node_ip="$(kubectl get "node/$node" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')"
  [ -n "$node_ip" ] || die "could not read InternalIP of node/$node"
  openssl ecparam -name prime256v1 -genkey -noout -out "$SCRATCH/ca.key"
  openssl req -x509 -new -key "$SCRATCH/ca.key" -out "$SCRATCH/ca.crt" \
    -days 3650 -subj "/CN=weftplane-dev-ca"
  openssl ecparam -name prime256v1 -genkey -noout -out "$SCRATCH/leaf.key"
  openssl req -new -key "$SCRATCH/leaf.key" -out "$SCRATCH/leaf.csr" \
    -subj "/CN=weftplane-core"
  printf 'subjectAltName=DNS:weftplane-core,DNS:weftplane-core.weftplane,DNS:weftplane-core.weftplane.svc,DNS:weftplane-core.weftplane.svc.cluster.local,DNS:localhost,IP:127.0.0.1,IP:%s\n' "$node_ip" \
    > "$SCRATCH/san.cnf"
  openssl x509 -req -in "$SCRATCH/leaf.csr" -CA "$SCRATCH/ca.crt" -CAkey "$SCRATCH/ca.key" \
    -CAcreateserial -out "$SCRATCH/leaf.crt" -days 3650 -extfile "$SCRATCH/san.cnf"
  kubectl -n "$NS" create secret generic weftplane-core-tls \
    --from-file=tls.crt="$SCRATCH/leaf.crt" \
    --from-file=tls.key="$SCRATCH/leaf.key" \
    --from-file=ca.crt="$SCRATCH/ca.crt"
fi

# 6. all nine agents.weftplane.io CRDs (schema frozen at operator 608644f,
# additive-only since; ships via config/crd/bases)
CRD_DIR="$OPERATOR_SRC/config/crd/bases"
[ -d "$CRD_DIR" ] || die "CRD directory not found: $CRD_DIR"
log "applying 9-kind CRD set from operator config/crd/bases"
kubectl apply -f "$CRD_DIR"

# 7. install the per-service charts with the locally built images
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
# tls.existingSecret + config.registryURL ride EVERY install/upgrade so
# re-renders stay consistent (the internal listener and registry proxy must
# not silently drop on an upgrade path that omits them).
install_chart weftplane-core "$CORE_SRC/chart" \
  --set tls.existingSecret=weftplane-core-tls \
  --set config.registryURL=http://weftplane-oci.weftplane.svc.cluster.local:5000
install_chart weftplane-registry "$REGISTRY_SRC/chart"
# registry.caSecret (chart 2e49a64) keeps the operator's SSL_CERT_FILE CA
# trust to weftplane-oci across re-rolls — without it a plain upgrade drops
# the mount and every private-registry bundle pull fails TLS verification.
# The seed Secret ships hermetically in deploy/local/manifests/
# operator-registry-ca.yaml (public key material only), so this is not
# live-cluster state; the T0 dev registry is plain-http, so the mount is
# inert until weftplane-oci serves TLS signed by that CA.
install_chart weftplane-operator "$OPERATOR_SRC/chart" \
  --set registry.caSecret=weftplane-operator-registry-ca

# 8. wait for rollouts
# Deployment names are stable: the core/registry charts default
# fullnameOverride, so svc/deploy render as the bare chart name regardless
# of release name.
CORE_DEPLOY="weftplane-core"
REGISTRY_DEPLOY="weftplane-registry"
OPERATOR_DEPLOY="weftplane-operator"
for deploy in "$CORE_DEPLOY" "$REGISTRY_DEPLOY" "$OPERATOR_DEPLOY"; do
  log "waiting for deployment/$deploy"
  kubectl -n "$NS" rollout status "deployment/$deploy" --timeout=300s
done

# 9. pin the hub NodePort (T2 fleet agents): the core chart has no nodePort
# knob, so every helm upgrade re-renders the internal svc ClusterIP and
# DROPS the pin — re-apply it after each install. Strategic merge (the
# kubectl default) keys the ports list on `port`, so this merges into the
# 9443 entry and preserves 8081; a JSON merge patch (--type merge) would
# replace the whole list. TLS-PASSTHROUGH: raw TCP to pod :9443 (core
# terminates; nothing re-terminates). The leaf in weftplane-core-tls
# carries SANs for the kind node InternalIP — if the node IP changes,
# delete the secret and re-run to re-mint.
CORE_SVC="$CORE_DEPLOY"
log "pinning hub NodePort 30944 on svc/$CORE_SVC"
kubectl -n "$NS" patch svc "$CORE_SVC" -p \
  '{"spec":{"type":"NodePort","ports":[{"port":9443,"nodePort":30944}]}}'

# 10. exit criteria checks
kubectl get crd agentreleases.agents.weftplane.io >/dev/null 2>&1 \
  || die "agentreleases.agents.weftplane.io CRD missing"
kubectl -n "$NS" get svc weftplane-oci -o name >/dev/null 2>&1 \
  || die "svc/weftplane-oci missing"

# 11. summary
PODS="$(kubectl -n "$NS" get pods -o wide 2>/dev/null || true)"
CRD_STATE="$(kubectl get crd agentreleases.agents.weftplane.io -o jsonpath='{.status.conditions[?(@.type=="Established")].status}' 2>/dev/null || echo unknown)"

cat <<EOF

Weftplane T0 dev environment is up.

Pods in namespace $NS:
$PODS

Component        Endpoint (port-forward, then curl)
---------------  --------------------------------------------------------------
core             kubectl -n $NS port-forward svc/weftplane-core 18080:8081
                 curl localhost:18080/healthz  (also /readyz)
registry         kubectl -n $NS port-forward svc/weftplane-registry 18081:8080
                 curl localhost:18081/healthz  (also /readyz)
operator         kubectl -n $NS port-forward svc/weftplane-operator-metrics 18082:8080
                 (metrics; healthz/readyz on the pod at :8081)
oci registry     kubectl -n $NS port-forward svc/weftplane-oci 5000:5000
                 curl localhost:5000/v2/_catalog
postgres         kubectl -n $NS port-forward svc/postgres-dev 5432:5432
clickhouse       kubectl -n $NS port-forward svc/clickhouse-dev 8123:8123 9000:9000

agentreleases.agents.weftplane.io CRD established: $CRD_STATE

First-run admin (bootstrap token: single-use, 24h):
  kubectl -n $NS get secret weftplane-core-bootstrap \
    -o jsonpath='{.data.token}' | base64 -d
  wftctl login --bootstrap-token
  Login auto-executes the setup checklist with the token's session:
  workspace 'default', project 'default' in it, and the admin role bound
  to the bootstrap user (workspace:default scope).

Teardown: make local-down (from the weftplane/ repo)
EOF
