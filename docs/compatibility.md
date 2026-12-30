# Compatibility

This page surfaces the platform compatibility matrix for the current release
train. The normative policies are §D13 of the
[platform design record](design/design-platform.md) and the pinned dependency
set in [`chart/weftplane/Chart.yaml`](https://github.com/weftplane/weftplane/blob/main/chart/weftplane/Chart.yaml).

## Current release set — umbrella 1.2.5

Components version independently; the umbrella chart pins the set below.

| Component | Chart | Image tag | Notes |
|---|---|---|---|
| `weftplane` (umbrella) | 1.2.5 | — | One release per cluster; components pass through under their top-level keys |
| `weftplane-core` | 1.0.10 | `weftplane-core:v1.0.10` | Inline publish orchestration, CloudEvents eventing/webhooks, `workspaceId` in `/v1/whoami` bindings; Studio 1.0.3 requires Core 1.0.9+ |
| `weftplane-gate` | 1.0.7 | `weftplane-gate:v1.0.7` | HA ops machinery (two replicas, PDB, leader election), `/metrics`; `apiserverPodPorts: [6443]` default |
| `weftplane-gateway` | 1.0.2 | `weftplane-gateway:v1.0.2` | A2A and MCP proxying; durable budget counters; 8443 agent listener; 9443 mTLS-only |
| `weftplane-lens` | 1.0.2 | `weftplane-lens:v1.0.2` | Postgres telemetry store; quotas, price book, purge ledger, deploy events |
| `weftplane-registry` | 1.0.3 | `weftplane-registry:v1.0.3` | Inline publish staging, verification/SBOM/SLSA metadata, OCI adapters; backend `distribution` → embedded `weftplane-oci` by default |
| `weftplane-console` | 1.0.9 | `console:v1.0.9` | Console image package is bare `console`; reserved routes and server-side IAM administration |
| `weftplane-fleet` | 1.0.5 | `weftplane-fleet:v1.0.5` | Agent chart 1.0.5; single-replica (leader election not implemented) |
| `weftplane-operator` | 1.0.5 | `weftplane-operator:v1.0.5` | Gateway lease refresh, `eval/invoke`, 9-kind `agents.weftplane.io` CRD set |
| `weftplane-studio` | 1.0.3 | `weftplane-studio:v1.0.3` | Vendored chart 1.0.3; disabled by default; requires Core 1.0.9+ |
| `weftplane-agent` | 1.0.5 | `weftplane-agent:v1.0.5` | Per workload cluster; not part of the umbrella |
| `wftctl` (CLI) | — | — | 1.0.8, contract `c10-v1`; `agent install --chart-version` still defaults to 1.0.3 |

## Platform support

| Item | Supported | Validated, not claimed | Notes |
|---|---|---|---|
| Kubernetes | 1.33–1.35 (N-2 window) | 1.36, 1.37 | Charts declare no `kubeVersion` constraint |
| Helm | 3.8+ with OCI registry support | — | Helm 4 installs the chart; use a values file for JSON-valued keys and avoid `--wait` on first install |
| Container images | linux/amd64, linux/arm64 | — | Multi-arch manifests |
| Embedded datastores | Single-replica PVCs | — | Non-HA; use external Postgres/OCI for HA |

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

**Contract implementation status in this release set:** Gateway 1.0.2
implements A2A v0.3.0 and MCP proxying (the earlier 501 responses are gone),
and Core 1.0.10 implements the `io.weftplane.*` CloudEvents 1.0 outbox, event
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
  documented per release.

See the [CHANGELOG](https://github.com/weftplane/weftplane/blob/main/CHANGELOG.md)
for release-level notes and [Administration §8](administration.md#8-limitations)
for current limitations.
