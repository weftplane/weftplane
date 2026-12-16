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

1. **Installation** — charts pulled from GHCR and ten releases deployed (recorded on the pre-umbrella per-component install; the one-command umbrella chart now deploys the whole stack as a single release, exposed through Ingress with no NodePorts).
2. **Agent setup** — register a workload cluster, stage its bootstrap token, watch the control stream connect.
3. **Console access** — bootstrap-token pickup login and the Overview dashboard.
4. **Agents & observability** — deployments, policy packs, Lens traces, and the hash-chained audit.

## Where to start

- **[Quickstart](quickstart.md)** — the happy path from zero to a working platform, copy-pasteable.
- **[Installation](installation.md)** — prerequisites, the one-command umbrella install (embedded datastores, hook-generated secrets, Ingress exposure), and per-component overrides with verification at every step.
- **[Identity, SSO, and access](identity.md)** — OIDC wiring for the Console and CLI, roles and team onboarding over Core REST, a Keycloak worked example that applies to any OIDC IdP, and a Dex lab alternative.
- **[Configuration](configuration.md)** — workspaces and roles, agent runtimes, telemetry bindings, and policy.
- **[Administration](administration.md)** — the deep reference: secrets matrix, TLS/PKI, day-2 operations, token rotation, upgrades, and backups.
- **[Troubleshooting](troubleshooting.md)** — every known failure mode as symptom → cause → fix.
- **[Datastore reference](appendix-datastore.md)** — tested reference manifests for a TLS Postgres 16 and a self-hosted OCI backend.
- **[Architecture](architecture.md)** — the component map, trust model, state stores, and request paths.

## Status

Components version independently; the current per-chart release set is tabled in [Installation §1.1](installation.md#11-component-versions-current-release-set). The supported install path is the [umbrella chart](https://github.com/weftplane/weftplane/tree/main/chart/weftplane) (chart 1.2.3): one `helm install` deploys every component, an embedded PostgreSQL datastore, an embedded OCI registry, and Ingress exposure, with the component charts available individually for advanced overrides. See the [CHANGELOG](https://github.com/weftplane/weftplane/blob/main/CHANGELOG.md) and the [platform design record](design/design-platform.md) for the normative cross-component decisions.
