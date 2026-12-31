# Weftplane — Platform Design (Umbrella)

> **Internal design record, retained for reference.** The maintained public overview is [Architecture](../architecture.md). This document is the normative cross-component design record — component boundaries, state-store ownership, the interface contract index (§9), and the decision log (§12) — kept for contributors.

## 1. Purpose

Weftplane is a Kubernetes-native AI agent infrastructure platform. It is **not** an agent framework and **not** a chatbot: it is the control fabric that sits *above* agent runtimes (kagent first, others via adapters) and *below* the humans and machines that discover, compose, deploy, govern, and operate agents.

This document is the umbrella specification. It fixes the decisions that every component depends on and that no single component should make alone:

- component boundaries and responsibilities,
- the domain model and state stores,
- cross-cutting concerns (identity, policy, supply-chain security, observability, multi-tenancy),
- the interface contract index (which document owns which contract),
- deployment topologies and SLOs.

Anything not fixed here is deferred to the component design records (see §9 for their locations), which must conform to this document or amend it explicitly via the decision log (§12).

## 2. Goals and Non-Goals

### 2.1 Goals

1. **G1 — Full artifact lifecycle.** Discover, curate, version, distribute, deploy, govern, observe, and retire AI agents, MCP servers, skills, and prompts.
2. **G2 — Kubernetes-native.** Desired state is expressed as Custom Resources in API group `agents.weftplane.io`; reconciliation is controller-based; GitOps is a first-class delivery mode.
3. **G3 — Runtime-agnostic.** kagent is the first runtime adapter; the adapter interface (§8.4) must admit additional runtimes without CRD schema changes.
4. **G4 — Provider-agnostic.** No hard binding to a single LLM provider, MCP implementation, or agent framework.
5. **G5 — Enterprise governance.** Signatures, SBOMs, policy evaluation, approval workflows, RBAC, and immutable audit trails are core, not add-ons.
6. **G6 — Multi-cluster by design.** One management plane, many workload clusters, egress-only connectivity from workload clusters (§9).
7. **G7 — Community-decoupled.** Each component lives in its own repository with its own API surface, so the community can contribute to one component without building the whole platform.

### 2.2 Non-Goals

1. **NG1 — Agent execution.** Weftplane never executes agents itself; runtimes do (kagent, custom agents, future adapters).
2. **NG2 — Model hosting.** No model serving; Weftplane routes to external providers via Weftplane Gateway.
3. **NG3 — General artifact registry.** The Registry handles the four agent artifact classes (§5.1); it is not a generic Docker Hub/Artifactory replacement (though it *uses* OCI registries as storage).
4. **NG4 — Replacement for Kubernetes security.** Gate layers policy *on top of* Kubernetes RBAC/admission; it does not replace them.
5. **NG5 — v1 scope:** Studio evaluation harnesses, AgentWorkflow orchestration engine, and cross-tenant artifact marketplace are specified beyond the core control plane. Studio 1.0.4 has since shipped from its own repository and is consumed by the umbrella chart as an OCI dependency (no vendored copy); the AgentWorkflow engine and cross-tenant artifact marketplace remain unimplemented and deferred past GA.

## 3. Glossary

| Term | Definition |
|---|---|
| **Artifact** | An immutable, content-addressed package of one of four types: `agent`, `mcp`, `skill`, `prompt`. Stored as an OCI artifact. |
| **Bundle** | The payload layers of an agent artifact: descriptor, instructions, tool/MCP references, sub-agent references, prompt/skill references, optional evals. |
| **Version** | Immutable semantic version of an artifact (`MAJOR.MINOR.PATCH`, optionally `-rc.N`). |
| **Channel** | A mutable tag (`stable`, `latest`, or custom) that resolves to a version. Used for controlled rollout and rollback. |
| **Curation** | Registry metadata describing review status: `community`, `reviewed`, `verified`, `featured`, `deprecated`. |
| **Workspace** | The tenant unit: an isolated scope grouping projects, RBAC, quotas, and namespaces. |
| **Release** | A `AgentRelease` custom resource binding an artifact (by digest) to a target environment with configuration values. |
| **Placement** | The decision of which clusters/namespaces a Release is materialized into (Fleet). |
| **Runtime** | The execution substrate for an agent: kagent, custom agent container, future adapters. |
| **Runtime Adapter** | The Operator sub-controller that translates platform CRDs into runtime-specific resources. |
| **Weft Agent** | Lightweight outbound connector (`weftplane-agent`) running in each workload cluster; maintains the registration/control stream to Core. |
| **Control stream** | The authenticated gRPC stream from Weft Agent to Core carrying desired state down and status/metrics up. |
| **Gate decision** | The recorded result of a policy evaluation (allow/deny/require-approval) with rule IDs and evidence. |

## 4. Stakeholders and System Context

| Actor | Interaction |
|---|---|
| Agent publisher | Builds artifacts, signs, publishes to Registry, requests curation/promotion. |
| Platform engineer | Installs Weftplane, registers clusters, writes policies, manages RBAC. |
| Agent operator | Deploys releases, approves changes, scales/rollbacks, reads Lens dashboards. |
| CI/CD system | Uses the CLI and REST APIs non-interactively (service accounts). |
| Agent (runtime) | Calls Gateway for model/MCP/A2A traffic; emits OTel telemetry to Lens. |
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

