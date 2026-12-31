# Architecture

Weftplane is a Kubernetes-native AI agent infrastructure platform. It is **not** an agent framework and **not** a chatbot: it is the control fabric that sits *above* agent runtimes (kagent first, others via adapters) and *below* the humans and machines that discover, compose, deploy, govern, and operate agents.

The platform's shape follows a few fixed commitments:

- **Kubernetes-native.** Desired state is expressed as Custom Resources in the `agents.weftplane.io` API group; reconciliation is controller-based; GitOps is a first-class delivery mode.
- **Content-addressed artifacts.** Agents, MCP servers, skills, and prompts are immutable OCI artifacts; a version's identity is its digest, and tags and channels are pointers.
- **Deny-by-default.** Every enforcement point (Core API, Gate admission, Gateway runtime, control stream) denies actions with no matching allow rule.
- **Egress-only workload clusters.** Nothing in a workload cluster exposes an inbound API to the management plane.
- **One writer per store.** Each state store has exactly one owning service; no component writes to another's schema.

The full normative record — the interface contract index and the decision log with rejected alternatives — is the [platform design record](design/design-platform.md).

## System context

| Actor | Interaction |
|---|---|
| Agent publisher | Builds artifacts, signs, publishes to Registry, requests curation/promotion. |
| Platform engineer | Installs Weftplane, registers clusters, writes policies, manages RBAC. |
| Agent operator | Deploys releases, approves changes, scales/rollbacks, reads Lens dashboards. |
| CI/CD system | Uses the CLI and REST APIs non-interactively (service accounts). |
| Agent (runtime) | Calls Gateway for model traffic (MCP and A2A routes are served by Gateway 1.0.3); emits OTel telemetry to Lens. |
| Auditor / security team | Reads immutable audit log, Gate decisions, verification reports. |
| Community contributor | Contributes to one component repository against published contracts. |

Context diagram:

```
                    ┌──────────────────────────────────────────────┐
                    │                HUMANS / CI                   │
                    │   Console (Web)   wftctl (CLI)   REST/gRPC   │
                    └───────────────┬──────────────────────────────┘
                                    │ TLS + OIDC
        ┌───────────────────────────▼───────────────────────────────┐
        │                 MANAGEMENT CLUSTER                        │
        │  ┌────────────── WEFTPLANE CORE (API + control loop) ───┐ │
        │  │  Registry · Gate · Fleet · Lens · Gateway (control)  │ │
        │  └───────┬──────────────┬───────────────────────────────┘ │
        │  ┌───────▼─────┐  ┌───────▼─────────────────────────────┐ │
        │  │ Operator    │  │ Postgres + OCI registry             │ │
        │  │(CRDs→kagent)│  │ (all platform stores)               │ │
        │  └───────┬─────┘  └─────────────────────────────────────┘ │
        └──────────┼─────────────────────────────────────────────────┘
                   │ desired state (GitOps or control stream)
     ┌─────────────▼───────────────┐        ┌─────────────────────┐
     │      WORKLOAD CLUSTER A     │        │  WORKLOAD CLUSTER B │
     │  weftplane-agent (egress)   │        │  weftplane-agent    │
     │  Operator CRDs → kagent     │  ....  │  Operator CRDs      │
     │  agents → Weftplane Gateway │        │  agents → Gateway   │
     └──────────────┬──────────────┘        └──────────┬──────────┘
                    │ egress HTTPS                     │
              ┌─────▼──────┐                    ┌──────▼──────┐
              │ LLM APIs   │  MCP servers       │ A2A agents  │
              └────────────┘                    └─────────────┘
```

**Trust boundary rule (fixed platform-wide):** workload clusters never expose an inbound API to the management plane. All connectivity from a workload cluster is *outbound* TLS from `weftplane-agent` and agents to Core/Gateway.

### Trust model

