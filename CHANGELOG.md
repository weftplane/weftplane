# weftplane (umbrella) — v1.2.6

Released 2026-12-31. Umbrella chart simplification and hardening train: fail-closed NetworkPolicy defaults and strict CIDR validation across components, chart-owned embedded OCI registry (weftplane-oci) with its own NetworkPolicy, Gate self-managed webhook TLS, digest-pinned images and optional image.digest, and the shared component-release.yml workflow. Ships Core 1.0.11, Gate 1.0.8, Gateway 1.0.3, Lens 1.0.3, Registry 1.0.4, Console 1.0.10, Fleet 1.0.6 (agent chart 1.0.6), Operator 1.0.6, Studio 1.0.4 as an OCI dependency, and `wftctl` 1.0.9.

## Breaking changes (upgrading from 1.2.5)

- **A plain default render now fails by design.** `helm template`, `helm lint`,
  `helm install`, and `helm upgrade` with no values file fail at render with an
  actionable error naming the missing NetworkPolicy CIDR keys. Supply
  cluster-specific values with `-f` — copy
  `chart/weftplane/examples/values-production.yaml` and replace its placeholder
  CIDRs/hostnames. Required per enabled component: Gate
  `networkPolicy.allowEgressCIDRs` (or `egressAllowAny`) and webhook
  `apiserverIngressCIDRs` (or `apiserverIngressAllowAny`); Operator
  `allowEgressCIDRs`/`allowAnyEgress` and webhook
  `apiserverIngressCIDRs`/`allowAnyApiserverIngress`; Gateway
  `networkPolicy.apiServerCIDR` and/or `apiserverPodCIDRs`; Fleet
  `allowEgressCIDRs`/`allowAnyEgress`; Core `egress.allowedCIDRs` or
  `allowedPeers` (or `egress.allowAny`); Studio
  `databaseCIDR`/`databaseCIDRs` and `probeCIDR`; Console SSO IdP source;
  Ingress TLS plus controller source.
- **Strict CIDR validation and catch-all gating.** Every CIDR is validated
  strictly (IPv4 4 octets 0–255 prefix 0–32; IPv6 hex groups, at most one `::`,
  prefix 0–128; no whitespace/zone). A catch-all (`/0`) CIDR is rejected
  unless the owning boolean opt-in is true:
  `gate.networkPolicy.apiserverIngressAllowAny`,
  `gate.networkPolicy.opsIngressAllowAny`, `gate.networkPolicy.egressAllowAny`,
  `operator.networkPolicy.allowAnyApiserverIngress`,
  `operator.networkPolicy.allowAnyEgress`, `gateway.providerEgressAllowAny`,
  `gateway.networkPolicy.apiserverAllowAny`,
  `core.networkPolicy.egress.allowAny`, `fleet.networkPolicy.allowAnyEgress`,
  `console.networkPolicy.idpAllowAny`,
  `studio.networkPolicy.databaseAllowAny`,
  `studio.networkPolicy.probeAllowAny`. Opt-ins must be real YAML booleans
  (`kindIs "bool"`); strings such as `"true"` are rejected. Core
  `ingress.publicCIDRs` and `agentCIDRs` reject catch-all outright (no opt-in).
- **NetworkPolicy key renames and new requirements.** Old singular Gate and
  Operator keys are ignored by the new subcharts (they silently stop
  configuring NetworkPolicies): gate `apiserverIngressCIDR` →
  `apiserverIngressCIDRs` + `apiserverIngressAllowAny`; `opsIngressCIDR` →
  `opsIngressCIDRs` + `opsIngressAllowAny`; `allowEgressCIDR` →
  `allowEgressCIDRs` + `egressAllowAny`; operator `allowEgressCIDR` →
  `allowEgressCIDRs` + `allowAnyEgress`; `apiserverIngressCIDR` →
  `apiserverIngressCIDRs` + `allowAnyApiserverIngress`. Gateway provider egress
  no longer allows any `:443` implicitly: require `providerEgressCIDRs` or
  `providerEgressAllowAny` when `providerEgress` is non-empty; Gateway
  apiserver destination requires `apiServerCIDR` and/or specific
  `apiserverPodCIDRs` (optional `apiserverAllowAny` only permits catch-all
  entries). Studio adds `databaseAllowAny`/`probeAllowAny`; Fleet requires
  `allowEgressCIDRs`/`allowAnyEgress`; Console adds `idpCIDR`/`idpAllowAny`;
  Core adds `egress.allowedCIDRs`/raw `egress.allowedPeers` (or `allowAny`) and
  validates ingress `publicCIDRs`/`agentCIDRs` (catch-all rejected outright).
- **Upgrade/adoption steps.** `lens-ingest-token` created by an old hook lacks
  Helm ownership — adopt (`--take-ownership` or ownership annotations) or the
  upgrade conflicts; never delete it (rotates `token`, `otlp-bindings`,
  `query-tokens`, `cursor-key`, `lens-query-token`). Gate's new chart-owned
  VWC `weftplane-gate-policy.weftplane.io` (caBundle, port 9444,
  `failurePolicy: Fail`) must be adopted or deleted before upgrade; new
  admissions fail closed during rollout until new Gate pods serve `:9444`.
  Registry chart `weftplane-oci` takeover is conflict-free for the same
  release name/namespace; its PVC carries `helm.sh/resource-policy: keep`.
  Full table and before/after example: Installation
  `#upgrading-from-125`.

## Added

- **Shared component release workflow.** `.github/workflows/component-release.yml`
  is now the `workflow_call` reusable release workflow for the component
  repositories (core, gate, gateway, lens, registry, operator, fleet, console,
  studio, umbrella). It first requires a successful `ci.yml` push run on `main`
  for the tagged commit (fails closed on a failed run or a 45-minute timeout),
  then guards the release tag against each chart's `Chart.yaml`
  version (and `Chart.lock` dependency consistency when `deps: true`), builds
  and pushes images with keyless cosign signing plus SPDX JSON SBOM and
  SLSA-lite provenance attestations (verified in-workflow), publishes keyless
  cosign-signed OCI charts, and creates a GitHub release with the chart packages
  attached. Component `release.yml` files are thin callers SHA-pinned to the
  `release-actions-v1` commit (`478230ffa4bb145b304f2a75dc31d07c06441251`;
  annotated tag `release-actions-v1` points to it) with a matching
  `reusable_ref`; `weftplane-cli` keeps its GoReleaser pipeline as the
  documented exception. Supply-chain docs now describe this model and note that
  previously published artifacts are not retroactively signed.