**Trust boundary rule (fixed by this document):** workload clusters never expose an inbound API to the management plane. All connectivity from a workload cluster is *outbound* TLS from `weftplane-agent` and agents to Core/Gateway. This is a hard requirement for enterprise adoption (G6).

### Trust model

| Party | Trust status | Constraints |
|---|---|---|
| Platform admins | Trusted | Full management-plane authority; every action audited (§D8). |
| Workload-cluster admins | Trusted | Administer their own cluster only; receive desired state only for their cluster (§D7). |
| Management plane (Core, Registry, Gate, Fleet, Lens, Gateway, Operator) | Trusted | Mutually authenticated internally (§D2); exactly one writer per state store (§5.2). |
| The network | Untrusted | TLS/mTLS on every hop; workload clusters are egress-only (trust-boundary rule above). |
| Other tenants (workspaces) | Untrusted | Artifact visibility is workspace-scoped (§5.1 rule 4); authorization is deny-by-default (§D4, §8). |
| Artifact publishers | Untrusted | Publisher content is untrusted until verified — signatures, SBOM, scans, referral checks (§D5, §D6). |
| Agent tool outputs (MCP servers, A2A peers, LLM providers) | Untrusted | Runtime egress is default-deny with SSRF protections (§D6); prompt/tool output is data, never instruction. |

## 5. Domain Model and State Stores

### 5.1 Artifact model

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
4. **Visibility.** Artifacts are private to the publishing workspace by default. Cross-workspace read, pull, and deploy are possible only via explicit promotion (curation state `verified` or `featured`) or an explicit per-artifact share grant. Registry search results are scoped to the caller's workspace plus platform-shared artifacts. Referral resolution never crosses workspaces except for shared artifacts.

### 5.2 State stores and source-of-truth ownership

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

Lens stores telemetry in Postgres; a columnar store (ClickHouse) is a design-direction item, not something a released chart configures.

### 5.3 Custom resources (summary)

