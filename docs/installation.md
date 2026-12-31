# Installation

This page is the canonical install manual for bringing Weftplane onto your
own Kubernetes cluster. The supported path is a **single umbrella chart**
that installs the whole platform — core, gate, gateway, lens, registry,
console, fleet, operator, an embedded PostgreSQL datastore, an embedded OCI
registry (rendered by the Registry chart), and optional exposure — with one
command. Exposure (Kubernetes Ingress or Istio VirtualService/DestinationRule)
is off by default and fail-closed; the chart's `values.yaml` is thin
umbrella wiring and cluster-specific production leaves are shown in
`chart/weftplane/examples/values-production.yaml`. The compressed happy path
is [Quickstart](quickstart.md); day-1 configuration is
[Configuration](configuration.md); day-2 operation and the deep value
reference are [Administration](administration.md).

## 1. Prerequisites

- **Kubernetes 1.33–1.35** — the supported N-2 window. Kubernetes 1.36 and
  1.37 have been validated but are not claimed as supported. The charts
  declare no `kubeVersion` constraint, so Helm will not stop you elsewhere.
- **Helm 3.8+** (OCI registry support).
- **An ingress controller reachable from the cluster (optional)** — nginx, an
  AWS ALB, istio, or another implementation. Exposure is **off by default**
  (`ingress.enabled=false`); to enable Kubernetes Ingress or Istio exposure
  set TLS (`ingress.tls.enabled` + `secretName`, or cert-manager), an explicit
  controller allowlist (`ingress.networkPolicy.allowController=true` plus
  `controllerNamespace` and/or `controllerCIDR`), and (for Gateway exposure)
  `gateway.agentTls.secretName` unless `ingress.allowPlaintext=true`. With
  `ingress.className=istio`, TLS-terminating backends (Studio, TLS Gateway,
  TLS Registry) verify against `ingress.istio.caCertificates`, which must
  already be a CA file mounted in the ingressgateway pod (e.g. Secret
  `istio-ingressgateway-ca-certs` at
  `/etc/istio/ingressgateway-ca-certs/ca.crt`); the chart cannot create or
  mount it, and installations without a TLS-terminating backend do not need
  it. With no controller, leave exposure off and port-forward the Services
  instead ([§7](#7-exposure-ingress-and-istio)).
- **Cluster-specific NetworkPolicy CIDRs** — the umbrella defaults are
  fail-closed and a plain `helm install`/`helm template` with no values file
  **fails by design** with an actionable error naming the missing CIDR keys.
  Start from
  [`chart/weftplane/examples/values-production.yaml`](https://github.com/weftplane/weftplane/blob/main/chart/weftplane/examples/values-production.yaml)
  and replace every RFC 5737 placeholder (`192.0.2.0/24` node/pod CIDR,
  `198.51.100.0/24` kube-apiserver Service VIP / controller-LB CIDR,
  `203.0.113.0/24` external IdP/provider CIDR). Catch-all (`/0`) CIDRs are
  rejected unless the owning component's explicit boolean allowAny flag is
  true.
- **A StorageClass** for the two embedded datastore PVCs (Postgres 8Gi, OCI
  registry 10Gi). The cluster default class is used unless you set
  `postgresql.persistence.storageClassName` /
  `registry.embedded.persistence.storageClassName`.
- **Anonymous access to `ghcr.io/weftplane`** — charts and images are public.
  Log Helm in only for private mirrors.
- **An OIDC issuer** (recommended, not required). Without one, bootstrap-token
  and API-token auth still work; browser SSO is disabled. To enable Console SSO
  and `wftctl login` against your IdP, see
  [Identity, SSO, and access](identity.md).
- **`wftctl` 1.0.9** — the CLI release matching this chart (it ships the
  `context`, `login --bootstrap-token`, `cluster`, `agent`, `iam`, and
  `render` verbs) — and **`cosign`** for artifact/publish flows. The install
  itself needs neither.
  `wftctl` ships as release assets on the
  [weftplane-cli releases page](https://github.com/weftplane/weftplane-cli/releases);
  `wftctl version` must print a release number (a `dev` build is not a
  release).

### 1.1 Component versions (current release set)

The umbrella chart **1.2.6** targets the following released components.
Components version independently; this table is the single source of truth
for the current version set (README and other pages link here). No component
chart is vendored in the umbrella source; all nine are OCI dependencies.
`Chart.lock` pins the dependency chart versions and the OCI provenance digests
of the chart artifacts. Container image digests are pinned separately: hook
images, `postgresql.image.digest`, and the Registry chart default (embedded
`registry:2.8.3`) carry digest pins; component `image.digest` defaults to
`""` (tag-pinned) and is set in your own values. The
The umbrella 1.2.6 release set pins the component versions above.

| Component | Chart | Image | Default exposure |
|---|---|---|---|
| `core` | `weftplane-core` 1.0.11 | `weftplane-core:v1.0.11` | `core.<domain>` → 8081 when exposure is enabled |
| `gate` | `weftplane-gate` 1.0.8 | `weftplane-gate:v1.0.8` | internal only (API 9443, webhook 9444) |
| `gateway` | `weftplane-gateway` 1.0.3 | `weftplane-gateway:v1.0.3` | `gateway.<domain>` → 8443 when exposure is enabled |
| `lens` | `weftplane-lens` 1.0.3 | `weftplane-lens:v1.0.3` | internal only |
| `registry` | `weftplane-registry` 1.0.4 | `weftplane-registry:v1.0.4` | internal by default; `registry.<domain>` → 8080 when its Ingress/VirtualService is enabled |
| `console` | `weftplane-console` 1.0.10 | `console:v1.0.10` | `console.<domain>` → 80 when exposure is enabled |
| `fleet` | `weftplane-fleet` 1.0.6 | `weftplane-fleet:v1.0.6` | internal only (9443) |
| `operator` | `weftplane-operator` 1.0.6 | `weftplane-operator:v1.0.6` | internal only (webhook 9443) |
| `studio` | `weftplane-studio` 1.0.4 (OCI dependency) | `weftplane-studio:v1.0.4` | `studio.<domain>` → 9447 when enabled and exposed, **disabled by default** |
| `agent` | `weftplane-agent` 1.0.6 | `weftplane-agent:v1.0.6` | per workload cluster, not part of the umbrella |

The umbrella also installs two datastores and the bootstrap hook images:
digest-pinned `postgres:17.6-alpine` and `alpine/k8s:1.31.4`,
`alpine/openssl:3.5.10`, and digest-pinned `registry:2.8.3` (from the
Registry chart's `registry.embedded` template). All component images are
published multi-arch (`linux/amd64` + `linux/arm64`). Studio's chart 1.0.4 is
pulled as an OCI dependency from `oci://ghcr.io/weftplane` (no vendored source
copy), uses `appVersion: 1.0.4`, and defaults to
`weftplane-studio:v1.0.4`. Studio 1.0.4 requires Core v1.0.10+.

### 1.2 Tag semantics — read this first

Charts and images share the GHCR org but use **different tag spaces**:

- **Charts use bare semver:** `--version 1.2.6` for the umbrella,
  `--version 1.0.11` for core, and so on. Chart package names are the full
  repository names (`weftplane-core`, `weftplane-registry`, …), except the
  umbrella itself, which is `weftplane`.
- **Images use a `v`-tag:** `ghcr.io/weftplane/weftplane-core:v1.0.11`.
  Never pull an image at a bare `1.0.11` — that tag belongs to the chart.
- Two special cases: the Console **image** package is bare `console`
  (`ghcr.io/weftplane/console:v1.0.10`); the Studio chart derives its default
  image tag from `appVersion` — the published chart 1.0.4
  (`appVersion: 1.0.4`) uses `weftplane-studio:v1.0.4`.

## 2. Datastore provisioning

The umbrella provisions both datastores for you. You do not pre-create a
database, roles, schemas, extensions, or DSN Secrets on the default path.

### 2.1 Embedded PostgreSQL (default)

| Property | Default |
|---|---|
| Workload | StatefulSet + Service `weftplane-postgres` |
| Address | `weftplane-postgres:5432` |
| Image | `postgres:17.6-alpine`, pinned by `postgresql.image.digest` (multi-arch index) |
| Database | `weftplane` (`POSTGRES_DB`) |
| Admin user | `postgres` (`POSTGRES_USER`) |
| Admin password | generated into Secret `weftplane-postgres-auth`, key `postgres-password` |
| Storage | PVC 8Gi, cluster default StorageClass, `PGDATA` in a subdirectory |

Override the datastore with `postgresql.enabled`, `postgresql.image.*`
(including `digest`), `postgresql.persistence.size` / `.storageClassName`,
or `postgresql.auth.existingSecret` (a Secret with the same
`postgres-password` key). Setting `postgresql.persistence.enabled=false`
uses an `emptyDir` — a dev posture, wiped on pod restart. The embedded
Postgres is covered by a default-deny NetworkPolicy (ingress TCP 5432 only
from enabled component pods and the DB-bootstrap hook pod; egress DNS only).

The **`weftplane-db-bootstrap`** hook Job (post-install and post-upgrade)
waits for `pg_isready` (`bootstrap.databaseBootstrap.timeoutSeconds`,
default 600), then creates, idempotently:

- database `weftplane` (if absent);
- login roles `wp_core`, `wp_gate`, `wp_gateway`, `wp_lens`, `wp_registry`,
  `wp_studio` (`wp_studio` also holds `CREATEROLE`), plus the NOLOGIN roles
  `studio` (Studio) and `lens_writer`/`lens_reader` (Lens);
- schemas `iam` and `events` (owned by `wp_core`), `gate`, `gateway`,
  `lens`, `registry`, `studio`, with ownership enforced;
- `CONNECT, CREATE` on the database for each `wp_*` role and `USAGE, CREATE`
  on its own schema;
- extensions `citext` and `pg_trgm` (installed as the admin);
- the Registry's vendored migrations `001_registry_schema.sql` and
  `002_idempotency.sql`, applied as `wp_registry`;
- the per-component DSN Secrets (only when absent): `weftplane-core-db`
  (`url`), `gate-db` (`url`), `lens-db` (`dsn`), `registry-db` (`dsn`),
  `studio-db` (`url`), and `gateway-db-creds` (`username` = `wp_gateway`,
  `password`).

DSNs use the short in-cluster host `weftplane-postgres:5432` with
`sslmode=disable`. The hook reuses the passwords already present in
existing DSN Secrets, so upgrades never break a running database.

### 2.2 Embedded OCI registry (default)

| Property | Default |
|---|---|
| Workload | Deployment + Service `weftplane-oci` (rendered by the Registry chart from `registry.embedded.*`, not an umbrella template) |
| Address | `weftplane-oci:5000` |
| Image | `registry:2.8.3`, digest-pinned by the Registry chart |
| Storage | PVC `weftplane-oci` 10Gi (`registry.embedded.persistence.size` / `.storageClassName`) |
| Registry backend | `kind=distribution`, `url=http://weftplane-oci:5000`, anonymous |

The umbrella sets `registry.embedded.enabled=true` and
`registry.backend.url=http://weftplane-oci:5000`, and renders a default-deny
NetworkPolicy (`<release>-oci-networkpolicy`) admitting TCP 5000 only from the
Registry, Gate, and Operator pods (egress DNS only). The Registry chart also
renders its own `weftplane-registry-oci-networkpolicy` when embedded and
`registry.networkPolicy.enabled` are true (registry pod plus
`registry.networkPolicy.ociIngressPeers` on TCP 5000; DNS-only egress); the
two policies are additive. This is the Registry component's blob/catalog
backend, not a mirror of GHCR. To use an external OCI
registry instead:

```sh
--set registry.embedded.enabled=false \
--set registry.backend.url=https://your-registry.example.com \
--set registry.backend.existingSecret=registry-backend
```

The credentials Secret carries keys `backend-username` and
`backend-password`. Protect a self-hosted `distribution` backend with
**bcrypt** htpasswd (`apr1` hashes silently fail auth), and mirror the same
credentials into `registry.backend.existingSecret`.

**Adoption on upgrade:** older releases rendered `weftplane-oci`
(Service/Deployment/PVC) from the umbrella's deleted `oci-registry.yaml`. When
the release name and namespace are unchanged, those objects are already
Helm-owned by the same release, so the Registry subchart takes over the same
names with no conflict; the PVC now carries `helm.sh/resource-policy: keep`
and survives uninstall. A different release name/namespace requires
adopting/annotating the objects (`app.kubernetes.io/managed-by: Helm`,
`meta.helm.sh/release-name` / `meta.helm.sh/release-namespace`, or Helm 4
`--take-ownership`) first; never delete the PVC (it destroys blobs).

### 2.3 External PostgreSQL

To use a managed Postgres instead of the embedded StatefulSet, disable it
and point the bootstrap hook at the external admin:

```sh
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.6 -n weftplane-system --create-namespace \
  -f my-values.yaml \
  --set postgresql.enabled=false \
  --set externalDatabase.enabled=true \
  --set externalDatabase.host=my-db.example.com \
  --set externalDatabase.adminSecret=my-db-admin \
  --set gateway.postgres.host=my-db.example.com
```

`my-values.yaml` is your copy of the production example with every placeholder
CIDR replaced (the example already supplies the required NetworkPolicy CIDRs).
Passing no values file fails the render by design.

- `externalDatabase.adminSecret` must hold the admin username/password under
  keys `adminUsernameKey` / `adminPasswordKey` (defaults `username` and
  `password`). The admin must be a **superuser**, or hold `CREATEDB` (the hook
  creates the database when absent) plus `CREATEROLE` (for the `wp_*` roles);
  owning an already-existing database needs only `CREATEROLE`.
- The Gateway chart composes its own DSN from host/port/database and the
  `gateway-db-creds` Secret, so set `gateway.postgres.host` too. If the
  database lives in a namespace the Gateway's NetworkPolicy must reach, set
  `gateway.postgres.networkNamespace`.
- The hook still writes the per-component DSN Secrets, using the external
  host with `sslmode` from `externalDatabase.sslmode` (default `require`).
  Set it to `disable` only for a plaintext database; for `verify-full` (or
  any DSN the hook cannot build), pre-create those DSN Secrets — existing
  Secrets are never overwritten.

The [Appendix: Datastore and backend reference](appendix-datastore.md)
covers the embedded default, external/managed PostgreSQL (including TLS
DSNs, [§2.3](appendix-datastore.md#23-tls-dsns)), and external OCI
backends. Tested self-hosted reference manifests are in
[§4.1 PostgreSQL](appendix-datastore.md#41-postgresql-16-tls-self-hosted)
and [§4.2 OCI backend](appendix-datastore.md#42-oci-distribution-backend-bcrypt-htpasswd).

## 3. One-command install

The umbrella's `values.yaml` is fail-closed: a plain `helm install` or
`helm template` with no values file **fails by design** with an actionable
error naming the missing NetworkPolicy CIDR keys. Required keys when a
component is enabled:

- Gate: `gate.networkPolicy.allowEgressCIDRs` (or `egressAllowAny=true`), and
  while `gate.webhook.enabled` (default true),
  `gate.networkPolicy.apiserverIngressCIDRs` (or
  `apiserverIngressAllowAny=true`);
- Operator: `operator.networkPolicy.allowEgressCIDRs` (or
  `allowAnyEgress=true`), and while `operator.webhook.enabled` (default true),
  `operator.networkPolicy.apiserverIngressCIDRs` (or
  `allowAnyApiserverIngress=true`);
- Gateway: `gateway.networkPolicy.apiServerCIDR` and/or `apiserverPodCIDRs`
  (`apiserverAllowAny` only permits catch-all entries and does not satisfy
  this requirement);
- Fleet: `fleet.networkPolicy.allowEgressCIDRs` (or `allowAnyEgress=true`);
- Core: `core.networkPolicy.egress.allowedCIDRs` or `allowedPeers` (or
  `egress.allowAny=true`);
- Studio (when `studio.enabled=true`): `studio.networkPolicy.databaseCIDR` or
  `databaseCIDRs`, and `probeCIDR`;
- Console SSO: `console.networkPolicy.idpNamespace` or `idpCIDR` (or
  `idpAllowAny=true`) when `console.idp.authorizeUrl` is set;
- Ingress: TLS, `ingress.networkPolicy.allowController=true`, and
  `controllerNamespace` and/or `controllerCIDR`.

A catch-all CIDR (any `<addr>/0`, IPv4 or IPv6) is rejected unless the owning
component's explicit boolean opt-in is `true`:
`gate.networkPolicy.apiserverIngressAllowAny` / `opsIngressAllowAny` /
`egressAllowAny`, `operator.networkPolicy.allowAnyApiserverIngress` /
`allowAnyEgress`, `gateway.providerEgressAllowAny` /
`networkPolicy.apiserverAllowAny`, `core.networkPolicy.egress.allowAny`,
`fleet.networkPolicy.allowAnyEgress`, `console.networkPolicy.idpAllowAny`, and
`studio.networkPolicy.databaseAllowAny` / `probeAllowAny`. The opt-in must be a
real YAML boolean, not the string `"true"`.

Copy
[`chart/weftplane/examples/values-production.yaml`](https://github.com/weftplane/weftplane/blob/main/chart/weftplane/examples/values-production.yaml),
replace every RFC 5737 documentation placeholder CIDR (`192.0.2.0/24` node/pod
CIDR, `198.51.100.0/24` kube-apiserver Service VIP and controller/LB CIDR,
`203.0.113.0/24` external IdP/provider CIDRs) plus hostnames, Secret names, and
storage class with your cluster's real values, and install with that file:

```sh
cp chart/weftplane/examples/values-production.yaml my-values.yaml
# edit my-values.yaml: replace every placeholder CIDR, hostname, and Secret name
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.6 -n weftplane-system --create-namespace \
  -f my-values.yaml
```

Verify the published example renders (placeholder CIDRs are valid RFC 5737
ranges and the example uses no catch-alls):

```sh
helm template weftplane chart/weftplane -n weftplane-system \
  -f chart/weftplane/examples/values-production.yaml >/dev/null
```

The release name is `weftplane` and the documented namespace is
`weftplane-system`. Helm runs the pre-install `weftplane-secret-bootstrap`
hook, applies the release, then runs the post-install `weftplane-db-bootstrap`
hook (database contract and DSN Secrets); `helm install` returns once the hook
Jobs complete. Gate chart 1.0.8 self-manages its webhook serving cert
(`weftplane-gate-webhook-cert`) and renders a non-empty `caBundle` into its
ValidatingWebhookConfiguration on dedicated webhook port 9444 — there is no
`gate-vwc-cabundle` hook. Lens chart self-provisions `lens-ingest-token`
(reused across upgrades), so the hooks create no Lens tokens. Do **not** add
`--wait` to a first install: Helm would wait for the workloads before running
the post-install hooks, but the workloads mount DSN Secrets that `db-bootstrap`
creates, so `--wait` times out (`Progress deadline exceeded`) with the hooks
never running. On a slow link or a cold managed database, also raise Helm's
own timeout: the default `--timeout` is 5 minutes, which can expire before
the DB-bootstrap wait (`timeoutSeconds` 600 plus a 180-second
`activeDeadlineSeconds` margin). Pass `--timeout 15m` (at least
`timeoutSeconds + 180`). Hook resources use `hook-delete-policy:
hook-succeeded,before-hook-creation`, so a successful install leaves no hook
Job, ServiceAccount, Role or ConfigMap behind; a failed hook Job and its logs
are kept for diagnosis. Hook images are digest-pinned, run non-root (65534)
with read-only root filesystems, dropped capabilities, and `RuntimeDefault`
seccomp; Roles name-scope `get` and drop unused patch/delete verbs (create
cannot be name-scoped in Kubernetes RBAC). No secret material is stored in
`values.yaml` or rendered as a literal.

### 3.1 What gets installed

The component set below is what a values file that satisfies the required
NetworkPolicy keys installs; a plain default render stops at validation before
rendering these resources. The [production example](https://github.com/weftplane/weftplane/blob/main/chart/weftplane/examples/values-production.yaml)
enables Ingress, Studio, Console SSO, and Lens telemetry; disable them there
for a minimal install.

| Component | Default | Notes |
|---|---|---|
| `core` | on | API 8081, internal policy listener 9443 |
| `gate` | on | fail-closed admission + policy on 9443; webhook 9444 |
| `gateway` | on | agent data path 8443; internal mTLS 9443 |
| `lens` | on | ingest `lens-ingest:4318`; query API off by default |
| `registry` | on | 8080; backend = embedded `weftplane-oci` via `registry.embedded.*` |
| `console` | on | 80; secure defaults, bootstrap-token pickup disabled (`pickupDisabled="1"`) |
| `fleet` | on | relay 9443; signing key auto-generated |
| `operator` | on | nine `agents.weftplane.io` CRDs; admission webhook |
| `studio` | **off** | enable after the first-run admin and explicit NetworkPolicy CIDRs ([§6.9](#69-studio)) |
| `postgresql` (embedded) | on | digest-pinned `weftplane-postgres:5432`; default-deny NetworkPolicy |
| `registry.embedded` (embedded OCI) | on | `weftplane-oci:5000`, rendered by the Registry chart; default-deny NetworkPolicy; PVC `helm.sh/resource-policy: keep` |
| `ingress` | **off** | fail-closed; when enabled renders nginx/alb Ingress or Istio VirtualService + DestinationRule for console/core/gateway (+studio when enabled), registry only when its service is enabled |

Everything is `ClusterIP`. No NodePort is created by default. Lens, Gate,
Fleet, and the Operator are cluster-internal and get no Ingress.

The registry Ingress is **off by default** because the Registry API
(`weftplane-registry:8080`) is unauthenticated — enabling it publishes an
anonymous push/pull endpoint. Enable it with
`--set ingress.services.registry.enabled=true` when external agents must
push/pull, and restrict it with an allowlist annotation under
`ingress.services.registry.annotations` or a NetworkPolicy.

### 3.2 Verify the install

```sh
# Pods: everything Running/Ready. Successful hook Jobs are deleted on
# completion; a failed one remains for logs (kubectl logs job/<name>).
kubectl -n weftplane-system get pods
kubectl -n weftplane-system get jobs

# The DB contract and DSN Secrets exist.
kubectl -n weftplane-system get secret \
  weftplane-core-db gate-db gateway-db-creds lens-db registry-db
# studio-db appears only when studio.enabled=true

# All Services are ClusterIP (no NodePorts).
kubectl -n weftplane-system get svc

# Default-deny datastore policies exist.
kubectl -n weftplane-system get networkpolicy

# Only when exposure is enabled (ingress.enabled=true):
kubectl -n weftplane-system get ingress
kubectl -n weftplane-system get virtualservice,destinationrule  # className=istio

# Core is ready and reports policy enforcement.
kubectl -n weftplane-system port-forward svc/weftplane-core 8081:8081 &
curl -s localhost:8081/healthz          # ok
curl -s localhost:8081/readyz           # {"status":"ready","checks":{"policyEnforced":true,...}}
```

`policyEnforced` comes from Core's enforcement-presence probe: it runs at
startup and every five minutes. If it reads `false` while Gate is healthy,
wait for the next probe or restart the Core pod. The Gate webhook
configuration is rendered by the Gate chart (`webhook.enabled` defaults
true), and Core verifies it against the generated platform CA — no manual
webhook step.

### 3.3 Installing in a non-default namespace

Service URLs use short in-namespace DNS names, so the defaults work in any
namespace. Values that name a namespace — NetworkPolicy peers and the Gate
service account — default to `weftplane-system`. If you install elsewhere,
also set:

- `console.networkPolicy.coreNamespace`
- `fleet.networkPolicy.coreNamespace`
- `gate.gateServiceAccount` (`system:serviceaccount:<ns>:weftplane-gate`)
- `gateway.keysNamespace` (umbrella default `weftplane-system`)
- `gateway.lens.ingestNamespace`
- `gateway.postgres.networkNamespace`
- `gateway.networkPolicy.gateCoreEgressNamespaces`
- `gateway.networkPolicy.studioIngressNamespaces`
- `studio.networkPolicy.allowedPeerNamespaces`

If Core, Gateway, or Lens run outside the release namespace, also list those
namespaces in `studio.networkPolicy.platformNamespaces`.
`console.lens.egressNamespace` defaults to `""`, which falls back to the
release namespace; set it only if Lens runs elsewhere.

### 3.4 Disabling components

Every component has an `enabled` flag: `core.enabled`, `gate.enabled`,
`gateway.enabled`, `lens.enabled`, `registry.enabled`, `console.enabled`,
`fleet.enabled`, `operator.enabled`, `studio.enabled`, `postgresql.enabled`,
`registry.embedded.enabled`, `bootstrap.enabled`, `ingress.enabled`. Disable
with `--set <component>.enabled=false`; the per-component values in
[§6](#6-per-component-install) still apply to whatever remains enabled.

## 4. Generating key material

**You do not need to generate anything on the default path.** The
pre-install `weftplane-secret-bootstrap` hook generates the platform CA,
every serving and client certificate, the ES256 signing keys, and the Postgres
admin password, and creates each Secret only when it is absent. It no longer
generates Lens tokens (the Lens chart self-provisions `lens-ingest-token`),
and it creates no Gate VWC `caBundle` (the Gate chart self-manages its webhook
certificate).

To reuse a pre-provisioned CA, create a Secret holding `ca.crt` and
`ca.key` and point the hook at it:

```sh
kubectl -n weftplane-system create secret generic weftplane-platform-ca \
  --from-file=ca.crt=ca.crt --from-file=ca.key=ca.key
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.6 -n weftplane-system --create-namespace \
  -f my-values.yaml \
  --set bootstrap.secretBootstrap.platformCASecret=weftplane-platform-ca
```

`my-values.yaml` is your copy of the production example with every placeholder
CIDR replaced; the umbrella fails render without the required NetworkPolicy
CIDR values ([§3](#3-one-command-install)).

The hook then signs the leaf certificates with your CA; the CA Secret
itself is never overwritten. The CA is EC P-256 (the hook's own generation
uses `prime256v1`); any CA key/cert pair that OpenSSL can load works.

If you need to mint material by hand (for a fully BYO secret set, or to
rotate a single certificate), the two conventions that matter are:

- **Client leaf CNs are pinned byte-exactly:** `sa/gate` (Gate dials Core),
  `sa/gateway` (Gateway dials Gate), `sa/core` (Core dials Gate and Fleet).
  Escape the slash in `-subj`: `-subj "/CN=sa\/gate"`.
- **Signing keys are ES256, unencrypted SEC1 PEM.** The secret-bootstrap
  hook mints a random 16-hex-character `kid` (`openssl rand -hex 8`); it is
  **not** a public-key digest. A hand-minted key may use any stable `kid` —
  the pubkey-digest recipe below works as long as the `kid` file and the
  matching `CORE_VERIFY_PEM_<kid>` key agree:

```sh
openssl ecparam -name prime256v1 -genkey -noout -out signing.pem
openssl pkey -pubout -outform DER < signing.pem | openssl sha256 | awk '{print $NF}' | cut -c1-12 > kid.txt
```

Serving certificates need SANs for every name clients dial — the short
Service name, the `<name>.<namespace>.svc` and `.svc.cluster.local` forms,
and `localhost`/`127.0.0.1`. A leaf missing the name a client dials fails
verification; reissue it and replace the Secret.

## 5. Secrets to stage before install

**On the default path you stage no Secrets.** The bootstrap hooks create the
full set, and they never overwrite a Secret that already exists — so re-running
`helm upgrade` is idempotent and cannot rotate credentials out from under a
running database.

### 5.1 What the hooks create

| Secret | Keys | Created by | Consumed by |
|---|---|---|---|
| `weftplane-platform-ca` | `ca.crt`, `ca.key` | secret-bootstrap | trust anchor / CA reuse |
| `core-tls` | `tls.crt`, `tls.key`, `ca.crt` | secret-bootstrap | Core serving + client CA |
| `gate-serving-tls` | `tls.crt`, `tls.key`, `ca.crt` | secret-bootstrap | Gate API serving + client CA |
| `weftplane-gate-webhook-cert` | `tls.crt`, `tls.key`, `ca.crt` | Gate chart (self-managed, rendered) | Gate webhook listener 9444 + VWC `caBundle` |
| `gateway-internal-tls` | `tls.crt`, `tls.key` | secret-bootstrap | Gateway internal mTLS |
| `fleet-tls` | `tls.crt`, `tls.key`, `ca.crt` | secret-bootstrap | Fleet serving + client CA |
| `studio-tls` | `tls.crt`, `tls.key` | secret-bootstrap (only when studio enabled) | Studio serving |
| `gate-core-client` | `tls.crt`, `tls.key` | secret-bootstrap | Gate → Core (CN `sa/gate`) |
| `gateway-gate-client` | `tls.crt`, `tls.key` | secret-bootstrap | Gateway → Gate (CN `sa/gateway`) |
| `core-spoke-clients` | `CORE_GATE_CLIENT_CERT/KEY`, `CORE_GATE_CA`, `CORE_FLEET_CLIENT_CERT/KEY`, `CORE_FLEET_CA` | secret-bootstrap | Core → Gate/Fleet (CN `sa/core`) |
| `core-agent-ca` | `CORE_AGENT_CA_CERT`, `CORE_AGENT_CA_KEY` | secret-bootstrap | Core issues agent credentials |
| `core-client-ca` | `ca.crt` | secret-bootstrap | Gate verifies Core |
| `gateway-internal-client-ca` | `ca.crt` | secret-bootstrap | Gateway verifies internal clients |
| `gate-serving-ca` | `ca.crt` | secret-bootstrap | Gateway verifies Gate |
| `weftplane-core-signing` | `pem`, `kid` | secret-bootstrap | Core ES256 signer |
| `gateway-lease-keys` | `current.pem` | secret-bootstrap | Gateway run leases |
| `weftplane-fleet-signing-key` | `cosign.key` | secret-bootstrap | Fleet signing |
| `lens-ingest-token` | `token`, `otlp-bindings`, `query-tokens`, `cursor-key`, and `lens-query-token` (query only) | Lens chart (`lens.ingestToken.create: true`, lookup reuse) | Gateway usage ingest, OTLP senders, Console query |
| `weftplane-postgres-auth` | `postgres-password` | secret-bootstrap | embedded Postgres admin |
| `weftplane-core-db` | `url` | db-bootstrap | Core DSN |
| `gate-db` | `url` | db-bootstrap | Gate DSN |
| `gateway-db-creds` | `username`, `password` | db-bootstrap | Gateway DSN |
| `lens-db` | `dsn` | db-bootstrap | Lens DSN |
| `registry-db` | `dsn` | db-bootstrap | Registry DSN |
| `studio-db` | `url` | db-bootstrap (only when studio enabled) | Studio DSN |

`weftplane-core-bootstrap` (key `token`) is created by **Core itself** on
first start, not by a hook ([§8](#8-first-run-admin)).

**Upgrade/adoption note:** if an older umbrella bootstrap hook created
`lens-ingest-token`, adopt that Secret into Helm ownership/metadata before
upgrading so the Lens chart can manage it (labels
`app.kubernetes.io/managed-by: Helm`, annotations `meta.helm.sh/release-name`
and `meta.helm.sh/release-namespace`, or Helm 4 `--take-ownership`). The
Secret carries `token`, `otlp-bindings`, `query-tokens`, `cursor-key`, and
(where enabled) `lens-query-token`; never delete it: delete+recreate rotates
every token and breaks Gateway ingest, OTLP senders, and Console query.
The same adoption applies to the `weftplane-oci` Service/Deployment/PVC now
owned by the Registry chart (same release name/namespace: already
Helm-owned, no conflict; PVC keeps `helm.sh/resource-policy: keep`).

### 5.2 Bringing your own Secrets

To override any generated Secret, create it in the release namespace
before install (or before the upgrade that adds the component) with the
same name and keys. The hooks leave it untouched. This is the supported
GitOps path: a pre-staged Secret is the source of truth, and rotation is a
Secret update plus a rollout restart of the consumer.

Two token rules apply when you stage a bootstrap/admin token yourself:

1. The value **must start with `wfp_boot_`** — Core prefix-checks the raw
   submitted token before hashing.
2. Write it **without a trailing newline** (`printf '%s'`); Core 1.0.3+
   trims staged and submitted tokens, older releases hash raw.

After changing a Secret's **value**, restart the consumer Deployment — a
Secret value change is not a pod-spec change and Helm will not roll it
([Troubleshooting](troubleshooting.md#changed-a-secret-value-but-the-pod-still-uses-the-old-one)).

## 6. Per-component install

You do not install the components individually — the umbrella does it. This
section documents the values the umbrella passes to each component chart,
the defaults, and the overrides you are likely to need. Pass overrides with
`--set <component>.<key>=...` on `helm install`/`helm upgrade`, or in a
values file.

### 6.1 Registry

| Value | Umbrella default | Notes |
|---|---|---|
| `backend.kind` | `distribution` | Required when `registry.embedded.enabled=true` (render fails otherwise); `memory` loses the catalog on restart |
| `backend.url` | `http://weftplane-oci:5000` | Embedded OCI backend |
| `backend.username` / `.password` | empty | Embedded backend is anonymous |
| `embedded.enabled` | `true` | Registry chart renders `weftplane-oci` Service/Deployment/PVC; umbrella adds the default-deny OCI NetworkPolicy |
| `embedded.image.*` | `registry:2.8.3` | Digest-pinned by the Registry chart; override repository/tag/digest for mirrors |
| `embedded.persistence.size` / `.storageClassName` | `10Gi` / `""` | Resize or pin the `weftplane-oci` PVC |
| `embedded.resources` | 50m/64Mi → 1/512Mi | Override as needed |
| `postgres.existingSecret` | `registry-db` | Key `dsn`; schema migrations applied by the DB hook |
| `tls.secretRef` | empty | When set, the Registry serves HTTPS on its HTTPS listener; nginx/ALB presets add `backend-protocol: HTTPS` to the Registry Ingress and Istio exposure adds a TLS `DestinationRule` for the Registry backend |

The Registry chart renders the embedded `weftplane-oci` Service, Deployment,
and PVC (umbrella adds the default-deny OCI NetworkPolicy; the PVC carries
`helm.sh/resource-policy: keep`). The Registry NetworkPolicy's default egress
allows DNS, Postgres, embedded OCI, and external TCP/443; narrow
`registry.networkPolicy.egress` in production. To point at an external OCI
registry, disable the embedded one (`registry.embedded.enabled=false`) and set
`registry.backend.url` plus `registry.backend.existingSecret`
([§2.2](#22-embedded-oci-registry-default)). On upgrade from a chart that
templated `weftplane-oci` from the umbrella, adopt those objects into Helm
ownership first (§2.2).

### 6.2 Gate

| Value | Umbrella default | Notes |
|---|---|---|
| `registry.url` | `http://weftplane-registry:8080` | **Fail-closed without it:** every evaluation denies |
| `core.url` | `https://weftplane-core:9443` | Core's policy/identity listener, not ops 8081 |
| `core.tls.existingSecret` | `gate-core-client` | Gate → Core client pair (CN `sa/gate`) |
| `core.tls.clientCASecret` | `core-client-ca` | CA verifying Core's serving cert |
| `tls.secretName` | `gate-serving-tls` | Serving cert/key + client CA (`ca.crt`) |
| `tls.clientCAKey` | `ca.crt` | Required for eval/audit/approval traffic |
| `policyClients` | `sa/gateway` | Byte-exact principals allowed to pull policy |
| `gateServiceAccount` | `system:serviceaccount:weftplane-system:weftplane-gate` | Override for a non-default namespace |
| `postgres.existingSecret` | `gate-db` | Key `url` |
| `conditionWriter.enabled` | `true` | Stamps `PolicyCompliant` on CR status |
| `conditionWriter.namespaces` | `[]` | Add each namespace you onboard agents in; for a dynamic namespace set, `conditionWriter.clusterScoped=true` binds one ClusterRoleBinding instead |
| `networkPolicy.apiserverIngressCIDRs` | `[]` | Fail-closed apiserver CIDRs (admission 9443 + webhook 9444); catch-all rejected unless `apiserverIngressAllowAny=true`; pin concrete CIDRs in the production example |
| `networkPolicy.apiserverIngressAllowAny` | `false` | Explicit opt-in to any apiserver source (dev only) |
| `networkPolicy.opsIngressCIDRs` | `[]` | Fail-closed ops CIDRs for 8081; catch-all rejected unless `opsIngressAllowAny=true` |
| `networkPolicy.opsIngressAllowAny` | `false` | Explicit opt-in to any ops source |
| `networkPolicy.allowReleaseNamespace` | `true` | Admit same-namespace peers (Core, Registry, Gateway, ...) on Gate's ports |
| `networkPolicy.allowedPeerNamespaces` | `[]` | Additional namespaces admitted to Gate |
| `networkPolicy.registryPodPorts` | `[5000, 8080]` | Registry/OCI destinations for Gate egress |
| `networkPolicy.apiserverPodPorts` | `[]` | Apiserver pod ports (e.g. `[6443]`) for post-DNAT CNIs; opt-in, rules render with egress destinations (`allowEgressCIDRs`/`egressAllowAny`); on post-DNAT CNIs `allowEgressCIDRs` must cover node/pod destination IPs |
| `networkPolicy.allowEgressCIDRs` | `[]` | Fail-closed egress destination CIDRs (registry, DB, apiserver) |
| `networkPolicy.egressAllowAny` | `false` | Explicit opt-in to any egress destination |

Gate render is fail-closed for NetworkPolicy destinations: with Gate enabled,
`gate.networkPolicy.allowEgressCIDRs` must be non-empty or
`egressAllowAny=true`; while `gate.webhook.enabled` (default true),
`gate.networkPolicy.apiserverIngressCIDRs` must be non-empty or
`apiserverIngressAllowAny=true`. Catch-all CIDRs require the matching boolean
opt-in; string values such as `"true"` are rejected.

Gate chart 1.0.8 ships the `weftplane-gate-policy.weftplane.io`
ValidatingWebhookConfiguration as a regular chart resource. Gate self-manages
its webhook serving certificate as the `weftplane-gate-webhook-cert` Secret,
mounts it at `/etc/weftplane-gate/webhook-tls`, and serves webhooks on the
dedicated HTTPS port 9444; the chart renders the `caBundle` into the VWC from
that certificate (non-empty on first install). The umbrella has **no**
`gate-vwc-cabundle` hook and does not patch the VWC; `gate-serving-tls`
remains the Gate API serving certificate on 9443. Verify `caBundle` is
non-empty and the webhook port is 9444:

```sh
kubectl get validatingwebhookconfiguration weftplane-gate-policy.weftplane.io \
  -o jsonpath='{.webhooks[0].clientConfig.caBundle}' | wc -c   # > 0
kubectl get validatingwebhookconfiguration weftplane-gate-policy.weftplane.io \
  -o jsonpath='{.webhooks[0].clientConfig.service.port}'       # 9444
```

**VWC ownership and upgrade.** The VWC is now a chart-owned resource in the
same release. Upgrading from a release whose VWC was created by a hook or
patched out-of-band can conflict: adopt it with Helm 4 `helm upgrade
--take-ownership` (or pre-annotate it with `meta.helm.sh/release-name`,
`meta.helm.sh/release-namespace`, and `app.kubernetes.io/managed-by: Helm`),
or delete the VWC before the upgrade. During the rollout the webhook has
`failurePolicy: Fail`; while old Gate pods still lack the `:9444` listener
new admissions fail closed — plan a maintenance window and verify the new pod
is Ready. See [§12](#12-upgrades-and-rollback).

Gate 1.0.5+ declares `sideEffects: NoneOnDryRun` and writes nothing on
server-side dry runs.

### 6.3 Operator

| Value | Umbrella default | Notes |
|---|---|---|
| `webhook.enabled` | `true` | Renders the schema ValidatingWebhookConfiguration for six of the nine CRDs (`agentpolicies`, `agentfleets`, and `sandboxruns` are schema-only/unserved) |
| `webhook.namespaceExclude` | `weftplane-system` | Deadlock avoidance |
| `policy.source` | `gate` | Releases render only after Gate stamps `PolicyCompliant` |
| `adapters.customAgent.enabled` | `false` | Requires digest-pinned `pullerImage` + `runtimeImage` |
| `adapters.kagent.enabled` | `false` | External kagent substrate prerequisite |
| `crdUpgrade.enabled` | `true` | Pre-upgrade CRD schema-diff gate |
| `networkPolicy.allowEgressCIDRs` | `[]` | Fail-closed egress destinations (TCP 443/8443/9443, registry pod port when >0, apiserver pod ports); catch-all rejected unless `allowAnyEgress=true` |
| `networkPolicy.allowAnyEgress` | `false` | Explicit opt-in to any egress destination (dev only) |
| `networkPolicy.apiserverIngressCIDRs` | `[]` | Fail-closed webhook ingress source CIDRs; catch-all rejected unless `allowAnyApiserverIngress=true` |
| `networkPolicy.allowAnyApiserverIngress` | `false` | Explicit opt-in to any webhook source |
| `networkPolicy.registryPodPort` | `5000` | Registry/OCI pod port included in egress rules; `0` omits |
| `networkPolicy.apiserverPodPorts` | `[]` | Apiserver pod ports (e.g. `[6443]`) for post-DNAT CNIs; rules render only with an egress destination or `allowAnyEgress`; ports validated 1..65535 |

The nine `agents.weftplane.io` CRDs are installed from the operator
subchart's `crds/` directory on first install. Helm does not modify or
delete CRDs on upgrade or uninstall ([§12](#12-upgrades-and-rollback)).

Operator render is fail-closed: with Operator enabled,
`operator.networkPolicy.allowEgressCIDRs` must be non-empty or
`allowAnyEgress=true`; while `operator.webhook.enabled` (default true),
`operator.networkPolicy.apiserverIngressCIDRs` must be non-empty or
`allowAnyApiserverIngress=true`. The Operator chart's metrics/probe ingress
rule is intentionally open to any source (kubelet probes and scrapes) and is
not fail-closed.

### 6.4 Core

| Value | Umbrella default | Notes |
|---|---|---|
| `config.registryURL` | `http://weftplane-registry:8080` | Required in-cluster |
| `config.gateURL` | `https://weftplane-gate:9443` | Gate's policy 9443 listener |
| `config.fleetURL` | `https://weftplane-fleet:9443` | Arms the Fleet relay (TLS in-cluster) |
| `config.idpIssuer` | empty | OIDC disabled; bootstrap/API-token auth works. Set it to the exact issuer Core accepts (Core fetches discovery/JWKS from it) — see [Identity](identity.md) |
| `config.idpAudience` | `wftctl` | ID-token audience Core accepts (`aud` must contain it); Keycloak puts the client id in `aud` by default, and Dex sets `aud` to `console.idp.clientId`. The CLI's client id is fixed at `wftctl`, so a shared Console+CLI client must use that id |
| `config.policyEnforced` | empty | Leave empty — Core probes Gate and reports `policyEnforced` on `/readyz` |
| `config.trustedProxyHops` | `1` | One ingress in front of Core |
| `database.existingSecret` / `.secretKey` | `weftplane-core-db` / `url` | DSN Secret |
| `signing.existingSecret` | `weftplane-core-signing` | Keys `pem`, `kid` |
| `tls.existingSecret` | `core-tls` | Serving cert/key + client CA |
| `tls.clientIdentity` | `sa/gate` | Identity Core expects Gate's client cert to carry |
| `extraEnvSecrets` | `[core-spoke-clients, core-agent-ca]` | Spoke-client env vars |
| `networkPolicy.egress.allowedPeers` | `[{podSelector: {}}]` | In-cluster peers in the release namespace on Core's default allowed ports (443/5432/6443/8080/9443); external destinations (IdP, apiserver node CIDRs) are pinned via `allowedCIDRs` in the production example. Trusted raw NetworkPolicyPeer list passed through as-is: no CIDR validation applies |
| `networkPolicy.egress.allowedCIDRs` | `[]` | Fail-closed external egress CIDRs; catch-all rejected unless `allowAny=true` |
| `networkPolicy.egress.allowAny` | `false` | Explicit boolean opt-in to any egress destination (only permits catch-all when true) |
| `networkPolicy.ingress.publicCIDRs` | `[]` | Public ingress source CIDRs; strict CIDR syntax validated, catch-all rejected outright (no opt-in flag) |
| `networkPolicy.ingress.agentCIDRs` | `[]` | Workload-agent ingress source CIDRs; strict CIDR syntax validated, catch-all rejected outright (no opt-in flag) |

Core render is fail-closed: with Core enabled,
`core.networkPolicy.egress.allowedCIDRs` or `allowedPeers` must be non-empty,
or `core.networkPolicy.egress.allowAny=true`. The default `allowedPeers` of
`[{podSelector: {}}]` is the raw NetworkPolicyPeer passthrough and satisfies
the presence check without CIDR validation. The production example pins
concrete egress destinations and no catch-all.

If you must bypass the enforcement probe deliberately, set
`config.policyEnforced` as a **string** (`--set-string config.policyEnforced=false`);
a bare boolean `--set` parses as false and the chart's `with` guard renders
no env var, silently no-oping the bypass.

### 6.5 Fleet

| Value | Umbrella default | Notes |
|---|---|---|
| `apiTLS.existingSecret` | `fleet-tls` | Serving cert/key + client CA |
| `signingKey.secretName` | `weftplane-fleet-signing-key` | Key `cosign.key` |
| `coreSelector.matchLabels` | `app.kubernetes.io/name: core` | Selects the Core pods — the Core subchart is aliased `core`, so its pods carry the label `core`, not `weftplane-core` |
| `networkPolicy.coreNamespace` | `weftplane-system` | Namespace Fleet may reach Core in |
| `networkPolicy.allowEgressCIDRs` | `[]` | Fail-closed egress destinations (apiserver; pin node/pod CIDRs on post-DNAT CNIs); catch-all rejected unless `allowAnyEgress=true` |
| `networkPolicy.allowAnyEgress` | `false` | Explicit opt-in to any egress destination (dev only) |
| `networkPolicy.apiserverPodPorts` | `[]` | Apiserver pod ports (e.g. `[6443]`) for post-DNAT CNIs; rules render only with an egress destination or `allowAnyEgress` |

Fleet's NetworkPolicy admits egress to Core in `networkPolicy.coreNamespace`
on `:9443`, DNS in `kube-system`, and only explicitly configured egress
destinations (`allowEgressCIDRs` / `apiserverPodPorts` / `allowAnyEgress`).
Defaults stay fail-closed; pin concrete CIDRs in the production example.
Fleet render fails by design unless `fleet.networkPolicy.allowEgressCIDRs` is
non-empty or `fleet.networkPolicy.allowAnyEgress=true`; catch-all entries
require that boolean opt-in.

Single replica is the supported topology.

### 6.6 Lens

| Value | Umbrella default | Notes |
|---|---|---|
| `database.urlSecret` | `lens-db` | Key `dsn` |
| `ingestToken.create` / `.name` | `true` / `lens-ingest-token` | Lens chart owns and renders the Secret; values reused via lookup |
| `telemetry.otlp.enabled` / `.cluster` / `.workspaceId` | `false` / empty / empty | Structured OTLP ingest opt-in; requires cluster + UUID workspaceId |
| `telemetry.otlp.token` | empty | Empty generates/reuses stored token |
| `telemetry.query.enabled` | `false` | **Query API disabled** by default |
| `telemetry.query.token` / `.class` / `.scopes` | empty / `human` / `[platform]` | Enabled query token config; class `human` or `internal`, scopes `platform`, `telemetry.admin`, `workspace:<uuid>`, `project:<uuid>` |
| `telemetry.query.cursorKey` | empty | Empty generates/reuses a >=32-char key; a shorter explicit value fails validation |

Usage ingest (Gateway → Lens) works out of the box using the `token` key in
`lens-ingest-token`. To enable OTLP ingest or the query API, set the
structured `lens.telemetry.otlp` / `lens.telemetry.query` values in a values
file (see [Configuration §3](configuration.md#3-lens-telemetry)). The Lens
chart renders all Secret keys (`token`, `otlp-bindings`, `query-tokens`,
`cursor-key`, and `lens-query-token` when query is enabled) and reuses
existing values on upgrade. To wire the Console query path set
`console.lens.queryUrl=http://lens-api:9443`,
`console.lens.queryTokenSecret=lens-ingest-token`, and
`console.lens.queryTokenKey=lens-query-token`; `console.lens.egressNamespace`
defaults to `""` and falls back to the release namespace. Existing clusters
whose hook created `lens-ingest-token` must adopt the Secret into Helm
ownership before upgrading (keys `token`, `otlp-bindings`, `query-tokens`,
`cursor-key`, and `lens-query-token` when enabled); never delete it (deletion
rotates tokens).

### 6.7 Gateway

| Value | Umbrella default | Notes |
|---|---|---|
| `clusterName` | `weftplane` | **Set to your cluster's name** for run-lease signing |
| `keysNamespace` | `weftplane-system` | Namespace for provider credential Secrets |
| `gate.url` | `https://weftplane-gate:9443` | Always include the scheme |
| `gate.clientCertSecret` | `gateway-gate-client` | CN `sa/gateway` |
| `gate.caSecret` | `gate-serving-ca` | Verifies Gate's serving cert |
| `internalTls.secretName` | `gateway-internal-tls` | Internal mTLS listener (9443) |
| `internalTls.clientCASecret` | `gateway-internal-client-ca` | Client CA for internal mTLS |
| `agentTls.secretName` | empty | Agent listener 8443 is plaintext in-cluster by default. When ingress exposes Gateway the umbrella **requires** a TLS Secret here (or explicit `ingress.allowPlaintext=true`); nginx/ALB presets switch to an HTTPS backend and Istio exposure renders the Gateway DestinationRule (`SIMPLE` + `caCertificates`). |
| `postgres.host` | `weftplane-postgres` | Durable budgets/leases |
| `postgres.database` | `weftplane` | Set explicitly when overriding |
| `postgres.credentialsSecret` | `gateway-db-creds` | Keys `username`, `password` |
| `postgres.networkNamespace` | `weftplane-system` | NetworkPolicy peer namespace |
| `lens.ingestURL` | `http://lens-ingest:4318/v1/ingest/usage` | Full path |
| `lens.ingestTokenSecret` | `lens-ingest-token` | Lens chart-owned Secret, key `token` |
| `lens.ingestNamespace` / `lens.ingestPort` | `weftplane-system` / `4318` | Lens ingest destination |
| `providerEgress` | `[]` | Fail-closed; non-empty requires `providerEgressCIDRs` or `providerEgressAllowAny=true` |
| `providerEgressCIDRs` | `[]` | Provider destination CIDRs on TCP 443; catch-all rejected unless `providerEgressAllowAny=true` |
| `providerEgressAllowAny` | `false` | Explicit opt-in to any provider destination on 443 (dev only) |
| `networkPolicy.gateCoreEgressNamespaces` | `[weftplane-system]` | Namespaces allowed to reach Gate/Core |
| `networkPolicy.studioIngressNamespaces` | `[weftplane-system]` | Studio's run/judge surfaces |
| `networkPolicy.apiserverPodPorts` | `[]` | Opt-in apiserver pod ports for post-DNAT CNIs (e.g. `[6443]`); destinations pinned by `apiserverPodCIDRs`; fails render if ports non-empty and CIDRs empty; rules render only when `leaseKeys.secretName` is set |
| `networkPolicy.apiserverPodCIDRs` | `[]` | Post-DNAT apiserver node/pod destination CIDR(s); one `ipBlock` per CIDR; catch-all rejected unless `apiserverAllowAny=true`; pin concrete cluster CIDRs |
| `networkPolicy.apiServerCIDR` | `""` | Pre-DNAT apiserver destination CIDR (TCP 443), rendered only when `leaseKeys.secretName` and this CIDR are set; catch-all rejected unless `apiserverAllowAny=true` |
| `networkPolicy.apiserverAllowAny` | `false` | Explicit boolean opt-in that permits catch-all (`/0`) entries in `apiServerCIDR` / `apiserverPodCIDRs`; does **not** satisfy the required-destination check on its own |

Gateway render is fail-closed for the apiserver destination:
`gateway.networkPolicy.apiServerCIDR` or `networkPolicy.apiserverPodCIDRs`
must be non-empty (setting `apiserverAllowAny=true` alone does not satisfy the
check). `providerEgress` entries require `providerEgressCIDRs` or
`providerEgressAllowAny=true`; catch-all provider CIDRs require that flag.

The `internalTls` trio is required: the 9443 listener is mTLS-only and the
pod fails fast without it. `agentTls` is deliberately empty in-cluster;
exposing 8443 through an ingress requires setting `gateway.agentTls.secretName`
unless you explicitly opt into plaintext (`ingress.allowPlaintext=true`). With
`ingress.className=istio`, the umbrella renders the Gateway VirtualService and
the DestinationRule (`trafficPolicy.tls.mode: SIMPLE`, `caCertificates` from
`ingress.istio.caCertificates`, no `insecureSkipVerify`). The production
example pins provider/apiserver CIDRs.

### 6.8 Console

| Value | Umbrella default | Notes |
|---|---|---|
| `core.url` | `http://weftplane-core:8081` | The browser never reaches Core directly |
| `console.url` | `https://console.weftplane.local` | Public origin; set it to your ingress/TLS origin. The IdP redirect URI must be exactly `<console.url>/auth/callback` |
| `idp.authorizeUrl` | empty | Browser-facing IdP authorize endpoint; enables Console SSO with the next two |
| `idp.tokenUrl` | empty | BFF-facing token endpoint (called server-side; an in-cluster URL is fine) |
| `idp.clientId` | `wftctl` | Public client id registered with the IdP; `wftctl` is required for CLI login and works for Console SSO too. A Console-only IdP may use another id (match `config.idpAudience`) |
| `networkPolicy.idpNamespace` | empty | Namespace of an in-cluster IdP for Console egress; fail-closed: when empty, set `idpCIDR` (or explicit `idpAllowAny=true`) |
| `networkPolicy.idpCIDR` | `[]` | External IdP CIDR allowlist for Console egress; catch-all rejected unless `idpAllowAny=true` |
| `networkPolicy.idpAllowAny` | `false` | Explicit opt-in to any IdP destination |
| `networkPolicy.idpPort` | `443` | IdP port for the egress policy; use `8080` for an in-cluster Keycloak or `5556` for Dex |
| `lens.queryUrl` | empty | `/v1/lens/*` routes 503 until Lens's query API is enabled and this is set |
| `lens.queryTokenSecret` / `lens.queryTokenKey` | `lens-ingest-token` / `lens-query-token` | Lens chart-owned Secret/key for the Console query token |
| `lens.egressNamespace` | `""` | Empty falls back to the release namespace; set only if Lens runs elsewhere |
| `pickupDisabled` | `"1"` (Console chart default; umbrella no longer overrides) | Session-pickup login is **disabled**; enable explicitly with `"0"` |
| `cookieSecure` | `"1"` (Console chart default) | Secure cookies; plain-HTTP dev installs must opt out explicitly with `"0"` |
| `csp.upgradeInsecureRequests` | `true` (Console chart default) | Keep `true` behind TLS; plain-HTTP dev installs explicitly set `false` |
| `service.type` | `ClusterIP` | NodePort is an explicit override |

The umbrella no longer carries insecure Console overrides. To enable browser
SSO, set `console.idp.authorizeUrl`, `console.idp.tokenUrl`, and
`console.idp.clientId` together, set `core.config.idpIssuer` (and usually
`core.config.idpAudience`), and provide an IdP egress source
(`console.networkPolicy.idpNamespace`, `idpCIDR`, or explicit
`idpAllowAny=true`; unless `networkPolicy.profile=open`). For plain-HTTP dev,
explicitly set `console.cookieSecure="0"` and
`console.csp.upgradeInsecureRequests=false`, and optionally
`console.pickupDisabled="0"` to enable browser pickup. The full procedure,
including a Keycloak worked example and a Dex lab alternative, is in
[Identity, SSO, and access](identity.md).

### 6.9 Studio

Studio is **disabled by default** because its service-principal credential
requires the first-run admin to exist. Studio 1.0.4 requires Core v1.0.10+
(umbrella 1.2.6 ships Core 1.0.11) for inline publish and `workspaceId`
workspace UUID selection and authorization; chart 1.0.4 (`appVersion: 1.0.4`,
image `v1.0.4`) is pulled from `oci://ghcr.io/weftplane` as an OCI dependency
(not vendored). Enabling Studio fails render unless you set explicit
`studio.networkPolicy.databaseCIDR` (or `databaseCIDRs`) and
`studio.networkPolicy.probeCIDR`. Catch-all database/probe CIDRs are rejected
unless the explicit booleans `studio.networkPolicy.databaseAllowAny` /
`probeAllowAny` are `true` (real YAML booleans, not strings). Enable it after
[§8](#8-first-run-admin):

1. Create a Core service account in the target workspace, bind it
   `publisher` (and `author` when the executor is enabled), and mint an API
   token — the REST recipe is in
   [Configuration §1.1](configuration.md#11-service-accounts-and-tokens).
   The token is a live credential; never echo it.
2. Stage it as the service-principal Secret:

   ```sh
   # Stage the token in a 0600 file so it never lands in shell history or
   # process argv:
   printf '%s' "$STUDIO_TOKEN" > studio-token.txt && chmod 600 studio-token.txt
   kubectl -n weftplane-system create secret generic studio-sp \
     --from-file=credential=studio-token.txt
   rm -f studio-token.txt
   ```

3. Pin the Studio probe CIDR and database egress CIDR(s) to your cluster's
   node/pod CIDR(s), then enable Studio:

   ```sh
   helm upgrade weftplane oci://ghcr.io/weftplane/weftplane \
     --version 1.2.6 -n weftplane-system --reuse-values \
     -f my-values.yaml \
     --set studio.enabled=true \
     --set studio.networkPolicy.probeCIDR=<node-or-pod-cidr> \
     --set studio.networkPolicy.databaseCIDR=<database-cidr>
   # or databaseCIDRs: [<cidr>, ...] for multiple destinations
   # catch-alls require studio.networkPolicy.databaseAllowAny / probeAllowAny=true
   ```

The pre-upgrade `weftplane-secret-bootstrap` hook then creates `studio-tls`
(only if absent); the post-upgrade `weftplane-db-bootstrap` hook writes
`studio-db`. Studio serves **HTTPS on 9447** in-cluster; the nginx/ALB
presets set `backend-protocol: HTTPS` automatically. With
`ingress.className=istio` the umbrella renders the Studio VirtualService and
DestinationRule (`trafficPolicy.tls.mode: SIMPLE`, `caCertificates` from
`ingress.istio.caCertificates`, no `insecureSkipVerify`) as it does for a
TLS-enabled Gateway and Registry. Studio's own NetworkPolicy admits API-port
ingress from `studio.networkPolicy.allowedPeerNamespaces` (default
`[weftplane-system]`); when ingress is enabled the umbrella additionally
renders the additive `<release>-studio-ingress-access` policy for the
controller/LB (§7), so an ingress controller in another namespace needs no
extra value. Studio egress admits Core/Gateway/Lens in the release namespace
plus `studio.networkPolicy.platformNamespaces` (matched with
`studio.networkPolicy.corePodLabels`/`gatewayPodLabels`/`lensPodLabels`, which
the umbrella sets to the subchart-aliased `core`/`gateway`/`lens` labels), and
sandbox namespaces labeled `weftplane.io/sandbox=true` on TCP 8080 (Service
port 80 DNATs to adapter port 8080).

## 7. Exposure (Ingress and Istio)

Exposure is **off by default** (`ingress.enabled=false`) and fail-closed;
there are no NodePorts. This section covers the umbrella's in-chart exposure.
When enabled, each enabled public component gets one Kubernetes Ingress
(nginx/alb/other class) **or** Istio `VirtualService` + `DestinationRule`
resources when `ingress.className=istio` — never both:

| Host (default) | Service | Port |
|---|---|---|
| `console.<domain>` | `weftplane-console` | 80 |
| `core.<domain>` | `weftplane-core` | 8081 |
| `registry.<domain>` | `weftplane-registry` | 8080 — **off by default** (`ingress.services.registry.enabled=false`) |
| `gateway.<domain>` | `weftplane-gateway` | 8443 |
| `studio.<domain>` | `weftplane-studio` | 9447 (HTTPS), only when enabled |

`ingress.domain` defaults to `weftplane.local`. Override individual hosts
with `ingress.hosts.<name>` (e.g. `ingress.hosts.console=console.example.com`).
The production example starts from `weftplane.example.com`.

**Enabling exposure.** `templates/validate.yaml` fails the render unless:

- TLS is configured — `ingress.tls.enabled=true` with
  `ingress.tls.secretName` (or empty to use per-host `<host>-tls`), or
  `ingress.certManager.enabled=true` with `clusterIssuer` — unless you set
  the explicit dev-only `ingress.allowPlaintext=true`;
- `ingress.networkPolicy.allowController=true` **and** an explicit
  `controllerNamespace` and/or `controllerCIDR` are set (a catch-all CIDR is
  rejected);
- when Gateway is exposed, `gateway.agentTls.secretName` is set (unless
  `ingress.allowPlaintext=true`);
- for `ingress.className=istio`, `ingress.istio.gatewayName` and
  `ingress.istio.gatewayNamespace` are set, and `ingress.istio.caCertificates`
  is non-empty whenever a TLS-terminating backend (Studio, TLS Gateway, TLS
  Registry) is exposed. The chart cannot create this CA file: it must point to
  a CA certificate actually mounted in the ingressgateway pod (for example a
  Secret such as `istio-ingressgateway-ca-certs` mounted at
  `/etc/istio/ingressgateway-ca-certs/ca.crt`). Installations that expose no
  TLS-terminating backend do not need it.

TLS: `ingress.tls.enabled=true` renders a per-host `<host>-tls` TLS block;
`ingress.tls.secretName` reuses one wildcard Secret.
`ingress.certManager.enabled=true` with `ingress.certManager.clusterIssuer`
adds the cert-manager annotation. User annotations win over presets;
per-service annotations go under `ingress.services.<name>.annotations`.

**Registry exposure.** The registry service is **off by default** because the
Registry API has no authentication: enabling it publishes an anonymous
push/pull endpoint. In-cluster components still reach the ClusterIP Service
(`weftplane-registry:8080`) and the embedded blob store
(`weftplane-oci:5000`). To expose it, set
`ingress.services.registry.enabled=true` and restrict the route with an
allowlist annotation under `ingress.services.registry.annotations` or a
NetworkPolicy. Any other component can be kept internal with
`ingress.services.<name>.enabled=false`. When `registry.tls.secretRef` is set
the Registry backend serves HTTPS; the nginx preset adds
`backend-protocol: HTTPS` alongside `proxy-body-size: "0"`, the ALB preset
sets `backend-protocol: HTTPS`, and Istio exposure renders the TLS
`DestinationRule` (see below).

**Controller presets.** `ingress.className` defaults to `nginx` (the local dev
cluster installs no ingress controller). Set it to your controller's class
name, or to `""` to defer to the cluster's default IngressClass — that only
works when the controller annotates its IngressClass with
`ingressclass.kubernetes.io/is-default-class: "true"`. ingress-nginx
installed from the plain manifests does not, and ignores class-less Ingresses
(all hosts 404). Presets are applied only when the class matches:

- **nginx**: registry `proxy-body-size: "0"`, plus `backend-protocol: HTTPS`
  when `registry.tls.secretRef` is set; gateway
  `proxy-read-timeout: "3600"` and `proxy-buffering: "off"`, plus
  `backend-protocol: HTTPS` when `gateway.agentTls.secretName` is set;
  studio `backend-protocol: HTTPS`.
- **alb**: `target-type: ip`, `scheme: internet-facing`, per-service
  `backend-protocol` (HTTP, HTTPS for Studio, for Registry when
  `registry.tls.secretRef` is set, and for the Gateway when
  `gateway.agentTls.secretName` is set), and gateway
  `load-balancer-attributes: idle_timeout.timeout_seconds=3600`.
- **istio**: see below — VirtualService and DestinationRule are rendered
  in-chart; Kubernetes Ingress is not rendered.
- **other / cluster default**: no presets — supply `ingress.annotations`
  yourself; TLS backends need a backend-protocol annotation.

**Istio exposure.** When `ingress.enabled=true` and
`ingress.className=istio`, the umbrella renders one `VirtualService` per
enabled public component (console, core, registry when its service is
enabled, gateway, studio when enabled) and a `DestinationRule` for each
TLS-terminating backend (Studio always, Gateway when
`gateway.agentTls.secretName` is set, Registry when `registry.tls.secretRef`
is set). Values:

| Value | Default | Meaning |
|---|---|---|
| `ingress.istio.gatewayName` | `weftplane-gateway` | Istio Gateway name referenced by each VirtualService (required) |
| `ingress.istio.gatewayNamespace` | `istio-system` | Istio Gateway namespace (required) |
| `ingress.istio.caCertificates` | `/etc/istio/ingressgateway-ca-certs/ca.crt` | CA certificate path inside the ingressgateway pod for TLS backend verification; required when a TLS backend is exposed. It must name a CA certificate actually mounted in the ingressgateway pod (e.g. Secret `istio-ingressgateway-ca-certs` at `/etc/istio/ingressgateway-ca-certs/ca.crt`); the chart cannot create it |

Each VirtualService attaches to `<gatewayNamespace>/<gatewayName>`, routes its
host to `<service>.<release-ns>.svc.cluster.local:<port>`, and disables
retries (`retries.attempts: 0`) for core, gateway, and Studio. Each
DestinationRule uses `trafficPolicy.tls.mode: SIMPLE` with `caCertificates`
and SNI set to the Service DNS name; `insecureSkipVerify` is never rendered.
The Istio Gateway resource and its TLS certificate/listeners are cluster
infrastructure and are not rendered by this chart; `ingress.tls.*` still
satisfies TLS validation. Verify with
`kubectl -n weftplane-system get virtualservice,destinationrule`.

**NetworkPolicy for the ingress path.** Component policies are fail-closed;
Gateway (`:8443`) and Studio (`:9447`) charts admit only in-cluster namespace
peers. An ingress controller in another namespace — and a cloud load balancer
whose traffic originates outside every namespace selector — would be dropped
(504 at the ingress) without an explicit source. Because validation requires
`ingress.networkPolicy.allowController=true` plus `controllerNamespace` and/or
`controllerCIDR`, the umbrella renders additive ingress-access policies for
core, registry, gateway, and Studio (`<release>-core-ingress-access`,
`-registry-ingress-access`, `-gateway-ingress-access`,
`-studio-ingress-access`) admitting the configured controller namespace/CIDR
on exactly those public ports; component policies still govern all other
traffic and egress. Catch-all CIDRs are rejected; pin the controller/LB
subnet. Note two intentionally open/default aspects: the Operator chart's
metrics/probe ingress rule is open to any source (kubelet probes/scrapes), and
the Registry chart's NetworkPolicy default egress allows DNS, Postgres,
embedded OCI, and external TCP/443 — narrow `registry.networkPolicy.egress` in
production.

**EKS (ALB).** Set `ingress.className=alb` with
`ingress.networkPolicy.allowController=true` and the controller/LB CIDR; use
an EBS-backed StorageClass for both datastores
(`postgresql.persistence.storageClassName` and
`registry.embedded.persistence.storageClassName`, e.g. `gp3`); terminate TLS
with an ACM certificate ARN (`alb.ingress.kubernetes.io/certificate-arn`) or
cert-manager.

**AKS.** Set `ingress.className=nginx` (or `webapprouting` with the managed
add-on) and use an Azure Disk StorageClass for the embedded datastores.

**NodePort is an explicit override, never required.** Set
`console.service.type=NodePort` (and `service.nodePort` to pin) or the same
on another component. Do not `kubectl patch` a Service's type: the later
`helm upgrade` fails on the field-manager conflict
([Troubleshooting §4](troubleshooting.md#helm-upgrade-fails-with-a-spectype-field-manager-conflict)).

**The agent hub is not exposed by the umbrella Ingress.** Core's public
Ingress/VirtualService targets 8081; workload agents dial Core's **9443**
listener, which must be exposed as a **TLS-passthrough** Ingress or load
balancer that does not terminate TLS — the Agent verifies Core's serving
certificate ([§9](#9-cluster-registration-and-the-agent)).

## 8. First-run admin

On a fresh install, **Core mints a single-use, 24-hour admin token**
(`wfp_boot_` prefix, 256-bit, stored hash-only) and writes the plaintext
only to the `weftplane-core-bootstrap` Secret in its own namespace:

```sh
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d   # single use, 24h TTL
```

The bootstrap identity is granted the platform `admin` role at redemption.

**CLI path (recommended).** Point `wftctl` at Core, then redeem the token
from stdin — it is never taken as a command-line argument:

```sh
wftctl context set <ctx> server=https://core.weftplane.example.com workspace=default
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d | wftctl login --bootstrap-token
```

`login` reads the token at a no-echo prompt when stdin is a terminal (or from
stdin as piped above), redeems it through Core's
`POST /v1/auth/bootstrap/session`, runs the bootstrap checklist through Core
REST — creating (or adopting) workspace `default`, project `default`, and a
workspace-admin binding for the session's own principal — and stores a
refreshable session in the OS keyring. Verify with `wftctl whoami`. The token
is single-use: pick one redemption path.

**Console alternative.** Bootstrap-token pickup is **disabled by default**
(the Console chart's `pickupDisabled="1"`; the umbrella no longer overrides
it). To use it, explicitly enable pickup with
`--set console.pickupDisabled="0"` (and for a plain-HTTP dev install also set
`console.cookieSecure="0"` and
`console.csp.upgradeInsecureRequests=false`), then open the Console, paste the
token into the **Session pickup** form, and choose **Sign in with bootstrap
token**. The token is **single-use**: redeeming it in the Console burns it, so
do not also run `wftctl login --bootstrap-token`. With Core 1.0.6 and later
the Console pickup also provisions the default workspace, project, and admin
binding; on older Core it only opens a session, and you must create them
yourself ([Configuration §1](configuration.md#1-workspaces-projects-and-roles)).

Use the Console origin configured in `console.console.url` (the umbrella
default is `https://console.weftplane.local`; the production example uses
`https://console.weftplane.example.com`). Exposure is off by default, so
port-forward the Console or enable TLS ingress before redeeming. The token
grants platform admin: for anything non-disposable, use TLS and keep the token
out of argv (as above).

**SSO alternative.** If Console SSO is enabled (`core.config.idpIssuer` plus
`console.idp.authorizeUrl`/`tokenUrl`/`clientId`), open the Console and sign
in with your IdP account instead of redeeming the bootstrap token. The first
sign-in JIT-provisions the Core user and syncs the IdP `groups` claim; new
users have no privileges until an admin grants role bindings through Core REST
([Identity §3](identity.md#3-team-onboarding)). The bootstrap token remains
the CLI/API first-run credential.

The raw REST redemption (`POST /v1/auth/bootstrap/session` with
`{"token":"…","client":"cli"}`) returns a short-lived access token instead of
a keyring session. On Core 1.0.6 and later it provisions by default like the
other paths and returns `provisioned`; pass `"provision": false` to skip the
checklist. Use it only for scripted onboarding.

### Map Kubernetes identities (required before agent CRs are admitted)

Gate resolves each admission request's Kubernetes identity through Core
(`iam.k8s_identity_mappings`). An unmapped write is denied at admission:

```text
admission webhook "policy.weftplane.io" denied the request: denied by baseline: gate.baseline.identity-mapped (admission identity "system:admin" not resolved via the Core mapping)
```

Map the Kubernetes principal Gate will see to an active Core user:

```sh
K8S_PRINCIPAL=$(kubectl auth whoami -o jsonpath='{.status.userInfo.username}')

wftctl cluster map-identity --cluster <cluster-name> \
  --principal "$K8S_PRINCIPAL" --user-id <user-uuid>
```

Mappings map Kubernetes principals to Core **users**, not to platform roles.
`--user-id` takes the Core user **UUID** from `wftctl whoami` →
`principal.id` (not a username; `--user` is an alias). It must name an active
Core user (an `iam.users` row): the FK references `iam.users`, so Core
service-account ids are not valid values. The same mappings are available over
REST (`GET`/`POST`/`DELETE` `/v1/clusters/{name}/identity_mappings`).

- Any Kubernetes principal string (`system:admin`,
  `system:serviceaccount:<ns>:<name>`) can be mapped. Use the principal named
  in the denial message (`system:admin` on RKE2, `kubernetes-admin` on kubeadm,
  `kind-kind` on kind).
- A row with `principal_id` NULL is an **explicit deny**: it wins for that
  principal across all clusters, even when another row would resolve an
  active user.
- Do not map a broad principal (`system:admin`, cluster-admin) to a Core user
  unless that is genuinely intended: anyone who can assume the principal
  inherits that user's platform RBAC. Prefer a dedicated service account per
  automation identity.
- The admission wire contract carries **no cluster name**, so mapping the same
  Kubernetes principal to distinct users on different clusters is ambiguous and
  fails closed — use distinct principal strings per cluster if you need that.

**Manual fallback (no CLI).** If `wftctl` is unavailable, insert the row in
Postgres. On the embedded datastore:

```sh
# The admin user id (the first-run bootstrap user).
USER_ID=$(kubectl -n weftplane-system exec statefulset/weftplane-postgres -- \
  psql -U postgres -d weftplane -Atc \
  "select id from iam.users where subject = 'bootstrap-admin';")

kubectl -n weftplane-system exec statefulset/weftplane-postgres -- \
  psql -U postgres -d weftplane -c \
  "insert into iam.k8s_identity_mappings (cluster_name,k8s_principal,principal_id,created_by) values ('<cluster-name>','<k8s-principal>','<user-uuid>','<user-uuid>') on conflict (cluster_name,k8s_principal) do update set principal_id=excluded.principal_id;"
```

A direct DB write **bypasses Core's audit trail** — record who granted the
mapping and why. `on conflict … do update` reassigns an existing mapping
silently; `select` first if the principal may already be mapped. Quote
substituted values (or use `psql -v`).

## 9. Cluster registration and the Agent

Workload clusters are attached from the management plane. Complete the
first-run login in [§8](#8-first-run-admin) first: `wftctl cluster register`
needs the platform-admin session.

1. **Register the cluster** (Platform-admin scope). This creates the cluster
   record and a single-use `wfp_abt_` agent-bootstrap token in one
   transaction, and stages the token in the target namespace:

   ```sh
   wftctl cluster register --name <cluster-name> --namespace <ns>
   ```

   The cluster name must be byte-identical to the `cluster.name` you pass to
   the Agent chart. If the token burns before the Agent installs,
   `wftctl agent install` rotates it and continues (the 409 path), and
   `wftctl cluster rotate-token` restages a replacement later.

2. **Agent values.** Agent chart 1.0.6 derives most values itself:
   `hub.endpoint` defaults to Core's in-cluster service address, and the
   egress CIDRs, credential StorageClass, and `wp-*`
   `rolebindingNamespaces` are auto-detected. Hub-CIDR auto-detection
   recognizes Core pods under the umbrella alias label
   `app.kubernetes.io/name: core` in addition to `weftplane-core`. The hub CA
   is Core's serving CA: `wftctl agent install` copies `ca.crt` from the management cluster's
   `weftplane-platform-ca` Secret into a ConfigMap named
   `weftplane-platform-ca` (key `ca.crt`) in the Agent's namespace. Derive
   the values by hand only when auto-detection cannot — for example a
   workload cluster that does not run Core:

   ```sh
   # Control-plane node InternalIP, as an apiserver CIDR /32:
   kubectl get nodes -o jsonpath='{range .items[*]}{.status.addresses[?(@.type=="InternalIP")].address}{"\n"}{end}'
   # The apiserver port (443 on a Service front end; 6443 post-DNAT on many CNIs):
   kubectl get endpoints kubernetes -o jsonpath='{.subsets[0].ports[0].port}{"\n"}'
   # Pod CIDR(s), for a hub/pod-network peer CIDR:
   kubectl get nodes -o jsonpath='{range .items[*]}{.spec.podCIDR}{"\n"}{end}'
   # Default StorageClass (the credential PVC needs a dynamic provisioner):
   kubectl get storageclass -o jsonpath='{range .items[?(@.metadata.annotations.storageclass\.kubernetes\.io/is-default-class=="true")]}{.metadata.name}{"\n"}{end}'
   ```

   The hub CA is Core's serving CA: copy `ca.crt` from the management
   cluster's `weftplane-platform-ca` Secret into a ConfigMap named
   `weftplane-platform-ca` (key `ca.crt`) in the Agent's namespace:

   ```sh
   kubectl -n weftplane-system get secret weftplane-platform-ca \
     -o jsonpath='{.data.ca\.crt}' | base64 -d > platform-ca.crt
   kubectl -n <ns> create configmap weftplane-platform-ca \
     --from-file=ca.crt=platform-ca.crt
   rm -f platform-ca.crt
   ```

   From a remote hub cluster, pass `--platform-kubeconfig <path>` so the CLI
   can reach the management plane, and pass `--hub-cidr`/`--apiserver-cidr`
   explicitly if the workload cluster cannot infer them; pre-stage the CA
   with the recipe above.

3. **Install the Agent** in the workload cluster. The CLI wrapper derives the
   values and runs the chart:

   ```sh
   wftctl agent install --cluster <cluster-name> --namespace <ns>
   ```

   `--name` is an alias for `--cluster`; `wftctl` 1.0.9 defaults
   `agent install --chart-version` to 1.0.6, matching the current Agent chart
   (released `wftctl` `v1.0.8` still defaulted `1.0.3`).
   Pass `--chart-version 1.0.6` explicitly when pinned to released `v1.0.8` or
   any older CLI; `--rolebinding-namespaces` overrides the auto-detected
   `wp-*` namespaces.
   If the bootstrap token is already burned (409), the command rotates it and
   continues, so register→install is safe. From a remote hub cluster add
   `--platform-kubeconfig` (and explicit CIDRs) as above. Or install the
   chart explicitly:

   ```sh
   helm install agent oci://ghcr.io/weftplane/weftplane-agent \
     --version 1.0.6 -n <ns> \
     --set cluster.name=<cluster-name> \
     --set hub.endpoint=<core-host>:9443 \
     --set networkPolicy.apiserverCidr=<apiserver-cidr> \
     --set networkPolicy.hubCidr=<hub-cidr> \
     --set rolebindingNamespaces={wp-ns-1,wp-ns-2}
   ```

   | Value | Default | Notes |
   |---|---|---|
   | `hub.endpoint` | Core's in-cluster service address | Set explicitly when the workload cluster does not run Core; Core's 9443 via TLS-passthrough |
   | `cluster.name` | required | Render-required on agent chart 1.0.3+; byte-identical to the registered name |
   | `networkPolicy.apiserverCidr` / `.hubCidr` | auto-detected | Pass explicitly when pinned egress (`allowAnyEgress=false`) cannot be auto-derived, e.g. a remote hub |
   | `cluster.bootstrapSecretRef` | `weftplane-bootstrap` / `token` | Staged by `cluster register`; restaged by `rotate-token` |
   | `hub.ca.configMapRef` | `weftplane-platform-ca` / `ca.crt` | Staged by `agent install`; pre-stage for a remote hub |
   | `credentials.storageClass` | cluster default | Auto-detected; a dynamic provisioner is required. Re-issue: `rotate-token` + restart the Agent pod |
   | `rolebindingNamespaces` | auto-detected `wp-*` | Optional; every namespace receiving delivered work, never the Agent's own release namespace |

4. **Verify** the connection — the cluster flips to `connected` with a fresh
   `lastSeen` once the control stream is up:

   ```sh
   kubectl -n <ns> rollout status deploy/weftplane-agent
   kubectl -n <ns> logs deploy/weftplane-agent | grep 'control stream'
   wftctl cluster list
   ```

5. **Map identities** (required before agent CRs are admitted) — see
   [§8](#map-kubernetes-identities-required-before-agent-crs-are-admitted):

   ```sh
   wftctl cluster map-identity --cluster <cluster-name> \
     --principal <k8s-principal> --user-id <user-uuid>
   ```

### Cluster lifecycle

```sh
wftctl cluster list                                      # status and lastSeen per cluster
wftctl cluster rotate-token <cluster-name> --namespace <ns>  # rotate + restage the Secret
wftctl cluster delete <cluster-name>                     # revokes the agent cert and bootstrap tokens
```

`rotate-token` rotates the token **and restages it into the bootstrap Secret**
in the target namespace; it never prints the token. Restart the Agent pod so
it re-registers with the replacement:

```sh
kubectl -n <ns> rollout restart deploy/weftplane-agent
```

`delete` revokes the Agent's certificate and every bootstrap token for that
cluster — revocation propagates to the control-stream hub within 60 seconds —
and asks for confirmation (`--yes` skips it). It does not uninstall the Agent
chart in the workload cluster; uninstall that release separately.

New receiving `wp-*` namespaces are auto-detected by prefix on agent 1.0.3+
(current 1.0.6); only an explicit `rolebindingNamespaces` override needs a
chart upgrade.

## 10. Smoke checks

```sh
kubectl -n weftplane-system get pods            # all Running/Ready
kubectl -n weftplane-system get jobs            # empty on success; a failed hook Job remains
kubectl -n weftplane-system get svc             # ClusterIP only
kubectl -n weftplane-system get networkpolicy   # component + default-deny datastore policies
# Only when ingress.enabled=true:
kubectl -n weftplane-system get ingress         # console/core/gateway (+studio when enabled)
kubectl -n weftplane-system get virtualservice,destinationrule  # className=istio
kubectl get crds | grep -c agents.weftplane.io  # 9
curl -s localhost:8081/healthz                  # after port-forward svc/weftplane-core 8081:8081
curl -s localhost:8081/readyz                   # checks.policyEnforced=true
wftctl version                                  # a release number, not "dev"
wftctl whoami                                   # after a wftctl login
wftctl cluster list                             # registered clusters and status
wftctl get agents                               # releases in project namespaces only
```

Then prove the control loop end-to-end. Two prerequisites apply on a
baseline install:

- the **identity mapping** above, or Gate denies every write with
  `gate.baseline.identity-mapped`;
- an **allow policy pack** — absent a matching rule, every matched
  CREATE/UPDATE that passes the baseline is denied by
  `gate.baseline.default-deny`, including pinless-inline
  `AgentDefinition`s. Load the demo allow pack from
  [Configuration §4.1](configuration.md#41-policy-packs) first.

Apply a **pinless-inline** definition (no artifact reference):

```yaml
apiVersion: agents.weftplane.io/v1alpha1
kind: AgentDefinition
metadata:
  name: smoke-inline
  namespace: wp-demo
spec:
  instructions:
    inline: "You are a smoke-test agent. Reply with a single word: pong."
  modelProfile:
    provider: Gateway
    model: <model-name>
```

```sh
kubectl create namespace wp-demo
kubectl apply -f smoke-inline.yaml
kubectl -n wp-demo get agentdefinition smoke-inline -o yaml
```

The Operator's schema webhook admits the write and Gate's policy webhook
evaluates it; Gate's condition writer then stamps the status (the stamp is
asynchronous — wait a few seconds):

```yaml
status:
  conditions:
    - type: PolicyCompliant
      status: "True"
      reason: PolicyAllowed
```

An artifact-bearing `AgentRelease` whose digest has no Registry publish
record is **denied at admission** by the baseline (`publish-committed`,
`not-tombstoned`, `deploy-visible`) — that refusal is correct fail-closed
behaviour. Publish through Core 1.0.11's publish orchestration (inline or
staged) or the aligned Studio/`wftctl` publish flow to create the publish
record before expecting `PolicyCompliant`. Rendering into a runtime object
additionally needs an Operator adapter enabled — with none, the release's
`SyncFailed` condition carries `AdapterMissing` while listing and stamping
still work.

## 11. Air-gapped installs

Weftplane ships as standard OCI artifacts, so an offline install uses the
same chart through a mirror:

1. Mirror the **umbrella chart and its nine OCI component-chart
   dependencies** from `ghcr.io/weftplane` into your private registry with
   your normal OCI tooling. All nine (including Studio 1.0.4 — no vendored
   copy) are OCI dependencies pinned by chart version and OCI provenance
   digest in `Chart.lock`; container image digests are pinned separately —
   hook images, `postgresql.image.digest`, and the Registry chart default carry
   digest pins; component `image.digest` defaults to `""` unless set. The
   umbrella `charts/*.tgz` are built by `helm dependency build`, not committed.
2. Mirror the images: the nine component images plus the Agent image
   (`weftplane-agent:v1.0.6`, for workload clusters), digest-pinned
   `postgres:17.6-alpine` (`sha256:ef257d…`), `registry:2.8.3` (Registry
   chart digest), and the hook images `alpine/k8s:1.31.4` and
   `alpine/openssl:3.5.10` (digest-pinned defaults). Point Helm at the mirror
   and set each subchart's image repository/registry values; when overriding
   the Postgres or hook images, supply `tag@sha256:…` refs (for Postgres set
   `postgresql.image.digest`). The registry chart pins its embedded image
   digest by default; component images are tag-pinned (`v<appVersion>`)
   unless you set each chart's `image.digest`.
3. Note the charts' image-pull-credential support differs: core, registry,
   gate, gateway, lens, operator, and studio accept an `imagePullSecrets`
   value; fleet, console, and agent do not, and the embedded Postgres/OCI
   and hook pods have no `imagePullSecrets` field. For a private mirror,
   deliver node-level credentials or serve those images from the mirror.
4. Pre-provision the datastore if you are not using the embedded one
   ([§2.3](#23-external-postgresql)) and distribute PKI out-of-band if you
   reuse a CA ([§4](#4-generating-key-material)).
5. Mirror the Gateway's pinned provider endpoints (`gateway.providerEgress`
   plus matching `gateway.providerEgressCIDRs`) if agents must reach model
   APIs through the mirror.

Gate's webhook certificate, the Lens `lens-ingest-token` Secret, hook-generated
CA/certs/signing keys, and DSN Secrets are all created/rendered at install
time; existing Lens/embedded-OCI objects adopted on upgrade require Helm
ownership metadata (see [§12](#12-upgrades-and-rollback)). There is no
dedicated offline-bundle tooling published in the current release — the
registry-mirror pattern above is the documented path.

## 12. Upgrades and rollback

```sh
helm upgrade weftplane oci://ghcr.io/weftplane/weftplane \
  --version <new-version> -n weftplane-system --reuse-values \
  -f my-values.yaml
```

`--reuse-values` carries your existing overrides forward and merges any new
`--set`/`-f` overrides on top; without it, Helm recomputes the values from the
chart defaults plus any `--set`/`-f` you pass, silently dropping earlier
customizations. `my-values.yaml` is your copy of the production example with
every placeholder CIDR replaced. An upgrade with no values file fails render
by design until the required NetworkPolicy CIDR keys are present
([§3](#3-one-command-install)).

- The pre-upgrade `weftplane-secret-bootstrap` hook creates only missing
  Secrets; existing ones are never overwritten. The post-upgrade
  `weftplane-db-bootstrap` hook is idempotent and reuses the passwords in
  existing DSN Secrets. Re-running an upgrade is therefore safe.
- **Adoption upgrades:** the Lens chart now owns `lens-ingest-token`, and the
  Registry chart owns `weftplane-oci` (Service/Deployment/PVC). If an older
  umbrella hook/template created those objects, adopt them into Helm
  ownership before upgrading: labels `app.kubernetes.io/managed-by: Helm`,
  annotations `meta.helm.sh/release-name` and
  `meta.helm.sh/release-namespace`, or Helm 4 `helm upgrade --take-ownership`.
  Never delete `lens-ingest-token` (rotates tokens) or the `weftplane-oci` PVC
  (destroys blobs).
- **Fail-closed validation on upgrade:** the new umbrella defaults are
  stricter. If your saved values enable `ingress` without TLS/controller
  sources, expose Gateway without `gateway.agentTls.secretName`, enable Studio
  without `studio.networkPolicy.databaseCIDR(s)` and `probeCIDR`, or use old
  broad CIDR keys, the render fails with an actionable message — update values
  from the production example before upgrading. Old `ociRegistry.*` values are
  replaced by `registry.embedded.*`.
- Gate chart 1.0.8 self-manages `weftplane-gate-webhook-cert` and its VWC
  `caBundle` on webhook port 9444; the deleted `gate-vwc-cabundle` hook is no
  longer needed. On an upgrade from an older release, a stored `caBundle`
  owned by the old hook may hit a server-side field-manager conflict; use
  `--force-conflicts` or remove/re-adopt the VWC per
  [Troubleshooting](troubleshooting.md).
- A Secret **value** change is not a pod-spec change; roll the consumer
  (`kubectl -n weftplane-system rollout restart deploy/<name>`) after
  rotating a Secret.
- CRDs ship in the operator subchart's `crds/` directory. Helm installs them
  on first install and does not modify or delete them on upgrade or
  uninstall. The operator chart's `crdUpgrade.enabled` pre-upgrade gate
  refuses destructive schema changes.
- `helm rollback weftplane <revision> -n weftplane-system` reverts the
  release. The bootstrap Jobs are annotated for install/upgrade, so a
  rollback does not re-run them; existing Secrets are preserved, and CRD
  schemas are not downgraded.
- The release is namespace-bound: to move to a different namespace,
  uninstall and reinstall (PVC-backed data is lost unless you migrate it).
- Enabling Studio later is a normal upgrade once the first-run admin and
  `studio-sp` exist, with explicit `studio.networkPolicy.databaseCIDR` (or
  `databaseCIDRs`) and `probeCIDR` ([§6.9](#69-studio)).

### Upgrading from 1.2.5

Umbrella 1.2.5 rendered a plain default and accepted broad CIDRs such as
`0.0.0.0/0` in several NetworkPolicy keys. Umbrella 1.2.6 is fail-closed by
default: a plain `helm template` or `helm upgrade`
with no values file fails at render with an actionable error naming the
missing NetworkPolicy CIDR keys, and old values files using the singular keys
or catch-all CIDRs fail or silently stop configuring NetworkPolicies. Follow
the checklist below before upgrading.

#### 1. Key renames

The component subcharts now read list-valued keys and explicit boolean
opt-ins. Old singular keys are ignored by the new subcharts — they do not
fail, they silently stop configuring NetworkPolicies — so migrate every one.

| Component | 1.2.5 key (now ignored) / behavior | New key(s) / behavior |
|---|---|---|
| Gate | `networkPolicy.apiserverIngressCIDR` (ignored) | `networkPolicy.apiserverIngressCIDRs` (list) + `networkPolicy.apiserverIngressAllowAny` (bool) |
| Gate | `networkPolicy.opsIngressCIDR` (ignored) | `networkPolicy.opsIngressCIDRs` + `opsIngressAllowAny` |
| Gate | `networkPolicy.allowEgressCIDR` (ignored) | `networkPolicy.allowEgressCIDRs` + `egressAllowAny` |
| Operator | `networkPolicy.allowEgressCIDR` (ignored) | `networkPolicy.allowEgressCIDRs` + `allowAnyEgress` |
| Operator | `networkPolicy.apiserverIngressCIDR` (ignored) | `networkPolicy.apiserverIngressCIDRs` + `allowAnyApiserverIngress` |
| Gateway | `providerEgress` non-empty implicitly allowed any `:443` destination; no CIDR key | `providerEgressCIDRs` (list) + `providerEgressAllowAny` (bool); with `providerEgress` non-empty one of the two is required at render |
| Gateway | `networkPolicy.apiserverPodCIDRs: [0.0.0.0/0]` catch-all default; no `apiServerCIDR` | `networkPolicy.apiServerCIDR` and/or specific `networkPolicy.apiserverPodCIDRs`; `networkPolicy.apiserverAllowAny` (bool) only permits catch-all entries and does not satisfy the destination requirement |
| Studio | catch-all `networkPolicy.databaseCIDR: 0.0.0.0/0` and wide `probeCIDR` | specific `networkPolicy.databaseCIDR` or `databaseCIDRs` (+ `databaseAllowAny` bool for catch-all); `networkPolicy.probeCIDR` (+ `probeAllowAny` bool for catch-all) |
| Fleet | egress unconstrained; no allow-list key | `networkPolicy.allowEgressCIDRs` (required) + `allowAnyEgress` (bool) |
| Console | `networkPolicy.idpNamespace` only (empty IdP egress = any destination) | `networkPolicy.idpNamespace` / `idpCIDR` + `idpAllowAny` |
| Core | `egress.extra` (raw rules); ingress `publicCIDRs` / `agentCIDRs` | `egress.allowedCIDRs` (or raw `egress.allowedPeers`) + `egress.allowAny`; ingress `publicCIDRs` / `agentCIDRs` validated, catch-all rejected (no opt-in) |

Every opt-in flag must be a real YAML boolean (`true`/`false`), not the string
`"true"`; non-boolean values fail render.

#### 2. New required values

With the component enabled, the following are required (all detailed in
[§3](#3-one-command-install)):

- Gate: `gate.networkPolicy.allowEgressCIDRs` (or `egressAllowAny=true`); with
  `gate.webhook.enabled` (default true), `gate.networkPolicy.apiserverIngressCIDRs`
  (or `apiserverIngressAllowAny=true`);
- Operator: `operator.networkPolicy.allowEgressCIDRs` (or `allowAnyEgress=true`);
  with `operator.webhook.enabled` (default true),
  `operator.networkPolicy.apiserverIngressCIDRs` (or `allowAnyApiserverIngress=true`);
- Gateway: `gateway.networkPolicy.apiServerCIDR` and/or `apiserverPodCIDRs`
  (`apiserverAllowAny=true` only permits catch-all entries and does not satisfy
  the requirement);
- Fleet: `fleet.networkPolicy.allowEgressCIDRs` (or `allowAnyEgress=true`);
- Core: `core.networkPolicy.egress.allowedCIDRs` or `allowedPeers` (or
  `egress.allowAny=true`);
- Studio (when enabled): `studio.networkPolicy.databaseCIDR` or
  `databaseCIDRs`, and `probeCIDR`;
- Console SSO: `console.networkPolicy.idpNamespace` or `idpCIDR` (or
  `idpAllowAny=true`) unless `networkPolicy.profile=open`;
- Ingress: TLS plus `ingress.networkPolicy.allowController=true` and
  `controllerNamespace` and/or `controllerCIDR`.

A catch-all (`/0`) CIDR is rejected unless the owning boolean opt-in is true.
Before → after, using documentation placeholders (replace with your cluster's
real ranges — see
[`values-production.yaml`](https://github.com/weftplane/weftplane/blob/main/chart/weftplane/examples/values-production.yaml)):

```yaml
# BEFORE (1.2.5-style values; old keys ignored, catch-alls silently broad)
gate:
  networkPolicy:
    apiserverIngressCIDR: 0.0.0.0/0
    allowEgressCIDR: 0.0.0.0/0
operator:
  networkPolicy:
    apiserverIngressCIDR: 0.0.0.0/0
    allowEgressCIDR: 0.0.0.0/0
gateway:
  providerEgress: [api.example.com:443]   # implicitly any :443 on 1.2.5
  networkPolicy:
    apiserverPodCIDRs: [0.0.0.0/0]
studio:
  networkPolicy:
    databaseCIDR: 0.0.0.0/0
    probeCIDR: 192.0.2.0/24
```

```yaml
# AFTER (documentation placeholders: 192.0.2.0/24 node/pod,
# 198.51.100.0/24 kube-apiserver Service VIP / controller,
# 203.0.113.0/24 external IdP/provider; replace with real ranges)
gate:
  networkPolicy:
    apiserverIngressCIDRs: [198.51.100.0/24]
    allowEgressCIDRs: [192.0.2.0/24]
operator:
  networkPolicy:
    apiserverIngressCIDRs: [192.0.2.0/24]
    allowEgressCIDRs: [192.0.2.0/24, 198.51.100.0/24]
gateway:
  providerEgress: [api.example.com:443]
  providerEgressCIDRs: [203.0.113.0/24]
  networkPolicy:
    apiServerCIDR: 198.51.100.0/24
    apiserverPodCIDRs: [192.0.2.0/24]
studio:
  networkPolicy:
    databaseCIDR: 192.0.2.0/24
    probeCIDR: 192.0.2.0/24
```

Prefer copying the production example and replacing its placeholders over
patching an old values file.

#### 3. `lens-ingest-token` Secret adoption

The Lens subchart owns `lens-ingest-token`. If an older umbrella hook created
it, it lacks Helm ownership metadata and an upgrade conflicts. Either use
Helm 4 `helm upgrade --take-ownership`, or pre-annotate the Secret with:

- `meta.helm.sh/release-name: weftplane`
- `meta.helm.sh/release-namespace: weftplane-system` (your release namespace)
- `app.kubernetes.io/managed-by: Helm`

The Secret carries `token`, `otlp-bindings`, `query-tokens`, `cursor-key`, and
`lens-query-token` (when query is enabled). Never delete it to resolve the
conflict: deletion rotates every credential and breaks Gateway usage ingest,
OTLP senders, and Console query.

#### 4. Gate ValidatingWebhookConfiguration

Gate chart 1.0.8 owns `weftplane-gate-policy.weftplane.io` as a regular chart
resource (with its `caBundle` and webhook port 9444). If the VWC was created
by a hook or patched out-of-band, adopt it (`helm upgrade --take-ownership` or
the ownership annotations above) or delete it before the upgrade. During the
rollout the webhook has `failurePolicy: Fail`; while old Gate pods still lack
the `:9444` listener, new admissions fail closed. Plan a maintenance window
and verify the new Gate pod is Ready before admitting workloads.

#### 5. Embedded OCI registry resources

When the release name and namespace are unchanged, the previous
umbrella-rendered `weftplane-oci` Service/Deployment/PVC are already
Helm-owned by the same release, so the Registry subchart takes them over with
no conflict; the PVC now carries `helm.sh/resource-policy: keep` and survives
uninstall. A different release name or namespace requires adopting or
annotating those objects first (`app.kubernetes.io/managed-by: Helm`,
`meta.helm.sh/release-name`, `meta.helm.sh/release-namespace`, or Helm 4
`--take-ownership`). Never delete the PVC — it destroys stored blobs.

## 13. Local development (T0)

`make local-up` in the [umbrella repo](https://github.com/weftplane/weftplane)
boots the whole T0 topology on kind. Prerequisites: docker (daemon running),
kind, helm, kubectl, openssl, and **sibling checkouts of `weftplane-core`,
`weftplane-registry`, and `weftplane-operator` next to the umbrella repo**
(the script builds their local `:dev` images from source, so the sibling
directories must exist). It is hermetic: no live-cluster state is assumed,
and every Secret is created only if absent, so re-runs keep credentials and
certs stable. The dev topology installs no ingress controller — reach
services by port-forward (the script prints the commands) and the hub on
NodePort 30944. First-run is the standard [§8](#8-first-run-admin) flow;
teardown is `make local-down`. The dev datastores are `emptyDir` and wiped
on pod restart — a dev topology, not a production path.