## Changed

- **Thin values + production example.** `chart/weftplane/values.yaml` now
  carries umbrella-owned wiring only; cluster-specific production overrides
  live in `chart/weftplane/examples/values-production.yaml`. The example uses
  RFC 5737 documentation placeholders labeled as placeholders to replace —
  `192.0.2.0/24` (node/pod CIDR), `198.51.100.0/24` (kube-apiserver Service
  VIP and controller/LB CIDR), `203.0.113.0/24` (external IdP/provider/LB
  CIDR) — replacing the old real-looking `10.42.0.0/16`/`10.43.0.0/16`
  values; it renders as-is with `helm template … -f`. The example's Console
  IdP egress now pins `console.networkPolicy.idpCIDR: ["203.0.113.0/24"]`
  (matching the external IdP URLs; `idpNamespace: keycloak` removed), and the
  digest comment notes the Registry chart intentionally renders
  `repository:tag@digest` while the digest still wins. Added a permissive
  draft-07 `chart/weftplane/values.schema.json` (now including
  `gateway.networkPolicy.apiserverAllowAny`,
  `studio.networkPolicy.databaseAllowAny`/`probeAllowAny`, and the Studio
  label-map keys) to catch wrong types early.
- **Fail-closed defaults and render-time validation.** Exposure is off by
  default (`ingress.enabled=false`). Enabling Ingress requires TLS (or an
  explicit dev-only `ingress.allowPlaintext=true`), an explicit controller
  source (`networkPolicy.allowController=true` plus `controllerNamespace`
  and/or non-catch-all `controllerCIDR`), and `gateway.agentTls.secretName`
  when Gateway is exposed. Console defaults are secure (`cookieSecure: "1"`,
  CSP upgrade on, `pickupDisabled: "1"`; insecure overrides removed).
  `gateway.keysNamespace` defaults to `weftplane-system`. `gateway.providerEgress`,
  `gateway.apiserverPodPorts`/`apiserverPodCIDRs`, and component CIDR lists
  default empty, `apiServerCIDR` is empty, and catch-all CIDRs are rejected
  unless the matching `*AllowAny` opt-in is set. Required destinations now
  fail the render when missing: Gate egress and (with webhook enabled)
  apiserver ingress; Operator egress and (with webhook enabled) apiserver
  ingress; Gateway apiserver destination (`apiServerCIDR` and/or
  `apiserverPodCIDRs`; `apiserverAllowAny` does not satisfy it); Fleet egress;
  Core egress (`allowedCIDRs` or `allowedPeers` or `allowAny`). Studio
  requires explicit database/probe CIDRs. Console IdP egress is fail-closed
  (`idpNamespace`, `idpCIDR`, or `idpAllowAny`). All checks live in
  `templates/validate.yaml`; the shared `weftplane.cidrList` helper validates
  CIDR syntax strictly (IPv4/IPv6, no whitespace/zone, prefix bounds) and
  `weftplane.optBool` requires real booleans.
- **Registry TLS backend annotation.** When `registry.tls.secretRef` is set,
  the nginx Ingress preset adds `backend-protocol: HTTPS` alongside
  `proxy-body-size: "0"` (user annotations still win); the ALB preset sets
  `backend-protocol: HTTPS` for Registry; Istio exposure renders the Registry
  TLS `DestinationRule` (unchanged). Docs mention the HTTPS backend.
- **Studio is an OCI dependency.** Removed the vendored
  `chart/weftplane/charts/weftplane-studio/` directory; `Chart.yaml` now
  depends on `oci://ghcr.io/weftplane/weftplane-studio` version 1.0.4 (alias
  `studio`, condition `studio.enabled`). Studio's NetworkPolicy matches
  Core/Gateway/Lens by pod-label maps; the umbrella sets
  `studio.networkPolicy.corePodLabels`/`gatewayPodLabels`/`lensPodLabels` to
  the subchart-aliased labels (`app.kubernetes.io/name: core` / `gateway` /
  `lens`), replacing the deleted additive `studio-egress-access.yaml`
  supplement. Studio 1.0.4 requires Core 1.0.10+.
- **Hooks hardened.** Added a Pod/container securityContext (non-root,
  read-only rootfs, dropped capabilities), digest-pinned default hook and
  Postgres images (`bootstrap.*` image refs are used verbatim and not
  format-validated; `postgresql.image.digest` is validated at render), and
  reduced RBAC: name-scoped Secret `get` (covering all six component DSN
  Secrets), unscoped `create` (Kubernetes cannot name-scope create), removed
  patch/delete and gate-vwc-only permissions.
- **Gate webhook cert self-managed.** Deleted
  `templates/gate-vwc-cabundle.yaml` and removed its hook; Gate chart 1.0.8
  owns `weftplane-gate-webhook-cert`, port 9444, and the VWC `caBundle`
  (`weftplane-gate-policy.weftplane.io`). `gate-serving-tls` remains the API
  serving cert. Upgrading an older release requires adopting the VWC
  (`--take-ownership` or ownership annotations) or deleting it; the webhook's
  `failurePolicy: Fail` denies new admissions during rollout until new Gate
  pods serve `:9444`.
- **Lens structured telemetry.** `lens.ingestToken.create: true`; the Lens
  chart owns and renders `lens-ingest-token`. Removed Lens token creation
  from the secret-bootstrap hook. Added structured `lens.telemetry.otlp.*`
  and `lens.telemetry.query.*` wiring (validation for cluster/workspace UUID,
  scopes, class, cursor key) and Console query wiring
  (`console.lens.queryUrl`/`queryTokenSecret`/`queryTokenKey`/`egressNamespace`,
  empty falling back to the release namespace). Docs include the
  migration/adoption note (adopt, never delete, the Secret).
