<p align="center">
  <img src="assets/product-image.png" alt="Weftplane — Kubernetes-native AI agent management platform" width="100%">
</p>

# Weftplane

[![CI](https://github.com/weftplane/weftplane/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/weftplane/weftplane/actions/workflows/ci.yml)
[![Docs](https://github.com/weftplane/weftplane/actions/workflows/docs.yml/badge.svg?branch=main)](https://github.com/weftplane/weftplane/actions/workflows/docs.yml)
[![Release](https://img.shields.io/github/v/release/weftplane/weftplane?label=release)](https://github.com/weftplane/weftplane/releases/tag/v1.2.6)
[![License](https://img.shields.io/github/license/weftplane/weftplane)](LICENSE)
[![Chart](https://img.shields.io/badge/chart-1.2.6-blue)](chart/weftplane/Chart.yaml)
[![Kubernetes](https://img.shields.io/badge/kubernetes-1.33--1.35-blue)](docs/compatibility.md)

**Weftplane is a Kubernetes-native AI agent management platform: publish → govern → render → run agents, with policy and audit over every step.** It is the control fabric that sits above agent runtimes (kagent first, others via adapters) and below the humans and machines that discover, compose, deploy, govern, and operate agents. It is **not** an agent framework and **not** a chatbot.

Quick links: [Quickstart](docs/quickstart.md) · [Installation](docs/installation.md) · [Docs site](https://weftplane.github.io/weftplane/) · [Compatibility](docs/compatibility.md)

## What it does

Every stage of the agent lifecycle maps to a dedicated component:

- **Publish & discover** — the [Registry](https://github.com/weftplane/weftplane-registry) stores agents, MCP servers, skills, and prompts as content-addressed OCI artifacts with search, curation, and verification metadata; [`wftctl`](https://github.com/weftplane/weftplane-cli) drives catalog `search`, `inspect --verify`, `pull`, and the aligned publish flow. [Core](https://github.com/weftplane/weftplane-core) fronts it all with the platform REST API, workspaces, IAM, and publish orchestration.
- **Govern** — [Gate](https://github.com/weftplane/weftplane-gate) is the policy decision point: fail-closed admission for `agents.weftplane.io` resources, versioned CEL policy rules, approvals, and a hash-chained decision/audit chain.
- **Render & deploy** — the [Operator](https://github.com/weftplane/weftplane-operator) ships the 9-kind `agents.weftplane.io` CRD set and reconciles releases into runtime resources (kagent adapter first, plus a plain-Deployment adapter), gated on Gate's `PolicyCompliant` condition. [Fleet](https://github.com/weftplane/weftplane-fleet) handles multi-cluster placement and staged rollouts with abort. The egress-only Weft Agent runs in each workload cluster and connects to Core's agent hub (port 9443).
- **Run** — the [Gateway](https://github.com/weftplane/weftplane-gateway) is the agent data path: model routing across providers with token budgets and run leases, plus the A2A v0.3.0 endpoint and MCP proxy (Gateway 1.0.3).
- **Observe** — [Lens](https://github.com/weftplane/weftplane-lens) ingests usage-v1/OTLP telemetry and serves token/cost metering and the query API. The [Console](https://github.com/weftplane/weftplane-console) is the web UI: catalog, deployment dashboard, policy editor, approvals inbox, and cost dashboards.

Four traffic paths cover the platform (full detail in [docs/architecture.md](docs/architecture.md) and the [design record](docs/design/design-platform.md)): Console/`wftctl` → Core (control), CR write → Operator + Gate (reconcile), agent pods → Gateway → providers (data), and Weft Agent → Core's agent hub on port 9443 over a single outbound TLS connection per workload cluster. Workload clusters are egress-only — nothing in them exposes an inbound API to the management plane.

## Repository map

| Repository | Role |
|---|---|
| [weftplane-core](https://github.com/weftplane/weftplane-core) | Control plane — REST API, IAM & workspaces, deploy orchestration, Weft Agent control-stream hub |
| [weftplane-registry](https://github.com/weftplane/weftplane-registry) | OCI artifact registry for agents, MCP servers, skills & prompts — search, curation, verification metadata |
| [weftplane-operator](https://github.com/weftplane/weftplane-operator) | Kubernetes operator — `agents.weftplane.io` CRDs, controllers, runtime adapters (kagent first) |
| [weftplane-gate](https://github.com/weftplane/weftplane-gate) | Policy engine — fail-closed admission webhooks, CEL policy rules, approvals, hash-chained audit |
| [weftplane-cli](https://github.com/weftplane/weftplane-cli) | `wftctl` — login, catalog search/inspect/pull, deploy lifecycle, approvals/audit/dashboard, cluster and agent lifecycle management |
| [weftplane-fleet](https://github.com/weftplane/weftplane-fleet) | Multi-cluster fleet management — placement, staged rollouts with abort; publishes the Weft Agent chart (the agent hub itself runs in Core) |
| [weftplane-gateway](https://github.com/weftplane/weftplane-gateway) | AI gateway — model routing with token budgets and run leases; A2A v0.3.0 endpoint and MCP proxy (Gateway 1.0.3) |
| [weftplane-lens](https://github.com/weftplane/weftplane-lens) | Observability & cost — usage-v1/OTLP trace ingest, token/cost metering, query API |
| [weftplane-console](https://github.com/weftplane/weftplane-console) | Management web UI — catalog, deployment dashboard, policy editor, approvals inbox, cost dashboards |

Studio — the agent authoring studio (agent definitions, drafts, evalsets, runs, grading) — lives at [weftplane-studio](https://github.com/weftplane/weftplane-studio). Its chart 1.0.4 is pulled as an OCI dependency from `oci://ghcr.io/weftplane` by the umbrella (no source is vendored) and defaults to Studio image `v1.0.4` (`appVersion: 1.0.4`). Studio 1.0.4 requires Core v1.0.10+.

## See it in action

Short clips from a live deployment — a real install, a real agent cluster, the real console (each ~18–40s, no audio):

<p>
  <video controls preload="metadata" width="48%" poster="docs/clips/thumbs/installation.png" src="docs/clips/installation.mp4"></video>
  <video controls preload="metadata" width="48%" poster="docs/clips/thumbs/agent-setup.png" src="docs/clips/agent-setup.mp4"></video>
</p>
<p>
  <video controls preload="metadata" width="48%" poster="docs/clips/thumbs/console-access.png" src="docs/clips/console-access.mp4"></video>
  <video controls preload="metadata" width="48%" poster="docs/clips/thumbs/agents-observability.png" src="docs/clips/agents-observability.mp4"></video>
</p>

1. **Installation** — charts pulled from GHCR and ten releases deployed (recorded on the pre-umbrella per-component install; the one-command umbrella chart now deploys the whole stack as a single release, with optional in-chart Ingress or Istio exposure and no NodePorts).
2. **Agent setup** — register a workload cluster, stage its bootstrap token, watch the control stream connect.
3. **Console access** — bootstrap-token pickup login and the Overview dashboard.
4. **Agents & observability** — deployments, policy packs, Lens traces, and the hash-chained audit.

## Installation

**Status: v1.2.6 — one-command umbrella install.** The [umbrella chart](chart/weftplane/) installs the whole platform — core, gate, gateway, lens, registry, console, fleet, operator, optional Studio (an OCI dependency), an embedded PostgreSQL datastore, an embedded OCI registry owned by the Registry chart, and optional Ingress or Istio exposure — in a single Helm release. The per-component charts remain published for advanced/BYO installs. The umbrella's `values.yaml` carries release wiring with fail-closed defaults that intentionally **fail the default render** with an error naming the missing NetworkPolicy CIDR keys. Start from [chart/weftplane/examples/values-production.yaml](chart/weftplane/examples/values-production.yaml), which shows the cluster-specific overrides a production install must set explicitly; every CIDR in it is an RFC 5737 documentation placeholder to replace with your cluster's real node/pod CIDR, kube-apiserver Service VIP CIDR, controller/LB CIDR, and provider/IdP egress CIDRs.

### Prerequisites

- **Kubernetes 1.33–1.35** — the supported N-2 window; 1.36 and 1.37 have been validated but are not claimed as supported. The charts declare no `kubeVersion` constraint, so Helm will not stop you elsewhere. The pinned component set for this release is [`chart/weftplane/Chart.yaml`](chart/weftplane/Chart.yaml); the per-component matrix is [Installation §1.1](docs/installation.md#11-component-versions-current-release-set), and release-level notes are on the [v1.2.6 release page](https://github.com/weftplane/weftplane/releases/tag/v1.2.6).
- **Helm 3.8+** (OCI registry support).
- **An ingress controller reachable from the cluster (optional)** — Ingress exposure is **off by default** (fail-closed). To enable it set `ingress.enabled=true` with TLS (`ingress.tls.enabled` + `secretName`, or `ingress.certManager.enabled` + `clusterIssuer`) and an explicit controller allowlist (`ingress.networkPolicy.allowController=true` plus `controllerNamespace` and/or `controllerCIDR`), or opt into plaintext explicitly with `ingress.allowPlaintext=true`. Controller presets exist for **nginx** (default `ingress.className`) and **AWS ALB**; `ingress.className=istio` renders Istio VirtualServices and DestinationRules in-chart. Istio TLS-terminating backends (Studio, Gateway with `agentTls`, Registry with `registry.tls.secretRef`) verify against `ingress.istio.caCertificates`, which must already be mounted in the ingressgateway pod (e.g. Secret `istio-ingressgateway-ca-certs` at `/etc/istio/ingressgateway-ca-certs/ca.crt`); the chart cannot create or mount it. Other controllers require user-supplied annotations under `ingress.annotations`. With no controller, leave `ingress.enabled=false` and reach Services from inside the cluster (or follow [Installation §7](docs/installation.md#7-exposure-ingress-and-istio)).
- **A default StorageClass** for the embedded datastore PVCs (Postgres 8Gi, OCI registry 10Gi), unless you pin `postgresql.persistence.storageClassName` / `registry.embedded.persistence.storageClassName`.
- **Access to `ghcr.io/weftplane`** — charts and images are published to GHCR and pull anonymously (the org is public). `helm registry login` and image-pull credentials are only needed for private mirrors (note: core, registry, gate, gateway, lens, operator, and studio accept an `imagePullSecrets` value; fleet, console, and agent do not).
- **An OIDC issuer** (recommended, not required) — without one, bootstrap-token and API-token auth still work; with one, Console SSO and `wftctl login` work per user. See [Identity, SSO, and access](docs/identity.md).

### Installing `wftctl`

`wftctl` ships as release assets (no image, no chart). From the [weftplane-cli v1.0.9 release](https://github.com/weftplane/weftplane-cli/releases/tag/v1.0.9), download the archive for your platform, verify it against `checksums.txt`, and unpack the `wftctl` binary onto your `PATH` — or `go install github.com/weftplane/weftplane-cli/cmd/wftctl@v1.0.9`. `wftctl version` must print `1.0.9` and contract `c10-v1` — a binary printing `dev` is not a release build. Config lives in `~/.weftplane/`.

### Tag semantics — read this first

Charts and images live in the same GHCR org but in **different tag spaces**:

- **Charts use bare semver:** `--version 1.2.6` for the umbrella (`weftplane`); the component chart packages are their full repository names (`weftplane-core`, `weftplane-registry`, …, `weftplane-console`). The umbrella's `Chart.lock` pins the dependency chart versions and their OCI provenance digests (chart artifacts only); container image digests are pinned separately in chart values (`bootstrap.*` hook images, `postgresql.image.digest`, and the Registry chart default; component `image.digest` values default to `""` unless set).
- **Images use a `v`-tag:** `ghcr.io/weftplane/weftplane-core:v1.0.11` (plus `:latest`). Never pull an image at a bare semver — that tag belongs to the chart. Two special cases: the Console **image** package is bare `console` (`ghcr.io/weftplane/console:v1.0.10`), and the Studio chart derives its default image tag from `appVersion` — the published chart 1.0.4 (`appVersion: 1.0.4`) defaults to `v1.0.4`.

All component images are multi-arch (linux/amd64 + linux/arm64).

### One-command install

A plain `helm install`/`helm template` with no values file **fails by design**: the fail-closed NetworkPolicy validation stops the render with an actionable error naming the missing CIDR keys (for example `gate.networkPolicy.allowEgressCIDRs`, `operator.networkPolicy.apiserverIngressCIDRs`, `gateway.networkPolicy.apiServerCIDR`/`apiserverPodCIDRs`, `fleet.networkPolicy.allowEgressCIDRs`). Copy the production example, replace every RFC 5737 placeholder (`192.0.2.0/24` node/pod CIDR, `198.51.100.0/24` kube-apiserver Service VIP and controller/LB CIDR, `203.0.113.0/24` external IdP/provider CIDRs) plus hostnames and Secret names with your cluster's real values, and install with that file:

```sh
cp chart/weftplane/examples/values-production.yaml my-values.yaml
# edit my-values.yaml: replace every placeholder CIDR, hostname, and Secret name
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.6 -n weftplane-system --create-namespace -f my-values.yaml
```

To verify the example renders as published: `helm template weftplane chart/weftplane -n weftplane-system -f chart/weftplane/examples/values-production.yaml >/dev/null`. The required keys when a component is enabled are: `gate.networkPolicy.allowEgressCIDRs` (or `egressAllowAny=true`) and, while `gate.webhook.enabled` (default true), `gate.networkPolicy.apiserverIngressCIDRs` (or `apiserverIngressAllowAny=true`); the same pair for `operator` (`allowEgressCIDRs`/`allowAnyEgress`, `apiserverIngressCIDRs`/`allowAnyApiserverIngress`); `gateway.networkPolicy.apiServerCIDR` and/or `apiserverPodCIDRs`; `fleet.networkPolicy.allowEgressCIDRs` (or `allowAnyEgress=true`); `core.networkPolicy.egress.allowedCIDRs` or `allowedPeers` (or `allowAny=true`); `studio.networkPolicy.databaseCIDR`/`databaseCIDRs` and `probeCIDR` when Studio is enabled; Console IdP NetworkPolicy wiring when Console SSO is enabled; and ingress TLS plus controller source when exposure is enabled. Catch-all (`/0`) CIDRs are rejected unless the component's explicit allowAny flag is true (see **Catch-all opt-ins** below). Each component's `networkPolicy.enabled=false` (`gate`, `operator`, `gateway`, `fleet`, `core`, `studio`, `console`, and also `lens` and `registry`) is the escape hatch for clusters with an external default-deny policy: it omits that chart's NetworkPolicy (including registry's embedded OCI policy, and the umbrella's additive ingress-access rule for it) and skips that component's required-CIDR/catch-all validation where it has one. The value must be a real boolean: a null or non-boolean value (for example `--set-json gate.networkPolicy.enabled=null`) fails the render in the component chart (umbrella `validate.yaml` also checks gate, operator, gateway, fleet, core, studio, and console; registry is checked by the umbrella registry-ingress rule when that ingress is enabled) instead of dropping the policy.

Helm runs the pre-install `weftplane-secret-bootstrap` hook — which generates the platform CA, every serving/client certificate, the ES256 signing keys, and the Postgres auth Secret, creating each Secret **only when absent** — applies the release, then runs the post-install `weftplane-db-bootstrap` hook, which creates the database `weftplane`, the `wp_*` and NOLOGIN component roles, schemas, extensions, the per-component DSN Secrets, and the Registry migrations. Gate's chart self-manages its webhook serving certificate (`weftplane-gate-webhook-cert`) and pins the CA into its ValidatingWebhookConfiguration on the dedicated webhook port 9444; Lens's chart self-provisions its `lens-ingest-token` Secret (reused across upgrades). Hook images are digest-pinned, run non-root with read-only root filesystems, and their Role is name-scoped for reads. **You pre-create no database, roles, schemas, or secrets when starting from the production example.** Do not add `--wait`: Helm would wait for workloads that mount the post-install-created DSN Secrets, so the wait times out before those hooks run (see [Troubleshooting](docs/troubleshooting.md)).

What the release installs: core, gate, gateway, lens, registry, console, fleet, operator, an embedded PostgreSQL StatefulSet (`weftplane-postgres:5432`), and an embedded OCI registry (`weftplane-oci:5000`, owned by the Registry chart via `registry.embedded.*`; its PVC carries `helm.sh/resource-policy: keep`), plus Ingress or Istio resources only when exposure is enabled. The registry Ingress stays off by default because the Registry API is unauthenticated; enable it with `ingress.services.registry.enabled=true` (with exposure configured). Every Service is `ClusterIP`; no NodePort is created. Studio is disabled by default (its service-principal credential needs the first-run admin) and, when enabled, requires explicit `studio.networkPolicy.databaseCIDR` (or `databaseCIDRs`) and `probeCIDR` — render fails otherwise.

Ingress is not rendered unless enabled; Console defaults to secure cookies/CSP with bootstrap-token pickup **disabled** (`console.pickupDisabled="1"`). For local plain-HTTP development override explicitly (`ingress.allowPlaintext=true`, `console.cookieSecure="0"`, `console.csp.upgradeInsecureRequests=false`, and optionally `console.pickupDisabled="0"`).

```sh
# Verify
kubectl -n weftplane-system get pods            # all Running/Ready
kubectl -n weftplane-system get jobs            # empty on success; a failed hook Job remains
kubectl -n weftplane-system get svc             # ClusterIP only
kubectl -n weftplane-system get networkpolicy   # component + default-deny datastore policies
kubectl get crds | grep -c agents.weftplane.io  # 9
# Only when ingress.enabled=true:
kubectl -n weftplane-system get ingress          # console/core/gateway (+studio when enabled, +registry when exposed)
kubectl -n weftplane-system get virtualservice,destinationrule   # when ingress.className=istio
```

**Ingress controllers and Istio.** `ingress.className` defaults to `nginx` but exposure is off until `ingress.enabled=true`. The chart ships presets only for `nginx` (registry body size, gateway timeouts, Studio HTTPS, and Registry HTTPS when `registry.tls.secretRef` is set) and `alb` (`target-type: ip`, scheme, idle timeout, backend protocol — Registry switches to HTTPS when `registry.tls.secretRef` is set). Set it to your controller's class name, or to `""` to defer to the cluster default IngressClass (only works when the controller marks its IngressClass as default; ingress-nginx from plain manifests does not). When `ingress.className=istio`, the umbrella renders Istio `VirtualService` and `DestinationRule` resources for the enabled public components instead of Kubernetes `Ingress` (TLS `SIMPLE` with `caCertificates` for TLS-terminating backends, never `insecureSkipVerify`); values live under `ingress.istio.*`. `ingress.istio.caCertificates` must point to a CA file actually mounted in the ingressgateway pod (e.g. Secret `istio-ingressgateway-ca-certs` at `/etc/istio/ingressgateway-ca-certs/ca.crt`); the chart cannot create it, and installations without a TLS-terminating backend do not need it. Traefik and other controllers get no presets and require your own annotations. Exposing the Gateway through the ingress requires `gateway.agentTls.secretName` (or explicit `ingress.allowPlaintext=true`); exposing via ingress also requires `ingress.networkPolicy.allowController=true` with `controllerNamespace` and/or `controllerCIDR` (a catch-all CIDR is rejected), and the umbrella renders additive ingress-access NetworkPolicies for core, registry, gateway, and Studio. EKS: use an EBS-backed StorageClass and an ACM certificate; AKS: nginx or the managed webapprouting add-on plus an Azure Disk class.

**Overrides.** Disable any component with `<key>.enabled=false` (`core`, `gate`, `gateway`, `lens`, `registry`, `console`, `fleet`, `operator`, `studio`, `postgresql`, `bootstrap`). Exposure is disabled with `ingress.enabled=false` (the default); the embedded OCI registry is disabled with `registry.embedded.enabled=false`. To use a managed Postgres instead of the embedded StatefulSet, set `postgresql.enabled=false`, `externalDatabase.enabled=true`, `externalDatabase.host=<host>`, `externalDatabase.adminSecret=<admin-secret>`, and `gateway.postgres.host=<host>`; to use an external OCI backend, set `registry.embedded.enabled=false` and `registry.backend.url` (+ `registry.backend.existingSecret` if authenticated). Component NetworkPolicies are fail-closed: CIDR allowlists default empty (Core's `allowedPeers` defaults to an in-namespace pod selector, a raw passthrough) and the umbrella rejects catch-all CIDRs unless the matching `*AllowAny` opt-in is true. The [production example](chart/weftplane/examples/values-production.yaml) sets the cluster-specific leaves (ingress/TLS/controller, IdP issuer/audience and egress, gateway provider/apiserver egress, operator/fleet/apiserver egress, Studio CIDRs, registry persistence, Lens telemetry). The full value surface is in the [Installation guide](docs/installation.md) and [chart README](chart/weftplane/README.md).

**Catch-all opt-ins and intentionally open rules.** A catch-all CIDR (any `<addr>/0`, IPv4 or IPv6) is rejected unless the owning component's explicit boolean opt-in is `true` (and the opt-in must be a real YAML boolean, not the string `"true"`): `gate.networkPolicy.apiserverIngressAllowAny`, `gate.networkPolicy.opsIngressAllowAny`, `gate.networkPolicy.egressAllowAny`, `operator.networkPolicy.allowAnyApiserverIngress`, `operator.networkPolicy.allowAnyEgress`, `gateway.providerEgressAllowAny`, `gateway.networkPolicy.apiserverAllowAny`, `core.networkPolicy.egress.allowAny`, `fleet.networkPolicy.allowAnyEgress`, `console.networkPolicy.idpAllowAny`, `studio.networkPolicy.databaseAllowAny`, and `studio.networkPolicy.probeAllowAny`. `gateway.networkPolicy.apiserverAllowAny` only permits catch-all entries — it does not satisfy the required `apiServerCIDR`/`apiserverPodCIDRs` destination. Core `networkPolicy.egress.allowedPeers` is a trusted raw `NetworkPolicyPeer` list passed through without CIDR syntax validation; ingress `publicCIDRs` and `agentCIDRs` always reject catch-alls. Two rules are intentionally not fail-closed: the Operator's metrics/probe ingress rule is open to any source so kubelet probes and scrapes work, and the Registry's NetworkPolicy default egress allows DNS, Postgres, the embedded OCI registry, and external TCP/443 — narrow `registry.networkPolicy.egress` in production if you do not need arbitrary HTTPS egress.

### First-run admin

On a fresh install, **Core mints a single-use, 24-hour admin token** (`wfp_boot_` prefix, 256-bit, stored hash-only) and writes the plaintext only to the `weftplane-core-bootstrap` Secret in its own namespace — never to logs or events:

```sh
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d | wftctl login --bootstrap-token
wftctl whoami
```

`login` runs the bootstrap checklist — workspace `default`, project `default`, and a workspace-admin binding — and prints report lines such as `workspace default: created` (it does not print commands). It stores a refreshable session in the OS keyring. The Console's **Session pickup** form accepts the same token; the token is single-use — pick one redemption path. With Core 1.0.6 and later the Console pickup and raw REST redemption provision the same defaults (pass `"provision": false` to the raw REST call to skip the checklist).

GitOps alternative: stage your own token in a Secret and point Core's chart at it via `core.bootstrap.existingSecret` — same single-use burn semantics.

**Per-user SSO and team onboarding.** When an OIDC issuer is configured, each member signs in through the Console's SSO button or `wftctl login`; Core JIT-provisions the user and syncs the IdP `groups` claim at each login. The CLI's client id is fixed at `wftctl`, so an IdP that serves both Console SSO and the CLI needs one public client named `wftctl` (set `console.idp.clientId` and `core.config.idpAudience` to it); a Console-only IdP may use any client id. An admin then grants workspace/project roles (or binds a group once for team-wide access) through the `wftctl` 1.0.9 `iam` commands, the Console 1.0.10 admin surfaces, or Core REST. The full procedure, including Dex and Keycloak examples, is [Identity, SSO, and access](docs/identity.md).

Before agent CRs are admitted, map the Kubernetes principal (`system:admin`, `kubernetes-admin`, `kind-kind`, …) to a Core **user**:

```sh
wftctl cluster map-identity --cluster <cluster-name> \
  --principal <k8s-principal> --user-id <user-uuid>
```

`--user-id` takes the Core user **UUID** from `wftctl whoami` → `principal.id` (not a username; `--user` is an alias); mappings are principal→user, not principal→platform-role. An unmapped write is denied fail-closed with `gate.baseline.identity-mapped`. The same mappings are exposed over REST (`GET`/`POST`/`DELETE` `/v1/clusters/{name}/identity_mappings`); the SQL fallback and cautions are in [Installation §8](docs/installation.md#map-kubernetes-identities-required-before-agent-crs-are-admitted).

### Smoke checks

```sh
kubectl get crds | grep agents.weftplane.io   # 9 kinds present (incl. mcpartifacts, sandboxruns)
kubectl -n weftplane-system get pods          # all Running/Ready
wftctl version                                # 1.0.9, contract c10-v1
wftctl login && wftctl whoami
wftctl search agent <query>                   # catalog search via Core's registry proxy
```

Finish with a liveness check against Core. With ingress disabled (the `values.yaml` default) exposure is off, so probe the Service from inside the cluster (`http://weftplane-core.weftplane-system.svc:8081/healthz` and `/readyz`) or port-forward. When ingress is enabled with TLS, the host is `core.<ingress.domain>` (or your configured `ingress.hosts.core`) and the scheme is `https://`; plaintext is used only when `ingress.allowPlaintext=true` without TLS:

```sh
# Ingress enabled with TLS (production example):
curl -s https://core.weftplane.example.com/healthz   # ok
curl -s https://core.weftplane.example.com/readyz    # checks.policyEnforced=true

# Default (no ingress): from inside the cluster or port-forward
curl -s http://weftplane-core.weftplane-system.svc:8081/healthz
```

To prove the control loop, load the demo allow policy pack and apply a **pinless-inline** `AgentDefinition` (no artifact reference); Gate stamps `PolicyCompliant=True` on its status. Artifact-bearing `AgentRelease`s require a publish record: publish through Core's publish orchestration (or the aligned Studio inline-publish flow) so Gate can evaluate the release. The manifests and expected denial messages are in [Installation §10](docs/installation.md#10-smoke-checks).

**Chart validation and CI.** The umbrella chart carries a permissive `values.schema.json`; `.github/workflows/ci.yml` lints the chart with the production example, asserts that a plain default render **fails** on missing CIDR keys, renders the production-example and Istio-exposure values, enforces fail-closed render smoke checks (including catch-all, non-boolean, null-`networkPolicy.enabled`, and malformed-CIDR negatives, plus an escape-hatch render asserting the disabled NetworkPolicies are absent), runs kubeconform against the rendered example manifests (pinned tool), checks `Chart.lock`/`charts` drift with `helm dependency build`, and validates Conventional Commit PR titles/subjects. `.github/workflows/docs.yml` builds the docs site with `mkdocs build --strict` on pull requests and deploys from `main`. Locally: `helm dependency build chart/weftplane && helm lint chart/weftplane -f chart/weftplane/examples/values-production.yaml`, then `helm template weftplane chart/weftplane -n weftplane-system -f chart/weftplane/examples/values-production.yaml >/dev/null`; plain `helm template weftplane chart/weftplane -n weftplane-system` is expected to fail with the missing-CIDR error.

## Air-gapped and offline installs

Weftplane ships as standard OCI artifacts — charts and multi-arch images in GHCR — so an offline install mirrors the same artifacts through a private registry rather than using a separate distribution. Mirror the umbrella chart and its nine OCI component-chart dependencies (including Studio 1.0.4, the dependency chart versions and chart-artifact provenance digests pinned in `Chart.lock`; container image digests are pinned in chart defaults where shipped (hook images, Postgres, embedded registry) and in component `image.digest` values when set), the component/Agent images, digest-pinned `postgres:17.6-alpine`, `registry:2.8.3`, `alpine/k8s:1.31.4`, and `alpine/openssl:3.5.10` (plus any overridden hook/datastore images with digest refs); point Helm and image repositories/pull secrets at the mirror; distribute the platform CA to workload clusters out-of-band (`weftplane-platform-ca`, key `ca.crt`); and mirror Gateway `providerEgress` endpoints if agents must reach model APIs through the mirror. The hooks still create the CA, certs, signing keys, and DSN Secrets automatically; Gate's chart self-manages its webhook cert and Lens self-provisions its ingest/query Secret. There is no dedicated offline-bundle tooling in this release. Full steps are in [Installation §11](docs/installation.md#11-air-gapped-installs).

## Documentation

- **[Quickstart](docs/quickstart.md)** — the happy path from empty cluster to a logged-in CLI and attached workload cluster.
- **[Installation](docs/installation.md)** — the v1.2.6 install story end-to-end: one-command umbrella install, embedded datastores, exposure and controllers, secrets, external DB, Studio, cluster registration, upgrades, air-gap.
- **[Configuration](docs/configuration.md)** — day-1 configuration: workspaces and roles, agent runtimes, Lens telemetry, Gate policy, Gateway runtime.
- **[Administration](docs/administration.md)** — the deep value reference and day-2 operations on any conformant cluster. The root-level [`ADMINISTRATION.md`](ADMINISTRATION.md) is a stub pointing here.
- **[Architecture](docs/architecture.md)** — the component map, trust model, state stores, and request paths.
- **[Identity, SSO, and access](docs/identity.md)** — OIDC wiring for Console and CLI, roles, team onboarding, Keycloak and Dex examples.
- **[Troubleshooting](docs/troubleshooting.md)** — known failure modes as symptom → cause → fix.
- [`docs/design/design-platform.md`](docs/design/design-platform.md) — the platform design record (retained for reference): contract index, decision log, risks.
- [`docs/`](docs/) — docs-site source (MkDocs, published at https://weftplane.github.io/weftplane/).
- Release notes per component on GitHub Releases (e.g. the [v1.2.6 umbrella release](https://github.com/weftplane/weftplane/releases/tag/v1.2.6)).
- Local development: `make local-up` in this repo boots the T0 topology on kind (hermetic dev datastores; dev-only, not a production path; requires sibling checkouts of `weftplane-core`, `weftplane-registry`, and `weftplane-operator` next to this repo) — see [`deploy/local/`](deploy/local/).

## How Weftplane compares

Weftplane complements agent frameworks, gateways, policy engines, and runtimes rather than replacing them:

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

## Compatibility

| Item | Supported | Notes |
|---|---|---|
| Kubernetes | 1.33–1.35 (N-2) | 1.36/1.37 validated, not claimed as supported; charts declare no `kubeVersion` constraint |
| Helm | 3.8+ with OCI support | Helm 4 installs the chart; do not add `--wait` on first install |
| Release set (umbrella 1.2.6) | Core 1.0.11, Gate 1.0.8, Gateway 1.0.3, Lens 1.0.3, Registry 1.0.4, Console 1.0.10, Fleet 1.0.6, Operator 1.0.6, Studio 1.0.4, Agent 1.0.6, `wftctl` 1.0.9 | Per-component matrix in [Installation §1.1](docs/installation.md#11-component-versions-current-release-set) |
| Contracts | REST `/v1`, CRDs `agents.weftplane.io/v1alpha1` | kagent v1.0.1, A2A v0.3.0 (implemented), usage-v1, c10-v1, CloudEvents 1.0 `io.weftplane.*` (implemented) |

The full per-release matrix, supported-version window, and deprecation policy are on the [Compatibility](docs/compatibility.md) page (§D13 of the [design record](docs/design/design-platform.md)).

## Support

- **Questions and usage help:** the repository's GitHub Discussions tracker is the intended Q&A channel (opening with the public promotion). Until then, reach the maintainers listed in [MAINTAINERS.md](MAINTAINERS.md).
- **Bug reports and feature requests:** GitHub Issues (opening with the public promotion). Include the component version (`wftctl version`, `helm list -n weftplane-system`), Kubernetes/CNI details, and reproduction steps.
- **Security vulnerabilities:** GitHub private vulnerability reporting only — see [SECURITY.md](SECURITY.md); never open a public issue.
- **Commercial support:** none is offered.

## Community

- [SECURITY.md](SECURITY.md) — report vulnerabilities via GitHub private vulnerability reporting (never public issues).
- [CONTRIBUTING.md](CONTRIBUTING.md) — trunk-based development; Conventional Commits subjects and DCO sign-offs are enforced by CI.
- [MAINTAINERS.md](MAINTAINERS.md) and [GOVERNANCE.md](GOVERNANCE.md) — the maintainer team and the lead-maintainer governance model.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
- **Compatibility policy** — supported Kubernetes window (N-2), upstream pins (kagent v1.0.1, A2A v0.3.0, usage-v1, c10-v1, CloudEvents 1.0 `io.weftplane.*`), and API stability per release; published in the release notes for this release (§D13 of the [design record](docs/design/design-platform.md)).
- **Deprecation policy** — REST APIs stable at `/v1`; CRD fields never removed or repurposed within a version; deprecations get at least two minor releases of notice (§D13 of the [design record](docs/design/design-platform.md)).

## Status and known gaps

**Status:** Weftplane v1.2.6 (released 2026-12-31; v1.0.0 GA 2026-11-27) is the current production-readiness release on the 1.2.x train. The umbrella chart composes core 1.0.11, gate 1.0.8, gateway 1.0.3, lens 1.0.3, registry 1.0.4, console 1.0.10, fleet 1.0.6, operator 1.0.6, and Studio 1.0.4 as an OCI dependency (disabled by default), plus `wftctl` 1.0.9. This train hardens defaults fail-closed (NetworkPolicy CIDR validation and opt-ins, chart-owned embedded OCI registry with its own NetworkPolicy, Gate self-managed webhook TLS, digest pinning, and the umbrella simplification) and moves the release workflows to the shared component-release.yml caller. Platform REST APIs are stable at `/v1`; the `agents.weftplane.io` CRDs are `v1alpha1`. See the [CHANGELOG](CHANGELOG.md) and the [v1.2.6 release notes](https://github.com/weftplane/weftplane/releases/tag/v1.2.6). The version matrix is owned by [Installation §1.1](docs/installation.md#11-component-versions-current-release-set).

Known gaps, stated so you can plan around them (full list in [Administration §8](docs/administration.md#8-limitations)):

- **One umbrella release per cluster:** the Gate and Operator ValidatingWebhookConfigurations are cluster-scoped with fixed names, so a second release in another namespace would collide on them.
- **Embedded datastore is non-HA:** the embedded PostgreSQL and OCI registry are single-replica with PVCs and no HA/failover/backup tooling; use a managed Postgres and external OCI backend for a highly available production posture.
- **No managed PKI, backup/restore, or rotation tooling:** the chart bootstraps certs and keys and documents manual rotation (§7.2) and durability posture (§7.3), but ships no backup/restore CLI and no automated CA/credential rotation — that remains standard Kubernetes/Postgres operations.
- **Fail-closed defaults:** the default `helm template`/`helm install` render fails by design with an error naming the missing NetworkPolicy CIDR keys; supply cluster-specific values (start from the production example). Exposure is off by default; enabling ingress requires TLS (or explicit `ingress.allowPlaintext=true`) and an explicit controller allowlist, Gateway exposure requires `gateway.agentTls.secretName`, component NetworkPolicy CIDR lists default empty (Core's raw `allowedPeers` defaults to an in-namespace pod selector), Console defaults to secure cookies/CSP with bootstrap-token pickup disabled, and Studio requires explicit `studio.networkPolicy.databaseCIDR` (or `databaseCIDRs`) and `probeCIDR`. Catch-all (`/0`) CIDRs require the matching component allowAny opt-in; the Operator metrics/probe ingress rule is intentionally open, Core `egress.allowedPeers` is a trusted raw peer list, and Registry default egress includes external TCP/443 unless narrowed. Use [the production example](chart/weftplane/examples/values-production.yaml) as the baseline and replace every RFC 5737 placeholder CIDR.
- **Studio is an OCI dependency, disabled by default:** chart 1.0.4 is pulled from `oci://ghcr.io/weftplane` (`appVersion: 1.0.4`, image `v1.0.4`; no `charts/weftplane-studio/` vendored copy); enabling it requires the first-run admin, a `studio-sp` credential, and explicit Studio network-policy CIDRs, and Studio 1.0.4 requires Core 1.0.10+.
- **Install-source verification applies to releases cut by the shared release workflow:** component repositories (core, gate, gateway, lens, registry, operator, fleet, console, studio, umbrella) call the reusable `component-release.yml` workflow in this repo. It waits for a successful `ci.yml` push run on `main` for the tagged commit (fails closed on a failed run or a 45-minute timeout), keyless cosign-signs every published image with SPDX JSON SBOM and SLSA-lite provenance attestations (verified in-workflow), keyless cosign-signs every OCI chart, guards the release tag against each chart's `Chart.yaml` (and `Chart.lock` for the umbrella), and creates a GitHub release with the chart package attached. `wftctl` remains on its GoReleaser pipeline (checksums, cosign signatures, SPDX SBOMs, GitHub release). Artifacts published before this workflow was adopted are not retroactively signed; offline verification follows your Sigstore roots policy.
- **Fleet is single-replica** with no HA story; its state lives in a single ConfigMap.
- **`wftctl agent install` tracks Agent chart 1.0.6:** `wftctl` 1.0.9 defaults `agent install --chart-version` to 1.0.6, matching the current Agent chart (released `wftctl` `v1.0.8` still defaulted `1.0.3`). Pass `--chart-version 1.0.6` explicitly when pinned to released `v1.0.8` or any older CLI.
- **The `AgentWorkflow` CRD is registered but the workflow engine is not implemented.**
- **Lens stores telemetry in Postgres;** a columnar store is a design-direction item. Lens query-token `internal`-class callers use token auth only — mTLS wiring for that class is not implemented in the Lens chart.
- **Validation scope:** validated on kind (dev profile) and on a production-grade air-gapped RKE2 cluster with durable PVC-backed datastores, with Kubernetes 1.36 and 1.37 also validated; the N-2 Kubernetes window (1.33–1.35) remains the supported claim.

## License

[Apache-2.0](LICENSE). DCO sign-off required on all commits (see [CONTRIBUTING.md](CONTRIBUTING.md)).
