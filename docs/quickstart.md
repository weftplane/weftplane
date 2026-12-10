# Quickstart

The ten-minute path from an empty cluster to a logged-in Console and a
mapped Kubernetes identity. One Helm command installs the whole platform,
including an embedded PostgreSQL datastore, an embedded OCI registry, and
an Ingress. Replace the `<placeholders>` with your own values.

For the full value surface, external databases, TLS, air-gap notes, and
day-2 operations, use [Installation](installation.md) and
[Administration](administration.md).

## Before you start

- Kubernetes 1.33–1.35 (1.36/1.37 validated).
- Helm 3.8+ with OCI support.
- An ingress controller reachable from the cluster (nginx, ALB, istio, …),
  or plan to port-forward the Console instead.
- A default StorageClass for the embedded datastores' PVCs.
- Anonymous access to `ghcr.io/weftplane`.
- `kubectl` pointed at the target cluster.

## 1. Install

```sh
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.1.0 -n weftplane-system --create-namespace
```

Helm runs the secret-bootstrap hook, applies the release, then runs the
DB-bootstrap and Gate-VWC caBundle hooks; it returns once all three Jobs
complete. No secrets are staged by hand. Do not add `--wait` — the
workloads mount DSN Secrets that the post-install hook creates, so Helm
would time out before that hook runs ([Installation §3](installation.md#3-one-command-install)).

## 2. Reach the Console

```sh
kubectl -n weftplane-system get ingress
```

The default host is `console.weftplane.local` (the other default hosts are
`core.weftplane.local` and `gateway.weftplane.local`; the
`registry.weftplane.local` route is off by default because the Registry API
is unauthenticated — enable it with
`--set ingress.services.registry.enabled=true`). Point that name at the
ingress `ADDRESS` in your `/etc/hosts`, then open
**http://console.weftplane.local**.

No ingress address (or no controller)? Port-forward the Console instead:

```sh
kubectl -n weftplane-system port-forward svc/weftplane-console 8080:80
```

and open **http://localhost:8080**. Use that base URL in the next step.

## 3. Pick up the bootstrap token

Core minted a single-use admin token on first start:

```sh
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d
```

Paste it into the Console's **Session pickup** form and choose **Sign in
with bootstrap token**. The same pickup is available over the API — this
form also returns your user id for the next step:

```sh
# Read the token into a 0600 file and build the request body from it, so the
# token never appears in argv or shell history:
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d > boot-token.txt
chmod 600 boot-token.txt
python3 -c 'import json,sys;print(json.dumps({"kind":"bootstrap","token":open(sys.argv[1]).read().strip()}))' boot-token.txt > pickup.json
curl -s -X POST http://console.weftplane.local/auth/session/pickup \
  -H 'Content-Type: application/json' -H 'x-weftplane-console: 1' \
  --data @pickup.json
rm -f boot-token.txt pickup.json
# {"accessToken":"…","expiresAt":"…","principal":{"type":"user","id":"<user-uuid>",…}}
```

The token is **single-use**: use either the Console form or the API call,
not both. (With port-forward, replace the host with
`http://localhost:8080`.) The bootstrap identity holds the platform `admin`
role.

This `http://console.weftplane.local` path is the **local/demo** default
(plain-HTTP ingress). The token grants platform admin: for anything
non-disposable, enable `ingress.tls.enabled=true` or port-forward the Console
to `localhost` before redeeming, and keep the token out of argv as above.

## 4. Map the first Kubernetes identity

Gate resolves admission identities through Core's
`iam.k8s_identity_mappings`; an unmapped write is denied with
`gate.baseline.identity-mapped`. v1.0.x has no REST or CLI endpoint for
mappings, so insert the row in Postgres. `principal_id` must be an active
Core **user** (an `iam.users` row), not a service account.

```sh
# Your kubectl principal — the string Gate will resolve.
K8S_PRINCIPAL=$(kubectl auth whoami -o jsonpath='{.status.userInfo.username}')

# The admin user id, if you did not keep it from the pickup response.
USER_ID=$(kubectl -n weftplane-system exec statefulset/weftplane-postgres -- \
  psql -U postgres -d weftplane -Atc \
  "select id from iam.users where subject = 'bootstrap-admin';")

kubectl -n weftplane-system exec statefulset/weftplane-postgres -- \
  psql -U postgres -d weftplane -c \
  "insert into iam.k8s_identity_mappings (cluster_name,k8s_principal,principal_id,created_by) values ('<cluster-name>','$K8S_PRINCIPAL','$USER_ID','$USER_ID') on conflict (cluster_name,k8s_principal) do update set principal_id=excluded.principal_id;"
```

This direct write bypasses Core's audit trail, and
`on conflict … do update` reassigns silently. Do not map a broad principal
unless intended; prefer a dedicated service account per automation
identity. The full cautions (NULL deny rows, quoting, cross-cluster
ambiguity) are in [Installation §9](installation.md#map-kubernetes-identities-required-before-agent-crs-are-admitted)
and [Troubleshooting](troubleshooting.md#admission-denied-gatebaselineidentity-mapped).

## 5. Smoke checks

```sh
kubectl -n weftplane-system get pods            # all Running/Ready
kubectl -n weftplane-system get jobs            # empty on success; a failed hook Job remains
kubectl -n weftplane-system get svc             # ClusterIP only — no NodePorts
kubectl -n weftplane-system get ingress         # console/core/gateway (+studio when enabled)
kubectl get crds | grep -c agents.weftplane.io  # 9

kubectl -n weftplane-system port-forward svc/weftplane-core 8081:8081 &
curl -s localhost:8081/healthz                  # ok
curl -s localhost:8081/readyz                   # checks.policyEnforced=true
```

`policyEnforced` comes from Core's Gate probe (startup, then every five
minutes). If it reads `false` while Gate is healthy, wait for the next
probe or restart the Core pod.

To prove the control loop end-to-end, load the demo allow pack
([Configuration §4.1](configuration.md#41-policy-packs)) and apply a
pinless-inline `AgentDefinition`; Gate stamps `PolicyCompliant=True` on its
status. The exact manifest and expected denial messages are in
[Installation §10](installation.md#10-smoke-checks). Artifact-bearing
releases cannot reach `PolicyCompliant` on v1.0.x — publish orchestration
is not implemented.

## 6. Clean up

```sh
helm uninstall weftplane -n weftplane-system

# The StatefulSet's data PVC is not Helm-managed and survives uninstall.
kubectl -n weftplane-system get pvc

# Deleting the namespace removes the remaining namespaced resources,
# including the datastore PVCs — this destroys the platform data.
kubectl delete namespace weftplane-system

# CRDs are cluster-scoped and survive Helm uninstall. Delete them only for
# a full teardown; doing so deletes every agents.weftplane.io object.
kubectl get crd | grep agents.weftplane.io
```

## Where to go next

- [Installation](installation.md) — prerequisites, exposure, external
  database, studio, upgrades, air-gap.
- [Configuration](configuration.md) — workspaces and roles, agent runtimes,
  telemetry, and policy.
- [Administration](administration.md) — the deep reference and day-2
  operations.
- [Troubleshooting](troubleshooting.md) — every known failure mode.
