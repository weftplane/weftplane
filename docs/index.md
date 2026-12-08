# Weftplane

Weftplane is a Kubernetes-native AI agent infrastructure platform: publish → govern → render → run agents, with policy and audit over every step. It is the control fabric that sits above agent runtimes (kagent first, others via adapters) and below the humans and machines that discover, compose, deploy, govern, and operate agents.

It is **not** an agent framework and **not** a chatbot: Weftplane never executes agents itself and never hosts models — it routes to external providers and reconciles agent runtimes declared as Custom Resources.

## What it does

Every stage of the agent lifecycle maps to a dedicated component:

| Stage | Components | Role |
|---|---|---|
| Publish & discover | Registry, Core, `wftctl` | Content-addressed OCI artifacts for agents, MCP servers, skills, and prompts — search, curation, and verification metadata. Core fronts the platform REST API, workspaces, and IAM. |
| Govern | Gate | Fail-closed admission for `agents.weftplane.io` resources, versioned CEL policy rules, approvals, and a hash-chained decision/audit chain. |
| Render & deploy | Operator, Fleet | The Operator ships the 9-kind `agents.weftplane.io` CRD set and reconciles releases into runtime resources (kagent adapter first, plus a plain-Deployment adapter), gated on Gate's `PolicyCompliant` condition. Fleet handles multi-cluster placement and staged rollouts with abort. |
| Run | Gateway | The agent data path: model routing across providers with token budgets, MCP proxying, the A2A endpoint, and run leases. |
| Observe | Lens, Console | Lens ingests usage-v1/OTLP telemetry and serves token/cost metering and the query API. The Console is the web UI: catalog, deployment dashboard, policy editor, approvals inbox, and cost dashboards. |

Workload clusters are **egress-only**: a lightweight Weft Agent in each workload cluster holds a single outbound TLS connection to Core's agent hub (port 9443) — nothing in a workload cluster exposes an inbound API to the management plane.

Studio — the agent authoring studio (agent definitions, drafts, evalsets, runs, grading) — is public: [weftplane-studio](https://github.com/weftplane/weftplane-studio).

## See it in action

Short clips from a live deployment — a real install, a real agent cluster, the real console (each ~18–40s, no audio):

<p>
  <video controls width="48%" src="clips/installation.mp4?v=20261208"></video>
  <video controls width="48%" src="clips/agent-setup.mp4?v=20261208"></video>
</p>
<p>
  <video controls width="48%" src="clips/console-access.mp4?v=20261208"></video>
  <video controls width="48%" src="clips/agents-observability.mp4?v=20261208"></video>
</p>

1. **Installation** — charts pulled from GHCR, ten releases deployed, NodePorts probed green.
2. **Agent setup** — register a workload cluster, stage its bootstrap token, watch the control stream connect.
3. **Console access** — bootstrap-token pickup login and the Overview dashboard.
4. **Agents & observability** — deployments, policy packs, Lens traces, and the hash-chained audit.

## Where to start

- **[Installation](installation.md)** — prerequisites, datastore provisioning, and the per-component Helm install path for the current release.
- **[Architecture](architecture.md)** — the component map, trust model, state stores, and request paths.
- **[Administration](administration.md)** — secrets, configuration, day-2 operations, and troubleshooting.

## Status

**v1.0.1** (released 2026-12-05) is the current release: all ten public components re-cut, install-verified end-to-end on a production-grade cluster. The per-component Helm charts are the supported install path; the [umbrella chart](https://github.com/weftplane/weftplane/tree/main/chart/weftplane) is a skeleton by design and installs no resources. See the [CHANGELOG](https://github.com/weftplane/weftplane/blob/main/CHANGELOG.md) and the [platform design record](design/design-platform.md) for the normative cross-component decisions.