- **Registry embedded wiring.** Removed the umbrella `oci-registry.yaml`
  template and top-level `ociRegistry` values; wired `registry.embedded.*`
  and `registry.backend.url` to preserve the `weftplane-oci` resource names.
  The Registry chart renders `weftplane-oci` Service/Deployment/PVC; the PVC
  carries `helm.sh/resource-policy: keep`. Same release name/namespace takes
  over existing Helm-owned objects without conflict; a different
  release/namespace must adopt them first. Docs include the adoption note
  (adopt, never delete, the PVC). When embedded and
  `registry.networkPolicy.enabled` are true the Registry chart also renders
  `weftplane-registry-oci-networkpolicy` (registry pod plus
  `registry.networkPolicy.ociIngressPeers` on TCP 5000; DNS-only egress),
  additive to the umbrella's `<release>-oci-networkpolicy`. The Registry
  chart's NetworkPolicy default egress allows DNS, Postgres, the embedded
  OCI registry, and external TCP/443; narrow `registry.networkPolicy.egress`
  in production. The Operator's metrics/probe ingress rule is intentionally
  open to any source (kubelet probes/scrapes);
  `core.networkPolicy.egress.allowedPeers` is a trusted raw
  `NetworkPolicyPeer` list with no CIDR validation.
- **Datastore NetworkPolicies and egress wiring.** Added default-deny
  datastore NetworkPolicies (Postgres 5432 and embedded OCI registry 5000),
  Core egress wiring, and aligned component NetworkPolicy keys/defaults;
  documented additive-policy requirements for cross-namespace probes/pullers.
- **In-chart Istio exposure.** When `ingress.className == "istio"` the chart
  renders VirtualService + DestinationRule (no Kubernetes Ingress). Values
  under `ingress.istio.*` (`gatewayName`, `gatewayNamespace`,
  `caCertificates`); TLS `SIMPLE` with `caCertificates`/SNI and no
  `insecureSkipVerify`; `attempts: 0` retries for Core, Gateway, and Studio.
  Additive ingress-access NetworkPolicy wired and fail-closed. Docs note
  `ingress.istio.caCertificates` must point to a CA certificate actually
  mounted in the ingressgateway pod (e.g. Secret
  `istio-ingressgateway-ca-certs` at
  `/etc/istio/ingressgateway-ca-certs/ca.crt`); the chart cannot create it,
  and installations without a TLS-terminating backend do not need it.
- **CI hardening.** `.github/workflows/ci.yml` pins actions/tools and adds
  schema validation, `helm lint` and render with the production example
  (asserting Studio resources render), a negative test asserting a plain
  default render fails with missing-CIDR errors, an Istio render (example +
  Istio overlay), drift checks, kubeconform against the example render, and
  fail-closed smoke checks (including null-`networkPolicy.enabled` negatives),
  and an escape-hatch render asserting the disabled NetworkPolicies are
  absent; `.github/workflows/release.yml` passes the example
  values to lint/render; `.github/workflows/docs.yml` builds docs strictly on
  PRs and deploys on main with pinned actions. `component-release.yml` gained
  a `ci-gate` job that requires a successful `ci.yml` push run on `main` for
  the tagged commit before publishing, and component `release.yml` callers
  grant `actions: read` for it.
- **Docs truth and single-source versions.** Installation §1.1 is the single
  source of the current chart/version set; refreshed Studio (OCI chart 1.0.4,
  no vendored copy, Core 1.0.10+), Gate webhook cert/9444, Lens structured
  telemetry, registry embedded, fail-closed exposure/validation, adoption, and
  CI descriptions across README, chart README, and docs. Added Installation
  `#upgrading-from-125` (key renames, required values, before/after example,
  Lens Secret/Gate VWC/OCI adoption). Corrected Chart.lock claims (`Chart.lock`
  pins dependency chart versions and OCI provenance digests of chart
  artifacts; container image digests are pinned by chart defaults where
  shipped or by component `image.digest` values when set), Studio
  non-vendoring claims, and stale `wftctl` `1.0.3` references. CLI version
  references now name released `wftctl` 1.0.9 as current; its
  `agent install --chart-version` default is the current Agent chart 1.0.6
  (released `v1.0.8` defaulted `1.0.3`), and users pinned to released `v1.0.8`
  or older CLIs must pass `--chart-version 1.0.6` explicitly.
  Signing/SBOM claims were updated to match the shared release workflow
  (previously published artifacts are not retroactively signed).
- **Null-safe NetworkPolicy booleans.** `networkPolicy.enabled` for gate,
  operator, gateway, fleet, core, studio, console, registry, and lens must be
  a real boolean in each component chart (umbrella `validate.yaml` enforces
  it for gate, operator, gateway, fleet, core, studio, and console; registry
  is also checked by the umbrella registry-ingress rule when that ingress is
  enabled): a null value (`enabled: null` or `--set-json ...=null`) or other
  non-boolean fails the render instead of silently dropping the NetworkPolicy
  (Helm does not enforce `values.schema.json` `type: boolean` for null). The
  shared `weftplane.npEnabled` helper in `_bootstrap.tpl` drives
  `validate.yaml` and the additive ingress-access rules.
- **DB-bootstrap Role reads all DSN Secrets.** The hook Role's name-scoped
  `get` lists the Postgres admin DSN Secret (`weftplane-postgres-auth`) plus
  `weftplane-core-db`, `gate-db`, `gateway-db-creds`, `lens-db`,
  `registry-db`, and `studio-db` unconditionally so a disabled component's
  existing Secret cannot 403 and trigger a password rotation; the hook still
  creates Secrets only for enabled components.
- **Console stable fullname default.** The Console chart defaults
  `fullnameOverride: weftplane-console` so Deployment, Service, and
  NetworkPolicy keep the stable `weftplane-console` names under any release
  name (the umbrella Ingress backend and cross-chart references assume them).
- **Registry embedded OCI NetworkPolicy.** The Registry chart renders
  `weftplane-registry-oci-networkpolicy` when embedded and
  `registry.networkPolicy.enabled` are true (registry pod plus
  `registry.networkPolicy.ociIngressPeers` on TCP 5000; DNS-only egress);
  the umbrella's `<release>-oci-networkpolicy` stays additive.

## Notes

- **Fail-closed values.** A plain default render fails by design with an
  actionable error naming the missing NetworkPolicy CIDR keys. Copy
  `chart/weftplane/examples/values-production.yaml` to `my-values.yaml` and
  replace its placeholder CIDRs/hostnames with cluster-specific values before
  installing or upgrading.
