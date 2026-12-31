# Compatibility

This page surfaces the platform compatibility matrix for the current release
train. The normative policies are §D13 of the
[platform design record](design/design-platform.md) and the pinned dependency
set in [`chart/weftplane/Chart.yaml`](https://github.com/weftplane/weftplane/blob/main/chart/weftplane/Chart.yaml).

## Current release set — umbrella 1.2.6

Components version independently; the umbrella chart pins the set below.

| Component | Chart | Image tag | Notes |
|---|---|---|---|
| `weftplane` (umbrella) | 1.2.6 | — | One release per cluster; thin wiring values + production example (RFC 5737 placeholders to replace); exposure (Ingress/Istio) off and fail-closed by default; a plain default render fails with actionable missing-CIDR errors — pass `-f` values; components pass through under their top-level keys |
| `weftplane-core` | 1.0.11 | `weftplane-core:v1.0.11` | Inline publish orchestration, CloudEvents eventing/webhooks, `workspaceId` in `/v1/whoami` bindings; Studio 1.0.4 requires Core 1.0.10+ |
| `weftplane-gate` | 1.0.8 | `weftplane-gate:v1.0.8` | HA ops machinery (two replicas, PDB, leader election), `/metrics`; self-managed webhook cert `weftplane-gate-webhook-cert` on port 9444 + VWC `caBundle` (no umbrella hook) |
| `weftplane-gateway` | 1.0.3 | `weftplane-gateway:v1.0.3` | A2A and MCP proxying; durable budget counters; 8443 agent listener; 9443 mTLS-only |
| `weftplane-lens` | 1.0.3 | `weftplane-lens:v1.0.3` | Postgres telemetry store; quotas, price book, purge ledger, deploy events; chart-owned `lens-ingest-token` (`ingestToken.create: true`) with structured telemetry/query keys |
| `weftplane-registry` | 1.0.4 | `weftplane-registry:v1.0.4` | Inline publish staging, verification/SBOM/SLSA metadata, OCI adapters; backend `distribution` → embedded `weftplane-oci` by default |
| `weftplane-console` | 1.0.10 | `console:v1.0.10` | Console image package is bare `console`; reserved routes and server-side IAM administration |
| `weftplane-fleet` | 1.0.6 | `weftplane-fleet:v1.0.6` | Agent chart 1.0.6; single-replica (leader election not implemented) |
| `weftplane-operator` | 1.0.6 | `weftplane-operator:v1.0.6` | Gateway lease refresh, `eval/invoke`, 9-kind `agents.weftplane.io` CRD set |
| `weftplane-studio` | 1.0.4 | `weftplane-studio:v1.0.4` | OCI dependency chart 1.0.4 (alias `studio`, no vendored copy); disabled by default; enabling requires explicit NetworkPolicy database/probe CIDRs; requires Core 1.0.10+ |
| `weftplane-agent` | 1.0.6 | `weftplane-agent:v1.0.6` | Per workload cluster; not part of the umbrella |
| `wftctl` (CLI) | — | — | 1.0.9, contract `c10-v1` (current released CLI); `agent install --chart-version` defaults to 1.0.6, matching the current Agent chart (released `v1.0.8` defaulted `1.0.3`) — pass `--chart-version 1.0.6` explicitly when pinned to released `v1.0.8` or any older CLI |

**CLI chart-version default note.** Released `wftctl` `v1.0.9` is the current CLI and defaults `agent install --chart-version` to Agent chart `1.0.6`; released `v1.0.8` and older defaulted `1.0.3`. Pass `--chart-version 1.0.6` explicitly when pinned to `v1.0.8` or older.

## Platform support

| Item | Supported | Validated, not claimed | Notes |
|---|---|---|---|
| Kubernetes | 1.33–1.35 (N-2 window) | 1.36, 1.37 | Charts declare no `kubeVersion` constraint |
| Helm | 3.8+ with OCI registry support | — | Helm 4 recommended; a plain default render fails by design — always pass a values file (production example); use a values file for structured/JSON-valued keys, pass `--take-ownership`/`--force-conflicts` for adoption upgrades, and avoid `--wait` on first install |
| Container images | linux/amd64, linux/arm64 | — | Multi-arch manifests; hook, Postgres, and embedded registry images are digest-pinned |
| Embedded datastores | Single-replica PVCs | — | Non-HA; default-deny umbrella NetworkPolicies; use external Postgres/OCI for HA |
| Exposure | Ingress or Istio (charted) | — | Off by default; enabling requires TLS (unless explicit `allowPlaintext`), explicit controller sources, and Gateway `agentTls` when exposed; Istio TLS backends also need `ingress.istio.caCertificates` mounted in the ingressgateway pod |

## Contracts and protocol pins

| Contract | Version | Owner |
|---|---|---|
| REST APIs | `/v1` (stable; additive within a major) | Core and components |
| CRDs (`agents.weftplane.io`) | `v1alpha1` | Operator |
| kagent runtime adapter | v1.0.1 | Operator |
| A2A (implemented) | v0.3.0 | Gateway |
| Usage telemetry | usage-v1 | Lens |
| CLI command contract | `c10-v1` | `wftctl` |
| CloudEvents envelope (implemented) | `io.weftplane.*` (CloudEvents 1.0) | Core |

**Contract implementation status in this release set:** Gateway 1.0.3
implements A2A v0.3.0 and MCP proxying (the earlier 501 responses are gone),
and Core 1.0.11 implements the `io.weftplane.*` CloudEvents 1.0 outbox, event
feeds, and HMAC-signed webhook delivery. Still unimplemented in this release
set: the `AgentWorkflow` execution engine (the CRD ships, but nothing
reconciles it), the Operator's kagent stdio MCP and `v1beta1` conversion and
mutating/defaulting paths, and Lens `internal`-class query-token mTLS (those
callers use token auth only).

## Compatibility policy

- **Kubernetes:** N-2 minor versions (currently 1.33–1.35). Validated also on
  1.36 and 1.37, which are not claimed as supported.
- **APIs:** REST APIs are stable at `/v1`; deprecations get at least two minor
  releases of notice with `Deprecation` and `Sunset` headers. Alpha/preview
  APIs are explicitly exempt from this stability promise.
- **CRDs:** fields are never removed or repurposed within a version;
  `v1alpha1` may break between minors with migration notes; `v1beta1`/`v1`
  follow Kubernetes API conventions.
- **Artifacts:** SemVer; registries must not re-push an existing `(name, version)`.
- **Upgrades:** upgrade one minor at a time; chart values and the
  [Installation §12](installation.md#12-upgrades-and-rollback) upgrade flow are
  documented per release. Upgrading from 1.2.5 needs the key-rename and
  adoption migration in
  [Installation §12](installation.md#upgrading-from-125).

See the [CHANGELOG](https://github.com/weftplane/weftplane/blob/main/CHANGELOG.md)
for release-level notes and [Administration §8](administration.md#8-limitations)
for current limitations.
