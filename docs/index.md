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
| Run | Gateway | Model routing across providers with token budgets and run leases; A2A v0.3.0 endpoint and MCP proxy (Gateway 1.0.2) |
| Observe | Lens, Console | usage-v1/OTLP ingest, token/cost metering and query API; web UI for catalog, deployments, policies, approvals, and cost dashboards |

Workload clusters are **egress-only**: a lightweight Weft Agent in each workload
cluster holds one outbound TLS connection to Core's agent hub (port 9443) —
nothing in a workload cluster exposes an inbound API to the management plane.

## Install in one command

```sh
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.5 -n weftplane-system --create-namespace
```

Do not add `--wait` on a first install: workloads mount DSN Secrets created by
the post-install `weftplane-db-bootstrap` hook, so Helm would time out before
that hook runs. The one-command path provisions an embedded PostgreSQL
datastore, an embedded OCI registry, hook-generated secrets, and Ingress
exposure; see [Installation §3](installation.md#3-one-command-install) for the
step-by-step walkthrough and [Quickstart](quickstart.md) for the ten-minute
happy path.

!!! warning "Known gaps in this release (v1.2.5)"

    Plan around these documented limits; the full list is in
    [Administration §8](administration.md#8-limitations).

    - **Embedded datastores are single-replica** (no HA/failover) and the
      platform ships **no backup/restore or managed PKI/rotation tooling**.
    - **Fleet is single-replica** — leader election is not implemented.
    - **The `AgentWorkflow` CRD is registered but the workflow engine is not
      implemented.**
    - **Install-source verification is incomplete** — the umbrella chart
      release itself still has no cosign signing or SBOM attestation, and the
      Lens, Registry, and Fleet release workflows still lack image/chart
      signing and SBOM attestation (Core, Gate, Gateway, Operator, CLI, and
      Studio releases publish signatures/SBOMs).
    - **Studio is vendored and disabled by default** — enabling it needs the
      first-run admin and a `studio-sp` credential; Studio 1.0.3 requires
      Core 1.0.9+.
    - **Lens internal mTLS is not implemented** — its 9443 query listener is
      token-gated but plaintext in-cluster (Lens 1.0.2).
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
| Model routing, budgets, run leases; A2A and MCP proxying | Gateway — routing, token budgets, run leases, A2A v0.3.0 endpoint and MCP proxy (Gateway 1.0.2) | Plugins/custom | Yes | No | Model config per agent |
| Runtime integration | Adapter interface; kagent first + plain Deployment | N/A | N/A | N/A | Native target |

## Compatibility at a glance

| Item | Supported | Notes |
|---|---|---|
| Kubernetes | 1.33–1.35 (N-2) | 1.36/1.37 validated, not claimed; charts declare no `kubeVersion` |
| Helm | 3.8+ with OCI support | Helm 4 installs the chart; no `--wait` on first install |
| Release set (umbrella 1.2.5) | Core 1.0.10, Gate 1.0.7, Gateway 1.0.2, Lens 1.0.2, Registry 1.0.3, Console 1.0.9, Fleet 1.0.5, Operator 1.0.5, Studio 1.0.3, Agent 1.0.5, `wftctl` 1.0.8 | See [Compatibility](compatibility.md) and [Installation §1.1](installation.md#11-component-versions-current-release-set) |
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