API group: **`agents.weftplane.io`**, initial storage version **`v1alpha1`**. Full schemas are specified in the [Operator design record](https://github.com/weftplane/weftplane-operator/blob/main/docs/design-operator.md); roles summarized here:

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
| `AgentWorkflow` | `agentworkflows` | Multi-agent coordination (specified; the kind ships but the workflow engine is not implemented yet). |

Status conventions for all CRs: `observedGeneration`, `conditions[]` (Type: `Ready`, `Verified`, `PolicyCompliant`, `Placed`; reason/required), and an `annotations.weftplane.io/digest` pin. Conditions are applicable per kind — the applicability matrix is specified in the [Operator design record](https://github.com/weftplane/weftplane-operator/blob/main/docs/design-operator.md); `Placed` applies only to placement-aware kinds and `Verified`/`PolicyCompliant` only where verification/admission applies.

## 6. Architecture Overview

### 6.1 Component map

| Component | Repo | Responsibility | Key interfaces owned |
|---|---|---|---|
| **Core** | `weftplane-core` | API server (REST), workspace/IAM, orchestration of the other services, **control-stream hub for Weft Agents (port 9443)** | REST OpenAPI, control-stream proto, IAM schema |
| **Registry** | `weftplane-registry` | Artifact storage (OCI), search, curation, referral validation, verification status | Registry REST API, OCI artifact spec |
| **Operator** | `weftplane-operator` | CRDs + controllers; runtime adapters (kagent first); renders runtime resources | CRD schemas, adapter interface |
| **Gate** | `weftplane-gate` | Policy engine (CEL), approval workflows, admission webhooks, audit log | Policy API, webhook contract, audit schema |
| **Fleet** | `weftplane-fleet` | Cluster registry, placement, rollout across clusters, Weft Agent lifecycle | Fleet API |
| **Gateway** | `weftplane-gateway` | Model routing (provider keys, budgets, fallback), MCP gateway, A2A endpoint | Model routing API, MCP proxy contract, A2A |
| **Lens** | `weftplane-lens` | OTel ingestion, trace/tool-call/token/cost store, query API | OTel semantic conventions for agents, Lens query API |
| **Console** | `weftplane-console` | Web UI: catalog, deployments, policies, approvals, observability dashboards | Consumes REST APIs only |
| **Studio** | `weftplane-studio` | Agent composition, eval harness, test runs via Gateway sandboxes | Public repository — released (chart 1.0.4) |
| **CLI** | `weftplane-cli` | `wftctl` binary; full platform surface; CI-friendly | CLI contract ([design-cli.md](https://github.com/weftplane/weftplane-cli/blob/main/docs/design-cli.md)) |
| **Umbrella** | `weftplane` | Brand, docs site, umbrella Helm chart, community files, release orchestration | Install experience (thin wiring values + production example; a plain default render fails closed until cluster-specific NetworkPolicy CIDRs are supplied) |

### 6.2 Request paths

1. **Control path (humans/CI):** Console/CLI → Core REST API → Core dispatches to Registry/Gate/Fleet/Lens internal APIs → responses. Console never talks to Kubernetes directly.
2. **Reconcile path:** CRD write (Core/GitOps/CLI) → Operator controllers → Gate admission hook → runtime adapter → runtime CRs (kagent) → Kubernetes workloads.
3. **Data path (agents):** agent pod → Gateway (model routing, MCP proxying, A2A) → external providers/servers. Telemetry: agent → OTel collector → Lens.
4. **Cluster path:** Weft Agent → outbound gRPC control stream → **Core (port 9443 — the C7 hub runs in Core)** (desired state down; status, health, lightweight metrics up).

### 6.3 Layering rules

- Console, Studio, CLI depend only on REST/protobuf contracts — never on each other or on internal DBs.
- Core may call Registry/Gate/Fleet/Lens; those services must not call each other for orchestration or mutations (hub-and-spoke). This keeps the dependency graph acyclic and the community contribution surface small. **Documented exception**: Gate performs read-only C2 metadata reads against Registry (resolve, verification status, pull-credentials) — part of C2's service surface; no other peer calls are permitted. Additional peer calls may be introduced later if latency demands. For promotion and curation evaluations, the Registry records the requested transition and Core sequences the Gate decision before any status commits — there is no direct Registry→Gate mutation call.
- Operator depends only on CRDs + the runtime adapter interface; it must be installable standalone (without Core) for kagent-only users. This is a deliberate adoption wedge.

## 7. Deployment Topologies

| Topology | Components | Use |
|---|---|---|
| **T0 — Local** | kind/k3d cluster via the umbrella repo's `deploy/local` dev environment (`make local-up`): per-repo charts plus hermetic dev datastores (Postgres, ClickHouse, local OCI registry) — the umbrella chart itself installs nothing | Development, demos, CI |
| **T1 — Single cluster** | All components in one cluster (`weftplane-system` ns); agents may run in the same cluster | Small teams, evaluation, single-cluster prod |
| **T2 — Management + workload clusters** | T1 management plane; workload clusters run Operator + Weft Agent + kagent only | Standard enterprise topology |
| **T3 — Split data plane** | T2 plus externalized Postgres/OCI (managed services) | Enterprise at scale |

Sizing baseline (T1): Core+services ≤ 4 vCPU / 8 GiB idle; Postgres 2 vCPU/8 GiB. Telemetry is the dominant load at scale.

## 8. Cross-Cutting Design Decisions

Each decision is summarized here with rationale; the authoritative detail lives in the component doc named in §9.

**Deny-by-default authorization** *(see §4 Trust model)*. Authorization is deny-by-default at every enforcement point (Core API, Gate admission, Gateway runtime, control stream): an action with no matching allow rule is denied. The platform threat model lives in §4; component docs inherit its assumptions and may extend but not contradict them.

### D1 — Languages and frameworks

- **Go (1.25+) for all backend services and the CLI.** Matches the cloud-native ecosystem (kagent, controller-runtime, cosign libs are Go-native), single hiring pool, one toolchain. HTTP via `net/http` + OpenAPI-generated server stubs; internal service calls via protobuf/ConnectRPC.
- **TypeScript + React for Console and Studio.** Vite build; shared design-token package published from `weftplane-console`.
- Alternatives rejected: Rust (community pool too small for this surface), Python services (packaging/performance for controllers), Java (weight).

### D2 — API conventions (platform-wide)

- Public surface: **REST/JSON, OpenAPI 3.1**, generated from a single `weftplane-core` API spec plus per-component specs. Errors: RFC 9457 `application/problem+json` with `type` URIs under `https://weftplane.io/problems/…`.
- Resource paths: `/v1/workspaces/{workspace}/…`; collection pagination via opaque cursors; field selection via `?fields=`.
- Internal service-to-service: protobuf over ConnectRPC on port 9443 within `weftplane-system`.
- **Internal transport security**. Internal calls use mutual TLS with per-component identities (SPIFFE-style) issued by the platform CA. NetworkPolicy in `weftplane-system` is default-deny with explicit per-service allowlists (including the Gate service port from Core and Gateway). Principle S1 is enforced at the database layer: each component uses a distinct least-privilege DB role; no component's credentials can write another's schema.
- Versioning: URL major (`/v1`); additive changes only within a major; deprecation notice via `Deprecation` + `Sunset` headers, minimum 2 minor releases notice (§D13).
- Idempotency: mutating requests accept `Idempotency-Key`; retried writes return the original result.
- All list endpoints sortable & filterable on a documented field set; every response carries `X-Request-Id`; tracing headers propagated (W3C `traceparent`).
- **Rate limiting**. Rate limiting is owned by Core for all REST/CLI traffic (per-identity and per-workspace quotas enforced at the API edge). Registry publish, Gateway inference, and Lens ingest define component-specific quotas in their own design docs and must return RFC 9457 `429` responses.

### D3 — Kubernetes CRD strategy

- Group `agents.weftplane.io`, versions `v1alpha1` → `v1beta1` → `v1`. CRD schemas live in `weftplane-operator` (single source), packaged via the umbrella chart.
- All CRs: namespaced, with `status` subresource, structural schemas, CEL validation rules for invariants, and printer columns (`Version`, `Phase`, `Age`).
- Storage version migrations handled by a conversion webhook from `v1beta1` onward; `v1alpha1` has no webhook (alpha breakage allowed with release notes).
- **Aggregation API decision:** Core does *not* use `k8s.io/apiserver` aggregated APIs at GA; it is a standalone REST service. Rationale: Registry/Gate data lives in Postgres, not etcd; an aggregated API would force that data into etcd or complicate auth. This may be revisited in a future release.

### D4 — Identity, authentication, authorization

- **Humans:** OIDC (any provider — Dex bundled for T0/T1; Okta/Entra/Auth0 in enterprise). CLI uses OAuth 2.0 Device Authorization Grant (`wftctl login`); tokens cached in `~/.weftplane/` with OS keychain where available. Console uses Authorization Code + PKCE.
- **Device-flow hardening and token storage**. Device-flow logins use verification codes valid ≤ 15 minutes, display an explicit anti-phishing notice ('Weftplane will never ask you to approve a login you did not start'), and bind the device code to the initiating session. Refresh tokens are stored only in the OS keychain; the plaintext-file fallback requires an explicit opt-in flag and warns on every use.
- **Workloads (agents):** bound Kubernetes service-account tokens projected into pods; exchanged at Gateway for short-lived scoped tokens. Cross-cluster Weft Agent authenticates with a per-cluster bootstrap token and an auto-renewed client certificate (credential lifecycle in §D10; registration protocol in the [Fleet design record](https://github.com/weftplane/weftplane-fleet/blob/main/docs/design-fleet.md)).
- **Gateway-issued token invariants**. Gateway-issued scoped tokens are ≤ 15 minutes, signed ES256 by the Gateway with JWKS published internally (keys rotated via `kid`), bound to a single agent lease and audience, and invalid on lease removal.
- **Authorization model:** platform RBAC in Postgres (`iam` schema): `User/Group/ServiceAccount → RoleBinding (role, scope=workspace|project|resource)`. Roles: `admin`, `publisher`, `deployer`, `approver`, `viewer`, `auditor` (read-only on audit log, Gate decisions, and verification reports; no publish/deploy/approve rights), plus custom roles. Kubernetes RBAC governs CRD access directly (Operator users); the two layers are bridged, not merged — Gate evaluates both for platform actions on CRDs (webhook).
- **Deny-by-default RBAC bridge**. The bridge is deny-by-default: at Gate admission, Kubernetes-authenticated principals are mapped to platform identities via a Core-owned mapping table; unmapped principals are denied unless the policy set explicitly marks the action `anonymous-allowed` (intended only for standalone Operator installs — see the standalone-Operator trade-off in §12). Platform roles never grant Kubernetes RBAC and vice versa. Mapping changes are audited.
- **Service-account lifecycle**. Service accounts use the client-credentials grant with workspace-scoped roles and mandatory expiry. The `approver` and `admin` roles are human-only — service accounts cannot hold them, so every approval traces to a person.
- Multi-tenancy: Workspace → Projects → Resources. Namespaces per project in each cluster: `wp-{workspace}-{project}` with a uniqueness-guaranteeing hash suffix (scheme below). Quotas per workspace enforced by Core; admission-level enforcement by Gate. A `platform` RoleBinding scope exists for bootstrap administration — workspace creation cannot be bootstrapped from within a workspace. The `platform` scope requires `workspace_id` to be NULL exactly when the scope is `platform`, enforced as a schema CHECK constraint.
- **Namespace naming uniqueness**. Namespace names are `wp-` + sanitized(workspace) + `-` + sanitized(project) + `-` + first 8 hex chars of a stable hash of `(workspace, project)`, truncated to 63 characters, guaranteeing uniqueness.
- **Quota source of truth and read path**. Workspace quotas are defined once (Core-owned) and read by Gate admission from a local cache with a maximum staleness of 60 s; quota-exceeded and quota-unavailable both deny (fail closed).
- **Workspace deletion semantics**. Workspace deletion revokes all role bindings and service accounts, tombstones artifacts, schedules namespace cleanup in registered clusters, and is itself an audited event.

### D5 — Artifact storage and supply-chain security

- Artifacts stored as OCI image manifests with custom config media types (§5.1) — compatible with GHCR/Harbor/ECR/ACR and `oras`/`cosign` tooling.
- **Signing:** Sigstore/cosign signatures required for `verified` curation and enforced by Gate at deploy time (policy-configurable: `require-signed: true`).
- **SBOM:** SPDX 2.3 SBOM attestation required at publish for `agent`/`mcp` types (policy-waivable).
- **Provenance:** SLSA v1.0 provenance attestation accepted and surfaced; generation guidance in publisher docs (GitHub Actions generic provenance).
- Referral validation: Registry resolves all `(name, version|digest)` references inside a bundle at publish; missing refs fail publish with a machine-readable report.
- **Immutability enforcement and referral pinning**. The Registry enforces immutability mechanically: republish of an existing `(name, version)` is rejected at the API layer and the OCI backend is configured with tag-immutability rules where supported. Referral resolution at publish stores the resolved digest of every reference; deploy-time re-validation compares against the recorded digests and fails closed on mismatch. Artifact names are namespaced by publishing workspace, and referral resolution is scoped to `(workspace, name, version)` — a same-named artifact from another workspace never satisfies a referral. The agent descriptor stores an `instructionsDigest` (SHA-256 of the `instructions` bundle layer); the instructions themselves ship only as a bundle layer.
- Vulnerability scanning: registry-side scan hook (Trivy) writes results as metadata; policy can block deploys with critical CVEs on referenced images (`mcp` container images).
- **Provenance verification and scan freshness**. When a policy requires a minimum SLSA level, provenance attestations are verified against a trusted-builder allowlist, not merely surfaced. Vulnerability scan results carry a scan timestamp; policies may require a maximum result age (default 7 days), and promotion to `verified` triggers a rescan.
- **Publish bounds**. Publish is bounded: per-workspace publish rate limits, maximum bundle size and layer count (defaults in chart values), and a referral-graph budget (default 200 resolved references per bundle); exceeding any bound rejects publish with a machine-readable report.

### D6 — Governance and policy architecture (Gate)

- Policy as CRD (`AgentPolicy`) + Gate engine. Evaluation points (fixed set):
  1. **Publish** (Core-orchestrated; see §10 S1) — artifact shape, licenses, signing, SBOM.
  2. **Promotion/Curation** — reviewer rules, who may mark `verified`.
  3. **Deploy/Admission** — validating webhook on `AgentRelease`/`AgentDefinition`/`MCPArtifact`: signature verification, image allowlists, budget limits, workspace quotas.
  4. **Runtime** (Gateway enforces) — model/tool allowlists per agent, token budget caps, egress targets for MCP.
- Expression languages: **CEL** for built-in rule types (fast, K8s-native); **OPA/Rego bundles** as the advanced escape hatch, loaded from OCI. Rule authoring UX lives in Console: the Console Policies view surfaces the recorded policy snapshot today (read-only), and a full authoring/CEL editor is a follow-up release item.
- **Rego bundle verification**. Rego bundles are cosign-verified against a platform-managed trust root before activation; unsigned or unverifiable bundles are rejected and the rejection is audited.
- **Decision semantics**. Gate decision semantics: any deny overrides any allow; require-approval holds the action until satisfied or expired; if no policy matches a mutating action, the decision is deny.
- Approval workflow: `Approval` resource (Gate-owned) with requested changes snapshot, required approvers (users/groups), timeout/auto-expire, and immutable decision record. Deploy-time policies of type `require-approval` pause reconciliation until satisfied — Operator *waits* on the condition, it does not interpret policy itself.
- **Approval binding**. An Approval binds to a specific Gate decision ID and the snapshotted change digest; the change author cannot satisfy their own approval (platform-identity check); approvals expire on timeout; the approving identity is re-verified at approval time.
- **Policy enforcement topology (T2)**. In T2 topologies, deploy-time policy evaluation happens in the management cluster before desired state leaves it (Fleet performs a Gate pre-flight per per-cluster revision). GitOps-delivered renders are cosign-signed by Fleet with a platform key, and Weft Agent verifies the signature before apply. A Gate admission webhook in a workload cluster, where present, is defense-in-depth, not the enforcement point.
- **Default-deny runtime egress**. Runtime MCP egress policy is default-deny: an agent may connect only to MCP servers and A2A peers on its allowlist. The Gateway's MCP proxy and A2A endpoint block private, link-local, and cloud-metadata ranges, reject rebind-prone DNS resolution, and pin the resolved IP per connection.
- **A2A loop guard**. A2A calls carry originating-agent identity and hop count; the Gateway enforces a maximum hop depth and attributes token spend to the originating agent's budget, refusing calls that would exceed it.
- **Policy-constrained fallback routing**. Fallback model routing is policy-constrained: a fallback provider is eligible only if the agent's runtime policy (model allowlist, data-residency rules) permits it; otherwise the call fails closed with an audited `policy.decided` event.
- **Budget defaults and staleness**. Agents without a resolvable budget policy get the workspace default budget (never unlimited); Gateway caches budget state with a maximum staleness of 30 s, after which enforcement fails closed.
- **Publish-state consumption.** Gate consumes Registry publish state via direct read-only C2 pulls with a cache of at most 60 seconds; if the state is unavailable or a referenced digest is unknown, admission fails closed.
- **Referral-verification baseline.** Admission of a referencing CR (`agent`, `mcp`) enforces a non-disableable baseline policy that every bundle referral resolves and matches its recorded digest; skills and prompts are not admission-enforced resource types (the validating webhook does not match them).
- **Fail-closed admission**. `ValidatingWebhookConfiguration` objects for `agents.weftplane.io` CRDs use `failurePolicy: Fail`. If Gate is unavailable or a policy cannot be evaluated, the request is denied with a problem+json body naming the unevaluated rules. Gate availability is therefore on the deploy critical path (running workloads are unaffected; only new or updated CRs are blocked).
- Audit: every decision → append-only audit table (Postgres, partitioned monthly) + CloudEvents export (§D8). Audit is written **before** the action is applied (write-ahead decision record).

### D7 — Multi-cluster strategy (Fleet)

- Management cluster runs Core/Fleet; each workload cluster runs **Weft Agent** (`weftplane-agent`) — a thin deployment with: registration (bootstrap token → mTLS cert), outbound gRPC control stream, local CRD applier (applies rendered manifests), status/health reporter, and a minimal metrics proxy.
- Placement: `AgentFleet` selects clusters by label selectors and per-cluster overrides; Fleet materializes per-cluster `AgentRelease` objects either (a) via control stream to Weft Agent (default), or (b) via GitOps — rendered manifests pushed to a user-specified Git repo/branch (enterprise option).
- Delivery guarantees: per-cluster desired-state versioning with ack; Weft Agent applies idempotently (server-side apply) and reports conditions; retries with backoff; no lost updates via resourceVersion tracking.
- **Per-cluster control-stream authorization**. A Weft Agent authenticated as cluster X may receive desired state addressed only to cluster X and publish status only for cluster X; any other request is denied and audited. The agent's in-cluster ServiceAccount is restricted to the `wp-*` namespaces it manages and to the resource types it applies (no secret reads, no cluster-scoped writes), and rendered manifests are validated against the published CRD schemas before server-side apply. Desired-state messages carry a monotonically increasing per-cluster revision; the agent rejects revisions ≤ the last applied.
- **Control-stream backpressure**. The control stream applies per-connection quotas and backpressure; Lens ingest enforces per-workspace/cluster telemetry quotas and drops-with-metric on excess rather than exhausting disk.
- Not used at GA: OCM/Sveltos/Rancher integration (evaluated as alternatives in the [Fleet design record](https://github.com/weftplane/weftplane-fleet/blob/main/docs/design-fleet.md)).

### D8 — Eventing and audit

- Canonical event envelope: **CloudEvents 1.0** (JSON) with `type` namespace `io.weftplane.*` (e.g., `io.weftplane.artifact.published`, `io.weftplane.release.reconciled`, `io.weftplane.policy.decided`).
- Internally: Postgres `events` table + in-process fan-out; **externally:** webhook subscriptions (user-configured, HMAC-signed); NATS is an optional deployment for high-volume consumers.
- **Webhook egress validation**. Webhook subscription URLs must be HTTPS, validated against an egress allowlist; deliveries originate from an egress proxy that blocks private/link-local/metadata ranges. Activation requires an HMAC-signed challenge handshake; subscriptions are rate-limited per workspace and their changes are audited.
- Audit events are a strict subset with extra integrity guarantees (hash-chained: each audit row includes `prev_hash`; nightly anchor job). Core and Gate maintain independently anchored, verifiable audit chains correlated by request ID. Deep spec in the [Gate design record](https://github.com/weftplane/weftplane-gate/blob/main/docs/design-gate.md).
- **External audit anchoring and write protection**. The nightly anchor job publishes the chain head hash and length to an external append-only sink (RFC 3161 timestamp authority, write-once object storage, or a public transparency log). The audit DB role holds INSERT and SELECT only — no UPDATE or DELETE — and audit-write failure blocks the audited action (fail closed).
- **Minimum audit event set**. The minimum audit event set is fixed here: Gate decisions (allow/deny/require-approval), approval grants/denials/expiries, IAM changes (users, groups, role bindings, service accounts, identity mappings), cluster registration/deletion/revocation, workspace and project lifecycle, AgentPolicy and quota changes, curation and verification status changes, and webhook subscription changes. Component docs may extend this set but not shrink it.

### D9 — Observability standards

- All services: OpenTelemetry SDK (traces + metrics + logs), OTLP export; standard K8s/Go runtime metrics; `/healthz`/`/readyz` endpoints.
- **Agent semantic conventions** (owned by the [Lens design record](https://github.com/weftplane/weftplane-lens/blob/main/docs/design.md)): spans for `agent.run`, `llm.call` (model, provider, tokens in/out, cost), `tool.call` (mcp server, tool, duration, error), `agent.handoff`. Gateway injects these attributes even for non-instrumented agents (proxy-side metering) — this is the fallback path that guarantees cost data.
- User clusters: OTel Collector DaemonSet → Lens ingest (optional egress proxy mode for air-gapped).
- **Telemetry redaction and retention**. Telemetry pipelines apply credential redaction before storage: Authorization headers are never recorded, and `llm.call`/`tool.call` span bodies are stored only under a workspace-level opt-in with per-workspace retention limits. Lens owns the redaction/retention spec; Gateway enforces it at emission.

### D10 — Secrets and configuration

- No secrets in CRD specs or Registry bundles, ever (CEL validation rule rejects `secret`-shaped fields).
- **Typed secret references**. Bundle and CR schemas define every secret-bearing field as `secretKeyRef`-only (typed object with name/key, no inline value string); CEL validation rejects any non-ref value in those fields. Free-form secret detection is best-effort and is never relied upon.
- Model provider keys: stored in Kubernetes Secrets (or External Secrets Operator to Vault/ASM/KeyVault), referenced by `secretKeyRef` in `ModelProfile`; Gateway is the only reader.
- Per-agent configuration values in `AgentRelease.spec.values` are plain data (non-secret); secret values must be `secretKeyRef`.
- **Weft Agent credentials**: the bootstrap token is single-use, invalidated on first successful cert issuance, stored hashed, and delivered out-of-band (never committed in Helm values); `wftctl cluster register` writes it directly to the target cluster as a Secret. The registration handshake carries a server-verified nonce to prevent replay, and the agent verifies the Core endpoint against a pinned platform CA before presenting the token. The issued client certificate is renewed automatically every 30 days over the control stream. Per-cluster identities are revoked immediately on cluster deletion or explicit revocation, propagating to the control-stream hub within 60 seconds.
- **Encryption at rest**. State stores are encrypted at rest (managed-service or disk-level); backups are encrypted and restore-tested.

### D11 — Configuration and feature flags

- Helm values are the deployment interface (umbrella chart in `weftplane` repo); every component chart must be installable standalone with sane defaults.
- Runtime feature flags: `FeatureFlag` ConfigMap consumed by Core; documented matrix in each release; no per-customer code branches — flags gate features, not forks.

### D12 — Extension points (stability promises)

| Extension | Mechanism | Stability |
|---|---|---|
| Runtime adapters | Go interface + plugin registration in Operator (compiled-in at GA; external CRD-based adapters considered post-GA) | `v1alpha1` interface, changes allowed |
| Policy rule types | CEL built-ins (versioned set) + Rego bundles | CEL rules versioned; Rego is user-owned |
| Artifact types | Media-type registry (only 4 at GA; new types require spec PR) | Additive |
| Event consumers | Webhook subscriptions | Stable |
| Console plugins | None at GA (avoid premature UI plugin API) | — |

### D13 — Compatibility and deprecation policy

- Artifacts: SemVer; registries must not re-push existing `(name, version)`.
- Platform APIs: deprecation = notice release + 2 minor releases minimum before removal; alpha APIs exempt.
- CRD schema: fields never removed or repurposed within a version; `v1alpha1` may break between minors with migration notes; `v1beta1`/`v1` follow K8s API conventions.
- Kubernetes support window: N-2 minor versions (currently 1.33–1.35).
- Component compatibility matrix published per release in the umbrella repo.

### D14 — Licensing and repository governance

- License: **Apache-2.0** everywhere. DCO sign-off required (`Signed-off-by`); no CLA (revisit if a foundation joins).
- Every repo: README (badge, quickstart), CONTRIBUTING.md, CODE_OF_CONDUCT.md, SECURITY.md, CODEOWNERS, `.github/` workflows (lint, test, build, release), and a `docs/` folder carrying its design documentation.
- Release engineering: GoReleaser (CLI), helm push to GHCR (OCI charts), semver tags `vX.Y.Z` per repo; umbrella chart pins component versions; CLI/formulae (Homebrew, scoop) from release CI. Images: `ghcr.io/weftplane/<repo>` (repo name, e.g. `ghcr.io/weftplane/weftplane-core` — exception: the Console image is bare `ghcr.io/weftplane/console`); multi-arch (amd64/arm64). Chart packages are published under full repository names (`weftplane-console`, not `console`).

## 9. Interface Contract Index

The single registry of inter-component contracts. **Each contract has exactly one owning document.** Component docs must not contradict this table.

| # | Contract | Producer | Consumers | Defined in |
|---|---|---|---|---|
| C1 | Core REST API (workspaces, IAM, orchestration, proxy endpoints) | weftplane-core | Console, CLI, Studio | [design-core.md](https://github.com/weftplane/weftplane-core/blob/main/docs/design-core.md) |
| C2 | Registry REST API (search, curation, publish orchestration) | weftplane-registry | Core, CLI, Console | [design-registry.md](https://github.com/weftplane/weftplane-registry/blob/main/docs/design-registry.md) |
| C3 | OCI artifact specification (media types, bundle layout, referral schema) | weftplane-registry | CLI, Operator, Gate, community publishers | [design-registry.md](https://github.com/weftplane/weftplane-registry/blob/main/docs/design-registry.md) |
| C4 | CRD schemas, `agents.weftplane.io/v1alpha1` | weftplane-operator | Core, CLI, Console, Gate, GitOps users | [design-operator.md](https://github.com/weftplane/weftplane-operator/blob/main/docs/design-operator.md) |
| C5 | Policy rule DSL (CEL built-ins) + webhook admission contract + decision-id annotation and Gate-owned `PolicyCompliant`/`Verified` condition writes on CR status (written post-admission by Gate's controller — a validating webhook cannot mutate) + condition reason vocabulary (defined in the Gate design record) + publish-pending visibility at admission | weftplane-gate | Operator, Registry, Core | [design-gate.md](https://github.com/weftplane/weftplane-gate/blob/main/docs/design-gate.md) |
| C6 | Approval workflow API + audit event schema | weftplane-gate | Core, Console, CLI | [design-gate.md](https://github.com/weftplane/weftplane-gate/blob/main/docs/design-gate.md) |
| C7 | Weft Agent registration + control-stream protobuf — **the hub runs in Core (port 9443)** | weftplane-core | weftplane-agent, Core | [design-fleet.md](https://github.com/weftplane/weftplane-fleet/blob/main/docs/design-fleet.md) |
| C8 | Model routing API, MCP gateway contract, A2A endpoint | weftplane-gateway | agents (runtime), Studio | [design-gateway.md](https://github.com/weftplane/weftplane-gateway/blob/main/docs/design-gateway.md) |
| C9 | Agent telemetry semantic conventions + Lens query API | weftplane-lens | Gateway, runtimes, Console (via Core proxy — Console never calls Lens directly, §6.2) | [lens docs/design.md](https://github.com/weftplane/weftplane-lens/blob/main/docs/design.md) |
| C10 | CLI command contract (`wftctl`) | weftplane-cli | users, CI | [design-cli.md](https://github.com/weftplane/weftplane-cli/blob/main/docs/design-cli.md) |
| C11 | Event envelope (`io.weftplane.*` CloudEvents) + webhook subscription API | weftplane-core | all (this doc §D8 defines envelope) | envelope: here; subscriptions: [design-core.md](https://github.com/weftplane/weftplane-core/blob/main/docs/design-core.md) |
| C12 | Umbrella Helm chart values contract | weftplane (umbrella) | installers | [chart/weftplane/](https://github.com/weftplane/weftplane/tree/main/chart/weftplane) |

## 10. Key End-to-End Scenarios

Scenario narratives that every component design must support. Numbered for reference (`S1`–`S6`).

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

Publish-time policy evaluation is orchestrated by Core (§6.3 hub-and-spoke, D6): every arrow originates from Core — no Registry→Gate call exists in this flow (the Gate arrow passes over the Registry column). The publish policy decision is blocking, not advisory: an unevaluable policy ⇒ `policy-pending` state, artifact blocked from deploy and curation. Enforcement at deploy remains Gate's fail-closed admission (D6).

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

## 11. Service-Level Objectives

| Objective | Target (T2 topology) |
|---|---|
| Core API availability | 99.9% monthly; p99 read < 300 ms, p99 write < 800 ms |
| Registry search p95 | < 250 ms (≤ 10k artifacts) |
| Deploy reconcile latency (CR accepted → runtime resource created) | p95 < 5 s |
| Control-stream desired-state propagation | p95 < 2 s end-to-end |
| Gateway added latency (proxy path) | p99 < 25 ms (excluding provider latency) |
| Lens ingest lag | p95 < 10 s |
| Durability | Audit log: zero loss (write-ahead + hash chain); catalog: PITR backups, RPO 15 min, RTO 1 h |

## 12. Decision Log

| Decision | Rationale | Alternatives considered |
|---|---|---|
| Multi-repo, one repo per component | Community decoupling, independent releases | Monorepo (rejected: coupling, CI scale) |
| OCI registries as artifact storage | Ubiquitous infrastructure, cosign/oras ecosystem | Custom blob store, Git LFS, S3-only |
| kagent as first runtime adapter | K8s-native, CRD-based, active ecosystem. Note: kagent 1.x requires a Harness/substrate (worker-pool) prerequisite — the Weftplane chart must supply a default Harness and the adapter fails closed without it (see the [Operator design record](https://github.com/weftplane/weftplane-operator/blob/main/docs/design-operator.md)) | Direct Deployment rendering (kept as "custom agent" adapter), LangGraph infra |
| CEL primary / OPA optional for policy | K8s-native, no extra dep for common rules | OPA-only, Kyverno reuse (insufficient domain model) |
| Egress-only workload clusters (Weft Agent) | Enterprise security posture; no inbound firewalling. Egress-only removes inbound attack surface but not exfiltration: outbound channels (Gateway, MCP, A2A, telemetry, control stream) each require their own egress policy (D6 runtime) and remain the platform's responsibility. | In-cluster agents / kube-apiserver federation (rejected) |
| Postgres as catalog/audit store; CRDs as desired-state store | Right tool per state class (S1/S2 principles) | Everything-in-etcd (rejected: scale, GC), everything-in-Postgres (loses GitOps) |
| Standalone Core REST API, not K8s aggregated API | Registry/Gate data is Postgres-native; simpler authz | `k8s.io/apiserver` aggregation (deferred, §D3) |
| ConnectRPC internally, REST publicly | Streaming + typed contracts internally; universal clients externally | gRPC-gateway, pure REST internal |
| CloudEvents + webhooks (NATS optional later) | Standard envelope, zero mandatory infra | NATS/Kafka mandatory (rejected for T0/T1) |
| Postgres-backed telemetry (Lens) | Durable usage/token metering without new infrastructure; a columnar store (ClickHouse) remains a design-direction item | ClickHouse now (no released chart consumes it), Loki-only (no cost metering) |
| Apache-2.0 + DCO | Frictionless adoption & contribution | CLA (deferred) |
| CLI binary `wftctl`, config in `~/.weftplane/` | `weftctl` conflicts with an existing project; avoids WeftOS collision | `weftplane` binary (reserved for possible rename, kept as alias) |
| Console/CLI never touch Kubernetes directly | Centralized authz, audit, and multi-cluster abstraction | Direct kubeconfig usage (allowed in `wftctl dev` local mode and for cluster bootstrap via `wftctl cluster register`, §D10) |
| Operator installable standalone | Adoption wedge for kagent users; simplifies testing. Standalone Operator installs run without Gate: policy evaluation, signature enforcement, and audit are absent. This is an explicit trade-off; the Helm value `gate.enforced=false` must be set deliberately and prints a security warning at install. | Core-mandatory coupling |

## 13. Risks and Open Questions

**Risks**

| # | Risk | Mitigation |
|---|---|---|
| R1 | kagent project drift/immaturity breaks the adapter | Adapter interface isolates runtime; keep "custom agent" (plain Deployment) adapter as fallback; upstream contributions |
| R2 | Scope too large for first release | The MVP slice (Registry+Core+Operator, single-cluster) shipped before breadth |
| R3 | Policy DSL grows into a second language | CEL built-ins are a fixed, versioned set; anything beyond → Rego, not new CEL libs |
| R4 | Token-cost attribution inaccuracy undermines trust | Gateway-side metering is the fallback source of truth; reconcile with provider invoices in Lens |
| R5 | Multi-repo drift (contracts diverge from code) | Contract index (§9) + CI contract tests generated from OpenAPI/proto; release checklist verifies |
| R6 | A2A/MCP spec churn | Version-pin protocols per release; Gateway translates; track upstream in the Gateway design record's open questions |

**Open questions (tracked to resolution in component docs)**

1. Registry search: Postgres FTS sufficient up to what scale before Meilisearch/OpenSearch? (Registry design record)
2. Do we ship a bundled Dex in the umbrella chart by default or make OIDC strictly bring-your-own? (Core design record)
3. AgentWorkflow engine: custom state machine vs. reusing Argo Workflows as a backend? (Operator design record, post-GA)
4. Webhook payload schema versioning policy for enterprise event consumers (Core design record)
5. Air-gapped Fulcio/Rekor mirror story details (Gate design record)
