# Weftplane Platform Administration

This guide covers installing, configuring, and operating the Weftplane
platform on a Kubernetes cluster you control. It is cluster-agnostic:
every values key, secret key, and default below was verified against the
published component Helm charts. For the linear, copy-pasteable install
walkthrough, see [Installation](installation.md) — this page is the
reference.

Policy references:

- **Compatibility** — the supported Kubernetes window is N-2 minor
  versions (currently 1.33–1.35); the per-release component matrix and
  protocol pins are published in each release's notes (see e.g. the
  [v1.0.1 release](https://github.com/weftplane/weftplane/releases/tag/v1.0.1)).
- **Deprecation** — deprecations get at least two minor releases of
  notice; breaking changes require a major version (§D13 of the
  [platform design record](design/design-platform.md)). REST APIs are
  stable at `/v1`; CRD fields are never removed or repurposed within a
  version.

## 1. Overview

Weftplane is a Kubernetes-native control plane for the AI agent
lifecycle: publishing and discovering agents and their artifacts,
governing them with policy, deploying them to clusters, routing their
model and tool traffic, and metering the result.

### Component map

| Component | Chart (`oci://ghcr.io/weftplane/<chart>`) | Role |
|---|---|---|
| Core | `weftplane-core` | REST API server: workspaces, IAM, orchestration hub for the other services, **and the Weft Agent control-stream hub (port 9443)** |
| Registry | `weftplane-registry` | Artifact storage (OCI), search, curation, referral validation |
| Operator | `weftplane-operator` | `agents.weftplane.io` CRDs, controllers, runtime adapters (kagent first) |
| Gate | `weftplane-gate` | Policy engine: fail-closed admission, approvals, hash-chained audit |
| Fleet | `weftplane-fleet` | Multi-cluster placement and staged rollouts with abort |
| Agent | `weftplane-agent` | Runs in each workload cluster; egress-only connection to the management plane |
| Gateway | `weftplane-gateway` | Model routing, MCP proxying, A2A endpoint, budgets and run leases |
| Lens | `weftplane-lens` | Usage/telemetry ingest and query API |
| Console | `weftplane-console` | Web UI (BFF + SPA); talks to Core and Lens through its own backend |
| Studio | `weftplane-studio` | Agent authoring studio (drafts, evalsets, runs, grading) — optional add-on, no deploy/inference critical path |
| Umbrella | `weftplane` | Skeleton chart — declares no dependencies and installs no resources |

The CLI (`wftctl`) ships as a release binary, not a chart. Fleet and the
Agent are two charts from the same repository (`charts/fleet` and
`charts/agent`).

### How traffic flows

Four paths cover the platform (full detail in
[Architecture](architecture.md)):

1. **Control path** — Console or `wftctl` calls the Core REST API; Core
   dispatches to the other services. The Console never talks to
   Kubernetes directly, and agents never reach Core's browser surface.
2. **Reconcile path** — a CR write (from Core, GitOps, or `wftctl`)
   is reconciled by the Operator; Gate evaluates it at admission and its
   condition writer stamps `PolicyCompliant` on the status; once that
   condition is `True` the enabled adapter renders runtime resources.
3. **Data path** — agent pods send model/MCP/A2A traffic through the
   Gateway to external providers and servers.
4. **Cluster path** — the Weft Agent holds one outbound TLS connection
   to **Core's agent hub (port 9443)**; desired state flows down, status
   flows up.

**Trust boundary:** workload clusters are egress-only. Nothing in a
workload cluster exposes an inbound API to the management plane; the
Agent initiates all connectivity.

### Listener ports

Plan firewall and NetworkPolicy rules around these (all
chart-verified):

| Component | Port | Purpose |
|---|---|---|
| Core | 8081 | Public REST API, `/healthz`, `/readyz` |
| Core | 9443 | Internal mTLS listener for platform services **+ the agent hub (Weft Agents connect here)** |
| Registry | 8080 | HTTP API (TLS when `tls.secretRef` is set) |
| Gate | 8081 | Ops API (approvals, audit, policy) |
| Gate | 9443 | Admission webhook + eval/audit mTLS surface |
| Gateway | 8443 | Agent-facing (token-auth TLS) |
| Gateway | 9443 | Internal mTLS — **mTLS-only: the pod fails fast unless the full `internalTls` trio is configured** |
| Gateway | 8081 | Ops |
| Fleet | 9443 | Internal TLS API (Core's spoke connection) |
| Fleet | 8081 | Ops (`/healthz`, `/readyz`) |
| Lens | 4318 | OTLP/HTTP ingest |
| Lens | 4317 | OTLP/gRPC ingest |
| Lens | 9443 | Query API (mTLS-free but token-gated; opens only when configured) |
| Lens | 8081 | Ops |
| Studio | 9447 | TLS REST API (+ `/openapi.json`) |
| Studio | 8082 | Ops (`/healthz`, `/readyz`, `/metrics`) — the only unauthenticated surfaces |
| Console | — | Served through the ingress (or port-forward) |

## 2. Prerequisites

- **Kubernetes 1.33–1.35.** The platform follows the N-2 minor-version
  window (see the compatibility policy above). Compatibility has been
  validated on clusters through 1.37, but only the N-2 window
  (1.33–1.35) is the supported claim; the charts declare no
  `kubeVersion` constraint, so Helm will not stop you from installing
  elsewhere.
- **Helm 3.8+** (OCI registry support).
- **Postgres 14+** reachable from the cluster. Core, Registry, Gate,
  Lens, and the Gateway each take a DSN (the Gateway's is for its
  durable usage outbox).
- **Access to `ghcr.io/weftplane`.** Charts and images are published to
  `ghcr.io/weftplane` and pull **anonymously** — the org is public, so
  no `helm registry login` or image-pull credentials are needed unless
  you mirror artifacts into a private registry. If you do use a private
  registry: the core, registry, gate, gateway, lens, and operator charts
  accept an `imagePullSecrets` value; the fleet, agent, and console
  charts do not expose one — deliver node-level credentials or use a
  mirrored registry for those images.
- **An OIDC issuer** (recommended, not required). Without one, OIDC
  login is unavailable but bootstrap and API-token authentication still
  work — see §6.1.
- **`wftctl` 1.0.2** — from the [weftplane-cli v1.0.2 release](https://github.com/weftplane/weftplane-cli/releases/tag/v1.0.2)
  (multi-platform archives with SHA-256 checksums) or
  `go install github.com/weftplane/weftplane-cli/cmd/wftctl@v1.0.2`.
  `wftctl version` must print a release number — a
  binary printing `dev` is not a release build.
- **Sizing baseline** (single-cluster topology, from the platform design
  doc): control-plane services idle around ≤ 4 vCPU / 8 GiB combined;
  Postgres 2 vCPU / 8 GiB. Telemetry is the dominant load at scale.
  Chart resource defaults are listed in §4.12.

Deployment topologies: T0 (local kind dev — see the umbrella repo's
`make local-up`, not this guide), T1 (all components in one cluster),
T2 (management cluster plus workload clusters running Agent + Operator),
T3 (T2 with externalized datastores). This guide targets T1–T3.

## 3. Datastores and secrets

### 3.1 Datastore provisioning

Charts never take a database password as a plain value — every DSN is
supplied through a Secret. Provision Postgres (and, optionally, a
ClickHouse datastore and an OCI registry backend) **before** installing
the charts:

1. **Roles.** Each component gets its own login role; no component
   writes to another's schema. Component bootstraps run DDL at startup
   (schemas and tables), so the app roles need **object ownership**: a
   `NOLOGIN` owner role (`wp_ddl`) that every app role inherits via
   `IN ROLE wp_ddl`, plus **`GRANT CREATE ON DATABASE`** — a plain
   `GRANT ALL` on objects is not enough for bootstrap DDL:

   ```sql
   CREATE ROLE wp_ddl NOLOGIN;

   CREATE ROLE wp_core     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
   CREATE ROLE wp_gate     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
   CREATE ROLE wp_registry LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
   CREATE ROLE wp_lens     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
   CREATE ROLE wp_gateway  LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
   -- Studio owns the `studio` schema; CREATEROLE lets its migration provision
   -- the `studio` NOLOGIN role on first boot. Provision it only if you run Studio.
   CREATE ROLE wp_studio   LOGIN CREATEROLE PASSWORD '<strong-password>' IN ROLE wp_ddl;

   GRANT CREATE ON DATABASE postgres TO wp_core, wp_gate, wp_registry, wp_lens, wp_gateway, wp_studio;
   ```

   (The example uses the default `postgres` database with one schema per
   component; any single database works as long as each role gets
   `CREATE` on it.)

2. **ClickHouse.** The reference install provisions a ClickHouse
   datastore alongside Postgres. No released chart consumes ClickHouse —
   Lens stores telemetry in Postgres (§3.1 table below) and a columnar
   store is a design-direction item — so this datastore is optional
   forward-looking infrastructure.

3. **OCI registry backend.** For `backend.kind=distribution`, protect
   the backend with **bcrypt** htpasswd only: `apr1` hashes silently
   fail auth (`401`), and the `registry:2` image ships no `htpasswd`
   binary — generate the bcrypt entry with Postgres `pgcrypto`
   (`SELECT 'user:' || crypt('<password>', gen_salt('bf', 12));`) or
   any bcrypt tool, and mirror the credentials into the Registry chart's
   `backend.existingSecret` (keys `backend-username`,
   `backend-password`).

4. **Registry migrations.** Apply `migrations/001_registry_schema.sql`
   and `002_idempotency.sql` from the weftplane-registry repo before
   first use — the server does not self-apply them.

### 3.1.1 Per-service DSNs

Each service owns its own schema and its own DSN; no service writes to
another's schema. All DSNs are supplied through Secrets — the charts
never take a database password as a plain value.

| Service | Chart value | Secret key | Notes |
|---|---|---|---|
| Core | `database.existingSecret` | `url` | Chart default secret name `weftplane-core-db` |
| Gate | `postgres.existingSecret` | `url` | A configured-but-unreachable Postgres fails Gate's startup — see §7.1 |
| Registry | `postgres.existingSecret` | `dsn` | Apply the migrations under `migrations/` (see §3.1) before first use — the server does not self-apply |
| Lens | `database.url` / `database.urlSecret` | `dsn` | Set exactly one; if both are set, `database.url` takes precedence and `urlSecret` is ignored — the render fails only when neither is set |
| Gateway | `postgres.host` + `postgres.credentialsSecret` | `username`, `password` | Credentials Secret is required whenever `postgres.host` is set |

Use TLS-carrying DSNs in production (`sslmode` values that disable
encryption are dev-grade).

### 3.2 In-memory seams

Several components degrade to in-memory state when their durable store
is not configured. This is a deliberate dev posture — data is lost on
restart:

| Component | Unconfigured | Consequence |
|---|---|---|
| Registry | `backend.kind` left as `memory` | Catalog/artifacts held in-process; lost on restart |
| Registry | `postgres.existingSecret` unset | Catalog metadata in-memory |
| Gate | `postgres.existingSecret` unset | Approval and decision stores in-memory |
| Gateway | `postgres.host` unset | Budget/metering state in-memory; the usage outbox is **not** durable |

For production, configure the durable store for every component you
expect to survive a restart.

### 3.3 Secrets philosophy and matrix

Charts reference pre-provisioned Secrets; private key material is never
rendered by a chart. Two exceptions are created by their owning
component: Core writes the bootstrap Secret itself, and the Lens chart
renders the shared ingest-token Secret.

| Secret / ConfigMap | Created by | Keys | Consumed by |
|---|---|---|---|
| Core database | you | `url` | `database.existingSecret` (default `weftplane-core-db`) |
| Core signing | you | `pem`, `kid` (ES256) | `signing.existingSecret` (default `weftplane-core-signing`) |
| Core bootstrap | **Core** (first boot) | `token` | Single-use first-run admin token — §6.1 |
| Core TLS | you | `tls.crt`, `tls.key`, `ca.crt` | `tls.existingSecret`; the client-CA key verifies `sa/gate` |
| Core spoke clients | you | keys named as env vars: `CORE_GATE_CLIENT_CERT`, `CORE_GATE_CLIENT_KEY` (CN `sa/core` — Core dials Gate), `CORE_GATE_CA`, `CORE_AGENT_CA_CERT`, `CORE_AGENT_CA_KEY` (agent-issuing CA — hub registration fails without them), `CORE_FLEET_CLIENT_CERT`, `CORE_FLEET_CLIENT_KEY`, `CORE_FLEET_CA`; rotation keys `CORE_VERIFY_PEM_<kid>` | `extraEnvSecrets` (list of Secret names, exploded via `envFrom` — quote the bracket on the command line) |
| Gate serving TLS | you | cert + key + a client-CA key (named by `tls.clientCAKey`) | `tls.secretName` |
| Gate → Core client keypair | you | `tls.crt`, `tls.key` (CN `sa/gate`, signed by Core's client CA) | `core.tls.existingSecret` |
| Core client-CA bundle | you | `ca.crt` | `core.tls.clientCASecret` |
| Gate database | you | `url` | `postgres.existingSecret` |
| Registry backend credentials | you | `backend-username`, `backend-password` | `backend.existingSecret` |
| Registry TLS | you | `tls-cert`, `tls-key` | `tls.secretRef` |
| Registry database | you | `dsn` | `postgres.existingSecret` |
| Lens database | you | `dsn` | `database.urlSecret` |
| Lens ingest token | **Lens chart** | `token` (plus `tokens`, `otlp-bindings`, `query-tokens`, `cursor-key` variants) | Shared with the Gateway by name (`lens-ingest-token`) |
| Lens query tokens | you | supplied via `queryTokens` (rendered into the ingest Secret when `ingestToken.create=true`) | Gates the 9443 query listener |
| Gateway agent TLS | you | `tls.crt`, `tls.key` | `agentTls.secretName` (8443) |
| Gateway internal TLS + client CA | you | `tls.crt`, `tls.key`; client-CA key `ca.crt` | `internalTls.secretName`, `internalTls.clientCASecret` — **the trio is required: 9443 is mTLS-only and fails fast without it** |
| Gateway → Gate client cert | you | `tls.crt`, `tls.key` (CN-only leaf, CN `sa/gateway`) | `gate.clientCertSecret` |
| Gate serving CA | you | `ca.crt` | `gate.caSecret` |
| Gateway database credentials | you | `username`, `password` | `postgres.credentialsSecret` |
| Gateway lease keys | you | `current.pem` (plus `previous.pem` during rotation) | `leaseKeys.secretName` |
| Provider keys | you | one Secret per (workspace, provider): `wp-{workspace}-{provider}` | Gateway provider vault, in the `keysNamespace` (default `weftplane-keys`) |
| Fleet signing key | you | `cosign.key` | `signingKey.secretName` (default `weftplane-fleet-signing-key`) — **must exist before install**; the volume is always mounted |
| Fleet TLS | you | `tls.crt`, `tls.key`, `ca.crt` | `apiTLS.existingSecret` — the client-CA key is required: Fleet refuses to boot its TLS listener without one |
| Agent bootstrap Secret | you, from cluster registration (§6.3) | `token` | `cluster.bootstrapSecretRef` (default `weftplane-bootstrap`) |
| Platform CA ConfigMap | you (out-of-band PKI distribution) | `ca.crt` | `hub.ca.configMapRef` (default `weftplane-platform-ca`) — verifies **Core's** serving cert (the agent hub runs in Core on 9443) |

For `openssl` recipes that generate the private material above
(signing keys, TLS leaves, CA bundles), see
[Installation §4 — Generating key material](installation.md#4-generating-key-material).

### 3.4 Provider keys

Model-provider credentials live in dedicated Secrets, one per
(workspace, provider) pair, named `wp-{workspace}-{provider}` in the
namespace given by the Gateway's `keysNamespace` value (default
`weftplane-keys`), labeled `weftplane.io/gateway-credential` and
`workspace-id`. The Gateway reads them at request time; rotating a key
is a Secret update.

## 4. Installation

Every Secret named in these commands is created in
[Installation §5](installation.md#5-secrets-to-stage-before-install).

### 4.1 Tag semantics

Charts and images live in the same GHCR org but in different tag
spaces — this trips everyone eventually:

- **Charts use bare semver:** `--version 1.0.2`. All chart package
  names are the full repository names (`weftplane-core`, …,
  `weftplane-console`, `weftplane-studio`); the Lens chart is
  `weftplane-lens`. Components version independently — the current
  per-chart set is tabled in
  [Installation §1.1](installation.md#11-component-versions-current-release-set).
- **Images use a `v`-tag:** `ghcr.io/weftplane/<image>:v1.0.2`. Never
  pull an image at bare `1.0.2` — that tag belongs to the chart. One
  naming exception: the Console **image** package is bare `console`
  (`ghcr.io/weftplane/console:v1.0.5`); `weftplane-console` is the
  chart only. The Studio chart's default image tag is `v1.0.0` — the
  Studio image has no `v1.0.1`.

All images are multi-arch (linux/amd64 + linux/arm64).

### 4.2 Install order

Install in this order:

1. **Registry** — no dependencies.
2. **Gate** — needs Registry's URL (and Core's, for identity), and its
   own database.
3. **Operator** — CRDs must exist before any CR is applied.
4. **Core** — needs Registry and Gate URLs.
5. **Fleet** — needs Core's client identity; asserts Core connectivity
   on startup (it is installable only alongside Core).
6. **Agent** — needs the hub (**Core :9443**) reachable and a
   registration token from Core (§6.3).
7. **Lens** — independent; the Gateway consumes its ingest token.
8. **Gateway** — needs Gate (policy) and Lens (usage ingest).
9. **Console** — needs Core and (for dashboards) Lens.
10. **Studio** (optional) — needs Core's URL (+ the Gateway for run/judge
    surfaces).

The umbrella chart (`oci://ghcr.io/weftplane/weftplane`) installs
nothing and is not part of this flow.

### 4.3 Registry

```sh
helm install registry oci://ghcr.io/weftplane/weftplane-registry \
  --version 1.0.2 -n weftplane \
  --set backend.kind=distribution \
  --set backend.url=<your-oci-backend-url> \
  --set backend.existingSecret=registry-backend \
  --set postgres.existingSecret=registry-db
```

- `backend.kind` is `memory` (default) or `distribution`. Production
  needs `distribution` plus an OCI backend URL and credentials.
- TLS is off by default (chart port 8080); set `tls.secretRef` (keys
  `tls-cert`, `tls-key`) to enable it.
- Apply the registry schema migration (§3.1) before relying on it.

### 4.4 Gate

```sh
helm install gate oci://ghcr.io/weftplane/weftplane-gate \
  --version 1.0.4 -n weftplane \
  --set fullnameOverride=weftplane-gate \
  --set registry.url=http://weftplane-registry.weftplane.svc.cluster.local:8080 \
  --set core.url=https://weftplane-core.weftplane.svc.cluster.local:9443 \
  --set core.tls.existingSecret=gate-core-client \
  --set core.tls.clientCASecret=core-client-ca \
  --set tls.secretName=gate-serving-tls \
  --set tls.clientCAKey=ca.crt \
  --set webhook.enabled=true \
  --set conditionWriter.clusterScoped=true \
  --set roots.existingSecret=gate-roots \
  --set roots.keyringFile=/etc/weftplane-gate/roots/keyring.pem \
  --set roots.ociBackend=<your-oci-backend-url> \
  --set roots.ociCredentialsSecret=gate-oci-creds \
  --set policyClients=sa/gateway \
  --set postgres.existingSecret=gate-db
```

- **Fail-closed by design:** without `registry.url` every admission
  decision denies; without the client-CA key on the serving secret,
  Gate refuses eval/audit/approval traffic on 9443 (only the
  cert-less webhook and `/healthz` answer).
- **Chart-shipped admission webhook (gate >= 1.0.3).** With
  `webhook.enabled=true` (default) and `tls.secretName` set, the chart
  renders `weftplane-gate-policy.weftplane.io` as a regular resource:
  CREATE/UPDATE on `agentreleases`, `agentdefinitions`, and
  `mcpartifacts` in all namespaces, `failurePolicy: Fail`, posting to
  `/admission` on the admission port. `caBundle` is copied from `ca.crt`
  in the `tls.secretName` Secret — stage it **before** install. The owner
  annotation `weftplane.io/webhook-owner: gate` identifies the config as
  Gate-owned (design-gate §5.1) but is **not** the probe key. Gate >= 1.0.4
  declares `sideEffects: NoneOnDryRun` and writes nothing on server-side
  dry runs. Core's §7.9 enforcement-presence probe **always** lists all
  ValidatingWebhookConfigurations, requiring one with `failurePolicy:
  Fail` covering CREATE/UPDATE on `agents.weftplane.io/v1alpha1`
  `agentreleases`; only the reachability leg varies. With `CORE_GATE_URL`
  set (the documented install) it issues an HTTPS `GET <gate>:9443/healthz`
  verified against `CORE_GATE_CA` when set (the decide-channel PEM;
  **Core >= 1.0.5** accepts a PEM body or a mounted-Secret path, 1.0.4 a
  PEM body only; Core <= 1.0.3 verifies against system roots, fails, and
  reports enforcement absent). With `CORE_GATE_CA` empty or unparsable
  the probe keeps the system-root client — verification fails, which is
  fail-closed, never an insecure skip. With `CORE_GATE_URL` empty the
  reachability leg is a TCP dial to the VWC's Service endpoint.
  `core_policy_admission_present` is 1 only while the
  probe passes; it runs at startup and every 5 minutes (restart the Core
  pod, or wait, after an upgrade). While it fails, Core's own
  AgentRelease-creating API refuses with 503
  `policy-enforcement-absent` unless the **Core** chart sets
  `config.policyEnforced: "false"` (`POLICY_ENFORCED`) — the standalone
  bypass; set it as a **string** (values file `policyEnforced: "false"`,
  or `--set-string config.policyEnforced=false`) because a bare
  `--set config.policyEnforced=false` is a boolean and renders no env
  var (silent no-op). The Operator's `policy.source: none` does not
  change Core's refusal. Upgrading from <= 1.0.2 adds the VWC; an
  out-of-band VWC of that name must be adopted, not deleted — annotate
  `meta.helm.sh/release-name`/`release-namespace` and label
  `app.kubernetes.io/managed-by: Helm` so `helm upgrade` can adopt it
  (deleting first opens a fail-open admission window; see
  [Installation §6.2](installation.md#62-gate)). `webhook.enabled=false`
  is an escape hatch only for admission wired out-of-band.
- **Resource names.** The gate chart's fullname helper renders
  `<release>-<chart>` (release `gate` → `gate-weftplane-gate`), which
  would miss every cross-chart URL — hence
  `fullnameOverride=weftplane-gate`. Registry and Core pin their
  fullname in-chart (`weftplane-registry` / `weftplane-core`), so those
  references are release-name independent.
- `conditionWriter.clusterScoped=true` is required for full-platform
  installs — the default (`namespaces=[]`, clusterScoped false) renders
  the writer ClusterRole with **no binding**, so releases in
  operator-materialized `wp-sbx-*` namespaces never get
  `PolicyCompliant` and park `PolicyBlocked`.
- `policyClients` values are byte-exact Kubernetes service-account
  principals (e.g. `sa/gateway`) and only mount when a client CA is
  configured.
- `gateServiceAccount` is a full principal string. Unset, the chart
  computes it from the release namespace and the rendered ServiceAccount
  name (`system:serviceaccount:<namespace>:<release>-weftplane-gate`),
  so the pin matches the pod's identity under any release name or
  namespace; set it explicitly only to pin a different identity.
- Signature-verification policy rules additionally need the `roots`
  block (cosign keyring, Rekor/Fulcio files, identity allowlist, OCI
  pull credentials); rules that cannot be evaluated deny fail-closed —
  so set `roots.existingSecret=gate-roots` (cosign `keyring.pem`),
  `roots.keyringFile`, `roots.ociBackend`, and
  `roots.ociCredentialsSecret=gate-oci-creds` as in the command.

### 4.5 Operator

```sh
helm install operator oci://ghcr.io/weftplane/weftplane-operator \
  --version 1.0.2 -n weftplane \
  --set webhook.enabled=true \
  --set policy.source=gate
```

- The chart ships the **nine** `agents.weftplane.io` CRDs
  (`agentdefinitions`, `agentfleets`, `agentpolicies`, `agentprompts`,
  `agentreleases`, `agentskills`, `agentworkflows`, `mcpartifacts`,
  `sandboxruns`).
- **Enable the validating webhook (`webhook.enabled=true`) for any
  full-platform install.** It defaults off so the Operator can run
  standalone. Chart 1.0.2 ships admission complete from `helm install`
  alone: the serving-cert Secret and the ValidatingWebhookConfiguration
  render as regular chart resources — no post-install hook, no
  `kubectl` post-steps — with one rule per served path across **eight**
  of the nine CRDs (`sandboxruns` is intentionally not webhook-gated —
  no validator is registered for it) and `webhook.failurePolicy` from
  values (default `Fail`).
- The serving-cert Secret (`weftplane-operator-webhook-cert` — the
  chart's fullname, independent of the release name) is the source of
  truth: upgrades **reuse** the stored CA pair, so admission never gaps
  mid-roll. Deliberate rotation = delete that Secret, then `helm
  upgrade` — a fresh pair is minted and the VWC `caBundle` updated in
  the same apply.
- `webhook.namespaceExclude` (default `weftplane-system`) and the
  release namespace are both excluded from the VWC's namespaceSelector
  (self-install deadlock avoidance).
- `policy.source` is `none` (default) or `gate`. Point it at Gate for
  full-platform installs.
- The kagent adapter (`adapters.kagent.enabled=true`) and the custom
  agent adapter (`adapters.customAgent.enabled=true`) both default
  off and **fail fast at startup** unless their images are
  digest-pinned (`name@sha256:<64-hex>`). The kagent Substrate
  controller is an external prerequisite the chart does not install
  (installed separately, e.g. via the kagent CLI).
- **Runtime adapters.** The release controller needs an adapter; with
  none enabled (the default) every AgentRelease fails closed with
  `AdapterMissing`. Enable `adapters.kagent.enabled=true` for
  kagent-backed runtimes — the render additionally **requires**
  `adapters.customAgent.runtimeImage` digest-pinned (`name@sha256:<64
  hex>`; the default Harness's `workload.image` is that same pin) and a
  non-empty `adapters.kagent.harness.workloadCommand`; set
  `adapters.kagent.gatewayEndpoint=<gateway endpoint>` for
  `provider: Gateway` profiles (`workerPool.workerImage` is already
  digest-pinned by default). Admission, stamping, and listing work
  without an adapter.
- `watchNamespaces` empty (default) means cluster-scoped. Setting it
  switches to namespaced RBAC, and the list **must** include the
  release namespace or the render fails.

### 4.6 Core

```sh
helm install core oci://ghcr.io/weftplane/weftplane-core \
  --version 1.0.5 -n weftplane \
  --set config.registryURL=http://weftplane-registry.weftplane.svc.cluster.local:8080 \
  --set config.gateURL=https://weftplane-gate.weftplane.svc.cluster.local:9443 \
  --set config.fleetURL=https://weftplane-fleet.weftplane.svc.cluster.local:9443 \
  --set config.idpIssuer=<your-oidc-issuer> \
  --set tls.existingSecret=weftplane-core-tls \
  --set 'extraEnvSecrets[0]=core-spoke-clients'
```

- `config.registryURL` is **required in-cluster** — Core fails fast at
  startup without it.
- `config.gateURL` must point at Gate's **admission** port 9443, not
  its ops port 8081. With it set, Core arms the §7.9
  enforcement-presence probe (HTTPS `/healthz`, verified against
  `CORE_GATE_CA` when set; Core >= 1.0.5 accepts a PEM body or a mounted
  path, 1.0.4 a PEM body only; an empty/unparsable CA keeps system roots
  and fails verification — fail-closed, never skipped). Core <= 1.0.3
  fails TLS verification against the platform-CA cert and reports absent.
- `config.fleetURL` unset disables the fleet relay; when set, it must
  be TLS (Core refuses a plaintext fleet URL in-cluster).
- The TLS secret's client-CA key verifies platform callers; the
  expected client identity defaults to `sa/gate` (`tls.clientIdentity`).
- Database and signing Secrets default to `weftplane-core-db` (key
  `url`) and `weftplane-core-signing` (keys `pem`, `kid`).
- `trustedProxyHops` controls how strictly `X-Forwarded-For` is
  validated when Core sits behind a proxy.
- Without `config.idpIssuer`, OIDC routes return 503
  (`oidc-unconfigured`), but bootstrap and API-token auth work (§6.1).
- Core 1.0.3 additions: `GET /v1/clusters` returns
  `[{id, name, status, lastSeen}]` from the cluster store, and staged /
  submitted bootstrap tokens are trimmed server-side (whitespace in a
  staged token no longer breaks the hash comparison — see §6.1).
- Core 1.0.4 fixes the §7.9 probe's TLS trust: the `GET /healthz` against
  `CORE_GATE_URL` now verifies Gate's chain with `CORE_GATE_CA` (the same
  PEM the decide channel uses) instead of system roots, so a
  platform-CA-signed cert no longer reads as enforcement absent.

### 4.7 Fleet

```sh
helm install fleet oci://ghcr.io/weftplane/weftplane-fleet \
  --version 1.0.2 -n weftplane \
  --set apiTLS.existingSecret=fleet-tls \
  --set networkPolicy.coreNamespace=weftplane
```

- **Single replica is the supported topology:** `replicaCount > 1` fails
  the render unless `leaderElection.enabled=true` — but leader election
  is not implemented (the flag is a guard, not a feature), and a
  leader-gate-only pair still drops follower-landed status (§8). Do not
  scale Fleet past one replica.
- The signing-key Secret (default `weftplane-fleet-signing-key`, key
  `cosign.key`, mounted at `/var/run/weftplane/signing`) must exist
  before install — the pod always mounts it.
- Fleet state lives in the `weftplane-fleet-state` ConfigMap. Deleting
  it resets fleet state; Fleet's RBAC can patch and update it by name
  but cannot recreate it. See §7.3.

### 4.8 Agent (workload clusters)

The Agent's hub is **Core**: `hub.endpoint` points at Core's internal
9443 listener (the ConnectRPC + agent hub), reached from the workload
cluster via TLS-passthrough ingress. The Agent needs a registration
token and the hub CA **before** install — do §6.3 first, then:

```sh
kubectl create namespace wp-prod
helm install agent oci://ghcr.io/weftplane/weftplane-agent \
  --version 1.0.2 -n wp-prod \
  --set hub.endpoint=<core-host>:9443 \
  --set cluster.name=<registered-cluster-name> \
  --set networkPolicy.apiserverCidr=<apiserver-cidr> \
  --set networkPolicy.hubCidr=<hub-cidr>
```

- **`cluster.name` must be set explicitly** — make it the name you
  registered via `POST /v1/clusters` (§6.3). (The chart comment
  suggesting that an unset name is read from the bootstrap Secret
  describes an unimplemented fallback.)
- `hub.endpoint` and the two egress CIDRs are **required** (render
  fails without them) unless `networkPolicy.allowAnyEgress=true` —
  pinned egress is the default and recommended posture.
- `rolebindingNamespaces` is an install-time requirement: it must list
  every `wp-*` namespace that will receive delivered work (omit unless
  you have additional receiving `wp-*` namespaces). The Agent
  cannot create RoleBindings at delivery time; missing namespaces
  fail with Forbidden at server-side-apply. The agent's own release
  namespace is always covered — do **not** list it there (a second
  same-named RoleBinding with a different `roleRef` is rejected by
  server-side apply over the immutable field). New receiving namespaces
  therefore require a chart upgrade (or add them at install).
- The bootstrap Secret (default `weftplane-bootstrap`, key `token`)
  and platform-CA ConfigMap (default `weftplane-platform-ca`, key
  `ca.crt`) must exist in the target namespace before install; the
  Agent refuses to boot its TLS connection without the CA bundle.
- Credentials persist to a PVC (`storageClass` unset uses the cluster
  default; a dynamic provisioner is required). The credential
  **must** survive rescheduling — the bootstrap token burns at
  registration and cannot be re-issued (§7.3).
- `signerKeys.secretName` unset means observe mode: signature-bearing
  deliveries warn and pass. Setting it (keys `cosign.pub` and
  `cosign.next.pub`) enforces signatures; a missing key file fails
  boot.
- `apiserverPort` defaults to 443. On CNIs that rewrite the API-server
  service (post-DNAT), set it to the port the Agent should use.
- `capabilities` defaults to `[log-proxy]` (pods' log streaming for
  managed `wp-*` namespaces).

### 4.9 Lens

```sh
helm install lens oci://ghcr.io/weftplane/weftplane-lens \
  --version 1.0.1 -n weftplane \
  --set fullnameOverride=weftplane-lens \
  --set database.urlSecret=lens-db \
  --set 'queryTokens=[{"token":"<query-token>"\,"class":"human"\,"scopes":["platform"]}]' \
  --set cursorKey=<32+-char-random>
```

- `database.url` and `database.urlSecret` — set exactly one; if both
  are set, `database.url` silently takes precedence. The render fails
  only when neither is set.
- The chart renders the shared ingest Secret `lens-ingest-token`
  (keys `token` and friends) by default; the Gateway reads it by
  name. Set `ingestToken.create=false` to supply your own.
- Usage ingest (`/v1/ingest/usage`) is live by default. OTLP trace
  ingest is fail-closed until `otlpBindings` is configured.
- The 9443 query listener **never opens** unless both `queryTokens`
  (JSON array of `{token, class, scopes}`) and `cursorKey` (≥ 32
  chars, re-validated at load — an invalid one exits non-zero) are
  set. The Console's Lens integration needs one of these
  platform-scope query tokens.
- **`queryTokens` must use escaped commas (`\,`) exactly as shown** —
  Helm's set-parser eats bare commas; `--set-json` renders garbage
  because the template pipes the raw string through `| quote`. Grammar:
  `class` is `human` or `internal`; scopes are `platform`,
  `workspace:{uuid}`, or `project:{uuid}` (a bare `*` is rejected).
- `serviceNames` (`lens-ingest`, `lens-api`) are a cross-component
  contract — keep them stable.

### 4.10 Gateway

```sh
helm install gateway oci://ghcr.io/weftplane/weftplane-gateway \
  --version 1.0.1 -n weftplane \
  --set fullnameOverride=weftplane-gateway \
  --set gate.url=https://weftplane-gate.weftplane.svc.cluster.local:9443 \
  --set gate.clientCertSecret=gateway-gate-client \
  --set gate.caSecret=gate-serving-ca \
  --set agentTls.secretName=gateway-agent-tls \
  --set internalTls.secretName=gateway-internal-tls \
  --set internalTls.clientCASecret=gateway-internal-ca \
  --set postgres.host=<postgres-host> \
  --set postgres.database=postgres \
  --set postgres.credentialsSecret=gateway-db-creds \
  --set lens.ingestURL=http://lens-ingest.weftplane.svc.cluster.local:4318/v1/ingest/usage \
  --set lens.ingestTokenSecret=lens-ingest-token \
  --set lens.ingestNamespace=weftplane \
  --set lens.ingestPort=4318 \
  --set 'networkPolicy.gateCoreEgressNamespaces[0]=weftplane' \
  --set 'networkPolicy.studioIngressNamespaces[0]=weftplane' \
  --set clusterName=<this-clusters-name> \
  --set leaseKeys.secretName=gateway-lease-keys
```

- **Port 9443 is mTLS-only and fails fast without the `internalTls`
  trio.** The internal listener requires the server cert/key Secret
  **and** the client-CA Secret — `WFP_INTERNAL_TLS_CERT`,
  `WFP_INTERNAL_TLS_KEY`, and `WFP_INTERNAL_TLS_CLIENT_CA` must all be
  set, or the pod refuses to serve. Do not assume an unconfigured 9443
  merely loses mTLS callers.
- **`networkPolicy.gateCoreEgressNamespaces` defaults to
  `[weftplane-system]`** — set it to `weftplane` for a co-located
  install, or the gateway cannot reach Gate/Core on :9443 and policy
  fetches fail.
- **`networkPolicy.studioIngressNamespaces` defaults to `[]`** —
  Studio's run/judge surfaces dial the token-auth listener (:8443) from
  the Studio namespace; list it (`weftplane` here) whenever Studio
  `executor.enabled`/run surfaces are used, or those calls are
  NetworkPolicy-denied.
- **Set `postgres.database` explicitly** — empty derives the database
  name from the username (`wp_gateway`), which does not exist →
  CrashLoop `database "wp_gateway" does not exist`.
- `lens.ingestURL` is the **full path** including `/v1/ingest/usage`.
- `agentTls.secretName` (8443) should always be set — unset renders a
  plaintext agent listener with a loud warning (dev posture; unlike
  9443 this does **not** fail fast).
- Lease tokens need `leaseKeys.secretName` and `clusterName` (and
  Postgres). `clusterName` must name *this* cluster — names that
  reference another cluster never verify.
- `replicaCount` defaults to 2 with a PDB of `minAvailable: 1`.

### 4.11 Console

```sh
helm install console oci://ghcr.io/weftplane/weftplane-console \
  --version 1.0.5 -n weftplane \
  --set fullnameOverride=weftplane-console \
  --set lens.queryUrl=http://lens-api.weftplane.svc.cluster.local:9443 \
  --set lens.egressNamespace=weftplane \
  --set lens.queryTokenSecret=lens-query-token
```

- `core.url` defaults to `http://weftplane-core.weftplane.svc.cluster.local:8081`.
  The browser never reaches Core directly — the Console's backend
  proxies everything (Core serves no CORS).
- `lens.queryUrl` empty means `/v1/lens/*` endpoints return 503. The
  query token is platform-scope and stays in the backend; the SPA
  never sees it.
- `lens.egressNamespace` defaults to `lens` — set it to Lens's
  namespace (`weftplane`) or the console→Lens query path is
  NetworkPolicy-blocked.
- `service.type` (default `ClusterIP`) and `service.nodePort` (new in
  1.0.5) expose the BFF directly — prefer the ingress, or a dedicated
  Helm-unmanaged Service; see §7.1 for why chart-owned Services must
  not be `kubectl patch`ed.
- `csp.upgradeInsecureRequests` (default `true`, new in 1.0.5) wires the
  `upgrade-insecure-requests` CSP directive. Behind TLS, leave it on.
  For plain-HTTP exposure (demo NodePorts) set it `false` — otherwise
  the SPA upgrades its own assets to HTTPS and never loads.
- `ingress.enabled` defaults true with class `nginx` and host
  `console.weftplane.local` (TLS off by default) — set `ingress.host`
  and TLS for production, or disable and front the service yourself.
- `cookieSecure` defaults to `"1"` — correct behind TLS. Only set
  `"0"` for plain-HTTP demos.
- `pickupDisabled` defaults `"1"` — session pickup is off in the
  shipped posture; set `"0"` to enable the bootstrap-token login path.
- `networkPolicy.profile` is `core` (default: DNS + Core egress to
  `coreNamespace:corePort`, plus Lens egress to
  `lens.egressNamespace:egressPort` when `lens.queryUrl` is set, plus
  :443 any-destination when `idp.authorizeUrl` is set) or `open` (dev
  posture).

### 4.12 Studio (optional)

```sh
helm install studio oci://ghcr.io/weftplane/weftplane-studio \
  --version 1.0.1 -n weftplane \
  --set fullnameOverride=weftplane-studio \
  --set tls.existingSecret=studio-tls \
  --set database.existingSecret=studio-db \
  --set core.url=http://weftplane-core.weftplane.svc.cluster.local:8081 \
  --set core.servicePrincipal.existingSecret=studio-principal
```

- One Deployment serves the TLS REST API on **9447** (`/openapi.json`)
  and the unauthenticated ops surface on **8082** (`/healthz`,
  `/readyz`, `/metrics`).
- `tls.existingSecret` (keys `tls.crt`/`tls.key`) is **required
  in-cluster** — the process refuses to serve without TLS material
  (fail fast). `core.url` is required in-cluster too (authn has no
  JWKS source otherwise).
- `database.existingSecret` (key `url`) points at the `wp_studio` DSN;
  the first boot's migrations create the `studio` schema and — when the
  connecting role has CREATEROLE — the `studio` NOLOGIN role with
  grants on that schema only. Issue a login role afterward:
  `CREATE ROLE studio_login LOGIN PASSWORD '<from your secret manager>'; GRANT studio TO studio_login;`
- `core.servicePrincipal.existingSecret` (key `credential`) carries the
  `sa/studio` credential for Core/Gateway calls — a **Core-issued API
  token** for a service account bound in the workspace (mint it via the
  REST flow in [Installation §5](installation.md#5-secrets-to-stage-before-install);
  there is no register-with-Core API). The ServiceAccount has
  `automountServiceAccountToken: false` and the chart renders **no
  RBAC rules** — Studio issues no API-server calls.
- `gateway.url` enables the token exchange + infer surfaces (unset =
  run/judge disabled); the exchange credential is a projected
  service-account token (audience `weftplane-gateway`).
- `executor.enabled` turns on the run lifecycle driver — requires
  `core.url`, the principal Secret, `gateway.url`, and `executor.evalModel`
  (rendered as `STUDIO_EVAL_MODEL`; the API fail-fasts at boot without it:
  "executor: STUDIO_EVAL_MODEL is required when STUDIO_EXECUTOR_ENABLED is
  set: eval sessions have no model"). It is a single-writer loop: **keep
  `replicaCount` at 1 when enabled** (the template refuses to render
  otherwise; default replicaCount is 2). The Studio service account must
  carry **both** `publisher` and `author` workspace bindings when the
  executor is enabled — the executor POSTs `/v1/sandboxes` as the same
  principal, and `author` supplies sandbox.read/sandbox.write (publisher
  alone is 403 policy-denied on sandbox calls; see
  [Installation §5](installation.md#5-secrets-to-stage-before-install)).
- `service.type` / `service.nodePort` (new in 1.0.1) expose the API
  port — mind the NetworkPolicy: the API port admits only the release
  namespace plus `networkPolicy.allowedPeerNamespaces`, so pin your
  ingress source or the NodePort is dead from outside.
- `networkPolicy.databaseCIDR` (Postgres egress, port-pinned 5432) and
  `networkPolicy.probeCIDR` (kubelet probes on the ops port) are
  wide/placeholder by default — pin both per cluster in production.

### 4.13 Resource defaults

Chart defaults (requests → limits), useful for capacity planning:

| Chart | Requests | Limits |
|---|---|---|
| Core | 100m / 128Mi | 500m / 256Mi |
| Registry | 100m / 128Mi | 500m / 256Mi |
| Gate | 250m / 256Mi | 1 / 512Mi |
| Operator | 100m / 128Mi | 1 / 512Mi |
| Fleet | 100m / 128Mi | 1 / 512Mi |
| Agent | 50m / 64Mi | 500m / 256Mi |
| Lens | 200m / 256Mi | 1 / 512Mi |
| Gateway | 500m / 512Mi | 2 / 1Gi |
| Console | 50m / 64Mi | (memory) 256Mi |
| Studio | 100m / 128Mi | 500m / 256Mi |

## 5. Configuration

### 5.1 TLS and PKI

The platform's internal conventions:

- **Client identities.** Service-to-service callers present leaf certs
  with well-known CNs: `sa/core` (Core → Gate), `sa/gate` (Gate → Core
  and the default `tls.clientIdentity` Core expects), `sa/gateway`
  (Gateway → Gate, CN-only leaf). The Gateway's internal listener
  additionally accepts only principals in `internalAllowedSAs`.
- **Client CAs.** Each mTLS listener verifies callers against a
  client-CA bundle you supply (`tls.clientCAKey` on Gate's serving
  secret; `ca.crt` on Core's TLS secret; `internalTls.clientCASecret`
  on the Gateway; `apiTLS` client CA on Fleet). Gate treats a missing
  client CA as "no mTLS callers" — `policyClients` will not mount.
- **Hub CA distribution.** The Agent verifies **Core's** serving cert
  against the `weftplane-platform-ca` ConfigMap — the agent hub runs
  in Core on port 9443. The ConfigMap is distributed out-of-band with
  your normal PKI process; there is no in-chart CA automation; bring
  your own issuance and distribution.
- **Dev-grade plaintext postures** (each labeled in chart docs):
  Registry without `tls.secretRef` (port 8080), the Gateway without
  `agentTls.secretName` (plaintext 8443 listener — 9443 behaves the
  opposite way: it fails fast without its trio), and the Console
  with `cookieSecure="0"`. None of these belong in production.
- **Lease keys.** The Gateway signs run leases with
  `leaseKeys.current.pem`; `previous.pem` is honored during the
  90-day dual-key overlap. Both live in the `leaseKeys.secretName`
  Secret and require `clusterName` to be set.

### 5.2 Identity and access

- **OIDC.** Set `config.idpIssuer` (and optionally `config.idpAudience`,
  default `weftplane-core`) on Core. Without an issuer, OIDC routes
  return 503 but bootstrap and API-token auth keep working. `wftctl
  login` performs the OIDC device flow; `wftctl login
  --bootstrap-token` covers first-run onboarding (the token is read at
  the no-echo prompt — §6.1).
- **API tokens.** Tokens carry mandatory expiry — the default is 90
  days, capped at 365.
- **Deny-by-default.** Every enforcement point (Core API, Gate
  admission, Gateway runtime, control stream) denies actions with no
  matching allow rule.
- **Console auth.** The Console's `idp` block (`authorizeUrl`,
  `tokenUrl`, `clientId`) enables the authorization-code + PKCE flow;
  leaving it empty disables browser login. Session pickup is disabled
  by default (`pickupDisabled="1"`).
- **Proxy awareness.** `trustedProxyHops` on Core controls strict
  `X-Forwarded-For` validation when deployed behind a reverse proxy.

### 5.3 Policy

- Policy evaluation for deploys is Gate's evaluation pipeline; with
  `policy.source=gate` the Operator renders a release only once Gate has
  stamped `PolicyCompliant=True` on it (default `none` — standalone
  Operator installs run without policy evaluation, an explicit
  trade-off the chart warns about).
- Policy packs load from `policyPacksFile` (wired as `GATE_POLICIES_FILE`
  only — the chart mounts no file; see
  [Configuration §4.1](configuration.md#41-policy-packs) for the
  ConfigMap/patch recipe). Absent a matching policy, every matched
  CREATE/UPDATE that passes the baseline is denied by
  `gate.baseline.default-deny` — including pinless-inline
  `AgentDefinition`s, which are exempt from the digest/publish baseline
  only (artifact-bearing writes with no Registry record are refused
  earlier by the baseline's publish-committed rules). Signature-verification rules also need
  the `roots` block (cosign keyring, Rekor log, Fulcio roots, identity
  allowlist). A rule that cannot be evaluated denies fail-closed — an
  unevaluable policy is never a pass.
- Gate's condition writer (on by default, `conditionWriter.enabled`)
  stamps `PolicyCompliant` (and related conditions) on CR status after
  admission. **Set `conditionWriter.clusterScoped=true` for full-platform
  installs** — the default (`namespaces=[]`) binds nothing, and no
  static namespace list can name the operator-materialized `wp-sbx-*`
  namespaces, so those releases park `PolicyBlocked` forever.
- Runtime policy distribution to `policyClients` principals (e.g.
  `sa/gateway`) happens over mTLS and requires a client CA on Gate's
  serving secret.

### 5.4 Gateway runtime

Verified defaults for the rate-limit table (override per environment):

| Limit | Default |
|---|---|
| Model requests per workspace | 600 |
| Model requests per release | 120 |
| Model tokens per minute | 400000 |
| Concurrent requests per release | 10 |
| Concurrent requests per workspace | 200 |
| MCP requests per workspace | 300 |
| MCP requests per release | 60 |
| A2A requests per workspace | 120 |
| Token exchanges per caller | 30 |

Other runtime knobs: `features` (`mcpProxy`, `a2a`, `directPath`),
`bodyCaptureDefault` (default `false` — request/response body capture
is opt-in per route), and `providerEgress` (the egress allowlist,
defaulting to the major model-provider API hosts). Provider keys
themselves are the Secrets in §3.4 — the chart carries none.

### 5.5 Network policies

The Gate, Operator, Gateway, Fleet, Agent, and Console charts ship a
NetworkPolicy, enabled by default; the Core, Registry, and Lens charts
ship none — apply your own namespace isolation for those. Keys to know:

| Chart | Keys | Default posture |
|---|---|---|
| Gate | `apiserverIngressCIDR`, `allowReleaseNamespace`, `registryPodPorts` | Kubelet/apiserver ingress allowed; `registryPodPorts` covers OCI backends whose pods are reached post-DNAT (e.g. `5000`, `8080`) |
| Operator | `apiserverIngressCIDR`, `allowEgressCIDR`, `registryPodPort` | Broadly permissive egress by default; `registryPodPort` `5000` for the OCI backend |
| Gateway | `apiServerCIDR` (for the release watcher + TokenReview), `dnsPorts` | Egress to apiserver + DNS; provider egress per `providerEgress` |
| Fleet | `coreNamespace` | Egress scoped to Core's namespace |
| Agent | `apiserverCidr`, `hubCidr`, `allowAnyEgress` | **Pinned by default** — the two CIDRs are required keys |
| Console | `profile: core` or `open` | `core`: DNS + egress to `coreNamespace:corePort` only |

On CNIs that rewrite service IPs (post-DNAT), also set the relevant
port keys (e.g. Agent `apiserverPort`, Gate `registryPodPorts`).

### 5.6 Storage backends

- **Registry OCI backend.** `backend.kind=distribution` points the
  Registry at any OCI-compliant registry (GHCR, Harbor, ECR, or
  self-hosted `distribution`). Blobs/manifests live there; catalog
  metadata lives in Postgres. Protect self-hosted backends with
  bcrypt htpasswd (§3.1).
- **Agent credential PVC.** The Agent persists its registration
  credential to a PVC (`storageClass` selects the class; empty uses
  the cluster default). A dynamic provisioner is required — the
  credential cannot be re-issued after the bootstrap token burns
  (§7.3), so this volume must survive pod rescheduling.
- **Lens datastore.** Lens uses Postgres (§3.1). There is no
  ClickHouse or other columnar option in the released chart.

## 6. Post-installation

### 6.1 First-run admin (bootstrap token)

On a fresh install, **Core mints a single-use, 24-hour admin token**
(`wfp_boot_` prefix) and writes the plaintext only to the
`weftplane-core-bootstrap` Secret in its own namespace — never to
logs or events:

```sh
kubectl -n weftplane get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d
wftctl login --bootstrap-token
```

`--bootstrap-token` is a boolean flag: the token is read at the
no-echo prompt, or from stdin (`wftctl login --bootstrap-token <
token.txt`). It is never taken as a command-line argument.

The login **redeems** the token — Core burns it atomically at redemption
(`POST /v1/auth/bootstrap/session`) **before** the checklist runs — then
executes the bootstrap checklist via REST:

1. workspace `default` (created, or adopted if it already exists),
2. project `default` in workspace `default`,
3. role `admin` granted to the session's own principal, scope
   `workspace:default`.

The login then **persists the refreshable admin session in the OS
keyring** — it does **not** destroy the session. That session is the
working admin credential (`wftctl logout` revokes it). If a step fails,
the session is still persisted and the remaining steps plus the error are
printed, so you can finish them by hand. CLI 1.0.2 has **no `iam`
commands**, so any remaining steps must be done via the Core REST API
([Configuration §1](configuration.md#1-workspaces-projects-and-roles)).
Create real users and service accounts afterward — the bootstrap identity
is not for daily use.

Before agent CRs are admitted, map the Kubernetes principal to an active
Core user ([Installation §9](installation.md#map-kubernetes-identities-required-before-agent-crs-are-admitted)):
Gate resolves admission identities through `iam.k8s_identity_mappings`
and denies unmapped writes with `gate.baseline.identity-mapped`. v1.0.x
has no REST or CLI endpoint for mappings — the row is inserted in
Postgres directly (`principal_id` must reference an `iam.users` row).

GitOps alternative: stage your own token in a Secret and point the
chart at it with `bootstrap.existingSecret` (wired as a secretKeyRef
to the `WEFT_BOOTSTRAP_TOKEN` env var, never a plaintext value). Same
single-use burn semantics. On clusters where no active bootstrap
token exists and none is staged, the chart does not pre-create one —
Core owns that Secret.

Staging rules for a BYO token (the GitOps path, or an admin-recovery
Secret): the value **must start with `wfp_boot_`** — Core prefix-checks
the raw submitted token before hashing — and it should be written
**without a trailing newline** (`printf '%s'`; Core 1.0.3+ trims
staged and submitted tokens, older releases hash raw). After changing
a staged token's **value**, restart Core — a Secret value change is
not a pod-spec change and Helm will not roll it (§7.1).

### 6.2 Log in

`wftctl login` (OIDC device flow, requires a reachable issuer) or the
bootstrap path above. Verify with `wftctl whoami`.

### 6.3 Register a workload cluster

1. From the management plane: `POST /v1/clusters` (Platform-admin
   scope) creates the cluster and returns a **single-use `wfp_abt_`
   agent-bootstrap token in one transaction** (distinct from the admin
   `wfp_boot_` token) — no manual database seeding is needed.
2. Stage it in the target namespace as the Secret the Agent chart
   expects (`cluster.bootstrapSecretRef`, default `weftplane-bootstrap`,
   key `token`). **Set `cluster.name` explicitly at install** (§4.8) to
   the registered cluster's name — the unset-name fallback is not
   implemented.
3. Distribute the hub CA: the `hub.ca.configMapRef` ConfigMap
   (default `weftplane-platform-ca`, key `ca.crt`) must exist in the
   target namespace — the Agent refuses to boot TLS without it. The
   hub is Core's 9443 listener, so this bundle is **Core's serving
   CA**.
4. Install the Agent chart (§4.8).

Verification (Core 1.0.3+): `GET /v1/clusters` returns
`[{id, name, status, lastSeen}]` — the cluster flips to `connected`
with a fresh `lastSeen` once the control stream is up. On older cores
there is no list route; verify via the `iam.clusters` row
(`status=connected`) and clean Fleet relay logs.

There is no delete or retire API in this release: removing the
cluster's rows from Core's datastore (Installation §8) takes its tokens
and certificate out of service immediately.

### 6.4 Smoke checks

```sh
kubectl get crds | grep agents.weftplane.io   # 9 kinds (incl. mcpartifacts, sandboxruns)
kubectl -n weftplane get pods                 # Running/Ready
curl <core>:8081/healthz                      # and /readyz
wftctl version && wftctl whoami
```

The full end-to-end loop — apply a pinless-inline AgentDefinition, let
Gate evaluate it at admission and its condition writer stamp
`PolicyCompliant`, then check the CR with `kubectl` (`wftctl get agents`
lists releases in project namespaces only, so a definition-only smoke
adds no row) — is the smoke path in
[Installation §10](installation.md#10-smoke-checks).

## 7. Day-2 operations

### 7.1 Upgrades

The platform follows the deprecation policy stated at the top of this
guide: deprecations get at least two minor releases of notice; breaking
changes require a major version (§D13 of the
[platform design record](design/design-platform.md)).

For a minor upgrade:

1. Apply the component charts in the dependency order of §4.2.
2. The Operator runs a pre-upgrade CRD schema check
   (`crdUpgrade.enabled=true`, the default) that **refuses** upgrades
   removing or re-typing existing fields. It does not run on first
   install.
3. Mind Gate's database posture: a configured-but-unreachable
   Postgres fails Gate's startup. Drain traffic from the old
   replica before rolling, so the new replica starts with the
   database available.
4. **Never `kubectl patch` a chart-owned Service.** A manual
   `kubectl patch svc … -p '{"spec":{"type":"NodePort"}}'` claims
   `.spec.type` under its own field manager; the next
   `helm upgrade` then fails server-side-apply on that field — even
   when the values match, and neither `--take-ownership` nor a
   `--force-conflicts` re-apply clears the co-ownership. Recover:
   delete the conflicted object and re-run the upgrade — Helm
   recreates it with clean field ownership (`kubectl -n <ns> delete svc
   <name> --wait=false`; confirm it is gone before re-running — a pinned
   NodePort can take a few seconds to release, and a too-fast upgrade
   fails with `provided port is already allocated`, so wait and retry).
   Stateless objects only — for anything
   stateful, front it with a dedicated Helm-unmanaged Service instead.
   After a failed `helm upgrade`, also check the `default` namespace for
   objects named after your release (a Helm 4 retry has been observed
   creating the release's Service, Deployment, and NetworkPolicy there):
   `kubectl -n default get deploy,svc,netpol -o name | grep <release>` —
   delete exactly those and nothing else in `default`. Expose via the
   chart's `service.type`/`service.nodePort` values (Core; Console ≥
   1.0.5; Studio ≥ 1.0.1).
5. **Changing a Secret's value does not restart anything.** Helm
   re-renders the Deployment only when its *spec* changes; a rotated
   DSN/token/key in an `existingSecret` is invisible to it. After any
   secret-value change, roll the consumer explicitly
   (`kubectl -n <ns> rollout restart deploy/<name>`) or the old
   credential stays live in the pod's env. (Changing a chart env var
   *value* — e.g. `--set pickupDisabled=0` — is a spec change and
   does restart.)
6. **Upgrading off a wedged chart-1.0.1 Operator release.** Its
   pre-delete hook Job (`weftplane-operator-webhook-delete`, a shell-less
   image) can never succeed, so plain `helm uninstall` blocks. Uninstall
   with `--no-hooks`, then delete the hook-applied
   `weftplane-operator-validation.agents.weftplane.io` VWC by hand — it
   is not a release resource and no hook will remove it; left in place
   it rejects every `agents.weftplane.io` write and collides with 1.0.2's
   install. Any leftover hook Jobs/ServiceAccount/ConfigMap: delete by
   hand. Full procedure:
   [Troubleshooting §1](troubleshooting.md#helm-uninstall-of-a-wedged-101-operator-release-never-completes).

For a major upgrade, run the new version side-by-side and migrate —
the policy explicitly does not promise in-place major upgrades.

No claim is made here about skipping releases; upgrade one minor at a
time and validate between steps.

### 7.2 Credential rotation

What the platform documents today:

| Credential | Rotation story |
|---|---|
| Core API tokens | Mandatory expiry; default 90 days, cap 365. Issue new, let old expire (or revoke via the API). |
| Staged admin tokens (`wfp_boot_…`) | Single-use by design; re-mint via the `bootstrap.existingSecret` GitOps path (§6.1). Restage = `printf '%s'` (no trailing newline) **and roll the consumer Deployment** (§7.1 rule 5). |
| Agent bootstrap tokens (`wfp_abt_…`) | Single-use by design; no re-issue API — a fresh cluster registration under a new name mints a new token (§6.3, Installation §8). The issued agent credential lives on a PVC and is not rotated by token restaging. |
| Core verification keys | Add a `CORE_VERIFY_PEM_<kid>` key to an `extraEnvSecrets` Secret; both old and new `kid`s verify during the overlap. |
| Gateway lease keys | Write the new key to `current.pem`, move the old to `previous.pem` — honored during the 90-day dual-key overlap. |
| Agent signer keys | Dual-key: `cosign.pub` (current) and `cosign.next.pub` (next), 30-day rotation window. |
| Provider keys | Update the `wp-{workspace}-{provider}` Secret (§3.4). |
| Fleet signing key | Consumed from the `signingKey.secretName` Secret; no managed rotation flow exists — plan a Secret update + rollout window. |
| mTLS leaf/client-CA certs | No managed rotation flow is documented; distribute new bundles per §5.1 and roll the referencing Secrets. |
| Operator webhook CA (`weftplane-operator-webhook-cert`) | The Secret is the source of truth — upgrades **reuse** the stored pair (no admission gap). Deliberate rotation: delete the Secret, then `helm upgrade`. |

Anything not in this table has no documented rotation procedure —
treat rotation as a manual Secret-management exercise.

### 7.3 Data durability and backups

The platform ships **no backup/restore tooling**. What exists is the
durability posture of each store:

| State | Store | Durability notes |
|---|---|---|
| Catalog, audit, decisions, usage, IAM | Postgres schemas | Durable once §3.1 is configured; back up with your standard Postgres tooling |
| Artifact blobs | External OCI registry | Durable per that registry's own posture |
| Fleet rollout state | `weftplane-fleet-state` ConfigMap | Written best-effort at boot; **deleting it resets fleet state**, and Fleet's RBAC cannot recreate it — snapshot it before any namespace surgery |
| Agent registration credential | PVC | Must survive rescheduling; the bootstrap token cannot be re-issued (§6.3), so losing the PVC means re-registering the cluster |
| Registry (memory backend) / Gate approvals (no DB) / Gateway budgets (no PG) | In-process | Lost on restart (§3.2) |

Registry's migrations (`migrations/001_registry_schema.sql`,
`002_idempotency.sql`) must be applied when standing up its database —
it is not applied automatically by the chart.

### 7.4 Observability

- **Health probes.** All services expose `/healthz` and `/readyz`
  (Core, Registry, Gate, Gateway, Lens on their probe ports; Fleet on
  ops 8081; the Console probes `/auth/config`).
- **Usage and telemetry.** The Gateway emits usage to Lens over the
  ingest token path (§4.10). Lens usage ingest is live by default;
  OTel trace ingest requires `otlpBindings`. Request/response body
  capture is off by default (`bodyCaptureDefault=false`) — enable
  deliberately, since bodies may contain prompts and tool output.
- **Audit.** Gate keeps an append-only, hash-chained decision/audit
  record (its Postgres schema); the condition writer stamps policy
  outcomes on CR status. Auditors read these via Gate's ops API and
  the CRD status fields.

### 7.5 Troubleshooting: documented fail-fast behaviors

The platform prefers loud failure over silent degradation. The
behaviors below are implemented defaults, not bugs to work around.

**Render-time (Helm install/upgrade fails):**

| Symptom | Cause |
|---|---|
| Fleet render fails | `replicaCount > 1` without `leaderElection.enabled=true` — and even that combination is unsupported (leader election is not implemented; see §8) |
| Agent render fails | `hub.endpoint` missing, `cluster.name` missing, or egress CIDRs missing while `allowAnyEgress=false` |
| Operator render fails | `watchNamespaces` set without including the release namespace; kagent/custom-adapter enabled without required digest-pinned images or `workloadCommand` |
| Gateway render fails | `gate.clientCertSecret`/`gate.caSecret` missing while `gate.url` is set; `postgres.credentialsSecret` missing while `postgres.host` is set; `leaseKeys.secretName` without `clusterName` |
| Lens render fails | Neither of `database.url`/`database.urlSecret`; `queryTokens`/`cursorKey` mismatched; ingest-token settings inconsistent |
| Core render fails | `database.existingSecret` unset |

**Startup (pod crashes or refuses to serve):**

| Symptom | Cause |
|---|---|
| Core exits at boot | `config.registryURL` unset in-cluster; internal listener plaintext in-cluster (no TLS secret); `config.fleetURL` plaintext in-cluster |
| Core OIDC routes return 503 | No `config.idpIssuer` — bootstrap/API-token auth still work |
| Gate exits at boot | Configured Postgres unreachable (check §7.1 ordering) |
| Gate refuses eval/audit/approvals on 9443 | No client-CA key on the serving secret (webhook + `/healthz` still answer) |
| Fleet exits at boot | TLS secret set without a client-CA key, or signing-key Secret missing |
| Agent exits at boot | Hub CA ConfigMap missing; signer key file missing while `signerKeys.secretName` is set |
| Operator exits at boot | Adapter images not digest-pinned; kagent adapter enabled with empty gateway endpoint |
| Lens exits at boot | `cursorKey` fails re-validation (must be ≥ 32 chars) |
| **Gateway exits at boot** | **The `internalTls` trio is incomplete — 9443 is mTLS-only and fails fast (`WFP_INTERNAL_TLS_CERT/_KEY/_CLIENT_CA` must all be set)** |

**Runtime (requests denied):**

| Symptom | Cause |
|---|---|
| Every Gate admission decision denies | `registry.url` unset — fail-closed by design |
| Agent server-side-apply fails Forbidden | Receiving namespace not in `rolebindingNamespaces` — upgrade the chart with the namespace listed |
| Lens 9443 closed | `queryTokens`/`cursorKey` not configured |
| Lens OTLP ingest closed | `otlpBindings` not configured (usage ingest unaffected) |
| Gateway loses budgets/metering on restart | `postgres.host` unset — outbox is in-memory (§3.2) |

### 7.6 Artifact publishing (v1.0.x limitation)

Artifact-bearing AgentReleases cannot reach `PolicyCompliant` on v1.0.x:
`wftctl publish` targets Core publish orchestration that Core v1.0.x does
not implement (verified through v1.0.4; 404), the Registry's push plan is host-less while the CLI
requires a host-qualified ref, and no push credentials are issued — so no
Registry publish record can be created. Gate's baseline
`publish-committed` rule therefore denies such releases by design; use
pinless-inline definitions until publish ships
([Troubleshooting §3](troubleshooting.md#a-release-parks-waiting-for-a-policy-gate-decision-policycompliant-absent)).

## 8. Limitations

Stated plainly, so you can plan around them:

- **The umbrella chart installs nothing.** The per-component charts in
  §4 are the supported install path.
- **Fleet is single-replica.** `replicaCount > 1` fails the render
  unless `leaderElection.enabled=true`, and leader election is not
  implemented — a two-replica pair with only the gate drops
  follower-landed status. There is no HA story for Fleet yet; its
  state lives in a single ConfigMap (§7.3).
- **No cosign/SBOM verification of released images or charts.** The
  platform verifies artifacts *inside* the platform (Gate policy,
  Agent signer keys), but there is no published verification story for
  the released GHCR images/charts themselves — do not claim
  supply-chain verification of your install source.
- **The AgentWorkflow CRD is registered but the workflow engine is
  not implemented.** The kind ships; nothing reconciles it into
  executions.
- **Lens stores telemetry in Postgres.** A columnar telemetry store is
  a design-direction item, not something you can configure today.
- **Validated on kind (dev profile) and on a production-grade RKE2
  cluster with durable PVC-backed datastores.** The N-2 Kubernetes
  window (1.33–1.35) is the supported claim; broader distribution
  validation is not published. The charts declare no `kubeVersion`
  constraint.
- **No managed PKI, backup, or rotation tooling.** §5.1, §7.2, §7.3
  describe what exists; everything else is your (standard Kubernetes)
  responsibility.