- **Upgrading from 1.2.5.** Helm 4 `helm upgrade --take-ownership` adopts
  existing cluster-scoped and release-owned objects instead of deleting them;
  when not using it, set the ownership labels/annotations
  (`app.kubernetes.io/managed-by: Helm` plus `meta.helm.sh/release-name` /
  `meta.helm.sh/release-namespace`), and add `--force-conflicts` if the Gate
  VWC `caBundle` field manager conflicts. Adoption applies to the Gate
  ValidatingWebhookConfiguration, the Lens `lens-ingest-token` Secret, and
  `weftplane-oci` objects only when the release name/namespace differs or the
  objects are not Helm-owned; a same-release/same-namespace upgrade takes over
  the Helm-owned `weftplane-oci` Service/Deployment/PVC without conflict.
  Never delete the Secret or PVC. The new Gate chart owns
  `weftplane-gate-webhook-cert`, port 9444, and the VWC `caBundle`; with
  `failurePolicy: Fail`, new admissions are denied during rollout until new
  Gate pods serve `:9444`.
- **Release artifacts and verification.** Component releases are cut by the
  shared `weftplane/.github/workflows/component-release.yml` workflow
  (SHA-pinned callers on `release-actions-v1`): images and published OCI
  charts are keyless cosign-signed, images carry SPDX JSON SBOM and SLSA-lite
  provenance attestations, and GitHub releases attach the signed chart
  package. `wftctl` remains GoReleaser-based. Earlier artifacts are not
  retroactively signed.

## Install

```sh
helm upgrade --install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.6 -n weftplane-system --create-namespace -f my-values.yaml
```