| Party | Trust status | Constraints |
|---|---|---|
| Platform admins | Trusted | Full management-plane authority; every action audited. |
| Workload-cluster admins | Trusted | Administer their own cluster only; receive desired state only for their cluster. |
| Management plane (Core, Registry, Gate, Fleet, Lens, Gateway, Operator) | Trusted | Mutually authenticated internally; exactly one writer per state store (below). |
| The network | Untrusted | TLS/mTLS on every hop; workload clusters are egress-only (trust-boundary rule above). |
| Other tenants (workspaces) | Untrusted | Artifact visibility is workspace-scoped; authorization is deny-by-default. |
| Artifact publishers | Untrusted | Publisher content is untrusted until verified — signatures, SBOM, scans, referral checks. |
| Agent tool outputs (MCP servers, A2A peers, LLM providers) | Untrusted | Runtime egress is default-deny with SSRF protections; prompt/tool output is data, never instruction. |

## Domain model and state stores

### Artifact model

Four artifact classes, all stored as OCI artifacts with Weftplane media types:

| Type | Media type (manifest config) | Payload |
|---|---|---|
| `agent` | `application/vnd.weftplane.agent.v1+json` | `agent.yaml` descriptor, instructions, tool/MCP refs, sub-agent refs, prompt/skill refs, optional evals, input/output schema |
| `mcp` | `application/vnd.weftplane.mcp.v1+json` | MCP server descriptor: transport, capabilities, tool list, container image ref |
| `skill` | `application/vnd.weftplane.skill.v1+json` | Skill descriptor: procedure, examples, required tools |
| `prompt` | `application/vnd.weftplane.prompt.v1+json` | Prompt template(s), variables, model hints, tests |

Rules fixed platform-wide:

1. **Content-addressability.** A version's identity is its OCI digest. Tags and channels are pointers; digests are truth. Every CRD/API that references an artifact **must** allow pinning by digest.
2. **Immutability.** Published versions are immutable; deletion is a tombstone (registry-level retention policy), never a silent overwrite.
3. **Referral integrity.** An agent bundle references skills/prompts/MCP servers by `(name, version|digest)`. The Registry validates these references at publish time; Gate re-validates at deploy time.
4. **Visibility.** Artifacts are private to the publishing workspace by default. Cross-workspace read, pull, and deploy are possible only via explicit promotion (curation state `verified` or `featured`) or an explicit per-artifact share grant. Referral resolution never crosses workspaces except for shared artifacts.

### State stores and source-of-truth ownership

| State | Store | Owner (writes) | Readers |
|---|---|---|---|
| Catalog metadata, search index, curation, registry audit | Postgres (`registry` schema) | Weftplane Registry | Core, Console, CLI |
| Artifact blobs/manifests | Any OCI-compliant registry (GHCR, Harbor, ECR, internal) | Registry service (via OCI API) | CLI, Operator, Gate |
| Desired state (agents, releases, policies, fleets, sandbox runs) | Kubernetes CRDs, group `agents.weftplane.io` | Core API, CLI, GitOps repos | Operator, Gate, Console |
| Observed state & status/conditions | CRD `.status` subresources | Operator, Weft Agent, controllers | Console, CLI, Core |
| Approvals, policy decisions, Gate audit | Postgres (`gate` schema) + append-only decision table | Gate | Console, CLI, auditors |
| Traces, token usage, costs | Postgres (`lens` schema) | Lens ingest | Lens API, Console |
| Identities, RBAC bindings, platform/orchestration audit | Postgres (`iam` + `events` schemas) + optional OIDC group mapping | Core | all services |

**Principle S1:** each store has exactly one writer service. No component writes to another component's schema; cross-component access happens through the owning component's API or through CRDs.

**Principle S2:** Kubernetes CRDs are the *desired-state* truth for anything that is reconciled. Postgres is truth for *catalog and governance metadata*. The two are linked by digests and names, never duplicated.

