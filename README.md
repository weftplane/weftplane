<p align="center">
  <img src="assets/product-image.png" alt="Weftplane — Kubernetes-native AI agent management platform" width="100%">
</p>

# Weftplane

**Weftplane is a Kubernetes-native AI agent management platform: publish → govern → render → run agents, with policy and audit over every step.** It is the control fabric that sits above agent runtimes (kagent first, others via adapters) and below the humans and machines that discover, compose, deploy, govern, and operate agents. It is **not** an agent framework and **not** a chatbot.

## What it does

Every stage of the agent lifecycle maps to a dedicated component:

- **Publish & discover** — the [Registry](https://github.com/weftplane/weftplane-registry) stores agents, MCP servers, skills, and prompts as content-addressed OCI artifacts with search, curation, and verification metadata; [`wftctl`](https://github.com/weftplane/weftplane-cli) drives `search` / `inspect --verify` / `publish`. [Core](https://github.com/weftplane/weftplane-core) fronts it all with the platform REST API, workspaces, and IAM.
- **Govern** — [Gate](https://github.com/weftplane/weftplane-gate) is the policy decision point: fail-closed admission for `agents.weftplane.io` resources, versioned CEL policy rules, approvals, and a hash-chained decision/audit chain.
- **Render & deploy** — the [Operator](https://github.com/weftplane/weftplane-operator) ships the 8-kind `agents.weftplane.io` CRD set and reconciles releases into runtime resources (kagent adapter first, plus a plain-Deployment adapter), gated on Gate's `PolicyCompliant` condition. [Fleet](https://github.com/weftplane/weftplane-fleet) handles multi-cluster placement, staged rollouts with abort, and the egress-only Weft Agent in each workload cluster.
- **Run** — the [Gateway](https://github.com/weftplane/weftplane-gateway) is the agent data path: model routing across providers with token budgets, MCP proxying, the A2A endpoint, and run leases.
- **Observe** — [Lens](https://github.com/weftplane/weftplane-lens) ingests usage-v1/OTLP telemetry and serves token/cost metering and the query API. The [Console](https://github.com/weftplane/weftplane-console) is the web UI: catalog, deployment dashboard, policy editor, approvals inbox, and cost dashboards.

Four traffic paths cover the platform (full detail in [docs/design-platform.md §6](docs/design-platform.md)): Console/`wftctl` → Core (control), CR write → Operator + Gate (reconcile), agent pods → Gateway → providers (data), and Weft Agent → Fleet over a single outbound TLS connection per workload cluster (cluster). Workload clusters are egress-only — nothing in them exposes an inbound API to the management plane.

## Repository map

| Repository | Role |
|---|---|
| [weftplane-core](https://github.com/weftplane/weftplane-core) | Control plane — REST API, IAM & workspaces, publish/deploy orchestration, event hub |
| [weftplane-registry](https://github.com/weftplane/weftplane-registry) | OCI artifact registry for agents, MCP servers, skills & prompts — search, curation, verification metadata |
| [weftplane-operator](https://github.com/weftplane/weftplane-operator) | Kubernetes operator — `agents.weftplane.io` CRDs, controllers, runtime adapters (kagent first) |
| [weftplane-gate](https://github.com/weftplane/weftplane-gate) | Policy engine — fail-closed admission webhooks, CEL policy rules, approvals, hash-chained audit |
| [weftplane-cli](https://github.com/weftplane/weftplane-cli) | `wftctl` — login, search, publish, `inspect --verify`, deploy, fleet, audit |
| [weftplane-fleet](https://github.com/weftplane/weftplane-fleet) | Multi-cluster fleet management — placement, staged rollouts with abort, Weft Agent control stream |
| [weftplane-gateway](https://github.com/weftplane/weftplane-gateway) | AI gateway — model routing with token budgets, MCP proxying, A2A endpoint, run leases |
| [weftplane-lens](https://github.com/weftplane/weftplane-lens) | Observability & cost — OTel ingest, token/cost metering, eval scorecards, query API |
| [weftplane-console](https://github.com/weftplane/weftplane-console) | Management web UI — catalog, deployment dashboard, policy editor, approvals inbox, cost dashboards |

Studio (the agent authoring studio) is in active development and **not released** — it has no public repository yet.

## Installation

**Status: v1.0.0 (GA).** The per-component Helm charts are the supported install path. The [umbrella chart](chart/weftplane/) in this repo is a skeleton by design — it declares no dependencies and installs no resources.

### Prerequisites

- **Kubernetes 1.33–1.35** — the supported N-2 window (see [COMPATIBILITY.md](https://github.com/weftplane/weftplane/releases/download/v1.0.0/COMPATIBILITY.md)); charts declare no `kubeVersion` constraint, but other versions are not validated.
- **Helm 3.8+** (OCI registry support).
- **Postgres 14+** reachable from the cluster — Core, Registry, Gate, and Lens each take a DSN; the Gateway uses Postgres for its durable usage outbox.
- **Access to `ghcr.io/weftplane`** — charts and images are published to GHCR; while the org is private, run `helm registry login ghcr.io` for chart pulls and supply image-pull credentials (most charts accept an `imagePullSecrets` value).
- **`wftctl` 1.0.0** — from the [weftplane-cli v1.0.0 release](https://github.com/weftplane/weftplane-cli/releases/tag/v1.0.0) (multi-platform archives with SHA-256 checksums) or `go install github.com/weftplane/weftplane-cli/cmd/wftctl@v1.0.0`. `wftctl version` must print `1.0.0` and contract `c10-v1` — a binary printing `dev` is not a release build.
- **An OIDC issuer** (recommended, not required) — without one, bootstrap-token and API-token auth still work.

### Tag semantics — read this first

Charts and images live in the same GHCR org but in **different tag spaces**:

- **Charts use bare semver:** `--version 1.0.0`.
- **Images use a `v`-tag:** `ghcr.io/weftplane/<image>:v1.0.0` (plus `:latest`). Never pull an image at bare `1.0.0` — that tag belongs to the chart.

All component images are multi-arch (linux/amd64 + linux/arm64).

### Install order

Install the component charts in dependency order — **Registry → Gate → Operator (CRDs first) → Core → Fleet → Agent (workload clusters) → Lens → Gateway → Console** — with details and full `--set` value lists in [ADMINISTRATION.md §4](ADMINISTRATION.md) and the [v1.0.0 QUICKSTART](https://github.com/weftplane/weftplane/releases/download/v1.0.0/QUICKSTART.md).

Charts do **not** create most secrets — they reference pre-provisioned ones; private key material is never chart-rendered (the [secret matrix](ADMINISTRATION.md) lists every Secret, its keys, and its consumer). A condensed smoke profile:

```sh
kind create cluster --name weftplane && kubectl create namespace weftplane

# Registry — runs on in-memory seams until a Postgres DSN / OCI backend is set.
helm install registry oci://ghcr.io/weftplane/weftplane-registry --version 1.0.0 -n weftplane

# Operator — ships the 8 agents.weftplane.io CRDs; point it at Gate.
helm install operator oci://ghcr.io/weftplane/weftplane-operator --version 1.0.0 -n weftplane \
  --set policy.source=gate

# Core — config.registryURL is REQUIRED in-cluster (fails fast without it);
# config.gateURL must be Gate's admission :9443, not its ops :8081.
helm install core oci://ghcr.io/weftplane/weftplane-core --version 1.0.0 -n weftplane \
  --set config.registryURL=http://weftplane-registry.weftplane.svc.cluster.local:8080 \
  --set config.gateURL=https://weftplane-gate.weftplane.svc.cluster.local:9443 \
  --set config.fleetURL=https://weftplane-fleet.weftplane.svc.cluster.local:9443 \
  --set tls.existingSecret=core-tls
```

Fleet, Agent, Lens, Gateway, and Console each carry required values (TLS secrets, CIDRs, DSNs, ingest tokens) — do not skip their entries in the QUICKSTART. For example, the Agent chart fails to render without `hub.endpoint` and its two egress CIDRs, and its bootstrap Secret must exist **before** install (§ below).

### First-run admin

On a fresh install, **Core mints a single-use, 24-hour admin token** (`wfp_boot_` prefix, 256-bit, stored hash-only) and writes the plaintext only to the `weftplane-core-bootstrap` Secret in its own namespace — never to logs or events:

```sh
kubectl -n weftplane get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d   # single use, 24h TTL
wftctl login --bootstrap-token <token>       # then create real users/service accounts
```

GitOps alternative: stage your own token in a Secret and point Core's chart at it via `bootstrap.existingSecret` — same single-use burn semantics.

### Smoke checks

```sh
kubectl get crds | grep agents.weftplane.io   # 8 kinds present
kubectl -n weftplane get pods                 # all Running/Ready
wftctl version                                # 1.0.0, contract c10-v1
wftctl login && wftctl whoami
wftctl search agent <query>                   # catalog search via Core's registry proxy
```

Then apply a minimal `AgentDefinition` + `AgentRelease`: the Operator renders it, Gate stamps `PolicyCompliant`, and `wftctl get releases` shows the release. Finish with a liveness check: `kubectl -n weftplane port-forward svc/weftplane-core 8081:8081`, then `curl localhost:8081/healthz` and `/readyz`.

## Air-gapped and offline installs

Weftplane ships as standard OCI artifacts — charts and multi-arch images in GHCR — so an offline install uses the same artifacts through a mirror rather than a separate distribution:

1. **Mirror the artifacts.** Copy the component charts and images from `ghcr.io/weftplane` into your private registry with your standard OCI tooling. The design doc's air-gapped scenario ([docs/design-platform.md §10 S6](docs/design-platform.md)) assumes a private OCI registry mirror as the substrate.
2. **Redirect the installs.** Point Helm at the mirror for chart pulls (`helm registry login <mirror>`, then `helm install … oci://<mirror>/weftplane-<component> --version 1.0.0`), and set each chart's image repository/registry values (or a mirrored-registry imagePullSecret) so rendered pods pull from the mirror. Note the charts' image-pull-credential support differs: core, registry, gate, gateway, lens, and operator accept an `imagePullSecrets` value; fleet, agent, and console do not — deliver node-level credentials or serve those images from the mirror ([ADMINISTRATION.md §2](ADMINISTRATION.md)).
3. **Pre-provision the secrets.** Charts never render private key material — DSNs, signing keys, TLS bundles, and provider keys are all supplied as pre-provisioned Secrets ([ADMINISTRATION.md §3](ADMINISTRATION.md)). Build them in the target namespace before install.
4. **Distribute PKI out-of-band.** mTLS serving certs, client-CA bundles, and the agent's platform-CA ConfigMap (`weftplane-platform-ca`, key `ca.crt` — the agent refuses to boot TLS without it) are minted and distributed with your normal PKI process ([ADMINISTRATION.md §5.1, §6.3](ADMINISTRATION.md)).
5. **Stay egress-free.** The Weft Agent holds one outbound connection to Fleet (in-cluster endpoint in the air-gapped scenario), and the only external egress in the S6 target is the LLM providers themselves.

There is no dedicated offline-bundle tooling published at v1.0.0 — the path above is the documented registry-mirror pattern.

## Documentation

- [`ADMINISTRATION.md`](ADMINISTRATION.md) — installing, configuring, and operating the platform on any conformant cluster (per-component charts, secrets, day-2 operations).
- [`docs/design-platform.md`](docs/design-platform.md) — the platform design document: architecture, trust model, contracts, decision log.
- [`docs/`](docs/) — docs-site source (MkDocs).
- Release assets on the [v1.0.0 release](https://github.com/weftplane/weftplane/releases/tag/v1.0.0): [`QUICKSTART.md`](https://github.com/weftplane/weftplane/releases/download/v1.0.0/QUICKSTART.md) (kind smoke path), [`COMPATIBILITY.md`](https://github.com/weftplane/weftplane/releases/download/v1.0.0/COMPATIBILITY.md), and [`DEPRECATION.md`](https://github.com/weftplane/weftplane/releases/download/v1.0.0/DEPRECATION.md).
- Local development: `make local-up` in this repo boots the T0 topology on kind (hermetic dev datastores; dev-only, not a production path) — see [`deploy/local/`](deploy/local/).

## Community

- [SECURITY.md](SECURITY.md) — report vulnerabilities via GitHub private vulnerability reporting (never public issues).
- [CONTRIBUTING.md](CONTRIBUTING.md) — trunk-based development; Conventional Commits subjects and DCO sign-offs are enforced by CI.
- [MAINTAINERS.md](MAINTAINERS.md) and [GOVERNANCE.md](GOVERNANCE.md) — the maintainer team and the lead-maintainer governance model.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
- [`COMPATIBILITY.md`](https://github.com/weftplane/weftplane/releases/download/v1.0.0/COMPATIBILITY.md) — supported Kubernetes window, upstream pins (kagent v1.0.1, A2A v0.3.0, usage-v1, c10-v1), and API stability per release.
- [`DEPRECATION.md`](https://github.com/weftplane/weftplane/releases/download/v1.0.0/DEPRECATION.md) — the platform deprecation policy (REST APIs stable at `/v1`; CRD fields never removed within a version).

## Status

**Status: production-ready.** Weftplane v1.0.0 (GA, released 2026-11-27) is validated end-to-end: air-gapped offline install (image/chart bundle), per-component Helm charts, durable Postgres-backed datastores, and a full agent lifecycle proof — workspace → definition → publish → policy gate → sandboxed run → dual-grader evaluation (LLM judge + JSON schema) → per-grader run leases → results and transcripts persisted → clean teardown. Platform REST APIs are stable at `/v1`; the `agents.weftplane.io` CRDs are `v1alpha1`.

Released v1.0.0 chart/image artifacts predate some post-GA hardening carried on main (notably the sandbox-runtime chain and install fixes); current main is the validated tree, and a v1.0.1 cut is recommended for release-artifact parity.

Known gaps, stated so you can plan around them (full list in [ADMINISTRATION.md §8](ADMINISTRATION.md) and [QUICKSTART §7](https://github.com/weftplane/weftplane/releases/download/v1.0.0/QUICKSTART.md)):

- The umbrella chart installs nothing — per-component charts are the supported install path.
- No cosign/SBOM verification of the released GHCR images or charts; the platform verifies artifacts *inside* the platform (Gate policy, Agent signer keys), but there is no published verification story for the install source itself.
- Fleet runs single-replica with no HA story; its state lives in a single ConfigMap.
- The `AgentWorkflow` CRD is registered but the workflow engine is not implemented.
- Lens stores telemetry in Postgres; a columnar store is a design-direction item.
- Validated on kind (dev profile) and on a production-grade air-gapped RKE2 cluster with durable PVC-backed datastores — the N-2 Kubernetes window remains the supported claim.
- Studio is not released.

## License

[Apache-2.0](LICENSE). DCO sign-off required on all commits (see [CONTRIBUTING.md](CONTRIBUTING.md)).
