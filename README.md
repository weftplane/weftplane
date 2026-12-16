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

Short clips from a live deployment — a real install, a real agent cluster, the real console (each ~18–40s, no audio):

https://github.com/user-attachments/assets/4cf125f6-fae6-4595-8102-7b546264711d

**Installation** — charts pulled from GHCR, ten releases deployed (the pre-umbrella per-component install).

https://github.com/user-attachments/assets/22633f50-a1da-450a-a78b-b47ea9609771

**Agent setup** — register a workload cluster, stage its bootstrap token, watch the control stream connect.

https://github.com/user-attachments/assets/a2c3f97b-3796-4ace-860a-bfbfc10d8c63

**Console access** — bootstrap-token pickup login and the Overview dashboard.

https://github.com/user-attachments/assets/db625b6a-77eb-4c13-b98a-dac49a0a97f2

**Agents & observability** — deployments, policy packs, Lens traces, and the hash-chained audit.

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

Studio — the agent authoring studio (agent definitions, drafts, evalsets, runs, grading) — is public: [weftplane-studio](https://github.com/weftplane/weftplane-studio) (chart 1.0.1; image v1.0.0).

## Installation

**Status: v1.2.3 — one-command umbrella install.** The [umbrella chart](chart/weftplane/) installs the whole platform — the eight OCI component charts, the vendored Studio chart, an embedded PostgreSQL datastore, an embedded OCI registry, and Ingress — in a single Helm release. The per-component charts remain published for advanced/BYO installs.

### Prerequisites

- **Kubernetes 1.33–1.35** — the supported N-2 window; charts declare no `kubeVersion` constraint, but other versions are not validated. The authoritative pinned component set for this release is [`chart/weftplane/Chart.yaml`](chart/weftplane/Chart.yaml); the per-component matrix is [Installation §1.1](docs/installation.md#11-component-versions-current-release-set), and release-level notes are on the [v1.2.3 release page](https://github.com/weftplane/weftplane/releases/tag/v1.2.3).
- **Helm 3.8+** (OCI registry support).
- **An ingress controller reachable from the cluster** (nginx, AWS ALB, istio, …) — Ingress is on by default; with no controller install with `ingress.enabled=false` and port-forward instead.
- **A default StorageClass** for the embedded datastore PVCs (Postgres 8Gi, OCI registry 10Gi), unless you pin `postgresql.persistence.storageClassName` / `ociRegistry.persistence.storageClassName`.
- **Access to `ghcr.io/weftplane`** — charts and images are published to GHCR and pull anonymously (the org is public). `helm registry login` and image-pull credentials are only needed for private mirrors (note: the core, registry, gate, gateway, lens, operator, and studio charts accept an `imagePullSecrets` value; fleet, console, and agent do not).
- **An OIDC issuer** (recommended, not required) — without one, bootstrap-token and API-token auth still work; with one, Console SSO and `wftctl login` work per user. See [Identity, SSO, and access](docs/identity.md).

### Installing `wftctl`

`wftctl` ships as release assets (no image, no chart). From the [weftplane-cli v1.0.7 release](https://github.com/weftplane/weftplane-cli/releases/tag/v1.0.7): download the archive for your platform (`wftctl_1.0.7_Darwin_arm64.tar.gz`, `wftctl_1.0.7_Darwin_x86_64.tar.gz`, `wftctl_1.0.7_Linux_arm64.tar.gz`, `wftctl_1.0.7_Linux_x86_64.tar.gz`, or the two Windows `.zip` archives), verify it against `checksums.txt`, and unpack the `wftctl` binary onto your `PATH` — or `go install github.com/weftplane/weftplane-cli/cmd/wftctl@v1.0.7`. `wftctl version` must print `1.0.7` and contract `c10-v1` — a binary printing `dev` is not a release build. Config lives in `~/.weftplane/`.

### Tag semantics — read this first

Charts and images live in the same GHCR org but in **different tag spaces**:

- **Charts use bare semver:** `--version 1.2.3` for the umbrella (`weftplane`); the component chart packages are their full repository names (`weftplane-core`, `weftplane-registry`, …, `weftplane-console`). The umbrella's `Chart.lock` pins the component chart versions it composes.
- **Images use a `v`-tag:** `ghcr.io/weftplane/<image>:v<version>` (plus `:latest`). Never pull an image at a bare semver — that tag belongs to the chart. Two naming exceptions: the Console **image** package is bare `console`, and Studio chart 1.0.1 defaults to image tag `v1.0.0`.

All component images are multi-arch (linux/amd64 + linux/arm64).

### One-command install

```sh
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.3 -n weftplane-system --create-namespace
```

Helm runs the pre-install `weftplane-secret-bootstrap` hook — which generates
the platform CA, every serving/client certificate, the ES256 signing keys and
the random tokens, creating each Secret **only when absent** — applies the
release, then runs the post-install `weftplane-db-bootstrap` hook, which
creates the database `weftplane`, the `wp_*` roles, schemas, extensions, the
per-component DSN Secrets and the Registry migrations. **You pre-create no
database, roles, schemas, or secrets on the default path.** Do not add
`--wait`: Helm would wait for workloads that mount the post-install-created
DSN Secrets, so the wait times out before those hooks run (see
[Troubleshooting](docs/troubleshooting.md)).

What the release installs: core, gate, gateway, lens, registry, console,
fleet, operator, an embedded PostgreSQL StatefulSet (`weftplane-postgres:5432`)
and an embedded OCI registry (`weftplane-oci:5000`), plus one Ingress per
public component — `console`, `core`, and `gateway` under `ingress.domain`
(default `weftplane.local`), plus `studio` when enabled. The registry Ingress
is off by default because the Registry API is unauthenticated; enable it with
`--set ingress.services.registry.enabled=true`. Every Service is `ClusterIP`;
no NodePort is created. Studio is disabled by default (its service-principal
credential needs the first-run admin).

```sh
# Verify
kubectl -n weftplane-system get pods            # all Running/Ready
kubectl -n weftplane-system get jobs            # empty on success; a failed hook Job remains
kubectl -n weftplane-system get svc             # ClusterIP only
kubectl -n weftplane-system get ingress         # console/core/gateway (+studio when enabled)
kubectl get crds | grep -c agents.weftplane.io  # 9
```

**Ingress controllers.** `ingress.className` defaults to `nginx`. Set it to
your controller's class name, or to `""` to defer to the cluster's default
IngressClass (only works when the controller marks its IngressClass as
default; ingress-nginx from plain manifests does not). Presets exist for nginx
(registry body size, gateway timeouts, Studio HTTPS) and AWS ALB
(`target-type: ip`, scheme, idle timeout, backend protocol); istio and other
controllers take your own annotations. The Gateway
and Studio NetworkPolicies are supplemented by an additive policy so the
ingress controller or cloud LB can reach their public ports. EKS: use an
EBS-backed StorageClass and an ACM certificate; AKS: nginx or the managed
webapprouting add-on plus an Azure Disk class.

**Overrides.** Disable any component with `<key>.enabled=false` (`core`,
`gate`, `gateway`, `lens`, `registry`, `console`, `fleet`, `operator`,
`studio`, `postgresql`, `ociRegistry`, `bootstrap`, `ingress`). To use a
managed Postgres instead of the embedded StatefulSet, set
`postgresql.enabled=false`, `externalDatabase.enabled=true`,
`externalDatabase.host=<host>`, `externalDatabase.adminSecret=<admin-secret>`
and `gateway.postgres.host=<host>`; to use an external OCI backend, set
`ociRegistry.enabled=false` and `registry.backend.url` (+
`registry.backend.existingSecret` if authenticated). The full value surface
is in the [Installation guide](https://weftplane.github.io/weftplane/installation/);
the per-component values pass through under their top-level keys.

### First-run admin

On a fresh install, **Core mints a single-use, 24-hour admin token** (`wfp_boot_` prefix, 256-bit, stored hash-only) and writes the plaintext only to the `weftplane-core-bootstrap` Secret in its own namespace — never to logs or events:

```sh
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d | wftctl login --bootstrap-token
wftctl whoami
```

`login` runs the bootstrap checklist — workspace `default`, project
`default`, and a workspace-admin binding — and prints report lines such as
`workspace default: created` (it does not print commands). It stores a
refreshable session in the OS keyring. The Console's **Session pickup** form
accepts the same token; the token is single-use — pick one redemption path.
With Core 1.0.6 and later the Console pickup and raw REST redemption
provision the same defaults (pass `"provision": false` to the raw REST call
to skip the checklist).

GitOps alternative: stage your own token in a Secret and point Core's chart at it via `core.bootstrap.existingSecret` — same single-use burn semantics.

**Per-user SSO and team onboarding.** When an OIDC issuer is configured, each member signs in through the Console's SSO button or `wftctl login`; Core JIT-provisions the user and syncs the IdP `groups` claim at each login. The CLI's client id is fixed at `wftctl`, so an IdP that serves both Console SSO and the CLI needs one public client named `wftctl` (set `console.idp.clientId` and `core.config.idpAudience` to it); a Console-only IdP may use any client id. An admin then grants workspace/project roles (or binds a group once for team-wide access) through Core REST. The full procedure, including Dex and Keycloak examples, is [Identity, SSO, and access](docs/identity.md).

Before agent CRs are admitted, map the Kubernetes principal (`system:admin`,
`kubernetes-admin`, `kind-kind`, …) to a Core **user**:

```sh
wftctl cluster map-identity --cluster <cluster-name> \
  --principal <k8s-principal> --user-id <user-uuid>
```

`--user-id` takes the Core user **UUID** from `wftctl whoami` →
`principal.id` (not a username; `--user` is an alias); mappings are
principal→user, not principal→platform-role. An unmapped write is denied
fail-closed with `gate.baseline.identity-mapped`. The same mappings are
exposed over REST (`GET`/`POST`/`DELETE`
`/v1/clusters/{name}/identity_mappings`); the SQL fallback and cautions are
in [Installation §8](https://weftplane.github.io/weftplane/installation/#map-kubernetes-identities-required-before-agent-crs-are-admitted).

### Smoke checks

```sh
kubectl get crds | grep agents.weftplane.io   # 9 kinds present (incl. mcpartifacts, sandboxruns)
kubectl -n weftplane-system get pods          # all Running/Ready
wftctl version                                # 1.0.7, contract c10-v1
wftctl login && wftctl whoami
wftctl search agent <query>                   # catalog search via Core's registry proxy
```

Finish with a liveness check: `kubectl -n weftplane-system port-forward svc/weftplane-core 8081:8081`, then `curl localhost:8081/healthz` and `/readyz` (`checks.policyEnforced=true`). To prove the control loop, load the demo allow policy pack and apply a **pinless-inline** `AgentDefinition` (no artifact reference); Gate stamps `PolicyCompliant=True` on its status. Artifact-bearing `AgentRelease`s cannot reach `PolicyCompliant` on v1.0.x because artifact publish orchestration is not implemented — plan rollouts around pinless-inline definitions. The manifests and expected denial messages are in [Installation §10](https://weftplane.github.io/weftplane/installation/#10-smoke-checks).

## Air-gapped and offline installs

Weftplane ships as standard OCI artifacts — charts and multi-arch images in GHCR — so an offline install uses the same artifacts through a mirror rather than a separate distribution:

1. **Mirror the artifacts.** Copy the umbrella chart and its nine component charts (eight OCI dependencies plus the vendored Studio chart) and the images from `ghcr.io/weftplane` into your private registry with your standard OCI tooling. The design doc's air-gapped scenario ([docs/design/design-platform.md §10 S6](docs/design/design-platform.md)) assumes a private OCI registry mirror as the substrate.
2. **Mirror the runtime images.** The nine component images, plus `postgres:17.6-alpine`, `registry:2.8.3`, `alpine/k8s:1.31.4`, and `alpine/openssl:3.5.10` (the two hook images). Point Helm at the mirror for chart pulls (`helm registry login <mirror>`, then `helm install … oci://<mirror>/weftplane --version 1.2.3`) and set the image repository values (or a mirrored-registry `imagePullSecrets`) so rendered pods pull from the mirror. Note the charts' image-pull-credential support differs: core, registry, gate, gateway, lens, operator, and studio accept an `imagePullSecrets` value; fleet, console, and agent do not, and the embedded Postgres/OCI and hook pods have no `imagePullSecrets` field — deliver node-level credentials or serve those images from the mirror.
3. **Secrets are still automatic.** The install hooks create the CA, certs, signing keys, tokens, and DSN Secrets from the mirrored images; you do not pre-provision them on the default path. To reuse a pre-provisioned CA, stage `bootstrap.secretBootstrap.platformCASecret`; to use an external database, pre-create its admin Secret ([Installation](https://weftplane.github.io/weftplane/installation/)).
4. **Distribute PKI to workload clusters out-of-band.** The agent's platform-CA ConfigMap (`weftplane-platform-ca`, key `ca.crt` — the agent refuses to boot TLS without it) is copied from the management cluster with your normal PKI process ([Installation §9](https://weftplane.github.io/weftplane/installation/#9-cluster-registration-and-the-agent)).
5. **Stay egress-free.** The Weft Agent holds one outbound connection to Core's agent hub (in-cluster endpoint in the air-gapped scenario), and the only external egress in the S6 target is the LLM providers themselves; mirror `gateway.providerEgress` endpoints if agents must reach model APIs through the mirror.

There is no dedicated offline-bundle tooling published in the current release — the path above is the documented registry-mirror pattern.

## Documentation

- **[Installation](https://weftplane.github.io/weftplane/installation/)** ([`docs/installation.md`](docs/installation.md)) — the v1.2.3 install story end-to-end: one-command umbrella install, embedded datastores, exposure and controllers, secrets, external DB, Studio, cluster registration, upgrades, air-gap.
- **[Configuration](https://weftplane.github.io/weftplane/configuration/)** ([`docs/configuration.md`](docs/configuration.md)) — day-1 configuration: workspaces and roles, agent runtimes, Lens telemetry, Gate policy, Gateway runtime.
- **[Administration](https://weftplane.github.io/weftplane/administration/)** ([`docs/administration.md`](docs/administration.md)) — the deep value reference and day-2 operations on any conformant cluster. The root-level [`ADMINISTRATION.md`](ADMINISTRATION.md) is a stub pointing here.
- **[Architecture](https://weftplane.github.io/weftplane/architecture/)** ([`docs/architecture.md`](docs/architecture.md)) — the component map, trust model, state stores, and request paths.
- [`docs/design/design-platform.md`](docs/design/design-platform.md) — the platform design record (retained for reference): contract index, decision log, risks.
- [`docs/`](docs/) — docs-site source (MkDocs).
- Release notes per component on GitHub Releases (e.g. the [v1.2.0 umbrella release](https://github.com/weftplane/weftplane/releases/tag/v1.2.0)).
- Local development: `make local-up` in this repo boots the T0 topology on kind (hermetic dev datastores; dev-only, not a production path) — see [`deploy/local/`](deploy/local/).

## Community

- [SECURITY.md](SECURITY.md) — report vulnerabilities via GitHub private vulnerability reporting (never public issues).
- [CONTRIBUTING.md](CONTRIBUTING.md) — trunk-based development; Conventional Commits subjects and DCO sign-offs are enforced by CI.
- [MAINTAINERS.md](MAINTAINERS.md) and [GOVERNANCE.md](GOVERNANCE.md) — the maintainer team and the lead-maintainer governance model.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
- **Compatibility policy** — supported Kubernetes window (N-2), upstream pins (kagent v1.0.1, A2A v0.3.0, usage-v1, c10-v1), and API stability per release; published in the release notes for this release (§D13 of the [design record](docs/design/design-platform.md)).
- **Deprecation policy** — REST APIs stable at `/v1`; CRD fields never removed or repurposed within a version; deprecations get at least two minor releases of notice (§D13 of the [design record](docs/design/design-platform.md)).

## Status

**Status: production-ready.** Weftplane v1.2.3 (released 2026-12-16; v1.0.0 GA 2026-11-27) is validated end-to-end: air-gapped offline install, the one-command umbrella chart, durable Postgres-backed datastores, and a full agent lifecycle proof — workspace → definition → publish → policy gate → sandboxed run → dual-grader evaluation (LLM judge + JSON schema) → per-grader run leases → results and transcripts persisted → clean teardown. Platform REST APIs are stable at `/v1`; the `agents.weftplane.io` CRDs are `v1alpha1`.

v1.2.3 (2026-12-16) is a production-readiness release on the 1.2.x train (core 1.0.8, gate 1.0.6, gateway 1.0.1, lens 1.0.1, registry 1.0.2, console 1.0.8, fleet 1.0.3, operator 1.0.3, and the vendored Studio 1.0.1, disabled by default): Gate 1.0.6 reuses a resolved approval for the same (subject, digest, approver set, quorum) so the operator's own metadata writes no longer re-open a pending window; Core 1.0.8 replaces the `AgentRelease` object when a re-deploy moves the artifact pin (the CRD pin is immutable) instead of failing admission with a 500; Console 1.0.8 renders Gate's approvals wire shape and forwards the decision POST; Operator 1.0.3 publishes the `bundle-puller` image alongside the operator and runtime images; and `wftctl` 1.0.7 sends PKCE S256 on device login and prints the `--print-code` screen immediately. The umbrella chart is the supported install: one Helm release deploys the full stack with an embedded PostgreSQL datastore, an embedded OCI registry, automatic secret bootstrap, an automatic database contract, and Ingress exposure on by default (no NodePorts).

Known gaps, stated so you can plan around them (full list in [docs/administration.md §8](docs/administration.md)):

- One umbrella release per cluster: the Gate and Operator ValidatingWebhookConfigurations are cluster-scoped with fixed names, so a second release in another namespace would collide on them.
- Studio 1.0.1 is vendored in the umbrella because its chart package is not yet published to GHCR; its service-principal credential still requires the first-run admin before enabling.
- The embedded PostgreSQL and OCI registry are single-replica with PVCs and no HA/failover/backup tooling; use a managed Postgres and external OCI backend for a highly available production posture.
- No cosign/SBOM verification of the released GHCR images or charts; the platform verifies artifacts *inside* the platform (Gate policy, Agent signer keys), but there is no published verification story for the install source itself.
- Fleet runs single-replica with no HA story; its state lives in a single ConfigMap.
- The `AgentWorkflow` CRD is registered but the workflow engine is not implemented.
- Lens stores telemetry in Postgres; a columnar store is a design-direction item.
- Validated on kind (dev profile) and on a production-grade air-gapped RKE2 cluster with durable PVC-backed datastores — the N-2 Kubernetes window remains the supported claim.

## License

[Apache-2.0](LICENSE). DCO sign-off required on all commits (see [CONTRIBUTING.md](CONTRIBUTING.md)).