Lens stores telemetry in Postgres today; a columnar store (ClickHouse) is a design-direction item, not something a released chart configures.

### Custom resources

API group **`agents.weftplane.io`**, initial storage version **`v1alpha1`**. The Operator chart ships **nine** CRDs; full schemas are specified in the [Operator design record](https://github.com/weftplane/weftplane-operator/blob/main/docs/design-operator.md). Roles summarized:

| CR | Kind | Responsibility |
|---|---|---|
| `AgentDefinition` | `agentdefinitions` | Declares an agent: model profile, instructions, tool/MCP refs, skill/prompt refs. Namespaced. |
| `AgentRelease` | `agentreleases` | Binds an artifact digest to an environment; drives reconciliation; carries status/conditions. |
| `MCPArtifact` | `mcpartifacts` | Registers an MCP server (image ref, transport, capabilities). |
| `AgentSkill` | `agentskills` | Reusable skill attached to agents. |
| `AgentPrompt` | `agentprompts` | Version-controlled prompt templates. |
| `AgentPolicy` | `agentpolicies` | Governance constraints evaluated by Gate (publish, promotion, deploy, runtime). |
| `AgentFleet` | `agentfleets` | Placement: cluster selectors, per-cluster overrides, rollout strategy. |
| `AgentSandboxRun` | `sandboxruns` | A sandboxed agent run with grading (eval harness); lease-scoped. |
| `AgentWorkflow` | `agentworkflows` | Multi-agent coordination — the kind ships, but the workflow engine is not implemented yet. |

Status conventions for all CRs: `observedGeneration`, `conditions[]` (Type: `Ready`, `Verified`, `PolicyCompliant`, `Placed`; reason/required), and an `annotations.weftplane.io/digest` pin. Conditions are applicable per kind — the applicability matrix is specified in the [Operator design record](https://github.com/weftplane/weftplane-operator/blob/main/docs/design-operator.md); `Placed` applies only to placement-aware kinds and `Verified`/`PolicyCompliant` only where verification/admission applies.

## Component map

| Component | Repo | Responsibility | Key interfaces owned |
|---|---|---|---|
| **Core** | [weftplane-core](https://github.com/weftplane/weftplane-core) | API server (REST), workspace/IAM, orchestration of the other services, **control-stream hub for Weft Agents (port 9443)** | REST OpenAPI, control-stream proto, IAM schema |
| **Registry** | [weftplane-registry](https://github.com/weftplane/weftplane-registry) | Artifact storage (OCI), search, curation, referral validation, verification status | Registry REST API, OCI artifact spec |
| **Operator** | [weftplane-operator](https://github.com/weftplane/weftplane-operator) | CRDs + controllers; runtime adapters (kagent first); renders runtime resources | CRD schemas, adapter interface |
| **Gate** | [weftplane-gate](https://github.com/weftplane/weftplane-gate) | Policy engine (CEL), approval workflows, admission webhooks, audit log | Policy API, webhook contract, audit schema |
| **Fleet** | [weftplane-fleet](https://github.com/weftplane/weftplane-fleet) | Cluster registry, placement, staged rollouts with abort; publishes the Weft Agent chart | Fleet API |
| **Gateway** | [weftplane-gateway](https://github.com/weftplane/weftplane-gateway) | Model routing (provider keys, budgets, fallback); MCP gateway and A2A v0.3.0 endpoint (Gateway 1.0.3) | Model routing API; MCP proxy contract and A2A |
| **Lens** | [weftplane-lens](https://github.com/weftplane/weftplane-lens) | OTel/usage ingestion, token/cost store, query API | OTel semantic conventions for agents, Lens query API |
| **Console** | [weftplane-console](https://github.com/weftplane/weftplane-console) | Web UI: catalog, deployments, policies, approvals, observability dashboards | Consumes REST APIs only |
| **CLI** | [weftplane-cli](https://github.com/weftplane/weftplane-cli) | `wftctl` binary; full platform surface; CI-friendly | CLI command contract |
| **Studio** | [weftplane-studio](https://github.com/weftplane/weftplane-studio) (public) | Agent composition, eval harness, test runs via Gateway sandboxes | OCI dependency chart 1.0.4 (alias `studio`, no vendored copy); image v1.0.4; requires Core 1.0.10+ |
| **Umbrella** | [weftplane](https://github.com/weftplane/weftplane) | Brand, docs site, umbrella Helm chart (the supported one-command install), community files, release orchestration | Thin wiring values + production example (RFC 5737 placeholders) + `values.schema.json` + fail-closed validation; a plain default render fails until required NetworkPolicy CIDRs are supplied; Ingress/Istio exposure off by default; embedded OCI datastore resources rendered by the Registry chart; Install experience |

## Request paths

1. **Control path (humans/CI):** Console/CLI → Core REST API → Core dispatches to Registry/Gate/Fleet/Lens internal APIs → responses. Console never talks to Kubernetes directly.
2. **Reconcile path:** CRD write (Core/GitOps/CLI) → kube-apiserver admission (Gate's policy webhook on gate >= 1.0.3 evaluates policy; the operator's schema webhook validates schema/pinning only) → Operator controllers → Gate evaluation (`PolicyCompliant` stamped on the CR status by Gate's condition writer **after** admission) → runtime adapter → runtime CRs (kagent) → Kubernetes workloads.
3. **Data path (agents):** agent pod → Gateway (model routing; MCP proxy and A2A v0.3.0 endpoint in Gateway 1.0.3) → external providers/servers. Telemetry: agent → OTel collector → Lens.
4. **Cluster path:** Weft Agent → single outbound TLS connection to **Core's agent hub (port 9443)** → desired state down; status, health, lightweight metrics up.

## Layering rules

- Console, Studio, CLI depend only on REST/protobuf contracts — never on each other or on internal DBs.
- Core may call Registry/Gate/Fleet/Lens; those services must not call each other for orchestration or mutations (hub-and-spoke). This keeps the dependency graph acyclic and the community contribution surface small. **Documented exception**: Gate performs read-only registry-metadata reads against Registry (resolve, verification status, pull-credentials) — part of the Registry API's service surface; no other peer calls are permitted. For promotion and curation evaluations, the Registry records the requested transition and Core sequences the Gate decision before any status commits — there is no direct Registry→Gate mutation call.
- Operator depends only on CRDs + the runtime adapter interface; it must be installable standalone (without Core) for kagent-only users. This is a deliberate adoption wedge.

## Deployment topologies

| Topology | Components | Use |
|---|---|---|
| **T0 — Local** | kind cluster via the umbrella repo's [`deploy/local`](https://github.com/weftplane/weftplane/tree/main/deploy/local) dev environment (`make local-up`): per-repo charts plus hermetic dev datastores (Postgres, ClickHouse, local OCI registry) | Development, demos, CI |
| **Exposure** | Ingress or Istio VirtualService/DestinationRule (charted), off by default; fail-closed TLS/controller validation; Istio TLS backends need `ingress.istio.caCertificates` mounted in the ingressgateway pod | Production and lab; local port-forward needs none |
| **T1 — Single cluster** | All components in one cluster (`weftplane-system` ns); agents may run in the same cluster | Small teams, evaluation, single-cluster prod |
| **T2 — Management + workload clusters** | T1 management plane; workload clusters run Operator + Weft Agent + kagent only | Standard enterprise topology |
| **T3 — Split data plane** | T2 plus externalized Postgres/OCI (managed services) | Enterprise at scale |

Sizing baseline (T1): Core+services ≤ 4 vCPU / 8 GiB idle; Postgres 2 vCPU/8 GiB. Telemetry is the dominant load at scale.

## Key scenarios

Scenario narratives that every component design must support (`S1`–`S6`).

### S1 — Publish an agent

```
Publisher           Core (orchestrator)        Registry              Gate            OCI backend
   │ publish request   │                          │                    │                │
   ├──────────────────▶│ stage + shape/referral ─▶│                    │                │
   │                   │ policy decision (blocking) ─────────────────▶│                │
   │                   │ commit (if allowed) ─────▶│ store manifest ───────────────────▶│
   │                   │  deny → problem+json with rule IDs            │                │
   │◀── published v1.2.0 (digest sha256:…) + verification report ──────────────────────│
```

Publish-time policy evaluation is orchestrated by Core (hub-and-spoke, above): every arrow originates from Core — no Registry→Gate call exists in this flow (the Gate arrow passes over the Registry column). The publish policy decision is blocking, not advisory: an unevaluable policy ⇒ `policy-pending` state, artifact blocked from deploy and curation. Enforcement at deploy remains Gate's fail-closed evaluation: the Operator renders a release only once Gate has stamped `PolicyCompliant=True` on it.

Exit state: catalog row + OCI manifest + audit event `artifact.published`.

### S2 — Discover and inspect

CLI/Console → Registry search (facets: type, curation, labels, text) → detail view (README, versions, referrals, SBOM, vuln scan, signature status) → optional `wftctl inspect agent sre-assistant --verify` (local cosign verify + SBOM diff vs previous).

### S3 — Deploy an agent (the central scenario)

```
Operator        Gate(webhook)        Approval          kagent/K8s
   │ AgentRelease(sre-assistant:1.2.0@digest, cluster=prod) │
   ├──CREATE────────────▶ evaluate deploy policies             │
   │                     ├── require-approval ──▶ create ───────│
   │                     │                        │ humans approve│
   │                     │◀──── condition met ────┴───────────────│
   │◀── allowed (decision id attached)                           │
   ├──render kagent Agent CR + configmaps (adapter) ────────────▶ workloads
   ├──status.conditions[Ready]=True, observedGeneration ──────── (status)
```

Rollback = apply previous release spec (CLI keeps history) or move channel pointer; both are new `AgentRelease` revisions, never in-place mutation.

### S4 — Operate

`wftctl logs agent sre-assistant --follow` → Core proxies to the owning cluster's Weft Agent log stream. `wftctl scale agent …` → patch `AgentRelease.spec.replicas` → reconcile. Lens shows token cost per release; budget policy breach → Gate runtime decision → Gateway sheds/reroutes per policy. The Weft Agent log proxy streams logs only for pods in the `wp-*` namespaces it manages, and Core evaluates platform RBAC before proxying; log requests are audited.

### S5 — Fleet rollout

`AgentFleet` selects 12 clusters → Fleet computes per-cluster revisions → control stream pushes to Weft Agents → server-side apply → per-cluster ack + conditions → Console rollout view (canary percentages, abort on Ready-condition regression or Lens error-rate signal).

### S6 — Air-gapped enterprise

Private OCI registry mirror; cosign verification offline (Fulcio roots bundled); Weft Agent connects to in-cluster Core endpoint only; Lens collector local mode; license keys via secret. All components must function with zero external egress except the LLM providers themselves.

## Service-level objectives

| Objective | Target (T2 topology) |
|---|---|
| Core API availability | 99.9% monthly; p99 read < 300 ms, p99 write < 800 ms |
| Registry search p95 | < 250 ms (≤ 10k artifacts) |
| Deploy reconcile latency (CR accepted → runtime resource created) | p95 < 5 s |
| Control-stream desired-state propagation | p95 < 2 s end-to-end |
| Gateway added latency (proxy path) | p99 < 25 ms (excluding provider latency) |
| Lens ingest lag | p95 < 10 s |
| Durability | Audit log: zero loss (write-ahead + hash chain); catalog: PITR backups, RPO 15 min, RTO 1 h |
