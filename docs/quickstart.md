# Quickstart

The ten-minute path from an empty cluster to a logged-in CLI, a registered
workload cluster, and a mapped Kubernetes identity. One Helm command installs
the whole platform, including an embedded PostgreSQL datastore, an embedded
OCI registry, and an Ingress. Replace the `<placeholders>` with your own
values.

For the full value surface, external databases, TLS, air-gap notes, and
day-2 operations, use [Installation](installation.md) and
[Administration](administration.md).

## Before you start

- Kubernetes 1.33–1.35 (1.36/1.37 validated, not claimed supported).
- Helm 3.8+ with OCI support.
- An ingress controller reachable from the cluster (nginx, ALB, istio, …),
  or plan to port-forward instead.
- A default StorageClass for the embedded datastores' PVCs.
- Anonymous access to `ghcr.io/weftplane`.
- `wftctl` 1.0.8 on your `PATH`, and
  `kubectl` pointed at the target cluster.

## 1. Install

```sh
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.5 -n weftplane-system --create-namespace
```

Helm runs the secret-bootstrap hook, applies the release, then runs the
DB-bootstrap and Gate-VWC caBundle hooks; it returns once all three Jobs
complete. No secrets are staged by hand. Do not add `--wait` — the
workloads mount DSN Secrets that the post-install hook creates, so Helm
would time out before that hook runs ([Installation §3](installation.md#3-one-command-install)).

## 2. Reach Core and the Console

```sh
kubectl -n weftplane-system get ingress
```

The default hosts are `console.weftplane.local`, `core.weftplane.local`, and
`gateway.weftplane.local`; the `registry.weftplane.local` route is off by
default because the Registry API is unauthenticated — enable it with
`--set ingress.services.registry.enabled=true`. Point those names at the
ingress `ADDRESS` in your `/etc/hosts`, then use
**http://console.weftplane.local** for the Console and
**http://core.weftplane.local** as Core's base URL.

No ingress address (or no controller)? Port-forward instead:

```sh
kubectl -n weftplane-system port-forward svc/weftplane-core 8081:8081
kubectl -n weftplane-system port-forward svc/weftplane-console 8080:80
```

Use **http://localhost:8081** as Core's base URL and open
**http://localhost:8080** for the Console.

The plain-HTTP hosts are the **local/demo** default. The bootstrap token
grants platform admin: for anything non-disposable, enable
`ingress.tls.enabled=true` or port-forward to `localhost` before redeeming,
and keep the token out of argv and shell history.

## 3. Log in with the CLI (recommended)

Core minted a single-use admin token on first start. It expires 24 hours
after minting:

```sh
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d
```

Point `wftctl` at Core, then redeem the token by piping it to stdin — never
as a command-line argument:

```sh
wftctl context set weftplane server=http://core.weftplane.local workspace=default

kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d | wftctl login --bootstrap-token
```

`login` runs the first-run checklist through Core REST — it creates (or
adopts) workspace `default`, project `default` in it, and grants the
session's own principal `admin` at `workspace:default` — then stores a
refreshable session in your OS keyring. Verify it:

```sh
wftctl whoami
```

If the token was already burned — it is single-use, so redeeming it in the
Console consumes it — re-mint a replacement through the GitOps path in
[Administration §6.1](administration.md#61-first-run-admin-bootstrap-token).

## 4. Console alternative (optional)

Instead of the CLI login, you can open the Console and redeem the same token
in the **Session pickup** form (choose **Sign in with bootstrap token**).

The token is **single-use**: the CLI login and the Console pickup are
alternatives, not steps to run one after the other. Redeeming it in the
Console burns it, so do not also run `wftctl login --bootstrap-token`.

With Core 1.0.6 and later, the Console pickup also provisions the default
workspace, project, and admin binding. On older Core it only opens a session,
and no workspace or project exists afterward — create them through the Core
REST API ([Configuration §1](configuration.md#1-workspaces-projects-and-roles))
or use the CLI path in step 3 instead.

## 5. Attach a workload cluster

The Agent runs in each workload cluster. Complete step 3 first: `wftctl`
needs the platform-admin session to register a cluster.

```sh
wftctl cluster register --name <cluster> --namespace <ns>
wftctl agent install --cluster <cluster> --namespace <ns>
```

`cluster register` creates the cluster record and a single-use `wfp_abt_`
agent-bootstrap token, and stages the token in the target namespace.
`agent install` installs the Agent chart with the hub endpoint, the platform
CA, the egress CIDRs, and the credential StorageClass; if the token was
already burned it rotates it and continues. If you install the chart directly
instead, `cluster.name` is required and `hub.endpoint` must be set when the
workload cluster does not run Core — the remaining values are auto-detected
— as shown in
[Installation §9](installation.md#9-cluster-registration-and-the-agent).

Before agent CRs are admitted, map the Kubernetes principal Gate will see to
an active Core user:

```sh
wftctl cluster map-identity --cluster <cluster> \
  --principal <k8s-principal> --user-id <user-uuid>
```

`--user-id` takes the Core user UUID from `wftctl whoami` → `principal.id`,
not a username.

This maps a Kubernetes principal to a **Core user**, not to a platform role.
An unmapped write is denied at admission with
`gate.baseline.identity-mapped`. The manual Postgres fallback (for installs
without the CLI) is in
[Installation §8](installation.md#map-kubernetes-identities-required-before-agent-crs-are-admitted).

## 6. Smoke checks

```sh
kubectl -n weftplane-system get pods            # all Running/Ready
kubectl -n weftplane-system get jobs            # empty on success; a failed hook Job remains
kubectl -n weftplane-system get svc             # ClusterIP only — no NodePorts
kubectl -n weftplane-system get ingress         # console/core/gateway (+studio when enabled)
kubectl get crds | grep -c agents.weftplane.io  # 9

wftctl whoami                                   # your Core principal
wftctl cluster list                             # the registered cluster flips to connected
```

```sh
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
releases require a Registry publish record — publish through Core's publish
orchestration (or the aligned Studio/`wftctl` flow) before expecting
`PolicyCompliant`.

## 7. Clean up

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
- [Identity, SSO, and access](identity.md) — enable OIDC SSO and onboard a
  team with role bindings.
- [Troubleshooting](troubleshooting.md) — every known failure mode.
