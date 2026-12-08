<p align="center">
  <img src="assets/product-image.png" alt="Weftplane — Kubernetes-native AI agent management platform" width="100%">
</p>

# Weftplane

**Weftplane is a Kubernetes-native AI agent management platform: publish → govern → render → run agents, with policy and audit over every step.** It is the control fabric that sits above agent runtimes (kagent first, others via adapters) and below the humans and machines that discover, compose, deploy, govern, and operate agents. It is **not** an agent framework and **not** a chatbot.

## What it does

Every stage of the agent lifecycle maps to a dedicated component:

- **Publish & discover** — the [Registry](https://github.com/weftplane/weftplane-registry) stores agents, MCP servers, skills, and prompts as content-addressed OCI artifacts with search, curation, and verification metadata; [`wftctl`](https://github.com/weftplane/weftplane-cli) drives `search` / `inspect --verify` / `publish`. [Core](https://github.com/weftplane/weftplane-core) fronts it all with the platform REST API, workspaces, and IAM.
- **Govern** — [Gate](https://github.com/weftplane/weftplane-gate) is the policy decision point: fail-closed admission for `agents.weftplane.io` resources, versioned CEL policy rules, approvals, and a hash-chained decision/audit chain.
- **Render & deploy** — the [Operator](https://github.com/weftplane/weftplane-operator) ships the 9-kind `agents.weftplane.io` CRD set and reconciles releases into runtime resources (kagent adapter first, plus a plain-Deployment adapter), gated on Gate's `PolicyCompliant` condition. [Fleet](https://github.com/weftplane/weftplane-fleet) handles multi-cluster placement and staged rollouts with abort. The egress-only [Weft Agent](https://github.com/weftplane/weftplane-fleet) (agent chart) runs in each workload cluster and connects to Core's agent hub (port 9443).
- **Run** — the [Gateway](https://github.com/weftplane/weftplane-gateway) is the agent data path: model routing across providers with token budgets, MCP proxying, the A2A endpoint, and run leases.
- **Observe** — [Lens](https://github.com/weftplane/weftplane-lens) ingests usage-v1/OTLP telemetry and serves token/cost metering and the query API. The [Console](https://github.com/weftplane/weftplane-console) is the web UI: catalog, deployment dashboard, policy editor, approvals inbox, and cost dashboards.

Four traffic paths cover the platform (full detail in [docs/design/design-platform.md §6](docs/design/design-platform.md) and the [Architecture page](https://weftplane.github.io/weftplane/architecture/)): Console/`wftctl` → Core (control), CR write → Operator + Gate (reconcile), agent pods → Gateway → providers (data), and Weft Agent → Core's agent hub (port 9443) over a single outbound TLS connection per workload cluster (cluster). Workload clusters are egress-only — nothing in them exposes an inbound API to the management plane.

## See it in action

Short clips from a live deployment — a real install, a real agent cluster, the real console. Click a thumbnail to watch (each 30–60s, no audio):

| | |
|---|---|
| [![Installation — Helm OCI installs to 10/10 releases](docs/clips/thumbs/installation.png)](https://github.com/weftplane/weftplane/blob/main/docs/clips/installation.mp4)<br>**Installation** — charts pulled from GHCR, ten releases deployed, NodePorts probed green | [![Agent setup — registration to connected](docs/clips/thumbs/agent-setup.png)](https://github.com/weftplane/weftplane/blob/main/docs/clips/agent-setup.mp4)<br>**Agent setup** — register a workload cluster, stage its bootstrap token, watch the control stream connect |
| [![Console access — bootstrap-token pickup to dashboard](docs/clips/thumbs/console-access.png)](https://github.com/weftplane/weftplane/blob/main/docs/clips/console-access.mp4)<br>**Console access** — bootstrap-token pickup login and the Overview dashboard | [![Agents and observability — policies, audit, traces](docs/clips/thumbs/agents-observability.png)](https://github.com/weftplane/weftplane/blob/main/docs/clips/agents-observability.mp4)<br>**Agents & observability** — deployments, policy packs, Lens traces, and the hash-chained audit |

## Repository map

| Repository | Role |
|---|---|
| [weftplane-core](https://github.com/weftplane/weftplane-core) | Control plane — REST API, IAM & workspaces, publish/deploy orchestration, event hub |
| [weftplane-registry](https://github.com/weftplane/weftplane-registry) | OCI artifact registry for agents, MCP servers, skills & prompts — search, curation, verification metadata |
| [weftplane-operator](https://github.com/weftplane/weftplane-operator) | Kubernetes operator — `agents.weftplane.io` CRDs, controllers, runtime adapters (kagent first) |
| [weftplane-gate](https://github.com/weftplane/weftplane-gate) | Policy engine — fail-closed admission webhooks, CEL policy rules, approvals, hash-chained audit |
| [weftplane-cli](https://github.com/weftplane/weftplane-cli) | `wftctl` — login, search, publish, `inspect --verify`, deploy, fleet, audit |
| [weftplane-fleet](https://github.com/weftplane/weftplane-fleet) | Multi-cluster fleet management — placement, staged rollouts with abort; publishes the Weft Agent chart (the agent hub itself runs in Core) |
| [weftplane-gateway](https://github.com/weftplane/weftplane-gateway) | AI gateway — model routing with token budgets, MCP proxying, A2A endpoint, run leases |
| [weftplane-lens](https://github.com/weftplane/weftplane-lens) | Observability & cost — OTel ingest, token/cost metering, eval scorecards, query API |
| [weftplane-console](https://github.com/weftplane/weftplane-console) | Management web UI — catalog, deployment dashboard, policy editor, approvals inbox, cost dashboards |

Studio — the agent authoring studio (agent definitions, drafts, evalsets, runs, grading) — is public: [weftplane-studio](https://github.com/weftplane/weftplane-studio) (v1.0.0).

## Installation

**Status: v1.0.1 (released 2026-12-05).** The per-component Helm charts are the supported install path. The [umbrella chart](chart/weftplane/) in this repo is a skeleton by design — it declares no dependencies and installs no resources.

### Prerequisites

- **Kubernetes 1.33–1.35** — the supported N-2 window; charts declare no `kubeVersion` constraint, but other versions are not validated. The per-release component matrix and protocol pins ship in each release's notes (see the [v1.0.1 release](https://github.com/weftplane/weftplane/releases/tag/v1.0.1)).
- **Helm 3.8+** (OCI registry support).
- **Postgres 14+** reachable from the cluster — Core, Registry, Gate, Lens, and the Gateway each take a DSN (the Gateway's is for its durable usage outbox).
- **Access to `ghcr.io/weftplane`** — charts and images are published to GHCR and pull anonymously (the org is public). `helm registry login` and image-pull credentials are only needed for private mirrors (note: the core, registry, gate, gateway, lens, and operator charts accept an `imagePullSecrets` value; fleet, agent, and console do not).
- **An OIDC issuer** (recommended, not required) — without one, bootstrap-token and API-token auth still work.

### Installing `wftctl`

`wftctl` ships as release assets (no image, no chart). From the [weftplane-cli v1.0.1 release](https://github.com/weftplane/weftplane-cli/releases/tag/v1.0.1): download the archive for your platform (`wftctl_1.0.1_Darwin_arm64.tar.gz`, `wftctl_1.0.1_Darwin_x86_64.tar.gz`, `wftctl_1.0.1_Linux_arm64.tar.gz`, `wftctl_1.0.1_Linux_x86_64.tar.gz`, or the two Windows `.zip` archives), verify it against `checksums.txt`, and unpack the `wftctl` binary onto your `PATH` — or `go install github.com/weftplane/weftplane-cli/cmd/wftctl@v1.0.1`. `wftctl version` must print `1.0.1` and contract `c10-v1` — a binary printing `dev` is not a release build. Config lives in `~/.weftplane/`.

### Tag semantics — read this first

Charts and images live in the same GHCR org but in **different tag spaces**:

- **Charts use bare semver:** `--version 1.0.1` (all ten chart package names are the full repository names — the Console chart is `weftplane-console`).
- **Images use a `v`-tag:** `ghcr.io/weftplane/<image>:v1.0.1` (plus `:latest`). Never pull an image at bare `1.0.1` — that tag belongs to the chart. One naming exception: the Console **image** package is bare `console`.

All component images are multi-arch (linux/amd64 + linux/arm64).

### Install order

Install the component charts in dependency order — **Registry → Gate → Operator (CRDs first) → Core → Fleet → Agent (workload clusters) → Lens → Gateway → Console** — with the full story in the [Installation guide](https://weftplane.github.io/weftplane/installation/) and full `--set` value lists in [docs/administration.md §4](docs/administration.md).

Charts do **not** create most secrets — they reference pre-provisioned ones; private key material is never chart-rendered (the [secret matrix](docs/administration.md) lists every Secret, its keys, and its consumer). A condensed smoke profile:

```sh
kind create cluster --name weftplane && kubectl create namespace weftplane

# Registry — runs on in-memory seams until a Postgres DSN / OCI backend is set.
helm install registry oci://ghcr.io/weftplane/weftplane-registry --version 1.0.1 -n weftplane

# Operator — ships the 9 agents.weftplane.io CRDs; point it at Gate.
helm install operator oci://ghcr.io/weftplane/weftplane-operator --version 1.0.1 -n weftplane \
  --set policy.source=gate

# Core — config.registryURL is REQUIRED in-cluster (fails fast without it);
# config.gateURL must be Gate's admission :9443, not its ops :8081.
helm install core oci://ghcr.io/weftplane/weftplane-core --version 1.0.1 -n weftplane \
  --set config.registryURL=http://weftplane-registry.weftplane.svc.cluster.local:8080 \
  --set config.gateURL=https://weftplane-gate.weftplane.svc.cluster.local:9443 \
  --set config.fleetURL=https://weftplane-fleet.weftplane.svc.cluster.local:9443 \
  --set tls.existingSecret=core-tls
```

Fleet, Agent, Lens, Gateway, and Console each carry required values (TLS secrets, CIDRs, DSNs, ingest tokens) — do not skip their entries in the installation guide. For example, the Agent chart fails to render without `hub.endpoint` (Core's agent hub, `<core-host>:9443`), `cluster.name`, and its two egress CIDRs, and its bootstrap Secret must exist **before** install (§ below).

### First-run admin

On a fresh install, **Core mints a single-use, 24-hour admin token** (`wfp_boot_` prefix, 256-bit, stored hash-only) and writes the plaintext only to the `weftplane-core-bootstrap` Secret in its own namespace — never to logs or events:

```sh
kubectl -n weftplane get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d   # single use, 24h TTL
wftctl login --bootstrap-token               # token is read at the no-echo prompt
                                             # (or: wftctl login --bootstrap-token < token.txt)
                                             # then create real users/service accounts
```

GitOps alternative: stage your own token in a Secret and point Core's chart at it via `bootstrap.existingSecret` — same single-use burn semantics.

### Smoke checks

```sh
kubectl get crds | grep agents.weftplane.io   # 9 kinds present (incl. mcpartifacts, sandboxruns)
kubectl -n weftplane get pods                 # all Running/Ready
wftctl version                                # 1.0.1, contract c10-v1
wftctl login && wftctl whoami
wftctl search agent <query>                   # catalog search via Core's registry proxy
```

Then apply a minimal `AgentDefinition` + `AgentRelease`: the Operator renders it, Gate stamps `PolicyCompliant`, and `wftctl get agents` shows the release (there is no `wftctl get releases`). Finish with a liveness check: `kubectl -n weftplane port-forward svc/weftplane-core 8081:8081`, then `curl localhost:8081/healthz` and `/readyz`.

## Air-gapped and offline installs

Weftplane ships as standard OCI artifacts — charts and multi-arch images in GHCR — so an offline install uses the same artifacts through a mirror rather than a separate distribution:

1. **Mirror the artifacts.** Copy the component charts and images from `ghcr.io/weftplane` into your private registry with your standard OCI tooling. The design doc's air-gapped scenario ([docs/design/design-platform.md §10 S6](docs/design/design-platform.md)) assumes a private OCI registry mirror as the substrate.
2. **Redirect the installs.** Point Helm at the mirror for chart pulls (`helm registry login <mirror>`, then `helm install … oci://<mirror>/weftplane-<component> --version 1.0.1`), and set each chart's image repository/registry values (or a mirrored-registry imagePullSecret) so rendered pods pull from the mirror. Note the charts' image-pull-credential support differs: core, registry, gate, gateway, lens, and operator accept an `imagePullSecrets` value; fleet, agent, and console do not — deliver node-level credentials or serve those images from the mirror ([docs/administration.md §2](docs/administration.md)).
3. **Pre-provision the secrets.** Charts never render private key material — DSNs, signing keys, TLS bundles, and provider keys are all supplied as pre-provisioned Secrets ([docs/administration.md §3](docs/administration.md)). Build them in the target namespace before install.
4. **Distribute PKI out-of-band.** mTLS serving certs, client-CA bundles, and the agent's platform-CA ConfigMap (`weftplane-platform-ca`, key `ca.crt` — the agent refuses to boot TLS without it) are minted and distributed with your normal PKI process ([docs/administration.md §5.1, §6.3](docs/administration.md)).
5. **Stay egress-free.** The Weft Agent holds one outbound connection to Core's agent hub (in-cluster endpoint in the air-gapped scenario), and the only external egress in the S6 target is the LLM providers themselves.

There is no dedicated offline-bundle tooling published in the current release — the path above is the documented registry-mirror pattern.

## Documentation

- **[Installation](https://weftplane.github.io/weftplane/installation/)** ([`docs/installation.md`](docs/installation.md)) — the v1.0.1 install story end-to-end: datastores, secrets, per-component charts, cluster registration.
- **[Administration](https://weftplane.github.io/weftplane/administration/)** ([`docs/administration.md`](docs/administration.md)) — installing, configuring, and operating the platform on any conformant cluster (per-component charts, secrets, day-2 operations). The root-level [`ADMINISTRATION.md`](ADMINISTRATION.md) is a stub pointing here.
- **[Architecture](https://weftplane.github.io/weftplane/architecture/)** ([`docs/architecture.md`](docs/architecture.md)) — the component map, trust model, state stores, and request paths.
- [`docs/design/design-platform.md`](docs/design/design-platform.md) — the platform design record (retained for reference): contract index, decision log, risks.
- [`docs/`](docs/) — docs-site source (MkDocs).
- Release notes per component on GitHub Releases (e.g. the [v1.0.1 umbrella release](https://github.com/weftplane/weftplane/releases/tag/v1.0.1)).
- Local development: `make local-up` in this repo boots the T0 topology on kind (hermetic dev datastores; dev-only, not a production path) — see [`deploy/local/`](deploy/local/).

## Community

- [SECURITY.md](SECURITY.md) — report vulnerabilities via GitHub private vulnerability reporting (never public issues).
- [CONTRIBUTING.md](CONTRIBUTING.md) — trunk-based development; Conventional Commits subjects and DCO sign-offs are enforced by CI.
- [MAINTAINERS.md](MAINTAINERS.md) and [GOVERNANCE.md](GOVERNANCE.md) — the maintainer team and the lead-maintainer governance model.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
- **Compatibility policy** — supported Kubernetes window (N-2), upstream pins (kagent v1.0.1, A2A v0.3.0, usage-v1, c10-v1), and API stability per release; published in each release's notes (§D13 of the [design record](docs/design/design-platform.md)).
- **Deprecation policy** — REST APIs stable at `/v1`; CRD fields never removed or repurposed within a version; deprecations get at least two minor releases of notice (§D13 of the [design record](docs/design/design-platform.md)).

## Status

**Status: production-ready.** Weftplane v1.0.1 (released 2026-12-05; v1.0.0 GA 2026-11-27) is validated end-to-end: air-gapped offline install (image/chart bundle), per-component Helm charts, durable Postgres-backed datastores, and a full agent lifecycle proof — workspace → definition → publish → policy gate → sandboxed run → dual-grader evaluation (LLM judge + JSON schema) → per-grader run leases → results and transcripts persisted → clean teardown. Platform REST APIs are stable at `/v1`; the `agents.weftplane.io` CRDs are `v1alpha1`.

v1.0.1 (2026-12-05) restores release-artifact parity: all ten public components re-cut following the repository consolidation, and v1.0.1 is install-verified end-to-end on a production-grade cluster with zero bypasses.

Known gaps, stated so you can plan around them (full list in [docs/administration.md §8](docs/administration.md)):

- The umbrella chart installs nothing — per-component charts are the supported install path.
- No cosign/SBOM verification of the released GHCR images or charts; the platform verifies artifacts *inside* the platform (Gate policy, Agent signer keys), but there is no published verification story for the install source itself.
- Fleet runs single-replica with no HA story; its state lives in a single ConfigMap.
- The `AgentWorkflow` CRD is registered but the workflow engine is not implemented.
- Lens stores telemetry in Postgres; a columnar store is a design-direction item.
- Validated on kind (dev profile) and on a production-grade air-gapped RKE2 cluster with durable PVC-backed datastores — the N-2 Kubernetes window remains the supported claim.

## License

[Apache-2.0](LICENSE). DCO sign-off required on all commits (see [CONTRIBUTING.md](CONTRIBUTING.md)).
