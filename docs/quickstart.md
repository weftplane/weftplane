# Quickstart

The ten-minute path from an empty cluster to a logged-in CLI, a registered
workload cluster, and a mapped Kubernetes identity. The umbrella chart's
defaults are fail-closed: a plain `helm install` with no values file fails the
render with an error naming the missing NetworkPolicy CIDR keys. This
walkthrough starts from the production example
(`chart/weftplane/examples/values-production.yaml`), replaces its RFC 5737
documentation placeholder CIDRs with your cluster's real values, and turns off
the production-only features (Ingress, Studio, Console SSO, Lens telemetry) for
a local port-forward install.

For the full value surface, external databases, TLS, air-gap notes, and
day-2 operations, use [Installation](installation.md) and
[Administration](administration.md).

## Before you start

- Kubernetes 1.33–1.35 (1.36/1.37 validated, not claimed supported).
- Helm 3.8+ with OCI support (Helm 4 recommended).
- A default StorageClass for the embedded datastores' PVCs.
- Exposure is off for this walkthrough (port-forward is used), so no ingress
  controller is required. For shared/production access enable Ingress or Istio
  with TLS and explicit controller sources — see
  [Installation §7](installation.md#7-exposure-ingress-and-istio) and the
  production example.
- Anonymous access to `ghcr.io/weftplane`.
- `wftctl` 1.0.9 on your `PATH`, and
  `kubectl` pointed at the target cluster.

## 1. Install

Copy the production example and replace every placeholder CIDR
(`192.0.2.0/24` node/pod, `198.51.100.0/24` kube-apiserver Service VIP /
controller, `203.0.113.0/24` external IdP/provider) with your cluster's real
ranges. The two CIDRs the default component set needs are your node/pod CIDR
and your kube-apiserver Service VIP CIDR; the example already wires them into
gate, operator, gateway, fleet, core, and Studio.

```sh
cp chart/weftplane/examples/values-production.yaml my-values.yaml
# edit my-values.yaml: replace the placeholders (192.0.2.0/24, 198.51.100.0/24,
# 203.0.113.0/24, hostnames, Secret names), then install. The --set flags below
# keep the local walkthrough to port-forward + bootstrap-token login.
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.6 -n weftplane-system --create-namespace \
  -f my-values.yaml \
  --set ingress.enabled=false \
  --set studio.enabled=false \
  --set gateway.agentTls.secretName= \
  --set console.console.url=http://localhost:8080 \
  --set core.config.idpIssuer= \
  --set console.idp.authorizeUrl= \
  --set console.idp.tokenUrl= \
  --set lens.telemetry.otlp.enabled=false \
  --set lens.telemetry.query.enabled=false
```

To verify the published example itself renders (placeholder CIDRs are valid
RFC 5737 ranges and the example uses no catch-alls):

```sh
helm template weftplane chart/weftplane -n weftplane-system \
  -f chart/weftplane/examples/values-production.yaml >/dev/null
```

A plain `helm install`/`helm template` with no values file is expected to fail
with an actionable error naming the missing CIDR keys (`gate.networkPolicy.allowEgressCIDRs`,
`gate.networkPolicy.apiserverIngressCIDRs`,
`operator.networkPolicy.allowEgressCIDRs`,
`operator.networkPolicy.apiserverIngressCIDRs`,
`gateway.networkPolicy.apiServerCIDR`/`apiserverPodCIDRs`,
`fleet.networkPolicy.allowEgressCIDRs`); catch-all (`/0`) CIDRs require the
matching component allowAny flag (see [Installation §3](installation.md#3-one-command-install)).

Helm runs the secret-bootstrap hook, applies the release, then runs the
DB-bootstrap hook; it returns once both hook Jobs complete. Gate self-manages
its webhook cert/9444/caBundle, and the Lens chart renders
`lens-ingest-token` — there is no Gate-VWC caBundle hook. No secrets are
staged by hand. Do not add `--wait` — the workloads mount DSN Secrets that
the post-install hook creates, so Helm would time out before that hook runs
([Installation §3](installation.md#3-one-command-install)).

## 2. Reach Core and the Console

Exposure is off for this walkthrough (`ingress.enabled=false`), so port-forward:

```sh
kubectl -n weftplane-system port-forward svc/weftplane-core 8081:8081
kubectl -n weftplane-system port-forward svc/weftplane-console 8080:80
```

Use **http://localhost:8081** as Core's base URL and open
**http://localhost:8080** for the Console.

If you enable exposure (`ingress.enabled=true` with TLS and explicit
controller sources — see [Installation §7](installation.md#7-exposure-ingress-and-istio)),
the hosts are `console.<domain>`, `core.<domain>`, and `gateway.<domain>`
(default domain `weftplane.local`); the `registry.<domain>` route is off by
default because the Registry API is unauthenticated. With
`ingress.className=istio` the chart renders VirtualService + DestinationRule
instead of Ingress. Use HTTPS origins in that case.

The bootstrap token grants platform admin: for anything non-disposable,
enable TLS or port-forward to `localhost` before redeeming, and keep the
token out of argv and shell history.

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
wftctl context set weftplane server=http://localhost:8081 workspace=default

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

Console session pickup is **disabled by default** (secure default). To use it
in this local walkthrough, opt in explicitly:

```sh
helm upgrade weftplane oci://ghcr.io/weftplane/weftplane --version 1.2.6 \
  -n weftplane-system -f my-values.yaml \
  --reuse-values --set console.pickupDisabled="0"
```

Then open the Console and redeem the same token in the **Session pickup**
form (choose **Sign in with bootstrap token**). Alternatively configure the
`idp` block for OIDC login ([Identity](identity.md)).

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
kubectl -n weftplane-system get networkpolicy   # component + default-deny datastore policies
# Only when ingress.enabled=true:
kubectl -n weftplane-system get ingress         # console/core/gateway (+studio when enabled)
kubectl -n weftplane-system get virtualservice,destinationrule  # className=istio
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
