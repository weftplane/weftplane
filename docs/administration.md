# Weftplane Platform Administration

This guide is the reference for installing, configuring, and operating the
Weftplane platform on a Kubernetes cluster you control. The supported install
is the **one-command umbrella chart** — it deploys the whole stack, an
embedded PostgreSQL datastore, and an embedded OCI registry in one release.
Exposure (Ingress or Istio) is off by default and fail-closed opt-in. Every
value, secret, and default below was verified against the published charts.
For the linear, copy-pasteable walkthrough, see
[Installation](installation.md); for day-1 application configuration
(workspaces, agents, telemetry, policy packs), see
[Configuration](configuration.md).

Policy references:

- **Compatibility** — the supported Kubernetes window is N-2 minor
  versions (currently 1.33–1.35); the component set and protocol pins for
  this release are listed in [Installation §1.1](installation.md#11-component-versions-current-release-set)
  and in the [v1.2.6 release notes](https://github.com/weftplane/weftplane/releases/tag/v1.2.6).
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

| Component | Chart (`oci://ghcr.io/weftplane/<chart>`) | Version | Role |
|---|---|---|---|
| Umbrella | `weftplane` | 1.2.6 | One-command install: core, gate, gateway, lens, registry, console, fleet, operator, Studio (optional OCI dependency), embedded Postgres, embedded OCI registry; Ingress/Istio exposure opt-in |
| Core | `weftplane-core` | 1.0.11 | REST API server: workspaces, IAM, publish orchestration, eventing/webhooks, orchestration hub, **and the Weft Agent control-stream hub (port 9443)** |
| Registry | `weftplane-registry` | 1.0.4 | Artifact storage (OCI), search, curation, verification metadata, publish staging |
| Operator | `weftplane-operator` | 1.0.6 | `agents.weftplane.io` CRDs, controllers, runtime adapters (kagent first) |
| Gate | `weftplane-gate` | 1.0.8 | Policy engine: fail-closed admission, approvals, hash-chained audit, HA ops machinery |
| Fleet | `weftplane-fleet` | 1.0.6 | Multi-cluster placement and staged rollouts with abort |
| Gateway | `weftplane-gateway` | 1.0.3 | Model routing, budgets and run leases; A2A v0.3.0 endpoint and MCP proxy |
| Lens | `weftplane-lens` | 1.0.3 | Usage/telemetry ingest and query API; quotas, price book, purge, deploy events |
| Console | `weftplane-console` | 1.0.10 | Web UI (BFF + SPA); talks to Core and Lens through its own backend |
| Studio | `weftplane-studio` | 1.0.4 | Agent authoring studio (drafts, evalsets, runs, grading) — optional OCI dependency, **disabled by default**, no deploy/inference critical path; requires Core 1.0.10 |
| Agent | `weftplane-agent` | 1.0.6 | Runs in each workload cluster; egress-only connection to the management plane — **not installed by the umbrella** |

The CLI (`wftctl`) ships as a release binary, not a chart. Fleet and the
Agent are two charts from the same repository (`charts/fleet` and
`charts/agent`); the Agent is installed separately in workload clusters.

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
3. **Data path** — agent pods send model traffic through the Gateway to
   external providers, with the A2A v0.3.0 endpoint and MCP proxy served by
   Gateway 1.0.3.
4. **Cluster path** — the Weft Agent holds one outbound TLS connection
   to **Core's agent hub (port 9443)**; desired state flows down, status
   flows up.

**Trust boundary:** workload clusters are egress-only. Nothing in a
workload cluster exposes an inbound API to the management plane; the
Agent initiates all connectivity.

### Listener ports

Plan firewall and NetworkPolicy rules around these (all chart-verified):

| Component | Port | Purpose |
|---|---|---|
| Core | 8081 | Public REST API, `/healthz`, `/readyz` |
| Core | 9443 | Internal mTLS listener for platform services **+ the agent hub (Weft Agents connect here)** |
| Registry | 8080 | HTTP API (TLS when `tls.secretRef` is set) |
| Gate | 8081 | Ops (`/healthz`, `/readyz`) |
| Gate | 9443 | Admission webhook + eval/approval/policy API + decision/audit reads (TLS; mTLS with a client CA) |
| Gateway | 8443 | Agent-facing (token-auth; plaintext in-cluster by default — required `gateway.agentTls.secretName` when exposed unless `ingress.allowPlaintext=true`) |
| Gateway | 9443 | Internal mTLS — **mTLS-only: the pod fails fast unless the full `internalTls` trio is configured** |
| Gateway | 8081 | Ops |
| Fleet | 9443 | Internal TLS API (Core's spoke connection) |
| Fleet | 8081 | Ops (`/healthz`, `/readyz`) |
| Lens | 4318 | OTLP/HTTP ingest |
| Lens | 4317 | OTLP/gRPC ingest |
| Lens | 9443 | Query API (mTLS-free but token-gated; opens only when configured) |
| Lens | 8081 | Ops |
| Studio | 9447 | TLS REST API (+ `/openapi.json`) |
| Studio | 8082 | Ops (`/healthz`, `/readyz`, `/metrics`) — unauthenticated |
| Postgres (embedded) | 5432 | `weftplane-postgres` Service; ClusterIP only |
| OCI registry (embedded) | 5000 | `weftplane-oci` Service; ClusterIP only, anonymous |
| Gate webhook | 9444 | Self-managed by Gate chart 1.0.8 (`weftplane-gate-webhook-cert`); the umbrella no longer patches VWC `caBundle` from a hook |
| Ingress / Istio | 80/443 | When enabled: fronts console (80), core (8081), gateway (8443), studio (9447 when enabled); the registry route (8080) is off by default |

Exposure is off by default. Use `kubectl port-forward` for first checks, or
enable Ingress (`ingress.enabled=true`) or Istio (`ingress.enabled=true`,
`ingress.className=istio`) with explicit TLS and controller sources. No
NodePorts are created by default.

Unauthenticated surfaces are Core's `/healthz` and `/readyz`, the Registry
API when its Ingress is enabled (off by default — see §4.4), Studio's ops
port, and Lens/Gate ops endpoints as applicable. Keep them internal or
restrict them at the edge.

## 2. Prerequisites

- **Kubernetes 1.33–1.35.** The platform follows the N-2 minor-version
  window (see the compatibility policy above). Compatibility has been
  validated on clusters through 1.37, but only the N-2 window
  (1.33–1.35) is the supported claim; the charts declare no
  `kubeVersion` constraint, so Helm will not stop you from installing
  elsewhere.
- **Helm 4** (recommended; Helm 3.8+ supports OCI). When setting
  JSON-valued keys (`lens.telemetry.*`, `lens.queryTokens`, `lens.otlpBindings`),
  use a values file rather than `--set`/`--set-json` (see
  [Configuration §3](configuration.md#3-lens-telemetry)). The umbrella's
  `values.schema.json` is permissive but catches wrong types; all
  production values belong in a values file based on
  `chart/weftplane/examples/values-production.yaml`.
- **PostgreSQL** — the umbrella ships a digest-pinned embedded
  `postgres:17.6-alpine` StatefulSet by default, so you do not need to
  provision one for a default install. To use a managed database, it must be PostgreSQL 14+ and
  reachable from the release namespace (see §3.2). A complete reference
  deployment (TLS-enabled StatefulSet, role SQL, self-hosted OCI backend) is
  in [the appendix](appendix-datastore.md).
- **Access to `ghcr.io/weftplane`.** Charts and images are published to
  `ghcr.io/weftplane` and pull **anonymously** — the org is public, so
  no `helm registry login` or image-pull credentials are needed unless
  you mirror artifacts into a private registry. If you do use a private
  registry: the core, registry, gate, gateway, lens, operator, and studio
  charts accept an `imagePullSecrets` value; the fleet, agent, and console
  charts do not expose one — deliver node-level credentials or use a
  mirrored registry for those images (the embedded Postgres/OCI pods and
  hook Jobs also have no `imagePullSecrets` field; Postgres, registry, and
  hook images are digest-pinned by default).
- **An OIDC issuer** (recommended, not required). Without one, OIDC
  login is unavailable but bootstrap and API-token authentication still
  work — see §6.1.
- **`wftctl` 1.0.9** — the CLI release matching this chart, from the
  [weftplane-cli releases](https://github.com/weftplane/weftplane-cli/releases)
  (multi-platform archives with SHA-256 checksums) or
  `go install github.com/weftplane/weftplane-cli/cmd/wftctl@v1.0.9`.
  `wftctl version` must print a release number — a
  binary printing `dev` is not a release build.
- **Sizing baseline** (single-cluster topology, from the platform design
  doc): control-plane services idle around ≤ 4 vCPU / 8 GiB combined;
  Postgres 2 vCPU / 8 GiB. The embedded datastore adds its own requests
  (Postgres 100m/256Mi → 1 CPU/1Gi; registry 50m/64Mi → 1 CPU/512Mi).
  Telemetry is the dominant load at scale. Chart resource defaults are
  listed in §4.5.

Deployment topologies: T0 (local kind dev — see the umbrella repo's
`make local-up`, not this guide), T1 (all components in one cluster),
T2 (management cluster plus workload clusters running Agent + Operator),
T3 (T2 with externalized datastores). This guide targets T1–T3.

## 3. Datastores and secrets

### 3.1 Embedded datastore (default)

With the default values, the umbrella installs:

- **PostgreSQL 17.6-alpine** as StatefulSet `weftplane-postgres` (Service
  `weftplane-postgres:5432`), digest-pinned, with `POSTGRES_DB=weftplane`,
  `POSTGRES_USER=postgres`, a generated password in Secret
  `weftplane-postgres-auth` (key `postgres-password`), and an 8Gi `data`
  PVC on the cluster default StorageClass. Single replica; no HA.
- **OCI registry 2.8.3** as Deployment `weftplane-oci` (Service
  `weftplane-oci:5000`), anonymous, with a 10Gi PVC on the default
  StorageClass. Single replica; rendered by the Registry chart's
  `registry.embedded.*` support (preserving the `weftplane-oci` name).

Both are ClusterIP-only and never exposed by the Ingress, and both are
covered by umbrella default-deny datastore NetworkPolicies (DNS, component
peers, probes as configured). Resize or pin storage with
`postgresql.persistence.*` and `registry.embedded.persistence.*`; set
`persistence.enabled=false` only for disposable dev installs. The embedded
datastore is not an HA posture — for production, use an external managed
Postgres and OCI backend (§3.2) or run your own highly available instances.
Full details and reference manifests are in
[the datastore appendix](appendix-datastore.md).

### 3.2 External datastore

**PostgreSQL.** Disable the embedded datastore and point the platform at a
managed instance:

```sh
--set postgresql.enabled=false \
--set externalDatabase.enabled=true \
--set externalDatabase.host=my-db.example.com \
--set externalDatabase.adminSecret=my-db-admin \
--set gateway.postgres.host=my-db.example.com
```

The admin Secret (`externalDatabase.adminSecret`, keys
`externalDatabase.adminUsernameKey`/`adminPasswordKey`, default
`username`/`password`) must hold a superuser, or a role that owns the target
database and holds `CREATEROLE`; the hook creates the `wp_*` roles, schemas,
and extensions. The `citext` and `pg_trgm` extensions must be installable by
that admin. The Gateway composes its own DSN, so also point
`gateway.postgres.host` (and `gateway.postgres.database` if not
`weftplane`) at the same instance.

The DB-bootstrap hook writes DSNs with `externalDatabase.sslmode` (default
`require`, which encrypts but does not verify the server certificate). For a
managed database that requires `verify-full` (certificate-chain
verification), pre-create the DSN Secrets with your TLS DSNs before install;
the hook creates only absent Secrets and reuses the passwords it finds;
those passwords must be URL-safe because the hook does not percent-decode
them. See [the datastore appendix](appendix-datastore.md) for the TLS DSN
guidance and the full contract.

**OCI backend.** Set `registry.embedded.enabled=false` and point the Registry
component at an external OCI-compliant registry:

```sh
--set registry.embedded.enabled=false \
--set registry.backend.kind=distribution \
--set registry.backend.url=https://my-registry.example.com \
--set registry.backend.existingSecret=registry-backend
```

To adopt an existing embedded `weftplane-oci` from an old umbrella into the
Registry chart's ownership, label the existing objects with
`app.kubernetes.io/managed-by: Helm` plus `meta.helm.sh/release-name`/
`release-namespace` annotations (or use Helm 4 `--take-ownership`) — never
delete the PVC.

The Secret carries `backend-username` and `backend-password` (omit it for an
anonymous backend). Self-hosted `registry:2` backends need a **bcrypt**
htpasswd entry — `apr1` silently fails auth and the image ships no
`htpasswd` binary.

### 3.3 Database contract created by the hook

The post-install/post-upgrade Job `weftplane-db-bootstrap` waits for
`pg_isready` (default 600 seconds), creates the database if absent, and
applies an idempotent contract:

| Item | Created |
|---|---|
| Login roles | `wp_core`, `wp_gate`, `wp_gateway`, `wp_lens`, `wp_registry`, `wp_studio` (LOGIN; `wp_studio` also `CREATEROLE`) and `studio`, `lens_writer`, `lens_reader` (NOLOGIN) |
| Schemas (owner) | `iam` + `events` (`wp_core`), `gate` (`wp_gate`), `gateway` (`wp_gateway`), `lens` (`wp_lens`), `registry` (`wp_registry`), `studio` (`wp_studio`) |
| Grants | `CONNECT, CREATE` on the database for each `wp_*` role; `USAGE, CREATE` on each component's own schema; `USAGE` on `studio` for the `studio` role |
| Extensions | `citext` and `pg_trgm`, as the admin |
| DSN Secrets | `weftplane-core-db` (`url`), `gate-db` (`url`), `lens-db` (`dsn`), `registry-db` (`dsn`), `studio-db` (`url`), `gateway-db-creds` (`username=wp_gateway`, `password`) — created only when absent, with passwords reused from existing secrets |
| Registry migrations | `files/registry-migrations/001_registry_schema.sql` and `002_idempotency.sql`, applied as `wp_registry` |

`studio-db` is created only when Studio is enabled. The hook validates that
an existing DSN's user matches the role it expects, and aborts rather than
silently rewriting credentials.

### 3.4 Secrets created by the bootstrap hooks

The pre-install/pre-upgrade Job `weftplane-secret-bootstrap` creates the
platform CA, server/client certificates, signing keys, and random tokens.
It creates each Secret **only when absent** — it never overwrites an
existing one, so `helm upgrade` is idempotent. It no longer creates the Lens
ingest token (the Lens chart owns `lens-ingest-token`) or the Gate webhook
certificate (Gate chart 1.0.8 self-manages `weftplane-gate-webhook-cert` and
the VWC `caBundle` on port 9444). The hook runs non-root with a read-only
root filesystem and a minimal name-scoped RBAC set (get Secrets by name,
create, documented update) and digest-pinned images. The CA is valid for
3650 days and certificates for 825 days (values
`bootstrap.secretBootstrap.caValidityDays`/`certValidityDays`). The hook uses
digest-pinned `alpine/k8s:1.31.4` (kubectl) and `alpine/openssl:3.5.10`
(openssl).

| Secret | Keys | Consumed by |
|---|---|---|
| `weftplane-platform-ca` | `ca.crt`, `ca.key` | Trust anchor; also distributed to workload clusters as the hub CA |
| `core-tls` | `tls.crt`, `tls.key`, `ca.crt` | Core internal listener (`core.tls.existingSecret`); `ca.crt` verifies `sa/gate` |
| `gate-serving-tls` | `tls.crt`, `tls.key`, `ca.crt` | Gate serving + webhook CA (`gate.tls.secretName`; `ca.crt` is the client CA) |
| `gateway-internal-tls` | `tls.crt`, `tls.key` | Gateway 9443 server cert |
| `gateway-internal-client-ca` | `ca.crt` | Gateway 9443 client CA |
| `fleet-tls` | `tls.crt`, `tls.key`, `ca.crt` | Fleet internal API (`fleet.apiTLS.existingSecret`) |
| `studio-tls` | `tls.crt`, `tls.key` | Studio 9447 — **created only when `studio.enabled=true`** |
| `gate-core-client` | `tls.crt`, `tls.key` (CN `sa/gate`) | Gate → Core client (`gate.core.tls.existingSecret`) |
| `core-client-ca` | `ca.crt` | Core's client-CA bundle (`gate.core.tls.clientCASecret`) |
| `gate-serving-ca` | `ca.crt` | Gateway's Gate-serving CA (`gateway.gate.caSecret`) |
| `gateway-gate-client` | `tls.crt`, `tls.key` (CN `sa/gateway`) | Gateway → Gate client (`gateway.gate.clientCertSecret`) |
| `core-spoke-clients` | `CORE_GATE_CLIENT_CERT`, `CORE_GATE_CLIENT_KEY`, `CORE_GATE_CA`, `CORE_FLEET_CLIENT_CERT`, `CORE_FLEET_CLIENT_KEY`, `CORE_FLEET_CA` (CN `sa/core`) | Core's `extraEnvSecrets` |
| `core-agent-ca` | `CORE_AGENT_CA_CERT`, `CORE_AGENT_CA_KEY` | Agent-issuing intermediate CA (Core's `extraEnvSecrets`) |
| `weftplane-core-signing` | `pem`, `kid` (ES256) | Core signing (`core.signing.existingSecret`) |
| `gateway-lease-keys` | `current.pem` | Gateway lease signing (`gateway.leaseKeys.secretName`) |
| `weftplane-fleet-signing-key` | `cosign.key` (EC P-256) | Fleet signing (`fleet.signingKey.secretName`) |
| `lens-ingest-token` | `token` (Lens-owned; also `otlp-bindings`, `query-tokens`, `cursor-key`, `lens-query-token` when enabled) | Lens chart-owned Secret (`lens.ingestToken.create: true`); Gateway/Console consume it. Adopt, never delete, on upgrade |
| `weftplane-postgres-auth` | `postgres-password` | Embedded Postgres (skipped when Postgres is disabled or `postgresql.auth.existingSecret` is set) |

To reuse a pre-provisioned CA, set
`bootstrap.secretBootstrap.platformCASecret` to a Secret holding `ca.crt`
and `ca.key`; the hook signs the leaves with it instead of generating one.

### 3.5 Secrets you still provide

A few credentials are not generated by the hooks:

| Secret | Keys | When |
|---|---|---|
| `studio-sp` | `credential` | After the first-run admin exists, before enabling Studio (§4.5, §6.1) |
| Provider keys | `wp-{workspace}-{provider}` (labeled `weftplane.io/gateway-credential`, `workspace-id`) | Before runs can infer (§3.7) |
| External DB admin | Keys named by `externalDatabase.adminUsernameKey`/`adminPasswordKey` | When `postgresql.enabled=false` |
| External OCI backend | `backend-username`, `backend-password` | When `registry.embedded.enabled=false` and the backend needs auth |
| Console Lens query token | `lens-query-token` | Rendered into the Lens-owned `lens-ingest-token` when the Console's Lens integration is enabled (Configuration §3.2) |
| Lens OTLP/query keys | `otlp-bindings`, `query-tokens`, `cursor-key` | Rendered into the structured `lens.telemetry.*` / `lens.query.*` Secret when you enable those surfaces (Configuration §3) |

### 3.6 In-memory seams

Several components degrade to in-memory state when their durable store
is not configured. This is a deliberate dev posture — data is lost on
restart:

| Component | Unconfigured | Consequence |
|---|---|---|
| Registry | `backend.kind` left as `memory` | Catalog/artifacts held in-process; lost on restart |
| Registry | `postgres.existingSecret` unset | Catalog metadata in-memory |
| Gate | `postgres.existingSecret` unset | Approval and decision stores in-memory |
| Gateway | `postgres.host` unset | Budget/metering state in-memory; the usage outbox is **not** durable |

The umbrella wires all of these to the embedded datastore by default. For
production, configure the durable store for every component you expect to
survive a restart.

### 3.7 Provider keys

Model-provider credentials live in dedicated Secrets, one per
(workspace, provider) pair, named `wp-{workspace}-{provider}` in the
namespace given by `gateway.keysNamespace` (umbrella default `weftplane-system`),
labeled `weftplane.io/gateway-credential` and `workspace-id`. The Gateway
reads them at request time; rotating a key is a Secret update. A fresh
install starts with none — add provider keys before runs can infer.

## 4. Installation

### 4.1 Tag semantics

Charts and images live in the same GHCR org but in different tag
spaces — this trips everyone eventually:

- **Charts use bare semver:** `--version 1.2.6` for the umbrella, `1.0.11`
  for Core, and so on. Chart package names are the full repository names
  (`weftplane-core`, …, `weftplane-console`, `weftplane-studio`); the Lens
  chart is `weftplane-lens`. Components version independently — the current
  per-chart set is in §4.2.
- **Images use a `v`-tag:** `ghcr.io/weftplane/<image>:v1.0.11`. Never
  pull an image at bare `1.0.11` — that tag belongs to the chart. One
  naming exception: the Console **image** package is bare `console`
  (`ghcr.io/weftplane/console:v1.0.10`); `weftplane-console` is the chart
  only. Studio is a normal OCI dependency (no vendored copy); chart 1.0.4's
  `appVersion: 1.0.4` uses image `weftplane-studio:v1.0.4` and requires
  Core 1.0.10+.

All images are multi-arch (linux/amd64 + linux/arm64).

### 4.2 One-command install

The umbrella's `values.yaml` is fail-closed: a plain `helm install`/`helm
template` with no values file **fails by design** with an actionable error
naming the missing NetworkPolicy CIDR keys. Copy
`chart/weftplane/examples/values-production.yaml` (RFC 5737 documentation
placeholders), replace every placeholder CIDR and hostname with your cluster's
real values, and install with `-f my-values.yaml`:

```sh
cp chart/weftplane/examples/values-production.yaml my-values.yaml
# edit my-values.yaml: replace placeholder CIDRs/hostnames/Secret names
helm install weftplane oci://ghcr.io/weftplane/weftplane --version 1.2.6 \
  -n weftplane-system --create-namespace -f my-values.yaml
```

Required keys when the component is enabled: Gate
`networkPolicy.allowEgressCIDRs` (or `egressAllowAny`) and, with
`webhook.enabled` (default true), `networkPolicy.apiserverIngressCIDRs` (or
`apiserverIngressAllowAny`); Operator `allowEgressCIDRs` (or `allowAnyEgress`)
and `apiserverIngressCIDRs` (or `allowAnyApiserverIngress`); Gateway
`networkPolicy.apiServerCIDR` and/or `apiserverPodCIDRs`; Fleet
`allowEgressCIDRs` (or `allowAnyEgress`); Core `egress.allowedCIDRs` or
`allowedPeers` (or `egress.allowAny`); Studio `databaseCIDR`/`databaseCIDRs`
and `probeCIDR` when enabled; Console SSO IdP source; Ingress TLS plus
`allowController` and controller source. Catch-all (`/0`) CIDRs are rejected
unless the owning boolean `*AllowAny` opt-in is true. See
[Installation §3](installation.md#3-one-command-install).

A values-satisfied install brings up the component set below:

| Component | Chart version | Enabled |
|---|---|---|
| Core | 1.0.11 | yes |
| Gate | 1.0.8 | yes |
| Gateway | 1.0.3 | yes |
| Lens | 1.0.3 | yes |
| Registry | 1.0.4 | yes (backend → embedded `weftplane-oci`) |
| Console | 1.0.10 | yes |
| Fleet | 1.0.6 | yes |
| Operator | 1.0.6 | yes |
| Studio | 1.0.4 | **no** |
| PostgreSQL (embedded) | `postgres:17.6-alpine` | yes |
| OCI registry (embedded) | `registry:2.8.3` | yes (`registry.embedded.enabled`) |
| Ingress / Istio | — | **off** (`ingress.enabled=false`) |

Two hooks run: pre-install/pre-upgrade `weftplane-secret-bootstrap` and
post-install/post-upgrade `weftplane-db-bootstrap`. Gate chart 1.0.8
self-manages `weftplane-gate-webhook-cert`, port 9444, and the VWC `caBundle`
(there is no `gate-vwc-cabundle` hook). The Lens chart renders
`lens-ingest-token`; the Registry chart renders `weftplane-oci`. `helm
install` waits for the hooks. Each component has an `enabled` flag
(`core.enabled`, `gate.enabled`, `gateway.enabled`, `lens.enabled`,
`registry.enabled`, `console.enabled`, `fleet.enabled`, `operator.enabled`,
`studio.enabled`, `postgresql.enabled`, `registry.embedded.enabled`,
`bootstrap.enabled`, `ingress.enabled`). Disabling a component also removes
its DSN from the DB bootstrap.

Default values are fail-closed: exposure stays off until enabled with TLS (or
explicit `ingress.allowPlaintext=true`), controller allowlist/CIDRs, Gateway
`agentTls` when exposed, empty provider egress and apiserver pod CIDRs,
explicit Studio probe/database CIDRs, and Console secure defaults (TLS
cookies/CSP, pickup disabled by default). The default render intentionally
fails until the required NetworkPolicy CIDR keys are supplied; see
Installation §3/§7 and the umbrella
`chart/weftplane/examples/values-production.yaml` (RFC 5737 placeholders to
replace).

### 4.3 Namespace

The documented namespace is `weftplane-system`, and `--create-namespace`
creates it. Service URLs use short in-namespace DNS names, so most defaults
also work in another namespace; if you install elsewhere, set the
namespace-dependent values together:

- `console.networkPolicy.coreNamespace`
- `fleet.networkPolicy.coreNamespace`
- `gate.gateServiceAccount` (the full principal string)
- `gateway.keysNamespace` (umbrella default `weftplane-system`)
- `gateway.lens.ingestNamespace`
- `gateway.postgres.networkNamespace`
- `gateway.networkPolicy.gateCoreEgressNamespaces`
- `gateway.networkPolicy.studioIngressNamespaces`
- `studio.networkPolicy.allowedPeerNamespaces`

If Core, Gateway, or Lens run outside the release namespace, also list those
namespaces in `studio.networkPolicy.platformNamespaces`. The Console's Lens
integration uses `console.lens.egressNamespace`; an empty value falls back to
the release namespace (set it explicitly if you install in another
namespace).

### 4.4 Exposure (Ingress and Istio)

Exposure is **off by default** (`ingress.enabled=false`). All Services are
ClusterIP and no NodePorts are created; use `kubectl port-forward` for first
checks. When enabled, the chart renders one Kubernetes Ingress per enabled
public component under `ingress.domain` (default `weftplane.local`), or, when
`ingress.className=istio`, one VirtualService + DestinationRule pair per
component instead (no Ingress object):

| Component | Default host | Backend port |
|---|---|---|
| Console | `console.weftplane.local` | 80 |
| Core | `core.weftplane.local` | 8081 |
| Registry | `registry.weftplane.local` | 8080 — **off by default** (`ingress.services.registry.enabled=false`) |
| Gateway | `gateway.weftplane.local` | 8443 |
| Studio (only when enabled) | `studio.weftplane.local` | 9447 |

Override a host with `ingress.hosts.<component>`. Lens, Gate, Fleet, and the
Operator stay cluster-internal and never get an Ingress.

Enabling exposure is fail-closed validated at render time:

- **TLS is required** unless you explicitly opt into a dev-only plaintext
  exposure with `ingress.allowPlaintext=true`. Provide
  `ingress.tls.enabled=true` plus `ingress.tls.secretName` (one wildcard
  Secret), or `ingress.certManager.enabled=true` plus
  `ingress.certManager.clusterIssuer` (per-host `<host>-tls` certificates).
- **Controller traffic is denied by default.** Admission is additive, so set
  `ingress.networkPolicy.allowController=true` with an explicit
  `ingress.networkPolicy.controllerNamespace` and/or
  `ingress.networkPolicy.controllerCIDR` (catch-all CIDRs are rejected; use
  the namespace). With both empty the render fails.
- **Gateway `agentTls` is required when exposed** unless
  `ingress.allowPlaintext=true`: set `gateway.agentTls.secretName` to a TLS
  Secret carrying `tls.crt`/`tls.key`. nginx/ALB presets switch the Gateway
  backend to HTTPS when it is set.
- **The registry route is off by default.** The Registry API
  (`weftplane-registry:8080`) has no authentication, so exposing it publishes
  an anonymous push/pull endpoint. Enable it with
  `ingress.services.registry.enabled=true` only when external agents must
  push/pull, with TLS and an allowlist.
- `ingress.className` defaults to `nginx`. Set it to your controller's class
  (`alb`, `istio`, `traefik`, …), or to `""` to defer to the cluster's default
  IngressClass — that only works when the controller marks its class with
  `ingressclass.kubernetes.io/is-default-class: "true"` (ingress-nginx from the
  plain manifests does not, and ignores class-less Ingresses). Controller
  presets apply only when the class is recognized: **nginx** adds a large
  registry body size and long/no-buffering gateway timeouts; **alb** sets
  `target-type: ip`, an internet-facing scheme, `backend-protocol: HTTP`,
  and a one-hour gateway idle timeout. **istio** renders VirtualService +
  DestinationRule; an unidentifiable cluster-default class gets only
  user-supplied `ingress.annotations`.
- **Istio path (`ingress.className=istio`).** Values live under
  `ingress.istio.*`: `gatewayName` (required, e.g. `weftplane-gateway`),
  `gatewayNamespace` (required, e.g. `istio-system`), `caCertificates` (CA
  cert path inside the ingressgateway pod, required when a TLS-terminating
  backend is exposed). VirtualServices attach to that Gateway; DestinationRules
  use TLS `SIMPLE` with SNI and `caCertificates` — never
  `insecureSkipVerify`. Retries are disabled (`attempts: 0`) for Core,
  Gateway, and Studio. The umbrella's additive NetworkPolicy admits the
  ingressgateway pods via `controllerNamespace`/`controllerCIDR`; same
  fail-closed rules as Ingress.
- **Studio serves HTTPS on 9447.** With nginx/ALB the chart sets
  `backend-protocol: HTTPS` automatically; with istio the rendered
  DestinationRule carries `tls.mode: SIMPLE` and `caCertificates`; with an
  unidentifiable default controller, set the backend-protocol annotation under
  `ingress.services.studio.annotations`.
- For EKS set `ingress.className: alb` and a certificate ARN (or cert-manager);
  for AKS use `nginx` (or the managed `webapprouting` class). See
  Installation §7 for the full exposure reference and production example.

### 4.5 Component value reference

The umbrella passes each block through to its subchart. The defaults below
are what the umbrella wires; override them under the same top-level key.
Several values depend on the namespace — see §4.3.

**Registry (`registry.*`)**

- `backend.kind: distribution`, `backend.url: http://weftplane-oci:5000`
  (anonymous ClusterIP blob store). The Registry API itself
  (`weftplane-registry:8080`) is unauthenticated — its Ingress is off by
  default. Embedded storage is `registry.embedded.*` (`enabled: true`,
  `persistence.size: 10Gi`, `persistence.storageClassName: ""`); it renders
  the `weftplane-oci` Service/Deployment/PVC owned by the Registry chart. For
  an external backend set `registry.embedded.enabled=false` and see §3.2.
- `postgres.existingSecret: registry-db`, key `dsn`.
- TLS is off by default (port 8080); set `registry.tls.secretRef` (keys
  `tls-cert`, `tls-key`) to enable it. The Registry does not self-apply its
  schema migrations — the DB-bootstrap hook applies them as `wp_registry`.

**Gate (`gate.*`)**

- `tls.secretName: gate-serving-tls`, `tls.clientCAKey: ca.crt` — the hook
  supplies the serving cert and client CA. Without a client-CA key Gate
  refuses eval/audit/approval traffic on 9443 (only the cert-less webhook
  and `/healthz` answer).
- `core.url: https://weftplane-core:9443`, `core.tls.existingSecret:
  gate-core-client`, `core.tls.clientCASecret: core-client-ca`.
- `registry.url: http://weftplane-registry:8080`.
- `postgres.existingSecret: gate-db`, key `url`. A configured-but-unreachable
  Postgres fails Gate's startup.
- `webhook.enabled: true` (the policy webhook, gate 1.0.3+; 1.0.4 adds
  `sideEffects: NoneOnDryRun`). Gate chart 1.0.8 self-manages the webhook
  serving cert `weftplane-gate-webhook-cert`, webhook port 9444, and the VWC
  `caBundle`; the umbrella renders no webhook-caBundle hook.
  `webhook.enabled=false` is an escape hatch only for admission wired
  out-of-band.
- `policyClients: sa/gateway` — byte-exact principals allowed to pull the
  compiled policy over mTLS; only mount with a client CA configured.
- `gateServiceAccount: system:serviceaccount:weftplane-system:weftplane-gate`
  — the self-write identity pin.
- `conditionWriter.enabled: true`, `conditionWriter.namespaces: []` — the
  writer stamps `PolicyCompliant` after admission; add each namespace you
  onboard agents in. Set `conditionWriter.clusterScoped: true` for
  operator-materialized `wp-sbx-*` namespaces that no static list can name.
- `networkPolicy.enabled: true`; CIDR keys are fail-closed lists
  (`apiserverIngressCIDRs`, `opsIngressCIDRs`, `allowEgressCIDRs`, default
  empty) — pin them to your control-plane/apiserver, registry, and database
  CIDRs; the corresponding `*AllowAny` booleans are the explicit opt-in.
- Signature rules additionally need `gate.roots.*` (keyring, Rekor/Fulcio,
  identity allowlist, OCI pull credentials); rules that cannot be evaluated
  deny fail-closed.

**Operator (`operator.*`)**

- `webhook.enabled: true`, `webhook.namespaceExclude: weftplane-system`.
  Operator chart 1.0.6 ships the serving-cert Secret and the
  ValidatingWebhookConfiguration as regular resources — no post-install hook,
  no `kubectl` post-steps — with one rule per served path across **six**
  of the nine CRDs (`agentpolicies`, `agentfleets`, and `sandboxruns` are intentionally not webhook-gated).
  `webhook.failurePolicy` defaults to `Fail`. The serving-cert Secret
  (`weftplane-operator-webhook-cert`) is the source of truth; upgrades reuse
  the stored pair, so admission never gaps mid-roll.
- `policy.source: gate` — the umbrella default; the Operator waits for
  `PolicyCompliant=True` before rendering. `none` runs a standalone Operator
  with no policy evaluation.
- `adapters.customAgent.enabled` and `adapters.kagent.enabled` default off
  and fail fast at startup unless their images are digest-pinned
  (`name@sha256:<64-hex>`). The kagent Substrate controller is an external
  prerequisite the chart does not install.
- With no adapter enabled, every AgentRelease fails closed with
  `AdapterMissing`; admission, stamping, and listing still work.
- `watchNamespaces` empty means cluster-scoped; a non-empty list must
  include the release namespace or the render fails.

**Core (`core.*`)**

- `config.registryURL: http://weftplane-registry:8080` — **required
  in-cluster**; Core fails fast at startup without it.
- `config.gateURL: https://weftplane-gate:9443` — must point at Gate's
  **admission** port 9443, not its ops port 8081. With it set, Core arms the
  §7.9 enforcement-presence probe (HTTPS `/healthz`, verified against
  `CORE_GATE_CA` when set).
- `config.fleetURL: https://weftplane-fleet:9443` — TLS only; Core refuses
  a plaintext Fleet URL in-cluster.
- `config.idpIssuer` empty leaves OIDC routes at 503 (`oidc-unconfigured`);
  bootstrap and API-token auth still work. `config.idpAudience` defaults to
  `wftctl`; it must match the ID-token audience, and the CLI's client id is
  fixed at `wftctl` ([Identity](identity.md)).
- `config.policyEnforced` empty by default; set it as the **string**
  `"false"` for the standalone bypass (a bare `--set` boolean renders no env
  var — a silent no-op).
- `config.trustedProxyHops: 1` — when exposure is enabled the Ingress/Istio
  path is in front of Core (keep 1 for port-forward/ClusterIP tests only if
  your client does not add forwarding headers).
- `tls.existingSecret: core-tls`, `tls.clientIdentity: sa/gate` — the
  client-CA key in `core-tls` verifies `sa/gate`.
- `database.existingSecret: weftplane-core-db` (key `url`);
  `signing.existingSecret: weftplane-core-signing` (keys `pem`, `kid`).
- `extraEnvSecrets: [core-spoke-clients, core-agent-ca]` — the Core→Gate and
  Core→Fleet client material plus the agent-issuing intermediate CA.
- `rbac.create: true` — the AgentRelease CRUD gateway and the §7.9 VWC list
  need a ServiceAccount with RBAC.

**Fleet (`fleet.*`)**

- `apiTLS.existingSecret: fleet-tls` — the hook supplies the server cert and
  the client CA (Fleet refuses to boot its TLS listener without one).
- `signingKey.secretName: weftplane-fleet-signing-key`, key `cosign.key`,
  mounted at `/var/run/weftplane/signing`. The hook creates an EC P-256 key;
  if the key is unloadable Fleet disables signing but still runs.
- `coreSelector.matchLabels: {app.kubernetes.io/name: core}` — the Core
  subchart is aliased `core`, so its pods are labeled `core`, not
  `weftplane-core`.
- `networkPolicy.coreNamespace: weftplane-system`.
- **Single replica is the supported topology:** `replicaCount > 1` fails
  the render unless `leaderElection.enabled=true`, but leader election is
  not implemented. Do not scale Fleet past one replica.

**Lens (`lens.*`)**

- `database.urlSecret: lens-db`, key `dsn` (set exactly one of
  `database.url`/`database.urlSecret`; `url` wins if both are set).
- `ingestToken.create: true`, `ingestToken.name: lens-ingest-token` — the
  Lens chart owns and renders the Secret (keys `token`, `otlp-bindings`,
  `query-tokens`, `cursor-key`, `lens-query-token` when their surfaces are
  enabled); the umbrella hook no longer creates it. Usage ingest
  (`/v1/ingest/usage`) is live by default; OTLP trace ingest is fail-closed
  until `lens.telemetry.otlp.enabled=true` (requires `cluster` and a UUID
  `workspaceId`).
- Structured query/telemetry: `lens.telemetry.query.enabled` (default false)
  requires `scopes` (non-empty: `platform`, `telemetry.admin`,
  `workspace:<uuid>`, `project:<uuid>`), `class` (`human`/`internal`,
  default `human`), and optional `cursorKey` (≥ 32 chars). With Console
  enabled, `console.lens.queryUrl` is required and `queryTokenSecret`/
  `queryTokenKey` must be `lens-ingest-token`/`lens-query-token`. See
  [Configuration §3.2](configuration.md#32-query-tokens-console-integration).
- `serviceNames` (`lens-ingest`, `lens-api`) are a cross-component
  contract — keep them stable.

**Gateway (`gateway.*`)**

- `gate.url: https://weftplane-gate:9443`, `gate.clientCertSecret:
  gateway-gate-client`, `gate.caSecret: gate-serving-ca`.
- `internalTls.secretName: gateway-internal-tls`,
  `internalTls.clientCASecret: gateway-internal-client-ca`. **Port 9443 is
  mTLS-only and fails fast without the trio** (`WFP_INTERNAL_TLS_CERT`,
  `_KEY`, `_CLIENT_CA`).
- `agentTls.secretName: ""` — plaintext agent listener on 8443 in-cluster
  (not fails-fast by itself). When `ingress.enabled=true` exposes Gateway,
  the umbrella requires `agentTls.secretName` unless
  `ingress.allowPlaintext=true`.
- `keysNamespace: weftplane-system` (umbrella default; the Gateway reads
  provider-credential Secrets from this namespace).
- `postgres.host: weftplane-postgres`, `port: 5432`, `database: weftplane`,
  `credentialsSecret: gateway-db-creds` — the Gateway composes its own DSN.
- `lens.ingestURL: http://lens-ingest:4318/v1/ingest/usage` (full path),
  `lens.ingestTokenSecret: lens-ingest-token`,
  `lens.ingestNamespace: weftplane-system`, `lens.ingestPort: 4318`.
- `clusterName: weftplane` (must name *this* cluster) and
  `leaseKeys.secretName: gateway-lease-keys` (key `current.pem`).
- `networkPolicy.gateCoreEgressNamespaces: [weftplane-system]`,
  `networkPolicy.studioIngressNamespaces: [weftplane-system]`.
- `networkPolicy.apiserverPodPorts: []` and
  `networkPolicy.apiserverPodCIDRs: []` by default (fail-closed); set ports
  only together with explicit `apiserverPodCIDRs` (one `ipBlock` per CIDR,
  IPv4 or IPv6; catch-all CIDRs are rejected). The chart fails render if
  ports are non-empty and CIDRs empty.
- `providerEgress: []` by default; when set, `providerEgressCIDRs` (pinned
  :443 destinations) is required unless `providerEgressAllowAny=true`. The
  NetworkPolicy allows only those pinned CIDRs.
- `networkPolicy.apiServerCIDR: ""` (set an explicit CIDR; catch-all
  rejected); `gateCoreEgressNamespaces` and `studioIngressNamespaces` default
  to `[weftplane-system]`.
- `replicaCount` defaults to 2 with a PDB of `minAvailable: 1`.

**Console (`console.*`)**

- `console.url: https://console.weftplane.local` (required whenever Console
  is enabled; the production example overrides it with your real origin),
  `core.url: http://weftplane-core:8081`. The browser never reaches Core
  directly — the Console's backend proxies everything (Core serves no CORS).
- Secure defaults: `cookieSecure: "1"`, `csp.upgradeInsecureRequests: true`,
  `pickupDisabled: "1"`. The umbrella no longer carries insecure override
  values; for a dev-only plaintext posture set them explicitly
  (`cookieSecure="0"`, `csp.upgradeInsecureRequests=false`,
  `pickupDisabled="0"`).
- `idp.authorizeUrl` / `idp.tokenUrl` / `idp.clientId` enable browser SSO
  (authorization code + PKCE); all three must be set together,
  `core.config.idpIssuer` must be set, and the IdP redirect URI must be
  exactly `<console.url>/auth/callback`.
- `lens.queryUrl` empty means `/v1/lens/*` endpoints return 503; set it to
  `http://lens-api:9443`, keep `lens.queryTokenSecret: lens-ingest-token` and
  `lens.queryTokenKey: lens-query-token`, and set
  `lens.egressNamespace` (empty falls back to the release namespace) to
  enable Lens.
- `service.type: ClusterIP`; `ingress.enabled: false` because the umbrella
  owns the Ingress/VirtualService resources.
- `networkPolicy.profile: core`, `coreNamespace: weftplane-system`,
  `corePort: 8081`; with SSO enabled, egress to the IdP needs one of
  `idpNamespace` (in-cluster IdP), `idpCIDR` (external IdP CIDRs; catch-all
  rejected unless `idpAllowAny: true`), or `idpAllowAny: true`; `idpPort`
  defaults to 443 (set `keycloak`/`8080` for an in-cluster Keycloak, or
  `weftplane-system`/`5556` for Dex).

**Studio (`studio.*`) — optional**

- Disabled by default, fetched as the OCI dependency
  `oci://ghcr.io/weftplane/weftplane-studio` chart 1.0.4 (alias `studio`).
  Enable **after** the first-run admin exists and `studio-sp` has been
  created (§3.5, §6.1), with explicit
  `studio.networkPolicy.databaseCIDR` (or `databaseCIDRs`) and
  `studio.networkPolicy.probeCIDR` — the render fails without them. The
  pre-upgrade hook then creates `studio-tls`, and the DB-bootstrap hook
  creates `studio-db`.
- `tls.existingSecret: studio-tls` — required in-cluster; the process refuses
  to serve without TLS material. `core.url:
  http://weftplane-core:8081` is required too.
- `database.existingSecret: studio-db` (key `url`).
- `core.servicePrincipal.existingSecret: studio-sp`, key `credential` — a
  Core-issued API token for a service account bound in the workspace.
- `gateway.url: http://weftplane-gateway:8443` enables the token exchange +
  infer surfaces; unset disables run/judge.
- `executor.enabled: false`; enabling it requires `core.url`, the principal
  Secret, and `gateway.url`, and pins `replicaCount` to 1. There is no
  eval-model setting: evaluation sessions invoke the candidate's in-sandbox
  endpoint.
- `networkPolicy.databaseCIDR`/`databaseCIDRs` and `networkPolicy.probeCIDR`
  default empty (fail-closed) and must be set explicitly when Studio is
  enabled; both are validated as CIDRs.
  `networkPolicy.allowedPeerNamespaces: [weftplane-system]`;
  `networkPolicy.platformNamespaces: []` adds Core/Gateway/Lens egress peers
  in namespaces beyond the release namespace (the release namespace is always
  included); `networkPolicy.corePodLabels`/`gatewayPodLabels`/`lensPodLabels`
  select those pods (the umbrella sets `app.kubernetes.io/name: core` /
  `gateway` / `lens` to match the subchart aliases). Egress to sandbox
  namespaces labeled
  `weftplane.io/sandbox=true` is always allowed on TCP 8080 (Service port 80
  DNATs to adapter port 8080).
- Studio 1.0.4 is the OCI dependency `weftplane-studio` chart 1.0.4
  (`appVersion: 1.0.4`, image `ghcr.io/weftplane/weftplane-studio:v1.0.4`)
  and requires Core 1.0.10+ for `workspaceId` workspace UUIDs.

**Resource defaults**

| Chart | Requests | Limits |
|---|---|---|
| Core | 100m / 128Mi | 500m / 256Mi |
| Registry | 100m / 128Mi | 500m / 256Mi |
| Gate | 250m / 256Mi | 1 / 512Mi |
| Operator | 100m / 128Mi | 1 / 512Mi |
| Fleet | 100m / 128Mi | 1 / 512Mi |
| Lens | 200m / 256Mi | 1 / 512Mi |
| Gateway | 500m / 512Mi | 2 / 1Gi |
| Console | 50m / 64Mi | (memory) 256Mi |
| Studio | 100m / 128Mi | 500m / 256Mi |
| Postgres (embedded) | 100m / 256Mi | 1 / 1Gi |
| OCI registry (embedded) | 50m / 64Mi | 1 / 512Mi |

### 4.6 External database and OCI backend

The switch commands, admin requirements, TLS DSN guidance, and the exact
database contract are in §3.2–§3.3 and
[the datastore appendix](appendix-datastore.md). In short: disable the
embedded piece, point the component at the external host, supply the admin
Secret (database) or backend credentials (OCI), and let the hooks create the
roles, schemas, and DSN Secrets. Pre-create DSN Secrets with TLS DSNs if
your database requires TLS.

### 4.7 Advanced: per-component charts

The component charts remain published individually. Installing them one by
one is an **advanced/legacy** path, not the supported default: you must
provision Postgres and the OCI backend yourself, stage every TLS/signing/DSN
Secret by hand, install in dependency order (Registry → Gate → Operator →
Core → Fleet → Lens → Gateway → Console → Studio), and set
`fullnameOverride` where cross-chart URLs assume stable names. The umbrella
exists precisely to remove that manual work. If you do go this route, each
component chart's README is authoritative for its values.

### 4.8 Workload clusters: the Agent chart

The Agent is **not** part of the umbrella. Install it in each workload
cluster after registering the cluster (§6.3). The Agent's hub is **Core**:
`hub.endpoint` points at Core's internal 9443 listener, reached from the
workload cluster via TLS passthrough; it defaults to Core's in-cluster
service address and must be set explicitly when the workload cluster does
not run Core. Agent chart 1.0.6 derives the rest:

- `cluster.name=<registered-name>` is render-required (byte-identical to the
  `wftctl cluster register --name` value). 1.0.2 rendered without it and then
  crash-looped with `cluster_mismatch`.
- The bootstrap Secret (`cluster.bootstrapSecretRef`, default
  `weftplane-bootstrap`, key `token`) is staged by `cluster register` /
  `rotate-token`; the hub CA ConfigMap (`hub.ca.configMapRef`, default
  `weftplane-platform-ca`, key `ca.crt`) is staged by `agent install`. For a
  remote hub, copy `ca.crt` from the management cluster's
  `weftplane-platform-ca` Secret into that ConfigMap yourself.
- `networkPolicy.apiserverCidr` and `networkPolicy.hubCidr` are
  auto-detected; pass them explicitly only when pinned egress
  (`allowAnyEgress=false`, the default) cannot be derived, e.g. a remote
  hub. Hub-CIDR auto-detection recognizes Core pods under the umbrella alias
  label `app.kubernetes.io/name: core` in addition to `weftplane-core`.
  `allowAnyEgress=true` is the escape hatch.
- `rolebindingNamespaces` is optional: namespaces with the `wp-` prefix are
  auto-detected. Override it to list namespaces that do not match, and do
  **not** list the Agent's own release namespace (it is covered
  automatically, and a duplicate RoleBinding is rejected by server-side
  apply).
- `credentials.storageClass` is auto-detected; a dynamic provisioner is
  required. The credential persists on a PVC and must survive rescheduling.
  The bootstrap token burns at registration; re-issue with
  `wftctl cluster rotate-token --namespace <ns>` (it restages the Secret)
  and restart the Agent pod.
- `signerKeys.secretName` unset means observe mode; setting it enforces
  signatures and fails boot if the key files are missing.

## 5. Configuration

### 5.1 TLS and PKI

The platform's internal conventions:

- **Automated issuance.** The secret-bootstrap hook creates the platform CA
  (`weftplane-platform-ca`) and every internal TLS secret, signing key, and
  token (§3.4). It creates only absent Secrets, so re-running `helm upgrade`
  does not rotate anything. To reuse an existing CA, set
  `bootstrap.secretBootstrap.platformCASecret` to a Secret holding `ca.crt`
  and `ca.key`.
- **Client identities.** Service-to-service callers present leaf certs
  with well-known CNs: `sa/core` (Core → Gate/Fleet), `sa/gate` (Gate → Core
  and the default `core.tls.clientIdentity` Core expects), `sa/gateway`
  (Gateway → Gate, CN-only leaf).
- **Client CAs.** Each mTLS listener verifies callers against a client-CA
  bundle: `ca.crt` in `core-tls`; `ca.crt` in `gate-serving-tls`; the
  separate `gateway-internal-client-ca`; `ca.crt` in `fleet-tls`. Gate treats
  a missing client CA as "no mTLS callers" — `policyClients` will not mount.
- **Hub CA distribution.** Workload-cluster Agents verify Core's serving
  cert against a ConfigMap named `weftplane-platform-ca` (key `ca.crt`) in
  their own namespace. The umbrella creates the CA as a Secret in the
  management namespace; copy `ca.crt` into the ConfigMap when you install
  the Agent.
- **Secure defaults, dev opt-outs:** exposure is off until enabled with TLS
  (or explicit `ingress.allowPlaintext=true`), Gateway `agentTls` is required
  when exposed, and Console defaults to TLS cookies, CSP upgrade, and pickup
  disabled. Plaintext dev postures require explicit overrides and never
  belong in production.
- **Lease keys.** The Gateway signs run leases with
  `leaseKeys.current.pem`; `previous.pem` is honored during the 90-day
  dual-key overlap. Both live in the `leaseKeys.secretName` Secret and
  require `clusterName` to be set.

### 5.2 Identity and access

- **OIDC.** Core is a pure relying party: `core.config.idpIssuer` is the
  exact `iss` Core accepts, and Core fetches
  `<issuer>/.well-known/openid-configuration` plus JWKS from it, so the issuer
  must be reachable from Core. `core.config.idpAudience` (default `wftctl`) is
  the audience the ID token's `aud` must contain; Keycloak puts the client id
  in `aud` by default, and with Dex `aud` is the client id, so the audience
  equals `console.idp.clientId`. To support both Console
  SSO and `wftctl login`, register one public client id `wftctl` (the CLI's
  fixed client id) and set `console.idp.clientId` to it; a Console-only IdP may
  use any client id as long as the audience matches.
  Without an issuer, OIDC routes return 503 but bootstrap and API-token auth
  keep working. `wftctl login` performs the RFC 8628 device flow with client
  id `wftctl` (`--issuer` overrides the context issuer); the Console uses
  authorization code + PKCE. The first sign-in JIT-provisions the Core user
  and syncs the `groups` claim into Core groups (effective at the next login).
  The full procedure, with a Keycloak worked example and a Dex lab alternative, is in
  [Identity, SSO, and access](identity.md). `wftctl login --bootstrap-token`
  covers first-run onboarding (§6.1).
- **API tokens.** Tokens carry mandatory expiry — the default is 90
  days, capped at 365.
- **Deny-by-default.** Every enforcement point (Core API, Gate
  admission, Gateway runtime, control stream) denies actions with no
  matching allow rule.
- **Console auth.** The Console's `idp` block (`authorizeUrl`,
  `tokenUrl`, `clientId`) enables the authorization-code + PKCE flow;
  leaving it empty disables browser login. Session pickup is **disabled by
  default**; opt in with `console.pickupDisabled="0"` (dev/local flows).
- **Proxy awareness.** `core.config.trustedProxyHops` controls strict
  `X-Forwarded-For` validation when deployed behind a reverse proxy; the
  umbrella sets it to 1 for the Ingress/Istio path.

### 5.3 Policy

- Policy evaluation for deploys is Gate's evaluation pipeline; the umbrella
  sets `operator.policy.source=gate`, so the Operator renders a release only
  once Gate has stamped `PolicyCompliant=True` on it.
- Policy packs load from `gate.policyPacks`: Gate chart 1.0.8 renders the
  inline JSON as ConfigMap `gate-packs` (key `packs.json`), mounts it at
  `/etc/weftplane-gate/policies`, and sets
  `GATE_POLICIES_FILE=/etc/weftplane-gate/policies/packs.json`; an upgrade
  rolls the Gate pod via a checksum annotation. See
  [Configuration §4.1](configuration.md#41-policy-packs); the manual
  ConfigMap/patch recipe is an appendix for gate chart 1.0.4. Absent a
  matching policy, every matched CREATE/UPDATE that passes the baseline is
  denied by
  `gate.baseline.default-deny` — including pinless-inline
  `AgentDefinition`s, which are exempt from the digest/publish baseline
  only. Signature-verification rules also need the `roots` block. A rule
  that cannot be evaluated denies fail-closed — an unevaluable policy is
  never a pass.
- Gate's condition writer (on by default, `conditionWriter.enabled`) stamps
  `PolicyCompliant` (and related conditions) on CR status after admission.
  The umbrella default is `conditionWriter.namespaces=[]`; add each
  namespace you onboard agents in. Set `conditionWriter.clusterScoped=true`
  for operator-materialized `wp-sbx-*` namespaces that no static list can
  name.
- Runtime policy distribution to `gate.policyClients` principals (e.g.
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

The MCP and A2A limits apply to the live Gateway 1.0.3 A2A/MCP routes; model
routing, token budgets, and run leases are live.

Other runtime knobs: `gateway.features` (`mcpProxy`, `a2a`, `directPath`),
`gateway.bodyCaptureDefault` (default `false` — request/response body
capture is opt-in per route), and `gateway.providerEgress` — pinned
provider endpoints, **empty by default** (fail-closed). When set, the
NetworkPolicy allows only `gateway.providerEgressCIDRs` on `:443` unless
`gateway.providerEgressAllowAny=true` (explicit opt-in); the render fails if
endpoints are set without CIDRs or the opt-in (see
[§5.5](#55-network-policies) and
[Configuration §5](configuration.md#5-gateway-runtime)). Provider keys
themselves are the Secrets in §3.7 — the chart carries none.

### 5.5 Network policies

The umbrella ships **default-deny NetworkPolicies for the embedded datastores**
(Postgres 5432 and OCI registry 5000; DNS, component peers, and probe sources
are explicit in the policy), Core egress wiring (peers in the release
namespace; external IdP/apiserver destinations via `allowedCIDRs`), and the
component policies below. All umbrella defaults are fail-closed: empty CIDR
lists, explicit `*AllowAny` opt-ins, catch-all CIDRs rejected unless the
opt-in is set. Keys to know (umbrella defaults):

| Chart | Keys (umbrella) | Default posture |
|---|---|---|
| Core | `networkPolicy.egress.allowedPeers`, `egress.allowedCIDRs`, `egress.allowAny`, `ingress.publicCIDRs`, `ingress.agentCIDRs` | DNS plus peers in the release namespace; external CIDRs (`allowedCIDRs`) empty, `allowAny: false`; catch-all rejected unless `allowAny: true`. `allowedPeers` is a trusted raw NetworkPolicyPeer list (no CIDR validation). Render fails if `allowedCIDRs` and `allowedPeers` are both empty and `allowAny` false. Core ingress CIDRs reject catch-all outright (no opt-in) |
| Gate | `networkPolicy.apiserverIngressCIDRs`, `apiserverIngressAllowAny`, `opsIngressCIDRs`, `opsIngressAllowAny`, `allowEgressCIDRs`, `egressAllowAny`, `allowReleaseNamespace`, `allowedPeerNamespaces`, `registryPodPorts`, `apiserverPodPorts` | All CIDR lists empty; `*AllowAny` false; release-namespace egress allowed; `registryPodPorts: [5000, 8080]`; `apiserverPodPorts: []`. Render fails unless `allowEgressCIDRs` or `egressAllowAny` is set and, while `webhook.enabled` (default true), `apiserverIngressCIDRs` or `apiserverIngressAllowAny` is set. Pin apiserver/ops ingress, egress, and registry CIDRs in production |
| Operator | `networkPolicy.apiserverIngressCIDRs`, `allowAnyApiserverIngress`, `allowEgressCIDRs`, `allowAnyEgress`, `registryPodPort: 5000`, `apiserverPodPorts` | Empty lists, opt-ins false, `registryPodPort: 5000`, `apiserverPodPorts: []`. Render fails unless `allowEgressCIDRs` or `allowAnyEgress` is set and, while `webhook.enabled` (default true), `apiserverIngressCIDRs` or `allowAnyApiserverIngress` is set. Operator metrics/probe ingress rule is intentionally open to any source (kubelet probes/scrapes) |
| Gateway | `networkPolicy.apiServerCIDR` (release watcher + TokenReview), `apiserverPodPorts`, `apiserverPodCIDRs`, `apiserverAllowAny`, `dnsPorts`, `gateCoreEgressNamespaces`, `studioIngressNamespaces`, `providerEgressCIDRs`, `providerEgressAllowAny` | `apiServerCIDR: ""`; `apiserverPodPorts: []` and `apiserverPodCIDRs: []`; provider egress `[]`; namespaces `[weftplane-system]`; catch-all CIDRs rejected unless `apiserverAllowAny`/`providerEgressAllowAny` is true. Render fails unless `apiServerCIDR` or `apiserverPodCIDRs` is non-empty (`apiserverAllowAny` only permits catch-alls and does not satisfy this). `providerEgress` non-empty requires `providerEgressCIDRs` or `providerEgressAllowAny=true`; only those CIDRs are allowed on `:443` |
| Fleet | `networkPolicy.coreNamespace`, `allowEgressCIDRs`, `allowAnyEgress`, `apiserverPodPorts` | Empty `allowEgressCIDRs`, `allowAnyEgress: false`, `apiserverPodPorts: []`; Core egress in `coreNamespace` on `:9443`, pinned apiserver Service `:443`, DNS. Render fails unless `allowEgressCIDRs` or `allowAnyEgress` is set |
| Agent | `networkPolicy.apiserverCidr`, `hubCidr`, `apiserverPort`, `allowAnyEgress` | **Pinned by default** — the two CIDRs are required keys; `apiserverPort` auto-derives 6443 from auto-detected node CIDRs (explicit CIDRs default to 443) |
| Console | `networkPolicy.profile` (`core` or `open`), `coreNamespace`, `corePort`, `idpNamespace`, `idpCIDR`, `idpAllowAny`, `idpPort` | `core` profile: DNS + Core egress; with SSO enabled, one of `idpNamespace`, `idpCIDR` (catch-all rejected unless `idpAllowAny: true`), or `idpAllowAny: true` is required |
| Studio | `networkPolicy.databaseCIDR`/`databaseCIDRs`, `databaseAllowAny`, `probeCIDR`, `probeAllowAny`, `corePodLabels`, `gatewayPodLabels`, `lensPodLabels`, `allowedPeerNamespaces`, `platformNamespaces` | Empty CIDRs (fail-closed) — render fails when Studio is enabled without explicit database and probe CIDRs; catch-all rejected unless `databaseAllowAny` / `probeAllowAny` is true; egress to Core/Gateway/Lens is pod-label-selected (umbrella sets `app.kubernetes.io/name: core`/`gateway`/`lens`) in the release namespace plus `platformNamespaces`; sandbox namespaces labeled `weftplane.io/sandbox=true` are always allowed on TCP 8080 |

The umbrella also renders default-deny egress/ingress for the embedded
Postgres and OCI registry (component peers, DNS, and configured probes only).
If tenant AgentRelease pullers or kubelet probes live outside the release
namespace, add an additive policy for those sources. The umbrella defaults
namespace-scoped values to `weftplane-system` (§4.3). On CNIs that rewrite
service IPs (post-DNAT), Gate, Operator, Fleet, and Gateway support
`networkPolicy.apiserverPodPorts` (Gate 1.0.7; Operator/Fleet 1.0.5+;
Gateway renders the rule when `leaseKeys.secretName` is set and pins
destinations with `networkPolicy.apiserverPodCIDRs`; the umbrella default is
empty — set ports with explicit CIDRs or leave both empty). Agent
`apiserverPort` auto-derives 6443 from auto-detected node CIDRs, while
explicit CIDRs default to 443. Gate also has `registryPodPorts` and Operator
has `registryPodPort`. All catch-all CIDR entries are rejected unless the
matching `*AllowAny` key is explicitly `true` (a real YAML boolean, not the
string `"true"`). The Registry chart's own NetworkPolicy default egress allows
DNS, Postgres, the embedded OCI registry, and external TCP/443; narrow
`registry.networkPolicy.egress` in production. The Operator chart's
metrics/probe ingress rule is intentionally open to any source (kubelet
probes/scrapes), and `core.networkPolicy.egress.allowedPeers` is a trusted raw
`NetworkPolicyPeer` passthrough with no CIDR validation.

### 5.6 Storage backends

- **Registry OCI backend.** `registry.backend.kind=distribution` points the
  Registry at any OCI-compliant registry (GHCR, Harbor, ECR, or a
  self-hosted `distribution`). Blobs/manifests live there; catalog metadata
  lives in Postgres. The umbrella defaults to the embedded
  `weftplane-oci:5000`; protect self-hosted external backends with bcrypt
  htpasswd (§3.2).
- **Embedded datastores.** Postgres and the OCI registry each use a PVC on
  the cluster default StorageClass unless you pin a class. Single replica;
  no HA (§3.1).
- **Agent credential PVC.** The Agent persists its registration credential
  to a PVC (`storageClass` selects the class; empty uses the cluster
  default). A dynamic provisioner is required. After the bootstrap token
  burns, re-issue with `wftctl cluster rotate-token --namespace <ns>` and
  restart the Agent pod (§6.3); the volume must still survive pod
  rescheduling.
- **Lens datastore.** Lens uses Postgres (§3.3). There is no ClickHouse or
  other columnar option in the released chart.

## 6. Post-installation

### 6.1 First-run admin (bootstrap token)

On a fresh install, **Core mints a single-use, 24-hour admin token**
(`wfp_boot_` prefix) and writes the plaintext only to the
`weftplane-core-bootstrap` Secret in its own namespace — never to logs or
events:

```sh
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d
```

**CLI path (recommended).** Point `wftctl` at Core, then redeem the token
from stdin — it is never taken as a command-line argument:

```sh
wftctl context set <ctx> server=http://core.weftplane.local workspace=default
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d | wftctl login --bootstrap-token
wftctl whoami
```

`--bootstrap-token` is a boolean flag: the token is read at the no-echo
prompt when stdin is a terminal, or from stdin as piped above. Redemption
burns the token atomically **before** the bootstrap checklist runs. The
checklist executes through Core REST — creating workspace `default` (or
adopting it), project `default` in it, and granting the session's own
principal `admin` at `workspace:default` — and prints report lines such as
`workspace default: created` (it does not print commands; `wftctl` 1.0.9
adds the `iam` command group for workspace/project/binding/service-account/
token administration afterward). The CLI persists a refreshable admin session in the OS
keyring (`wftctl logout` revokes it). If a checklist step fails, the session
is still persisted and the error is printed, so you can finish the remaining
steps through the Core REST API. Create real users and service accounts
afterward — the bootstrap identity is not for daily use.

**Console alternative.** The login form accepts the same token through
session pickup (the umbrella enables pickup by default):

```text
POST /auth/session/pickup
X-Weftplane-Console: 1
{"kind":"bootstrap","token":"<token>"}
```

The token is single-use: use the CLI or the Console, not both. With Core
1.0.6 and later the Console pickup runs the same checklist (workspace,
project, admin binding); on older Core it only opens a session, so create
them with the REST recipes in
[Configuration §1](configuration.md#1-workspaces-projects-and-roles).

**Raw REST.** `POST /v1/auth/bootstrap/session` with
`{"token":"<wfp_boot_…>","client":"cli"}` returns a short-lived access token
instead of a keyring session. On Core 1.0.6 and later it provisions by
default and returns `provisioned`; pass `"provision": false` to skip the
checklist.

If the token burns before you have a usable CLI session — it was redeemed in
the Console, or the 24-hour window closed — re-mint a replacement: stage a
fresh `wfp_boot_…` value and point Core at it with
`core.bootstrap.existingSecret`, then roll Core. The umbrella does not
re-mint a burned token on its own ([Troubleshooting
§2](troubleshooting.md#2-bootstrap-tokens-and-auth)).

GitOps alternative: stage your own token in a Secret and point the Core
chart at it with `core.bootstrap.existingSecret` (wired as a secretKeyRef to
the `WEFT_BOOTSTRAP_TOKEN` env var, never a plaintext value). Same
single-use burn semantics. Staging rules: the value **must start with
`wfp_boot_`** — Core prefix-checks the raw submitted token before hashing —
and it should be written **without a trailing newline** (`printf '%s'`;
Core 1.0.3+ trims staged and submitted tokens, older releases hash raw).
After changing a staged token's **value**, restart Core — a Secret value
change is not a pod-spec change and Helm will not roll it (§7.1).

Before agent CRs are admitted, map the Kubernetes principal to an active
Core user (§6.3). Gate resolves admission identities through
`iam.k8s_identity_mappings` and denies unmapped writes with
`gate.baseline.identity-mapped`. Mappings map Kubernetes principals to Core
**users**, not to platform roles:

```sh
wftctl cluster map-identity --cluster <cluster-name> \
  --principal <k8s-principal> --user-id <user-uuid>
```

`--user-id` takes the Core user **UUID** from `wftctl whoami` →
`principal.id` (not a username; `--user` is an alias). The mappings are also
available over REST (`GET`/`POST`/`DELETE`
`/v1/clusters/{name}/identity_mappings`); the manual Postgres fallback is in
[Installation §8](installation.md#map-kubernetes-identities-required-before-agent-crs-are-admitted).

### 6.2 Log in

`wftctl login` (OIDC device flow, requires a reachable issuer; set
`issuer=` in the context or pass `--issuer`) or the bootstrap path above.
Verify with `wftctl whoami`. Per-user SSO, group sync, and team onboarding
are covered in [Identity, SSO, and access](identity.md).

### 6.3 Register a workload cluster

1. From the management plane, register the cluster (Platform-admin scope).
   This creates the cluster and a **single-use `wfp_abt_` agent-bootstrap
   token in one transaction** (distinct from the admin `wfp_boot_` token),
   and stages the token in the target namespace:

   ```sh
   wftctl cluster register --name <cluster-name> --namespace <ns>
   ```

   The cluster name must be byte-identical to the Agent chart's
   `cluster.name` (§4.8); agent chart 1.0.3+ fails the render when it is
   missing or empty.

2. Install the Agent. The CLI wrapper derives the values and runs the chart:

   ```sh
   wftctl agent install --cluster <cluster-name> --namespace <ns>
   ```

   `--name` is an alias for `--cluster`; current released `wftctl` 1.0.9
   defaults `agent install --chart-version` to 1.0.6, matching the current
   Agent chart (older `v1.0.8` defaulted `1.0.3`) — pass
   `--chart-version 1.0.6` explicitly when pinned to an older CLI;
   `--rolebinding-namespaces` overrides auto-detection. If
   the bootstrap token is already burned (409), the command rotates it and
   continues, so register→install is safe. From a remote hub cluster, add
   `--platform-kubeconfig <path>` and explicit `--hub-cidr`/`--apiserver-cidr`
   if they cannot be derived. Or install the chart explicitly with the
   required values — `cluster.name`, `hub.endpoint` when the workload
   cluster does not run Core, and the egress CIDRs when pinned egress cannot
   be auto-derived (§4.8). The hub is Core's 9443 listener, so the hub CA is
   **Core's serving CA**: `wftctl agent install` copies `ca.crt` from the
   management cluster's `weftplane-platform-ca` Secret into a ConfigMap named
   `weftplane-platform-ca` (key `ca.crt`) in the Agent's namespace; pre-stage
   it for a remote hub.

3. Verify: `wftctl cluster list` — the cluster flips to `connected` with a
   fresh `lastSeen` once the control stream is up.

**Cluster lifecycle.**

```sh
wftctl cluster rotate-token <cluster-name> --namespace <ns>  # rotate + restage the Secret
wftctl cluster delete <cluster-name>                        # revokes the agent cert and bootstrap tokens
```

`rotate-token` rotates the token **and restages it into the bootstrap Secret**
in the target namespace; it never prints the token. Restart the Agent pod so
it re-registers with the replacement:
`kubectl -n <ns> rollout restart deploy/weftplane-agent`. `delete` revokes
the Agent's certificate and every bootstrap token for that cluster
(propagation to the control-stream hub within 60 seconds) and asks for
confirmation (`--yes` skips it). It does not uninstall the Agent release in
the workload cluster.

### 6.4 Smoke checks

```sh
kubectl get crds | grep agents.weftplane.io   # 9 kinds (incl. mcpartifacts, sandboxruns)
kubectl -n weftplane-system get pods          # Running/Ready
curl <core>:8081/healthz                      # and /readyz
wftctl version && wftctl whoami
```

The full end-to-end loop — apply a pinless-inline AgentDefinition, let
Gate evaluate it at admission and its condition writer stamp
`PolicyCompliant`, then check the CR with `kubectl` (`wftctl get agents`
lists releases in project namespaces only, so a definition-only smoke
adds no row) — is the smoke path in [Installation](installation.md).

## 7. Day-2 operations

### 7.1 Upgrades

The platform follows the deprecation policy stated at the top of this
guide: deprecations get at least two minor releases of notice; breaking
changes require a major version (§D13 of the
[platform design record](design/design-platform.md)).

For a minor upgrade, upgrade the umbrella release in one step:

```sh
helm upgrade weftplane oci://ghcr.io/weftplane/weftplane --version <new> \
  -n weftplane-system --reuse-values -f my-values.yaml
```

The render is fail-closed: an upgrade with no values file fails until the
required NetworkPolicy CIDR keys are present (`my-values.yaml` is your copy of
the production example with placeholders replaced). See
[Installation §12](installation.md#upgrading-from-125) for the key renames,
adoption steps (`lens-ingest-token`, Gate VWC, `weftplane-oci`), and the
fail-closed rollout notes when migrating from 1.2.5.

The pre-upgrade secret-bootstrap hook and the post-upgrade DB-bootstrap hook
are idempotent: they create only absent Secrets, reuse existing passwords, and
re-apply the same database contract. Gate chart 1.0.8 owns its
`weftplane-gate-policy.weftplane.io` ValidatingWebhookConfiguration and
`weftplane-gate-webhook-cert` as regular chart resources (port 9444); there is
no separate caBundle hook. The Operator runs a pre-upgrade CRD schema check
(`crdUpgrade.enabled=true`, the default) that **refuses** upgrades removing or
re-typing existing fields.

Points to watch:

1. **Gate's database posture.** A configured-but-unreachable Postgres fails
   Gate's startup. Drain traffic from the old replica before rolling, so
   the new replica starts with the database available.
2. **Never `kubectl patch` a chart-owned Service.** A manual
   `kubectl patch svc … -p '{"spec":{"type":"NodePort"}}'` claims
   `.spec.type` under its own field manager; the next `helm upgrade` then
   fails server-side-apply on that field — even when the values match, and
   neither `--take-ownership` nor a `--force-conflicts` re-apply clears the
   co-ownership. Recover by deleting the conflicted object and re-running
   the upgrade (`kubectl -n <ns> delete svc <name> --wait=false`; confirm it
   is gone before re-running). Stateless objects only — for anything
   stateful, front it with a dedicated Helm-unmanaged Service instead.
   Expose via the chart's `service.type`/`service.nodePort` values (Core;
   Console ≥ 1.0.5; Studio ≥ 1.0.1) or, preferably, the Ingress/Istio
   exposure.
3. **Changing a Secret's value does not restart anything.** Helm re-renders
   a Deployment only when its *spec* changes; a rotated DSN/token/key in an
   `existingSecret` is invisible to it. After any secret-value change, roll
   the consumer explicitly (`kubectl -n <ns> rollout restart deploy/<name>`)
   or the old credential stays live in the pod's env.
4. **Upgrading off a wedged chart-1.0.1 Operator release.** Its pre-delete
   hook Job (`weftplane-operator-webhook-delete`, a shell-less image) can
   never succeed, so plain `helm uninstall` blocks. Uninstall with
   `--no-hooks`, then delete the hook-applied
   `weftplane-operator-validation.agents.weftplane.io` VWC by hand — it is
   not a release resource and no hook will remove it; left in place it
   rejects every `agents.weftplane.io` write and collides with 1.0.2's
   install. See [Troubleshooting](troubleshooting.md#helm-uninstall-of-a-wedged-101-operator-release-never-completes).
5. **Helm 4 retry byproducts.** After a failed `helm upgrade`, check the
   `default` namespace for objects named after your release (a Helm 4 retry
   has been observed creating the release's Service, Deployment, and
   NetworkPolicy there): `kubectl -n default get deploy,svc,netpol -o name |
   grep <release>` — delete exactly those and nothing else in `default`.

For a major upgrade, run the new version side-by-side and migrate —
the policy explicitly does not promise in-place major upgrades. Upgrade one
minor at a time and validate between steps.

### 7.2 Credential rotation

What the platform documents today:

| Credential | Rotation story |
|---|---|
| Core API tokens | Mandatory expiry; default 90 days, cap 365. Issue new, let old expire (or revoke via the API). |
| Staged admin tokens (`wfp_boot_…`) | Single-use by design; re-mint via the `core.bootstrap.existingSecret` GitOps path (§6.1). Restage with `printf '%s'` (no trailing newline) **and roll Core** (§7.1). |
| Agent bootstrap tokens (`wfp_abt_…`) | Single-use by design. `wftctl cluster rotate-token <cluster> --namespace <ns>` rotates the token and restages it into the bootstrap Secret (it never prints the token); restart the Agent pod afterward. `wftctl cluster delete` revokes the agent certificate and all bootstrap tokens for the cluster. The issued agent credential lives on a PVC and is not rotated by token restaging. |
| Hook-created TLS leaves and signing keys | The hook never overwrites an existing Secret. To rotate one, delete that Secret and run `helm upgrade`; the hook re-creates it (signed by the existing `weftplane-platform-ca`). Roll the consumers afterward. |
| Platform CA (`weftplane-platform-ca`) | Rotating the CA invalidates every leaf. Delete the CA Secret and the leaf Secrets, then `helm upgrade` to regenerate the whole set, and roll every consumer — a coordinated operation, not a rolling one. |
| Core verification keys | Add a `CORE_VERIFY_PEM_<kid>` key to `core-spoke-clients`; both old and new `kid`s verify during the overlap. |
| Gateway lease keys | Write the new key to `current.pem` and keep the old as `previous.pem`; during the 90-day dual-key overlap set `gateway.leaseKeys.previousKey: previous.pem` (the chart only mounts it when set — moving the file alone does nothing). Clear `previousKey` after the overlap. |
| Agent signer keys | Dual-key: `cosign.pub` (current) and `cosign.next.pub` (next), 30-day rotation window. |
| Provider keys | Update the `wp-{workspace}-{provider}` Secret (§3.7). |
| Fleet signing key | Delete `weftplane-fleet-signing-key` and `helm upgrade` to regenerate (or supply your own Secret); plan a rollout window. |
| Embedded Postgres password | Rotate the role password in Postgres, update `weftplane-postgres-auth`, and roll the Postgres pod (or use `postgresql.auth.existingSecret`). |
| Operator webhook CA (`weftplane-operator-webhook-cert`) | The Secret is the source of truth — upgrades **reuse** the stored pair (no admission gap). Deliberate rotation: delete the Secret, then `helm upgrade`. |

Anything not in this table has no documented rotation procedure —
treat rotation as a manual Secret-management exercise.

### 7.3 Data durability and backups

The platform ships **no backup/restore tooling**. What exists is the
durability posture of each store:

| State | Store | Durability notes |
|---|---|---|
| Catalog, audit, decisions, usage, IAM | Postgres schemas | Durable on the embedded PVC (or your external database); back up with your standard Postgres tooling |
| Artifact blobs | Embedded `weftplane-oci` PVC or external OCI registry | Durable per that registry's own posture |
| Fleet rollout state | `weftplane-fleet-state` ConfigMap | Written best-effort at boot; **deleting it resets fleet state**, and Fleet's RBAC cannot recreate it — snapshot it before any namespace surgery |
| Agent registration credential | PVC | Must survive rescheduling; a replacement token comes from `wftctl cluster rotate-token --namespace <ns>` (it restages the Secret; restart the Agent pod), and losing the PVC means re-registering the cluster |
| Registry (memory backend) / Gate approvals (no DB) / Gateway budgets (no PG) | In-process | Lost on restart (§3.6) |

The embedded datastores are single-replica PVCs: back up the Postgres data
directory with your standard tooling, and snapshot the OCI PVC (or use an
external registry with its own durability). Registry's migrations are
applied by the DB-bootstrap hook; they are not applied by the Registry
server itself.

### 7.4 Observability

- **Health probes.** All services expose `/healthz` and `/readyz`
  (Core, Registry, Gate, Gateway, Lens on their probe ports; Fleet on
  ops 8081; the Console probes `/auth/config`).
- **Usage and telemetry.** The Gateway emits usage to Lens over the
  ingest token path (§4.5). Lens usage ingest is live by default;
  OTel trace ingest requires `lens.otlpBindings`. Request/response body
  capture is off by default (`gateway.bodyCaptureDefault=false`) — enable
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
| Fleet render fails | `replicaCount > 1` without `leaderElection.enabled=true` — and even that combination is unsupported |
| Agent render fails | `cluster.name` missing or empty (agent chart 1.0.3+); egress CIDRs missing while `allowAnyEgress=false` and they cannot be auto-derived |
| Operator render fails | `watchNamespaces` set without including the release namespace; kagent/custom-adapter enabled without required digest-pinned images or `workloadCommand` |
| Gateway render fails | `gate.clientCertSecret`/`gate.caSecret` missing while `gate.url` is set; `postgres.credentialsSecret` missing while `postgres.host` is set; `leaseKeys.secretName` without `clusterName` |
| Lens render fails | Neither of `database.url`/`database.urlSecret`; `queryTokens`/`cursorKey` mismatched; ingest-token settings inconsistent |
| Core render fails | `database.existingSecret` unset |

`cluster.name` is render-required on agent chart 1.0.3 and later; 1.0.2
rendered without it and then crash-looped with `cluster_mismatch`. Set it to
the registered cluster name (§4.8).

**Startup (pod crashes or refuses to serve):**

| Symptom | Cause |
|---|---|
| Core exits at boot | `config.registryURL` unset in-cluster; internal listener plaintext in-cluster (no TLS secret); `config.fleetURL` plaintext in-cluster |
| Core OIDC routes return 503 | No `config.idpIssuer` — bootstrap/API-token auth still work |
| Gate exits at boot | Configured Postgres unreachable (check §7.1 ordering) |
| Gate refuses eval/audit/approvals on 9443 | No client-CA key on the serving secret (webhook + `/healthz` still answer) |
| Fleet exits at boot | TLS secret set without a client-CA key, or the signing-key Secret is missing |
| Agent exits at boot | Hub CA ConfigMap missing; signer key file missing while `signerKeys.secretName` is set |
| Operator exits at boot | Adapter images not digest-pinned; kagent adapter enabled with empty gateway endpoint |
| Lens exits at boot | `cursorKey` fails re-validation (must be ≥ 32 chars) |
| **Gateway exits at boot** | **The `internalTls` trio is incomplete — 9443 is mTLS-only and fails fast** |

**Runtime (requests denied):**

| Symptom | Cause |
|---|---|
| Every Gate admission decision denies | `registry.url` unset — fail-closed by design |
| Agent server-side-apply fails Forbidden | Receiving namespace not in `rolebindingNamespaces` — upgrade the chart with the namespace listed |
| Lens 9443 closed | `queryTokens`/`cursorKey` not configured |
| Lens OTLP ingest closed | `otlpBindings` not configured (usage ingest unaffected) |
| Gateway loses budgets/metering on restart | `postgres.host` unset — outbox is in-memory (§3.6) |

Hook failures (secret-bootstrap, db-bootstrap), missing DSN Secrets, Gate
webhook-cert/9444 issues, Ingress/Istio 404/502, Studio TLS/backend-protocol,
fail-closed validation errors, and storage-class issues are covered in
[Troubleshooting](troubleshooting.md).

### 7.6 Artifact publishing

Artifact publishing is supported in this release set. Core 1.0.11 exposes
publish orchestration (`POST /v1/workspaces/{ws}/publishes`, inline and
staged) plus publish-session proxy routes; Registry 1.0.4 stages inline
publishes and records verification metadata; Studio 1.0.4 aligns its inline
agent publish to the Core route; Console 1.0.10 and `wftctl` 1.0.9 use the
same contract.

An artifact-bearing `AgentRelease` still fails closed until a Registry
publish record exists for its digest: Gate's baseline `publish-committed`,
`not-tombstoned`, and `deploy-visible` rules deny it by design. Publish
through Core's publish orchestration or the aligned Studio/`wftctl` flow
first, then Gate's publish pre-check evaluates the release; use
pinless-inline `AgentDefinition`s only when you intentionally avoid
artifacts ([Troubleshooting](troubleshooting.md#a-release-parks-waiting-for-a-policy-gate-decision-policycompliant-absent)).

## 8. Limitations

Stated plainly, so you can plan around them:

- **One umbrella release per cluster.** The Gate (`weftplane-gate-policy.weftplane.io`)
  and Operator (`weftplane-operator-validation.agents.weftplane.io`)
  ValidatingWebhookConfigurations are cluster-scoped with fixed names, so a
  second release in another namespace would collide on them. Run one
  management-plane release per cluster.
- **The embedded datastore is single-replica.** Postgres and the OCI
  registry each run one replica on a `ReadWriteOnce` PVC with no HA,
  replication, failover, or backup tooling. For production, use a managed
  Postgres and an external OCI backend (or run your own HA instances).
- **Studio is disabled by default.** Enabling it requires the first-run
  admin, a `studio-sp` credential, and explicit
  `studio.networkPolicy.databaseCIDR`/`probeCIDR` values (§4.5, §6.1).
- **Fleet is single-replica.** `replicaCount > 1` fails the render
  unless `leaderElection.enabled=true`, and leader election is not
  implemented — a two-replica pair with only the gate drops
  follower-landed status. There is no HA story for Fleet yet; its
  state lives in a single ConfigMap (§7.3).
- **The Agent is not in the umbrella.** Workload clusters install the Agent
  chart separately (§4.8).
- **Per-component charts are an advanced/legacy path.** The umbrella chart
  is the supported one-command install; installing components individually
  requires manual datastore provisioning and secret staging (§4.7).
- **Install-source verification covers releases cut by the shared release
  workflow.** Component repositories invoke the reusable `component-release.yml`
  workflow in `weftplane/weftplane`: it waits for a successful `ci.yml` push
  run on `main` for the tagged commit (fails closed on a failed run or a
  45-minute timeout), images are keyless cosign-signed with SPDX JSON SBOM and
  SLSA-lite provenance attestations (verified in-workflow), OCI charts are
  keyless cosign-signed, release tags are guarded against each chart's
  `Chart.yaml` (and `Chart.lock` for the umbrella), and a GitHub release is
  created with the chart package attached. The CLI remains on its
  GoReleaser pipeline (checksums, signatures, SBOMs, GitHub release). Artifacts
  published before this workflow was adopted are not retroactively signed.
- **The AgentWorkflow CRD is registered but the workflow engine is
  not implemented.** The kind ships; nothing reconciles it into
  executions.
- **`wftctl agent install` chart-version default.** Current released `wftctl`
  1.0.9 defaults `agent install --chart-version` to the current Agent chart
  1.0.6 (older `v1.0.8` defaulted `1.0.3`).
  Pass `--chart-version 1.0.6` explicitly when pinned to an older CLI
  (see [Installation §9](installation.md#9-cluster-registration-and-the-agent)).
- **Lens stores telemetry in Postgres.** A columnar telemetry store is
  a design-direction item, not something you can configure today.
- **Lens `internal`-class query tokens are not mTLS-wired.** The 9443 query
  listener is token-gated and plaintext in-cluster for that class; mTLS
  wiring is not implemented in the Lens chart (§3.2 of
  [Configuration](configuration.md#32-query-tokens-console-integration)).
- **Validated on kind (dev profile) and on a production-grade RKE2
  cluster with durable PVC-backed datastores.** The N-2 Kubernetes
  window (1.33–1.35) is the supported claim; broader distribution
  validation is not published. The charts declare no `kubeVersion`
  constraint.
- **No managed PKI, backup, or rotation tooling.** §5.1, §7.2, §7.3
  describe what exists; everything else is your (standard Kubernetes)
  responsibility.
