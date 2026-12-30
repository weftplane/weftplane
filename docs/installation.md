# Installation

This page is the canonical install manual for bringing Weftplane onto your
own Kubernetes cluster. The supported path is a **single umbrella chart**
that installs the whole platform — core, gate, gateway, lens, registry,
console, fleet, operator, an embedded PostgreSQL datastore, an embedded OCI
registry, and an Ingress — with one command. The compressed happy path is
[Quickstart](quickstart.md); day-1 configuration is
[Configuration](configuration.md); day-2 operation and the deep value
reference are [Administration](administration.md).

## 1. Prerequisites

- **Kubernetes 1.33–1.35** — the supported N-2 window. Kubernetes 1.36 and
  1.37 have been validated but are not claimed as supported. The charts
  declare no `kubeVersion` constraint, so Helm will not stop you elsewhere.
- **Helm 3.8+** (OCI registry support).
- **An ingress controller reachable from the cluster** — nginx, an AWS ALB,
  istio, or another implementation. Ingress is on by default; with no
  controller, install with `ingress.enabled=false` and port-forward the
  Services instead ([§7](#7-exposure)).
- **A StorageClass** for the two embedded datastore PVCs (Postgres 8Gi, OCI
  registry 10Gi). The cluster default class is used unless you set
  `postgresql.persistence.storageClassName` /
  `ociRegistry.persistence.storageClassName`.
- **Anonymous access to `ghcr.io/weftplane`** — charts and images are public.
  Log Helm in only for private mirrors.
- **An OIDC issuer** (recommended, not required). Without one, bootstrap-token
  and API-token auth still work; browser SSO is disabled. To enable Console SSO
  and `wftctl login` against your IdP, see
  [Identity, SSO, and access](identity.md).
- **`wftctl` 1.0.8** — the CLI release matching this chart (it ships the
  `context`, `login --bootstrap-token`, `cluster`, `agent`, `iam`, and
  `render` verbs) — and **`cosign`** for artifact/publish flows. The install
  itself needs neither.
  `wftctl` ships as release assets on the
  [weftplane-cli releases page](https://github.com/weftplane/weftplane-cli/releases);
  `wftctl version` must print a release number (a `dev` build is not a
  release).

### 1.1 Component versions (current release set)

The umbrella chart **1.2.5** targets the following released components.
Components version independently; the table is the set for this release
train.

| Component | Chart | Image | Default exposure |
|---|---|---|---|
| `core` | `weftplane-core` 1.0.10 | `weftplane-core:v1.0.10` | `core.<domain>` → 8081 |
| `gate` | `weftplane-gate` 1.0.7 | `weftplane-gate:v1.0.7` | internal only (9443) |
| `gateway` | `weftplane-gateway` 1.0.2 | `weftplane-gateway:v1.0.2` | `gateway.<domain>` → 8443 |
| `lens` | `weftplane-lens` 1.0.2 | `weftplane-lens:v1.0.2` | internal only |
| `registry` | `weftplane-registry` 1.0.3 | `weftplane-registry:v1.0.3` | internal by default; `registry.<domain>` → 8080 when its Ingress is enabled |
| `console` | `weftplane-console` 1.0.9 | `console:v1.0.9` | `console.<domain>` → 80 |
| `fleet` | `weftplane-fleet` 1.0.5 | `weftplane-fleet:v1.0.5` | internal only (9443) |
| `operator` | `weftplane-operator` 1.0.5 | `weftplane-operator:v1.0.5` | internal only (webhook 9443) |
| `studio` | `weftplane-studio` 1.0.3 | `weftplane-studio:v1.0.3` | `studio.<domain>` → 9447, **disabled by default** |
| `agent` | `weftplane-agent` 1.0.5 | `weftplane-agent:v1.0.5` | per workload cluster, not part of the umbrella |

The umbrella also installs two datastores and two bootstrap hook images:
`postgres:17.6-alpine`, `registry:2.8.3`, `alpine/k8s:1.31.4`, and
`alpine/openssl:3.5.10`. All component images are published multi-arch
(`linux/amd64` + `linux/arm64`). Studio's chart 1.0.3 is also published to
GHCR; the umbrella vendors chart 1.0.3 verbatim (NetworkPolicy
`platformNamespaces`, sandbox TCP 8080 egress,
`config.rateLimitRunStarts`/`rateLimitWrites`/`rateLimitReads`,
`config.retentionDays`, the `weftplane.io/studio` pod label, and no
`executor.evalModel`). Both the vendored copy and the published chart use
`appVersion: 1.0.3` and default to `weftplane-studio:v1.0.3`. Studio 1.0.3
requires Core v1.0.9+.

### 1.2 Tag semantics — read this first

Charts and images share the GHCR org but use **different tag spaces**:

- **Charts use bare semver:** `--version 1.2.5` for the umbrella,
  `--version 1.0.10` for core, and so on. Chart package names are the full
  repository names (`weftplane-core`, `weftplane-registry`, …), except the
  umbrella itself, which is `weftplane`.
- **Images use a `v`-tag:** `ghcr.io/weftplane/weftplane-core:v1.0.10`.
  Never pull an image at a bare `1.0.10` — that tag belongs to the chart.
- Two special cases: the Console **image** package is bare `console`
  (`ghcr.io/weftplane/console:v1.0.9`); the Studio chart derives its default
  image tag from `appVersion` — the published chart 1.0.3 and the umbrella's
  vendored copy (`appVersion: 1.0.3`) both use
  `weftplane-studio:v1.0.3`.

## 2. Datastore provisioning

The umbrella provisions both datastores for you. You do not pre-create a
database, roles, schemas, extensions, or DSN Secrets on the default path.

### 2.1 Embedded PostgreSQL (default)

| Property | Default |
|---|---|
| Workload | StatefulSet + Service `weftplane-postgres` |
| Address | `weftplane-postgres:5432` |
| Image | `postgres:17.6-alpine` |
| Database | `weftplane` (`POSTGRES_DB`) |
| Admin user | `postgres` (`POSTGRES_USER`) |
| Admin password | generated into Secret `weftplane-postgres-auth`, key `postgres-password` |
| Storage | PVC 8Gi, cluster default StorageClass, `PGDATA` in a subdirectory |

Override the datastore with `postgresql.enabled`, `postgresql.image.*`,
`postgresql.persistence.size` / `.storageClassName`, or
`postgresql.auth.existingSecret` (a Secret with the same
`postgres-password` key). Setting `postgresql.persistence.enabled=false`
uses an `emptyDir` — a dev posture, wiped on pod restart.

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
| Workload | Deployment + Service `weftplane-oci` |
| Address | `weftplane-oci:5000` |
| Image | `registry:2.8.3` |
| Storage | PVC 10Gi |
| Registry backend | `kind=distribution`, `url=http://weftplane-oci:5000`, anonymous |

This is the Registry component's blob/catalog backend, not a mirror of
GHCR. To use an external OCI registry instead:

```sh
--set ociRegistry.enabled=false \
--set registry.backend.url=https://your-registry.example.com \
--set registry.backend.existingSecret=registry-backend
```

The credentials Secret carries keys `backend-username` and
`backend-password`. Protect a self-hosted `distribution` backend with
**bcrypt** htpasswd (`apr1` hashes silently fail auth), and mirror the same
credentials into `registry.backend.existingSecret`.

### 2.3 External PostgreSQL

To use a managed Postgres instead of the embedded StatefulSet, disable it
and point the bootstrap hook at the external admin:

```sh
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.5 -n weftplane-system --create-namespace \
  --set postgresql.enabled=false \
  --set externalDatabase.enabled=true \
  --set externalDatabase.host=my-db.example.com \
  --set externalDatabase.adminSecret=my-db-admin \
  --set gateway.postgres.host=my-db.example.com
```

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

```sh
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.5 -n weftplane-system --create-namespace
```

The release name is `weftplane` and the documented namespace is
`weftplane-system`. Helm runs the pre-install `weftplane-secret-bootstrap`
hook, applies the release, then runs the post-install hooks
`weftplane-db-bootstrap` (database contract and DSN Secrets) and
`weftplane-gate-vwc-cabundle` (patches the Gate ValidatingWebhookConfiguration
`caBundle` from the bootstrap-created serving Secret — the Gate chart's
render-time lookup is necessarily empty on a first install, because Helm
renders every manifest before the pre-install hook creates that Secret);
`helm install` returns once the hook Jobs complete. Do **not** add `--wait`
to a first install: Helm would wait for the workloads before running the
post-install hooks, but the workloads mount DSN Secrets that `db-bootstrap`
creates, so `--wait` times out (`Progress deadline exceeded`) with the hooks
never running. On a slow link or a cold managed database, also raise Helm's
own timeout: the default `--timeout` is 5 minutes, which can expire before
the DB-bootstrap wait (`timeoutSeconds` 600 plus a 180-second
`activeDeadlineSeconds` margin). Pass `--timeout 15m` (at least
`timeoutSeconds + 180`). The `gate-vwc-cabundle` hook runs post-install,
**pre-upgrade**, post-upgrade, and post-rollback, keeping `caBundle` in sync
across upgrades and CA rotation — the pre-upgrade run refreshes `caBundle`
before Helm's server-side apply, so a rotated CA does not conflict with the
stored object. Hook resources are deleted on success (`hook-succeeded`),
so a successful install leaves no hook Job, ServiceAccount, Role or
ConfigMap behind; a failed hook Job and its logs are kept for diagnosis. No
secret material is stored in `values.yaml` or rendered as a literal.

### 3.1 What gets installed

| Component | Default | Notes |
|---|---|---|
| `core` | on | API 8081, internal policy listener 9443 |
| `gate` | on | fail-closed admission + policy on 9443 |
| `gateway` | on | agent data path 8443; internal mTLS 9443 |
| `lens` | on | ingest `lens-ingest:4318`; query API off by default |
| `registry` | on | 8080; backend = embedded `weftplane-oci` |
| `console` | on | 80; session pickup enabled |
| `fleet` | on | relay 9443; signing key auto-generated |
| `operator` | on | nine `agents.weftplane.io` CRDs; admission webhook |
| `studio` | **off** | enable after the first-run admin ([§6.9](#69-studio)) |
| `postgresql` (embedded) | on | `weftplane-postgres:5432` |
| `ociRegistry` (embedded) | on | `weftplane-oci:5000` |
| `ingress` | on | console/core/gateway (+studio when enabled); the registry Ingress is off by default |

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

# Ingress hosts were rendered.
kubectl -n weftplane-system get ingress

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
- `gateway.lens.ingestNamespace`
- `gateway.postgres.networkNamespace`
- `gateway.networkPolicy.gateCoreEgressNamespaces`
- `gateway.networkPolicy.studioIngressNamespaces`
- `studio.networkPolicy.allowedPeerNamespaces`

If Core, Gateway, or Lens run outside the release namespace, also list those
namespaces in `studio.networkPolicy.platformNamespaces`.

### 3.4 Disabling components

Every component has an `enabled` flag: `core.enabled`, `gate.enabled`,
`gateway.enabled`, `lens.enabled`, `registry.enabled`, `console.enabled`,
`fleet.enabled`, `operator.enabled`, `studio.enabled`, `postgresql.enabled`,
`ociRegistry.enabled`, `bootstrap.enabled`, `ingress.enabled`. Disable with
`--set <component>.enabled=false`; the per-component values in
[§6](#6-per-component-install) still apply to whatever remains enabled.

## 4. Generating key material

**You do not need to generate anything on the default path.** The
pre-install `weftplane-secret-bootstrap` hook generates the platform CA,
every serving and client certificate, the ES256 signing keys, the random
tokens, and the Postgres admin password, and creates each Secret only when
it is absent.

To reuse a pre-provisioned CA, create a Secret holding `ca.crt` and
`ca.key` and point the hook at it:

```sh
kubectl -n weftplane-system create secret generic weftplane-platform-ca \
  --from-file=ca.crt=ca.crt --from-file=ca.key=ca.key
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.5 -n weftplane-system --create-namespace \
  --set bootstrap.secretBootstrap.platformCASecret=weftplane-platform-ca
```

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
| `gate-serving-tls` | `tls.crt`, `tls.key`, `ca.crt` | secret-bootstrap | Gate serving + client CA |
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
| `lens-ingest-token` | `token` | secret-bootstrap | Gateway → Lens ingest |
| `weftplane-postgres-auth` | `postgres-password` | secret-bootstrap | embedded Postgres admin |
| `weftplane-core-db` | `url` | db-bootstrap | Core DSN |
| `gate-db` | `url` | db-bootstrap | Gate DSN |
| `gateway-db-creds` | `username`, `password` | db-bootstrap | Gateway DSN |
| `lens-db` | `dsn` | db-bootstrap | Lens DSN |
| `registry-db` | `dsn` | db-bootstrap | Registry DSN |
| `studio-db` | `url` | db-bootstrap (only when studio enabled) | Studio DSN |

`weftplane-core-bootstrap` (key `token`) is created by **Core itself** on
first start, not by a hook ([§8](#8-first-run-admin)).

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
| `backend.kind` | `distribution` | Production posture; `memory` loses the catalog on restart |
| `backend.url` | `http://weftplane-oci:5000` | Embedded OCI backend |
| `backend.username` / `.password` | empty | Embedded backend is anonymous |
| `postgres.existingSecret` | `registry-db` | Key `dsn`; schema migrations applied by the DB hook |

To point at an external OCI registry, disable the embedded one
(`ociRegistry.enabled=false`) and set `registry.backend.url` plus
`registry.backend.existingSecret` ([§2.2](#22-embedded-oci-registry-default)).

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
| `networkPolicy.apiserverIngressCIDR` | `0.0.0.0/0` | **Pin it** to your control-plane/apiserver CIDR in production |
| `networkPolicy.allowEgressCIDR` | `0.0.0.0/0` | Any destination on 443/6443/9443/5432 (`apiserverPodPorts` adds 6443 to this rule); **pin it** to your registry/DB CIDRs in production and, on post-DNAT CNIs, include node/pod destination IPs for apiserver access |
| `networkPolicy.apiserverPodPorts` | `[6443]` | Extra apiserver pod ports added to Gate's `networkPolicy.allowEgressCIDR` TCP egress rule for post-DNAT CNIs (Calico/Canal Service `:443` → node `:6443`); destination follows `allowEgressCIDR`, not always `0.0.0.0/0`; Gate chart 1.0.7 native, umbrella explicit default; `[]` omits port 6443 from the existing rule (rule remains); on post-DNAT CNIs `allowEgressCIDR` must cover node/pod destination IPs |

Gate >= 1.0.3 ships the `weftplane-gate-policy.weftplane.io`
ValidatingWebhookConfiguration as a regular chart resource when
`webhook.enabled` (default true) and `tls.secretName` are set. Its
`caBundle` is read from the `ca.crt` key of the serving Secret at render
time; on a first install that lookup is empty (Helm renders before the
pre-install hook creates the Secret), so the umbrella's
`weftplane-gate-vwc-cabundle` hook patches the `caBundle` from
`gate-serving-tls` immediately afterwards. That hook runs post-install,
pre-upgrade, post-upgrade, and post-rollback; the pre-upgrade run syncs
`caBundle` before Helm's server-side apply so CA rotation does not conflict.
Verify it is non-empty:

```sh
kubectl get validatingwebhookconfiguration weftplane-gate-policy.weftplane.io \
  -o jsonpath='{.webhooks[0].clientConfig.caBundle}' | wc -c   # > 0
```

Gate 1.0.5 declares `sideEffects: NoneOnDryRun` and writes nothing on
server-side dry runs.

### 6.3 Operator

| Value | Umbrella default | Notes |
|---|---|---|
| `webhook.enabled` | `true` | Renders the schema ValidatingWebhookConfiguration for eight of the nine CRDs (`sandboxruns` is schema-only) |
| `webhook.namespaceExclude` | `weftplane-system` | Deadlock avoidance |
| `policy.source` | `gate` | Releases render only after Gate stamps `PolicyCompliant` |
| `adapters.customAgent.enabled` | `false` | Requires digest-pinned `pullerImage` + `runtimeImage` |
| `adapters.kagent.enabled` | `false` | External kagent substrate prerequisite |
| `crdUpgrade.enabled` | `true` | Pre-upgrade CRD schema-diff gate |
| `networkPolicy.apiserverIngressCIDR` | `0.0.0.0/0` | **Pin it** to your control-plane/apiserver CIDR in production |
| `networkPolicy.allowEgressCIDR` | `0.0.0.0/0` | Broadly permissive egress; narrow it in production (on post-DNAT CNIs it must cover node/pod destination IPs) |
| `networkPolicy.apiserverPodPorts` | `[6443]` | Apiserver pod ports added as TCP egress to `networkPolicy.allowEgressCIDR` for post-DNAT CNIs; `[]`/`{}` opts out; ports render-time validated 1..65535. On post-DNAT CNIs `networkPolicy.allowEgressCIDR` must cover node/pod destination IPs, not just the Service VIP |

The nine `agents.weftplane.io` CRDs are installed from the operator
subchart's `crds/` directory on first install. Helm does not modify or
delete CRDs on upgrade or uninstall ([§12](#12-upgrades-and-rollback)).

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
| `networkPolicy.apiserverPodPorts` | `[6443]` | Extra apiserver pod ports allowed to `0.0.0.0/0` TCP alongside the pinned Service port 443 for post-DNAT CNIs; `[]` omits the extra rule |

Fleet's NetworkPolicy admits egress to Core in `networkPolicy.coreNamespace`
on `:9443`, the pinned apiserver Service port `:443`, extra apiserver pod
ports listed in `apiserverPodPorts` (default `[6443]`) to `0.0.0.0/0` TCP for
post-DNAT CNIs, and DNS in `kube-system`; `[]` omits the extra rule.

Single replica is the supported topology.

### 6.6 Lens

| Value | Umbrella default | Notes |
|---|---|---|
| `database.urlSecret` | `lens-db` | Key `dsn` |
| `ingestToken.create` / `.name` | `false` / `lens-ingest-token` | Created by the bootstrap hook |
| `queryTokens` | empty | **Query API disabled** — the 9443 query listener never opens without it |
| `cursorKey` | empty | Required with `queryTokens`; >= 32 chars |
| `otlpBindings` | empty | OTLP ingest fail-closed until configured |

Usage ingest (Gateway → Lens) works out of the box. To enable the query
API and the Console's Lens pages, set both `lens.queryTokens` and
`lens.cursorKey` **in a values file** — Helm's `--set`/`--set-json` mangle
JSON-valued keys (they render invalid JSON or Go map syntax), so a values
file is required. Then point `console.lens.queryUrl` at
`http://lens-api:9443` and give the Console a matching
`lens.queryTokenSecret`. Because the umbrella sets
`lens.ingestToken.create=false`, the Lens chart renders no
`otlp-bindings`/`query-tokens`/`cursor-key` keys; add them to the existing
`lens-ingest-token` Secret and restart Lens, or the pod stalls on the
missing keys. The token grammar and the full procedure are in
[Configuration §3](configuration.md#3-lens-telemetry).

### 6.7 Gateway

| Value | Umbrella default | Notes |
|---|---|---|
| `clusterName` | `weftplane` | **Set to your cluster's name** for run-lease signing |
| `gate.url` | `https://weftplane-gate:9443` | Always include the scheme |
| `gate.clientCertSecret` | `gateway-gate-client` | CN `sa/gateway` |
| `gate.caSecret` | `gate-serving-ca` | Verifies Gate's serving cert |
| `internalTls.secretName` | `gateway-internal-tls` | Internal mTLS listener (9443) |
| `internalTls.clientCASecret` | `gateway-internal-client-ca` | Client CA for internal mTLS |
| `agentTls.secretName` | empty | Agent listener 8443 is plaintext in-cluster by default. Set a TLS Secret to serve HTTPS on 8443 — the nginx/ALB Ingress preset then switches to an HTTPS backend (with istio, add a Gateway DestinationRule; see §7). The public Ingress terminates TLS only when `ingress.tls.enabled=true`. |
| `postgres.host` | `weftplane-postgres` | Durable budgets/leases |
| `postgres.database` | `weftplane` | Set explicitly when overriding |
| `postgres.credentialsSecret` | `gateway-db-creds` | Keys `username`, `password` |
| `postgres.networkNamespace` | `weftplane-system` | NetworkPolicy peer namespace |
| `lens.ingestURL` | `http://lens-ingest:4318/v1/ingest/usage` | Full path |
| `lens.ingestTokenSecret` | `lens-ingest-token` | Key `token` |
| `networkPolicy.gateCoreEgressNamespaces` | `[weftplane-system]` | Namespaces allowed to reach Gate/Core |
| `networkPolicy.studioIngressNamespaces` | `[weftplane-system]` | Studio's run/judge surfaces |
| `networkPolicy.apiserverPodPorts` | `[6443]` | Extra apiserver pod ports for post-DNAT CNIs (Calico/Canal Service `:443` → node `:6443`); destinations are pinned by `gateway.networkPolicy.apiserverPodCIDRs` (below); rendered only when `leaseKeys.secretName` is set; `[]` opts out for CNIs that preserve 443 |
| `networkPolicy.apiserverPodCIDRs` | `[0.0.0.0/0]` | Post-DNAT apiserver node/pod destination CIDR(s) for `apiserverPodPorts` (IPv4/IPv6, one `ipBlock` per CIDR); umbrella explicitly opts into any destination so post-DNAT CNIs work out of the box — **pin to the cluster's node/pod CIDR(s) in production**; the gateway chart fails render if ports are non-empty and this list is empty; `apiserverPodPorts: []` omits the rule |

The `internalTls` trio is required: the 9443 listener is mTLS-only and the
pod fails fast without it. `agentTls` is deliberately empty in-cluster;
exposing 8443 through an ingress (which terminates TLS) is the supported
external path ([§7](#7-exposure)). With istio, a TLS-enabled agent listener
(`agentTls.secretName` set) requires a DestinationRule (TLS `SIMPLE`) for the
Gateway Service, just like Studio; the chart does not render one.

### 6.8 Console

| Value | Umbrella default | Notes |
|---|---|---|
| `core.url` | `http://weftplane-core:8081` | The browser never reaches Core directly |
| `console.url` | `http://console.weftplane.local` | Public origin; change it if you change `ingress.domain`. The IdP redirect URI must be exactly `<console.url>/auth/callback` |
| `idp.authorizeUrl` | empty | Browser-facing IdP authorize endpoint; enables Console SSO with the next two |
| `idp.tokenUrl` | empty | BFF-facing token endpoint (called server-side; an in-cluster URL is fine) |
| `idp.clientId` | `wftctl` | Public client id registered with the IdP; `wftctl` is required for CLI login and works for Console SSO too. A Console-only IdP may use another id (match `config.idpAudience`) |
| `networkPolicy.idpNamespace` | empty | Namespace of an in-cluster IdP for Console egress; empty = any destination (public IdP) |
| `networkPolicy.idpPort` | `443` | IdP port for the egress policy; use `8080` for an in-cluster Keycloak or `5556` for Dex |
| `lens.queryUrl` | empty | `/v1/lens/*` routes 503 until Lens's query API is enabled |
| `pickupDisabled` | `"0"` | Session-pickup login is **enabled** (the component chart defaults it off) |
| `cookieSecure` | `"0"` | Demo-friendly for plain HTTP; set `"1"` behind TLS |
| `csp.upgradeInsecureRequests` | `false` | Plain-HTTP posture; set `true` behind TLS |
| `service.type` | `ClusterIP` | NodePort is an explicit override |

The umbrella's Console defaults are tuned for the HTTP quickstart. For a
TLS ingress, set `console.cookieSecure=1` and (optionally)
`console.csp.upgradeInsecureRequests=true`. To enable browser SSO, set
`console.idp.authorizeUrl`, `console.idp.tokenUrl`, and `console.idp.clientId`
together, and set `core.config.idpIssuer` (and usually
`core.config.idpAudience`); for an in-cluster IdP also set
`console.networkPolicy.idpNamespace` and `console.networkPolicy.idpPort`.
The full procedure, including a Keycloak worked example and a Dex lab alternative, is in
[Identity, SSO, and access](identity.md).

### 6.9 Studio

Studio is **disabled by default** because its service-principal credential
requires the first-run admin to exist. Studio 1.0.3 requires Core v1.0.9+
(umbrella 1.2.5 ships Core 1.0.10) for `workspaceId` workspace UUID selection
and authorization; chart 1.0.3 (`appVersion: 1.0.3`, image `v1.0.3`) is
vendored verbatim from the released Studio chart. Enable it after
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

3. Pin the Studio probe CIDR to your cluster's node/pod CIDR, then enable
   Studio:

   ```sh
   helm upgrade weftplane oci://ghcr.io/weftplane/weftplane \
     --version 1.2.5 -n weftplane-system --reuse-values \
     --set studio.enabled=true \
     --set studio.networkPolicy.probeCIDR=<node-or-pod-cidr>
   ```

The pre-upgrade `weftplane-secret-bootstrap` hook then creates `studio-tls`
(only if absent); the post-upgrade `weftplane-db-bootstrap` hook writes
`studio-db`. Studio serves **HTTPS on 9447** in-cluster; the nginx/ALB
presets set `backend-protocol: HTTPS` automatically. With istio, add a
DestinationRule (TLS `SIMPLE`) for the Studio Service (and for the Gateway
Service when `gateway.agentTls.secretName` is set) — the chart does not
render one. Studio's own NetworkPolicy admits API-port ingress from
`studio.networkPolicy.allowedPeerNamespaces` (default `[weftplane-system]`);
when ingress is enabled the umbrella additionally renders the additive
`<release>-studio-ingress-access` policy for the controller/LB (§7), so an
ingress controller in another namespace needs no extra value. Studio egress
admits Core/Gateway/Lens in the release namespace plus
`studio.networkPolicy.platformNamespaces`, and sandbox namespaces labeled
`weftplane.io/sandbox=true` on TCP 8080 (Service port 80 DNATs to adapter
port 8080).

## 7. Exposure

Ingress is **on** by default; there are no NodePorts. Each enabled public
component gets one Ingress:

| Host (default) | Service | Port |
|---|---|---|
| `console.<domain>` | `weftplane-console` | 80 |
| `core.<domain>` | `weftplane-core` | 8081 |
| `registry.<domain>` | `weftplane-registry` | 8080 — **off by default** (`ingress.services.registry.enabled=false`) |
| `gateway.<domain>` | `weftplane-gateway` | 8443 |
| `studio.<domain>` | `weftplane-studio` | 9447 (HTTPS), only when enabled |

`ingress.domain` defaults to `weftplane.local`. Override individual hosts
with `ingress.hosts.<name>` (e.g. `ingress.hosts.console=console.example.com`).

The registry Ingress is **off by default** because the Registry API has no
authentication: enabling it publishes an anonymous push/pull endpoint.
In-cluster components still reach the ClusterIP Service
(`weftplane-registry:8080`) and the embedded blob store
(`weftplane-oci:5000`). To expose it, set
`ingress.services.registry.enabled=true` and restrict the route with an
allowlist annotation under `ingress.services.registry.annotations` or a
NetworkPolicy. Any other component can be kept internal with
`ingress.services.<name>.enabled=false`.

**Controller presets.** `ingress.className` defaults to `nginx` (the most
common controller; the local dev cluster installs no ingress controller). Set it to your
controller's class name, or to `""` to defer to the cluster's default
IngressClass — that only works when the controller annotates its IngressClass
with `ingressclass.kubernetes.io/is-default-class: "true"`. ingress-nginx
installed from the plain manifests does not, and ignores class-less Ingresses
(all hosts 404). Presets are applied only when the class matches:

- **nginx**: registry `proxy-body-size: "0"`; gateway
  `proxy-read-timeout: "3600"` and `proxy-buffering: "off"`, plus
  `backend-protocol: HTTPS` when `gateway.agentTls.secretName` is set;
  studio `backend-protocol: HTTPS`.
- **alb**: `target-type: ip`, `scheme: internet-facing`, per-service
  `backend-protocol` (HTTP, HTTPS for Studio and for the Gateway when
  `gateway.agentTls.secretName` is set), and gateway
  `load-balancer-attributes: idle_timeout.timeout_seconds=3600`.
- **istio / other**: no presets — supply `ingress.annotations` yourself.
  Studio over istio additionally needs a DestinationRule (`trafficPolicy.tls.mode:
  SIMPLE`, with SNI/caCertificates as appropriate) for the Studio Service; the
  same is required for the Gateway Service when `gateway.agentTls.secretName`
  is set. Documented, not rendered.

**TLS.** Off by default. `ingress.tls.enabled=true` renders a per-host
`<host>-tls` TLS block; `ingress.tls.secretName` reuses one wildcard
Secret. `ingress.certManager.enabled=true` with
`ingress.certManager.clusterIssuer` adds the cert-manager annotation.
User annotations win over presets; per-service annotations go under
`ingress.services.<name>.annotations`.

**NetworkPolicy for the ingress path.** Gateway (`:8443`) and Studio
(`:9447`) ship NetworkPolicies that only admit in-cluster namespace peers.
An ingress controller in another namespace — and a cloud load balancer,
whose traffic originates outside every namespaceSelector — would be dropped,
surfacing as a 504 at the ingress. The umbrella renders an additive policy
(`<release>-gateway-ingress-access`, plus `-studio-ingress-access` when
Studio is enabled) admitting the controller/LB on exactly those ports; the
component policies still govern all other traffic and egress. Narrow the
source with `ingress.networkPolicy.controllerCIDR` (default `""` = any
source) or set `ingress.networkPolicy.allowController=false` when a
cluster-wide policy already admits the controller.

**EKS (ALB).** Set `ingress.className=alb`; use an EBS-backed StorageClass
for both datastores (`postgresql.persistence.storageClassName` and
`ociRegistry.persistence.storageClassName`, e.g. `gp3`); terminate TLS with
an ACM certificate ARN
(`alb.ingress.kubernetes.io/certificate-arn`) or cert-manager.

**AKS.** Set `ingress.className=nginx` (or `webapprouting` with the managed
add-on) and use an Azure Disk StorageClass for the embedded datastores.

**NodePort is an explicit override, never required.** Set
`console.service.type=NodePort` (and `service.nodePort` to pin) or the same
on another component. Do not `kubectl patch` a Service's type: the later
`helm upgrade` fails on the field-manager conflict
([Troubleshooting §4](troubleshooting.md#helm-upgrade-fails-with-a-spectype-field-manager-conflict)).

**The agent hub is not exposed by the umbrella Ingress.** Core's public
Ingress targets 8081; workload agents dial Core's **9443** listener, which
must be exposed as a **TLS-passthrough** Ingress or load balancer that does
not terminate TLS — the Agent verifies Core's serving certificate
([§9](#9-cluster-registration-and-the-agent)).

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
wftctl context set <ctx> server=http://core.weftplane.local workspace=default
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

**Console alternative.** The umbrella enables session pickup
(`console.pickupDisabled="0"`). Open the Console, paste the token into the
**Session pickup** form, and choose **Sign in with bootstrap token**. The
token is **single-use**: redeeming it in the Console burns it, so do not also
run `wftctl login --bootstrap-token`. With Core 1.0.6 and later the Console
pickup also provisions the default workspace, project, and admin binding; on
older Core it only opens a session, and you must create them yourself
([Configuration §1](configuration.md#1-workspaces-projects-and-roles)).

This `http://console.weftplane.local` path is the **local/demo** default
(plain-HTTP ingress). The token grants platform admin: for anything
non-disposable, enable `ingress.tls.enabled=true` or port-forward the Console
to `localhost` before redeeming, and keep the token out of argv (as above).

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

2. **Agent values.** Agent chart 1.0.5 derives most values itself:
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

   `--name` is an alias for `--cluster`; `--chart-version` defaults to 1.0.3
   in `wftctl` 1.0.8 (a known lag behind the current Agent chart 1.0.5) —
   pass `--chart-version 1.0.5` for the current Agent chart release;
   `--rolebinding-namespaces` overrides the auto-detected `wp-*` namespaces.
   If the bootstrap token is already burned (409), the command rotates it and
   continues, so register→install is safe. From a remote hub cluster add
   `--platform-kubeconfig` (and explicit CIDRs) as above. Or install the
   chart explicitly:

   ```sh
   helm install agent oci://ghcr.io/weftplane/weftplane-agent \
     --version 1.0.5 -n <ns> \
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
(current 1.0.5); only an explicit `rolebindingNamespaces` override needs a
chart upgrade.

## 10. Smoke checks

```sh
kubectl -n weftplane-system get pods            # all Running/Ready
kubectl -n weftplane-system get jobs            # empty on success; a failed hook Job remains
kubectl -n weftplane-system get svc             # ClusterIP only
kubectl -n weftplane-system get ingress         # console/core/gateway (+studio when enabled)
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
behaviour. Publish through Core 1.0.10's publish orchestration (inline or
staged) or the aligned Studio/`wftctl` publish flow to create the publish
record before expecting `PolicyCompliant`. Rendering into a runtime object
additionally needs an Operator adapter enabled — with none, the release's
`SyncFailed` condition carries `AdapterMissing` while listing and stamping
still work.

## 11. Air-gapped installs

Weftplane ships as standard OCI artifacts, so an offline install uses the
same chart through a mirror:

1. Mirror the **umbrella chart and its nine component charts** from
   `ghcr.io/weftplane` into your private registry with your normal OCI
   tooling. The Studio chart is vendored in the umbrella package; the other
   eight are OCI dependencies.
2. Mirror the images: the nine component images plus the Agent image
   (`weftplane-agent:v1.0.5`, for workload clusters), and
   `postgres:17.6-alpine`, `registry:2.8.3`, `alpine/k8s:1.31.4`, and
   `alpine/openssl:3.5.10` (the two hook images). Point Helm at the mirror
   and set each subchart's image repository/registry values.
3. Note the charts' image-pull-credential support differs: core, registry,
   gate, gateway, lens, operator, and studio accept an `imagePullSecrets`
   value; fleet, console, and agent do not, and the embedded Postgres/OCI
   and hook pods have no `imagePullSecrets` field. For a private mirror,
   deliver node-level credentials or serve those images from the mirror.
4. Pre-provision the datastore if you are not using the embedded one
   ([§2.3](#23-external-postgresql)) and distribute PKI out-of-band if you
   reuse a CA ([§4](#4-generating-key-material)).
5. Mirror the Gateway's provider egress endpoints (`providerEgress`) if
   agents must reach model APIs through the mirror.

There is no dedicated offline-bundle tooling published in the current
release — the registry-mirror pattern above is the documented path.

## 12. Upgrades and rollback

```sh
helm upgrade weftplane oci://ghcr.io/weftplane/weftplane \
  --version <new-version> -n weftplane-system --reuse-values
```

`--reuse-values` carries your existing overrides forward; without it, Helm
recomputes the values from the chart defaults plus any `--set`/`-f` you pass,
silently dropping earlier customizations.

- The pre-upgrade `weftplane-secret-bootstrap` hook creates only missing
  Secrets; existing ones are never overwritten. The post-upgrade
  `weftplane-db-bootstrap` hook is idempotent and reuses the passwords in
  existing DSN Secrets. Re-running an upgrade is therefore safe.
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
- Enabling Studio later is a normal upgrade
  (`--set studio.enabled=true`) once the first-run admin and `studio-sp`
  exist ([§6.9](#69-studio)).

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