Do not add `--wait` to a first install: workloads mount DSN Secrets created by
the post-install `weftplane-db-bootstrap` hook, so Helm would time out before
that hook runs. For an existing release, pass `--reuse-values -f my-values.yaml`
so earlier customizations are kept; without `--reuse-values` Helm drops them.
Full walkthrough: [docs/installation.md](docs/installation.md); upgrades:
[Administration §7.1](docs/administration.md#71-upgrades).

## Known gaps in this release

See [Administration §8](docs/administration.md#8-limitations) and the
[README known-gaps list](README.md#status-and-known-gaps). In short: one umbrella
release per cluster; embedded datastores and Fleet are single-replica (Fleet
leader election is not implemented); Studio is an OCI dependency disabled by
default — enabling it requires the first-run admin, a `studio-sp` credential,
and explicit Studio NetworkPolicy database/probe CIDRs, and Studio 1.0.4
requires Core 1.0.10+; component release artifacts (excluding `wftctl`, which
remains GoReleaser-based) are signed and attested by the shared
`component-release.yml` workflow (keyless cosign signatures on images and
published OCI charts, SPDX JSON SBOM and SLSA-lite provenance attestations on
images; earlier artifacts are not retroactively signed); `wftctl` 1.0.9
defaults `agent install --chart-version` to the current Agent chart 1.0.6
(released `v1.0.8` defaulted 1.0.3); Lens `internal`-class query tokens are
plaintext in-cluster on the token-gated 9443 listener (no mTLS); the
`AgentWorkflow` engine is not implemented; there is no managed backup/restore
or PKI/rotation tooling; and the supported Kubernetes claim remains N-2
(1.33–1.35; 1.36/1.37 validated, not claimed).

---

# weftplane (umbrella) — v1.2.5

Released 2026-12-30. Feature and hardening train across the platform: Core
1.0.10 (`weftplane-core:v1.0.10`) adds inline publish orchestration and
staging routes, CloudEvents 1.0 outbox/event feeds with HMAC-signed webhook
delivery, SSE/WebSocket log streaming, cursor pagination/fields/sort,
idempotency, workspace-delete finalizer/audit verification, quotas, Fleet
REST/abort, ops resources, and cosign image/chart signing plus CycloneDX SBOM
attestation. Gate 1.0.7 (`weftplane-gate:v1.0.7`) adds HA ops machinery (two
replicas, PDB, leader election on Leases, optional HPA, `/readyz`,
`/metrics`), `gate.enforced`/advisory mode, audit anchoring/verification, the
retention tool, policy-pack Rego rejects, and fixes for AgentRelease condition
stamps and Core-forwarded actor binding. Gateway 1.0.2
(`weftplane-gateway:v1.0.2`) implements A2A and MCP proxying (no longer 501),
adds durable budget counters to `/metrics`, and adds destination-scoped
post-DNAT apiserver egress (`apiserverPodCIDRs`). Lens 1.0.2
(`weftplane-lens:v1.0.2`) adds ingest quotas, aggregate metering, redaction
ruleset v2/canary, span body
capture, price book, retention/purge ledger, deploy-event ingest/query,
migrations 003–008, chart NetworkPolicy/values, and a collector DaemonSet
chart, with fixes for aggregate hashing, workspace partition checks, purge
hardening, deploy-event cursor/authz/shape, leak guards, role split, and
OTLP-JSON/GetTrace handling. Registry 1.0.3 (`weftplane-registry:v1.0.3`)
adds inline publish staging, verification metadata for SBOM/provenance/scan
attachments and SLSA statuses, a Trivy scanner hook, promotion fresh-scan
gate, GHCR/Harbor/ECR OCI adapters, operational jobs, `/metrics`, configurable
quotas/TTL/roots, and chart resources. Console 1.0.9 (`console:v1.0.9`)
implements the reserved routes (`/publish`, `/deploy/new`,
`/lens/deploy-events`, `/lens/reconciliation`, `/admin/workspaces`,
`/settings/sessions`, `/link`), Lens deploy events, server-side IAM
administration, policy pack authoring, deep links, and the aligned publish
backend. Fleet 1.0.5 (`weftplane-fleet:v1.0.5`, agent chart 1.0.5) adds
`:8081` `fleet_*` metrics, capabilities/defense probe, opt-in `rbacSync`,
strict signer-key option, workspace ownership markers, cross-namespace
AgentRelease resolution, and same-generation refresh; the default fleet
namespace now matches Core (`weftplane-system`). Operator 1.0.5
(`weftplane-operator:v1.0.5`) adds the Gateway lease-refresh loop and
agent-runtime token reader, `eval/invoke`, SandboxRun release-digest C9,
Studio NetworkPolicy ingress selector fix, `/metrics` auth RBAC, and webhook
status-subresource coverage. Studio 1.0.3 (`weftplane-studio:v1.0.3`) aligns
inline publish with Core, adds optional SemVer versions, PromptResolver,
referral map-reduce, `policyPending`, and the C9 release-digest carrier, and
fixes whoami role-name binding plus NetworkPolicy cross-namespace egress and
selector alignment. `wftctl` 1.0.8 adds IAM/credential administration, local
`render --file`, audit verify, Fleet status/abort, dashboard `--link`, publish
contract alignment, output sanitization, and cosign/SBOM/Homebrew/Scoop
release hardening.

## Changed

- Vendored Studio chart is now the released chart 1.0.3 verbatim under
  `chart/weftplane/charts/weftplane-studio`: it is published to GHCR as
  `weftplane-studio` chart 1.0.3 (`appVersion: 1.0.3`, Studio image
  `v1.0.3`) and includes NetworkPolicy `platformNamespaces` and sandbox TCP
  8080 egress, `config.rateLimitRunStarts`/`rateLimitWrites`/`rateLimitReads`
  and `config.retentionDays`, the `weftplane.io/studio` pod label, and the
  removal of `executor.evalModel` (eval sessions invoke the candidate's
  in-sandbox endpoint). Umbrella values/docs aligned
  (`studio.networkPolicy.platformNamespaces`, Studio NetworkPolicy posture,
  executor requirements, and vendored-chart wording).
- Fixed docs residue from the vendored Studio chart: removed stale
  `executor.evalModel` requirements and refreshed overview/reference wording.
- Gateway values pass-through: `gateway.networkPolicy.apiserverPodPorts:
  [6443]` plus the explicit destination-scoping list
  `gateway.networkPolicy.apiserverPodCIDRs: [0.0.0.0/0]` (one `ipBlock` per
  CIDR, IPv4 or IPv6; rendered when `leaseKeys.secretName` is set). The
  umbrella explicitly opts into any-destination (`[0.0.0.0/0]`) so post-DNAT
  CNIs work out of the box — pin to the cluster's node/pod CIDR(s) in
  production; the gateway chart fails render if ports are non-empty and CIDRs
  empty; `apiserverPodPorts: []` opts out. Umbrella network-policy docs
  aligned across the chart README and
  administration/installation/configuration references.

## Fixed

- DB-bootstrap now pre-creates the NOLOGIN roles `lens_writer` and
  `lens_reader` alongside `studio`, so Lens migration 005 skips `CREATE ROLE`
  and succeeds as the non-superuser `wp_lens` without `CREATEROLE`.
- Docs now state the Istio TLS-origination requirement for a TLS-enabled
  Gateway agent listener (`gateway.agentTls.secretName` set): add a
  DestinationRule (`trafficPolicy.tls.mode: SIMPLE`, with SNI/caCertificates
  as appropriate) for the `weftplane-gateway` Service, matching Studio;
  nginx/ALB presets switch to `backend-protocol: HTTPS` automatically and the
  chart renders no DestinationRule.

## Notes

- Target component set: core 1.0.10, gate 1.0.7, gateway 1.0.2, lens 1.0.2,
  registry 1.0.3, console 1.0.9, fleet 1.0.5, operator 1.0.5, studio 1.0.3
  (vendored), agent 1.0.5, `wftctl` 1.0.8.
- Studio 1.0.3 requires Core 1.0.9+ (for `workspaceId` in `/v1/whoami`
  bindings); this umbrella pins Core 1.0.10.
- Gateway post-DNAT apiserver egress: `gateway.networkPolicy.apiserverPodPorts:
  [6443]` is destination-scoped by `gateway.networkPolicy.apiserverPodCIDRs`
  (`[0.0.0.0/0]` in the umbrella — an explicit any-destination opt-in so
  post-DNAT CNIs work out of the box; one `ipBlock` per CIDR, IPv4 or IPv6;
  rendered only when `leaseKeys.secretName` is set). Pin the CIDRs to the
  cluster's node/pod CIDR(s) in production. The Gateway chart fails render if
  `apiserverPodPorts` is non-empty and `apiserverPodCIDRs` is empty;
  `apiserverPodPorts: []` opts out on CNIs that preserve port 443. Gate,
  Operator, and Fleet `apiserverPodPorts` behavior is unchanged.
- Upgrade caveat: when overriding values, keep
  `gateway.networkPolicy.apiserverPodCIDRs` non-empty whenever
  `apiserverPodPorts` is non-empty; setting `apiserverPodCIDRs: []` with
  non-empty ports fails render. Pin the CIDRs to the cluster's node/pod
  CIDR(s) in production.
- `wftctl` 1.0.8 still defaults `wftctl agent install --chart-version` to 1.0.3
  while the current Agent chart is 1.0.5; pass `--chart-version 1.0.5`
  explicitly.

## Install

```sh
helm upgrade --install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.5 -n weftplane-system --create-namespace
```

Do not add `--wait` to a first install (the post-install DB bootstrap hook must
run first). For an existing release, pass your values file or `--reuse-values`.
Full walkthrough: [docs/installation.md](docs/installation.md); upgrades:
[Administration §7.1](docs/administration.md#71-upgrades).

## Known gaps in this release

See [Administration §8](docs/administration.md#8-limitations) and the
[README known-gaps list](README.md#status-and-known-gaps). In short: one umbrella
release per cluster; embedded datastores and Fleet are single-replica (Fleet
leader election is not implemented); Studio is vendored/disabled by default and
requires Core 1.0.9+; install-source verification is incomplete (the umbrella
chart release has no cosign signing or SBOM attestation, and the Lens, Registry,
and Fleet release workflows lack image/chart signing and SBOM attestation); the
`AgentWorkflow` engine is not implemented; `wftctl` 1.0.8 defaults
`--chart-version` to 1.0.3 (Agent chart is 1.0.5); Lens internal-class query
tokens are not mTLS-wired; there is no managed backup/restore or PKI/rotation
tooling; and the supported Kubernetes claim remains N-2 (1.33–1.35; 1.36/1.37
validated, not claimed).

---

# weftplane (umbrella) — v1.2.4

Released 2026-12-27. Feature and hardening train: Core 1.0.9, Fleet 1.0.4,
Operator 1.0.4 (chart-only), and the vendored Studio chart 1.0.2, plus
explicit post-DNAT apiserver egress defaults for Gate, Operator, and Fleet.

## Changed

- Core dependency bumped to chart 1.0.9 (`weftplane-core:v1.0.9`).
  `/v1/whoami` bindings and the binding list/create APIs now include
  `workspaceId` (the workspace UUID) alongside the workspace display name.
  The chart ClusterRole now grants CRUD on `mcpartifacts` alongside
  `agentreleases`/`agentdefinitions`, authorizing Gateway MCPArtifact writes.
- Fleet dependency bumped to chart 1.0.4 (`weftplane-fleet:v1.0.4`; Agent
  chart `weftplane-agent:v1.0.4`, image `v1.0.4`). Agent hub-CIDR
  auto-detection now recognizes Core pods under the umbrella alias label
  `app.kubernetes.io/name: core` in addition to `weftplane-core`. The Fleet
  chart adds `networkPolicy.apiserverPodPorts` with default `[6443]` (egress
  to `0.0.0.0/0` TCP per listed port alongside the pinned 443/9443 rules)
  for post-DNAT CNIs; `[]` opts out. Both Fleet and Agent charts are bumped
  to 1.0.4.
- Operator dependency bumped to chart 1.0.4 (`weftplane-operator:v1.0.4`,
  chart-only — no image code change). `networkPolicy.apiserverPodPorts`
  defaults to `[6443]` and adds TCP egress to `allowEgressCIDR` for each
  listed apiserver pod port for post-DNAT CNIs; `[]`/`{}` opts out;
  render-time port validation enforces 1..65535. On post-DNAT CNIs,
  `allowEgressCIDR` must cover node/pod destination IPs. The release
  publishes operator/agent-runtime/bundle-puller images at v1.0.4; existing
  explicit digest pins remain valid.
- Studio vendored chart bumped to 1.0.2 from tag v1.0.2 verbatim (matching
  the published chart 1.0.2), both with `appVersion: 1.0.2` and default
  image `weftplane-studio:v1.0.2` (no more vendored `appVersion: 1.0.0`).
  Studio 1.0.2's user-visible fixes: the SPA calls `/v1/whoami` and the
  workspace picker/API routes use the workspace UUID from Core `workspaceId`
  with display-name labels; authz matches `workspaceId` UUID with a legacy
  display-name fallback, while composition routes require canonical
  lowercase UUID paths (400 invalid-input on malformed/non-lowercase values);
  the SPA catalog normalizes the Registry C2/C3 response (`results[]`,
  `type: "agent"` -> `subAgent`, `latest.policyState`, `cosignStatus`, legacy
  `{items}`) and fails closed on unknown policy states to `pending`;
  first-page keyset pagination fixes NULL predicate `22P02` 500s; migrations
  are serialized under a Postgres session advisory lock with safe
  unlock/discard; Go 1.27.5 / OSV fix. Studio 1.0.2 requires Core v1.0.9+.
  Studio's first GitHub release v1.0.2 was published.
- Umbrella values/docs: explicit `apiserverPodPorts: [6443]` defaults and
  comments for Gate, Operator, and Fleet; docs updated for native post-DNAT
  egress, Studio chart 1.0.2/v1.0.2 and the Core 1.0.9+ prerequisite,
  install/upgrade commands at 1.2.4, and the component matrix.

## Notes

- Target component set: core 1.0.9, gate 1.0.6, gateway 1.0.1, lens 1.0.1,
  registry 1.0.2, console 1.0.8, fleet 1.0.4, operator 1.0.4, studio 1.0.2
  (vendored), agent 1.0.4, `wftctl` 1.0.7 (CLI unchanged).
- Studio 1.0.2 requires Core 1.0.9+ (for `workspaceId` in `/v1/whoami`
  bindings).

## Install

```sh
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.4 -n weftplane-system --create-namespace
```

Do not add `--wait` to a first install (the post-install DB bootstrap hook must
run first). Full walkthrough: [docs/installation.md](docs/installation.md);
upgrades: [Administration §7.1](docs/administration.md#71-upgrades).

## Known gaps in this release

See [Administration §8](docs/administration.md#8-limitations) and the
[README known-gaps list](README.md#status-and-known-gaps). In short: one umbrella
release per cluster; embedded datastores and Fleet are single-replica; Studio
is vendored/disabled by default; Core 1.0.x artifact publishing is not
implemented; the `AgentWorkflow` engine is not implemented; `wftctl` 1.0.7
defaults `--chart-version` to 1.0.3 (Agent chart is 1.0.4); Lens internal-class
query tokens are not mTLS-wired; and there is no cosign/SBOM verification of
release artifacts or managed backup/rotation tooling.

---

# weftplane (umbrella) — v1.2.3

Released 2026-12-16. Production-readiness release: Core 1.0.8, Gate 1.0.6,
Console 1.0.8, Operator 1.0.3 (with the new published `bundle-puller`
image), and `wftctl` 1.0.7. No chart-template changes beyond the dependency
bump and version.

## Changed

- Core dependency bumped to chart 1.0.8 (`weftplane-core:v1.0.8`).
  Re-deploying an existing release name with a different artifact digest or
  repository now replaces the `AgentRelease` object (delete conditioned on
  the fetched resourceVersion, wait for the operator cleanup finalizer,
  recreate under the same name) instead of mutating the immutable
  `spec.artifact` pin in place and failing admission with a 500. Caller
  labels and non-pin annotations survive the swap; a failed create restores
  the prior object on a best-effort basis. Non-pin re-deploys still update
  in place.
- Gate dependency bumped to chart 1.0.6 (`weftplane-gate:v1.0.6`).
  Require-approval re-evaluations of the same spec bytes (including the
  operator's own metadata writes) reuse the resolved approval for the same
  `(subject, digest, approver set, quorum)` instead of opening a fresh
  pending window; an approved change stays approved, a denied or expired one
  stays decided, and void rows no longer shadow a new window. The reuse is
  recorded with `reason=approved` without a duplicate `approval.requested`
  event.
- Console dependency bumped to chart 1.0.8 (`console:v1.0.8`). The approvals
  inbox normalizes Gate's protojson wire shape (artifact pins from the
  snapshot annotations/spec, project derived from the `wp-*` namespace) and
  the BFF dev-proxy admits `POST /v1/approvals/<id>/decision`, forwarding
  the JSON body and `content-type`/`idempotency-key` headers.
- Operator dependency bumped to chart 1.0.3 (`weftplane-operator:v1.0.3`).
  The custom-agent adapter's puller is now a published multi-arch image
  (`ghcr.io/weftplane/bundle-puller:v1.0.3` and `:latest`), built by a
  dedicated release job; `adapters.customAgent`
  remains off by default and still requires digest-pinned `pullerImage` and
  `runtimeImage` values.
- Docs pin `wftctl` 1.0.7, which sends PKCE S256 on the device
  authorization request when the issuer advertises it and prints the
  `--print-code` approval screen immediately.

---

# weftplane (umbrella) — v1.2.2

Released 2026-12-14. Corrective release on the v1.2.1 OIDC/SSO train:
Core 1.0.7 fixes `whoami` authorization for ordinary users, and `wftctl`
1.0.6 fixes RFC 8628 device-flow polling. No chart-template changes beyond
the dependency bump and version.

## Changed

- Core dependency bumped to chart 1.0.7 (`weftplane-core:v1.0.7`).
  `GET /v1/whoami` is now authn-only: any authenticated principal receives
  its own bindings, including workspace- and project-scope users and users
  with no binding. Previously the route evaluated `workspace.read` against
  the platform target, so `wftctl whoami` and the Console's Lens gate
  returned 403 for ordinary users. The handler still lists only the
  caller's bindings.
- Docs pin `wftctl` 1.0.6, which honors RFC 8628 `authorization_pending`
  and `slow_down` responses during device login instead of treating them
  as failures (HTTP 400). Device-flow behavior for issuers without the
  `groups` scope is unchanged.

---

# weftplane (umbrella) — v1.2.1

Released 2026-12-12. Wires OIDC/SSO end to end: the umbrella now passes
Console IdP values and a matching Core audience, validates partial
configurations at install time, and ships a mature identity and access manual
with Dex and Keycloak guides.

## Added

- Console SSO values in the umbrella: `console.idp.authorizeUrl`,
  `console.idp.tokenUrl`, `console.idp.clientId` (authorization code + PKCE),
  plus `console.networkPolicy.idpNamespace` / `console.networkPolicy.idpPort`
  so an in-cluster IdP on a non-443 port works under the `core`
  NetworkPolicy profile.
- Install-time validation (`chart/weftplane/templates/validate.yaml`): the
  render fails with an actionable message when `console.idp.authorizeUrl` is
  set without `tokenUrl`/`clientId`, or when Console SSO is enabled without
  `core.config.idpIssuer`.
- `NOTES.txt` OIDC block: issuer/audience, Console SSO status (or how to set
  `console.idp.*`), the CLI `wftctl login --issuer` path, and the
  JIT-provisioning/group-sync/role-binding onboarding note.
- New [Identity, SSO, and access](docs/identity.md) manual: how identity
  works, built-in roles and custom roles, team onboarding over Core REST,
  enabling SSO, a Dex worked example, Keycloak notes, and troubleshooting.

## Changed

- Console dependency bumped to chart 1.0.7, which deploys the `console:v1.0.7`
  image; the release is chart-focused (IdP egress scoping and validation).
- Shared-client defaults: `core.config.idpAudience` defaults to `wftctl` (was
  `weftplane-core`) and `console.idp.clientId` defaults to `wftctl`. The CLI's
  client id is fixed, so one public client named `wftctl` serves both Console
  SSO and `wftctl login`; a Console-only IdP may set both values to any
  matching client id. OIDC installs that relied on an earlier default must set
  the audience explicitly.
- Docs pin `wftctl` 1.0.5, which requests the `groups` scope only when the
  issuer's discovery advertises it (device flow and `--browser` PKCE), so IdP
  group bindings apply to CLI sessions. Issuers without the scope behave as
  before.

## Fixed

- Partial `console.idp` configuration is rejected at render time instead of
  producing a Console that silently cannot complete the PKCE flow.

---

# weftplane (umbrella) — v1.2.0

Released 2026-12-11. Ships the CLI-first first-run documentation and the
dependency bump onto the Core 1.0.6 train (core 1.0.6, gate 1.0.5, console
1.0.6, fleet 1.0.3) from the published component charts; the chart version
moves to 1.2.0 so the published docs and NOTES match the release.

## Changed

- `NOTES.txt` leads with the CLI first-run path (`wftctl context set` →
  bootstrap token piped to `wftctl login --bootstrap-token` → `wftctl
  whoami`), states the token is single-use with a 24-hour TTL, and presents
  the Console pickup as an alternative that burns it. With Core 1.0.6+ every
  redemption path (CLI, Console pickup, raw REST) provisions the default
  workspace, project, and admin binding by default. Workload-cluster
  guidance uses `wftctl cluster register`,
  `wftctl agent install --cluster`, and `wftctl cluster map-identity`.
- Quickstart, Installation, Configuration, Administration, and
  Troubleshooting are reorganized around the CLI-first flow: the first-run
  admin precedes cluster registration (so `$WFTCTL_TOKEN` is never used
  before it is defined), registration/install/lifecycle/identity mapping use
  the `wftctl cluster` verbs, plain-HTTP defaults are consistent, and the
  manual REST/psql recipes move to appendices.
- Gate policy packs: inline `gate.policyPacks` is rendered by gate chart
  1.0.5 as ConfigMap `gate-packs` (key `packs.json`), mounted at
  `/etc/weftplane-gate/policies` with
  `GATE_POLICIES_FILE=/etc/weftplane-gate/policies/packs.json`; the upgrade
  rolls the Gate pod via a checksum annotation. The manual ConfigMap +
  strategic-patch recipe remains an appendix for gate chart 1.0.4.
- Agent guidance targets agent 1.0.3: `cluster.name` is render-required;
  `hub.endpoint` defaults to Core's in-cluster service address; the egress
  CIDRs, credential StorageClass, and `wp-*` `rolebindingNamespaces` are
  auto-detected. Remote hubs need `--platform-kubeconfig` and explicit
  CIDRs.
- CLI guidance targets `wftctl` 1.0.3: `agent install --cluster` (`--name`
  alias), `--rolebinding-namespaces`, `--chart-version` (default 1.0.3),
  `--platform-kubeconfig`, `--print`, and `--from-cluster`; a 409 rotates
  the token and continues, so register→install is safe.
  `cluster rotate-token --namespace` restages the Secret and never prints
  the token; `cluster map-identity --user-id <uuid>` takes the Core user
  UUID (`--user` alias).
- Raw REST bootstrap redemption provisions by default on Core 1.0.6 and
  returns `provisioned`; `"provision": false` skips the checklist. Identity
  mappings are exposed at `GET`/`POST`/`DELETE`
  `/v1/clusters/{name}/identity_mappings`; the SQL recipe is a fallback.
- Troubleshooting corrects OS-keyring guidance (service `wftctl`, values
  wrapped `go-keyring-base64:`, never extracted; verify with `wftctl
  whoami`) and documents the burned-token re-mint path.

## Notes

- Target component set: core 1.0.6, gate 1.0.5, gateway 1.0.1, lens 1.0.1,
  registry 1.0.2, console 1.0.6, fleet 1.0.3, operator 1.0.2, studio 1.0.1
  (vendored), agent 1.0.3, wftctl 1.0.3.
- The umbrella chart 1.2.0 dependency pins target those published component
  charts.

---

# weftplane (umbrella) — v1.1.0

Released 2026-12-10. The umbrella chart becomes the supported install: one
`helm install` deploys the full stack with an embedded PostgreSQL datastore,
an embedded OCI registry, automatic secret and database bootstrap, and
Ingress exposure on by default (no NodePorts).

## Added

- Umbrella chart `weftplane` 1.1.0: embedded PostgreSQL StatefulSet
  (`postgres:17.6-alpine`, PVC 8Gi, Service `weftplane-postgres:5432`) and
  embedded OCI registry (`registry:2.8.3`, PVC 10Gi, `weftplane-oci:5000`).
- Ingress on by default for console, core, and gateway; the registry API
  Ingress is off by default because registry 1.0.2 has no authentication.
- Bootstrap hooks: pre-install/pre-upgrade secret bootstrap (creates the
  platform Secrets only when absent and never overwrites); post-install/
  post-upgrade database bootstrap (database `weftplane`, `wp_*` roles and
  schemas, per-component DSN Secrets, registry migrations); Gate VWC
  caBundle reconciler on post-install, pre-upgrade, post-upgrade, and
  post-rollback.
- Vendored Studio chart 1.0.1 (disabled by default; enabling requires the
  first-run admin credential).

## Fixed

- Documentation aligned with chart 1.1.0, including corrected external-DB
  TLS guidance, the manual caBundle patch, resource limits, port labels,
  provider-egress semantics, and the published site's code-block rendering.

## Notes

- Component set: core 1.0.5, gate 1.0.4, gateway 1.0.1, lens 1.0.1,
  registry 1.0.2, console 1.0.5, fleet 1.0.2, operator 1.0.2, studio 1.0.1
  (vendored), agent 1.0.2, wftctl 1.0.2.
- Protocol pins: kagent v1.0.1, A2A v0.3.0, usage-v1, c10-v1; REST APIs
  stable at `/v1`; `agents.weftplane.io` CRDs `v1alpha1`.
- Do not add `--wait` to a first install: Helm would wait for workloads
  whose DSN Secrets are created by the post-install hook.

---

# weftplane (umbrella) — v1.0.1

Released 2026-12-05. All ten public components re-cut at v1.0.1 following
the repository consolidation; charts are `1.0.1`, images `v1.0.1`, and the
CLI release ships goreleaser assets only (no image, no chart).

## Fixed

- Core: orphaned-pin fix and the 9-CRD fixture set — the Operator ships
  nine `agents.weftplane.io` CRDs (including `sandboxruns`), matching the
  shipped controllers.
- Release-artifact parity restored: the v1.0.0 GitHub releases were
  drafts (their assets were unreachable publicly); v1.0.1 is the public
  release line.

## Notes

- v1.0.1 is install-verified end-to-end on a production-grade RKE2
  cluster with durable PVC-backed datastores: the full agent lifecycle
  (publish → govern → render → run → evaluate) ran with zero bypasses.
- Studio remains a private platform component, not released.

---

# weftplane (umbrella) — v1.0.0

Platform umbrella: docs, compatibility matrix, community files, and the
umbrella Helm chart (skeleton — per-component charts are the install
path for v1.0.0).

## Added

- Documentation site (mkdocs) with design/plan pairs for all 11
  components (§6 Documentation Tracker: all complete).
- Local development environment: `deploy/local/up.sh` boots the T0
  skeleton topology on kind with the full 8-kind
  `agents.weftplane.io` CRD set and hermetic dev manifests
  (Postgres, ClickHouse, registry, operator registry CA).
- Compatibility matrix (Kubernetes 1.33–1.35, kagent v1.0.1 pin,
  protocol pins) published for v1.0.0 per D13.
- Community files: GOVERNANCE.md, MAINTAINERS.md, CONTRIBUTING.md,
  SECURITY.md, CODEOWNERS.

## Fixed

- README carries GA-truth posture: production installs use the
  per-component Helm charts with persistence and secrets configured via
  chart values; the dev-only local topology is clearly scoped, and the
  compatibility matrix is pointed at from the front door.
- Dev datastores run non-root with digest-pinned images; ClickHouse dev
  memory raised after sustained-load OOM.
- Hub NodePort 30944 pinned across helm upgrades; operator registry CA
  trust survives re-rolls.

## Notes

- Phase exit criteria were tracked in the internal plan ledger
  (`docs/plan-platform.md`, retired from the repo before v1.0.1; the
  platform design record is now [`docs/design/design-platform.md`](docs/design/design-platform.md));
  S3, S4 (all exits), and Phase-4 exits #1–#4 were ticked with recorded
  evidence at the time.
- Studio remains a stub, deferred post-GA (plan amendment df860cf).
