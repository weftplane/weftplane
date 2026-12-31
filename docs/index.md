# Weftplane

<div class="hero" markdown>

![Weftplane — the control plane for agentic AI](assets/product-image.png){: .hero-image }

**The control plane for agentic AI.** Publish, govern, render, and run agents on Kubernetes — with policy and audit over every step.

[Quickstart](quickstart.md){: .md-button .md-button--primary }
[Installation](installation.md){: .md-button }
[GitHub](https://github.com/weftplane/weftplane){: .md-button }

</div>

Weftplane is a Kubernetes-native AI agent infrastructure platform. It is **not**
an agent framework and **not** a chatbot: it is the control fabric that sits
above agent runtimes (kagent first, others via adapters) and below the humans
and machines that discover, compose, deploy, govern, and operate agents.

## Why Weftplane

| Stage | Component | Role |
|---|---|---|
| Publish & discover | Registry, Core, `wftctl` | Content-addressed OCI artifacts for agents, MCP servers, skills, and prompts — search, curation, and verification metadata |
| Govern | Gate | Fail-closed admission for `agents.weftplane.io` resources, versioned CEL policy rules, approvals, and a hash-chained decision/audit chain |
| Render & deploy | Operator, Fleet | 9-kind CRD set, runtime adapters (kagent first + plain Deployment), multi-cluster placement and staged rollouts |
| Run | Gateway | Model routing across providers with token budgets and run leases; A2A v0.3.0 endpoint and MCP proxy (Gateway 1.0.3) |
| Observe | Lens, Console | usage-v1/OTLP ingest, token/cost metering and query API; web UI for catalog, deployments, policies, approvals, and cost dashboards |

Workload clusters are **egress-only**: a lightweight Weft Agent in each workload
cluster holds one outbound TLS connection to Core's agent hub (port 9443) —
nothing in a workload cluster exposes an inbound API to the management plane.

## Install in one command

The umbrella `values.yaml` is fail-closed: a plain `helm install`/`helm
template` with no values file **fails by design** with an actionable error
naming the missing NetworkPolicy CIDR keys. Copy the production example,
replace its RFC 5737 documentation placeholders with your cluster's real
CIDRs/hostnames, and install with that file:

```sh
cp chart/weftplane/examples/values-production.yaml my-values.yaml
# edit my-values.yaml: replace every placeholder CIDR/hostname/Secret name
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.6 -n weftplane-system --create-namespace -f my-values.yaml
```

Required when the component is enabled: Gate `networkPolicy.allowEgressCIDRs`
(or `egressAllowAny`) and webhook `apiserverIngressCIDRs` (or
`apiserverIngressAllowAny`); Operator `allowEgressCIDRs`/`allowAnyEgress` and
webhook `apiserverIngressCIDRs`/`allowAnyApiserverIngress`; Gateway
`apiServerCIDR` and/or `apiserverPodCIDRs`; Fleet
`allowEgressCIDRs`/`allowAnyEgress`; Core `egress.allowedCIDRs`/`allowedPeers`
(or `egress.allowAny`); Studio `databaseCIDR`/`probeCIDR` when enabled; Console
SSO IdP source; Ingress TLS plus controller source. Catch-all (`/0`) CIDRs are
rejected unless the owning boolean opt-in is true. The example uses no
catch-alls and renders as-is:

```sh
helm template weftplane chart/weftplane -n weftplane-system \
  -f chart/weftplane/examples/values-production.yaml >/dev/null
```

Do not add `--wait` on a first install: workloads mount DSN Secrets created by
the post-install `weftplane-db-bootstrap` hook, so Helm would time out before
that hook runs. The one-command path provisions an embedded PostgreSQL
datastore, an embedded OCI registry, hook-generated secrets, and fail-closed
defaults. Exposure (Ingress or Istio) is **off by default** and must be
enabled with TLS and explicit controller sources; see
[Installation §3](installation.md#3-one-command-install) and §7 for the
production example, and [Quickstart](quickstart.md) for the ten-minute
port-forward happy path.

!!! warning "Known gaps in this release (v1.2.6)"

    Plan around these documented limits; the full list is in
    [Administration §8](administration.md#8-limitations).

    - **Embedded datastores are single-replica** (no HA/failover) and the
      platform ships **no backup/restore or managed PKI/rotation tooling**.
    - **Fleet is single-replica** — leader election is not implemented.
    - **The `AgentWorkflow` CRD is registered but the workflow engine is not
      implemented.**
    - **Install-source verification covers releases cut by the shared release
      workflow** — component repos call the reusable `component-release.yml`
      workflow, which requires a successful `ci.yml` push run on `main` for the
      tagged commit (fails closed on a failed run or timeout), keyless
      cosign-signs images and OCI charts, attaches SPDX JSON SBOM + SLSA-lite
      provenance attestations to images (verified in-workflow), guards tags
      against `Chart.yaml`, and creates a GitHub release with the chart
      attached; `wftctl` remains GoReleaser-based. Earlier artifacts are not
      retroactively signed.
    - **Studio is an OCI dependency and disabled by default** — enabling it
      needs the first-run admin, a `studio-sp` credential, and explicit
      Studio NetworkPolicy database/probe CIDRs; Studio 1.0.4 requires
      Core 1.0.10+.
    - **Lens internal mTLS is not implemented** — its 9443 query listener is
      token-gated but plaintext in-cluster (Lens chart).
    - **Exposure and NetworkPolicy defaults are fail-closed** — Ingress/Istio
      is off until enabled with TLS and explicit controller sources; Studio,
      provider egress, apiserver pod CIDRs, and IdP egress require explicit
      values. See the production example.
    - **Validation scope:** Kubernetes 1.33–1.35 is the supported N-2 window;
      1.36 and 1.37 are validated but not claimed as supported.

## How Weftplane compares

Weftplane complements agent frameworks, gateways, policy engines, and runtimes
rather than replacing them:

| Capability | Weftplane | Agent framework (LangGraph, CrewAI, …) | Model gateway (LiteLLM, Kong AI Gateway, …) | Policy engine (OPA Gatekeeper, Kyverno) | kagent |
|---|---|---|---|---|---|
| Primary job | Control fabric: publish → govern → render → run | Build and execute agent logic | Route and meter model calls | Admit/deny Kubernetes resources | Reconcile agent CRs into workloads |
| Executes agent code | No — delegates to runtimes | Yes | No | No | Yes (runtime) |
| Artifact registry & curation | Yes — OCI, workspace-scoped, verification metadata | Framework-specific | No | No | No |
| Admission policy on CRs | Gate: CEL rules, approvals, fail-closed webhook | No | No | Yes — generic Kubernetes policies | No |
| Hash-chained audit & approvals | Yes — Gate decisions and write-ahead audit | No | Usage logs only | Audit only (no approvals) | No |
| Multi-cluster placement | Yes — Fleet + egress-only Weft Agent | No | Per-cluster | No | No |
| Model routing, budgets, run leases; A2A and MCP proxying | Gateway — routing, token budgets, run leases, A2A v0.3.0 endpoint and MCP proxy (Gateway 1.0.3) | Plugins/custom | Yes | No | Model config per agent |
| Runtime integration | Adapter interface; kagent first + plain Deployment | N/A | N/A | N/A | Native target |

## Compatibility at a glance

| Item | Supported | Notes |
|---|---|---|
| Kubernetes | 1.33–1.35 (N-2) | 1.36/1.37 validated, not claimed; charts declare no `kubeVersion` |
| Helm | 3.8+ with OCI support | Helm 4 installs the chart; no `--wait` on first install |
| Release set (umbrella 1.2.6) | Core 1.0.11, Gate 1.0.8, Gateway 1.0.3, Lens 1.0.3, Registry 1.0.4, Console 1.0.10, Fleet 1.0.6, Operator 1.0.6, Studio 1.0.4 (OCI), Agent 1.0.6, `wftctl` 1.0.9 | Single source: [Installation §1.1](installation.md#11-component-versions-current-release-set); see also [Compatibility](compatibility.md) |
| Contracts | REST `/v1`, CRDs `agents.weftplane.io/v1alpha1` | kagent v1.0.1, A2A v0.3.0 (implemented), usage-v1, c10-v1, CloudEvents 1.0 `io.weftplane.*` (implemented) |

The full per-release matrix and deprecation policy are on the
[Compatibility](compatibility.md) page.

## See it in action

Short clips from a live deployment — a real install, a real agent cluster, the
real console (each ~18–40s, no audio):

<p>
  <video controls preload="metadata" width="48%" poster="clips/thumbs/installation.png" src="clips/installation.mp4"></video>
  <video controls preload="metadata" width="48%" poster="clips/thumbs/agent-setup.png" src="clips/agent-setup.mp4"></video>
  <video controls preload="metadata" width="48%" poster="clips/thumbs/console-access.png" src="clips/console-access.mp4"></video>
  <video controls preload="metadata" width="48%" poster="clips/thumbs/agents-observability.png" src="clips/agents-observability.mp4"></video>
</p>

## Explore the docs

<div class="cards" markdown>

<div class="card" markdown>
### [Quickstart](quickstart.md)

From an empty cluster to a logged-in CLI and an attached workload cluster.
</div>

<div class="card" markdown>
### [Installation](installation.md)

Prerequisites, the one-command umbrella install, exposure, external databases,
Studio, upgrades, and air-gapped installs.
</div>

<div class="card" markdown>
### [Administration](administration.md)

Secrets matrix, TLS/PKI, day-2 operations, rotation, upgrades, backups, and
limitations.
</div>

<div class="card" markdown>
### [Architecture](architecture.md)

Component map, trust model, state stores, request paths, and topologies.
</div>

</div>

- [Identity & SSO](identity.md) — OIDC wiring, roles, team onboarding, Keycloak and Dex examples.
- [Configuration](configuration.md) — workspaces and roles, agent runtimes, Lens telemetry, Gate policy, Gateway runtime.
- [Troubleshooting](troubleshooting.md) — known failure modes as symptom → cause → fix.
- [Datastore reference](appendix-datastore.md) — reference TLS Postgres and self-hosted OCI backend manifests.
- [Compatibility](compatibility.md) — the release matrix, supported versions, and protocol pins.
- [Platform design record](design/design-platform.md) — normative cross-component decisions (retained for contributors).
