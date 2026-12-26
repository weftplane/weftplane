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

- Phase exit criteria tracked in docs/plan-platform.md; S3, S4 (all
  exits), and Phase-4 exits #1–#4 ticked with recorded evidence.
- Studio remains a stub, deferred post-GA (plan amendment df860cf).
