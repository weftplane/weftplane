# weftplane (umbrella) — v1.2.0

Released 2026-12-11. Documentation and first-run experience only: the chart
version moves to 1.2.0 so the published docs and NOTES match the release;
no component dependency versions change.

## Changed

- `NOTES.txt` leads with the CLI first-run path (`wftctl context set` →
  bootstrap token piped to `wftctl login --bootstrap-token` → `wftctl
  whoami`), states the token is single-use with a 24-hour TTL, and presents
  the Console pickup as an alternative that burns it. With Core 1.0.6+ the
  Console pickup also provisions the default workspace, project, and admin
  binding. Workload-cluster guidance now uses `wftctl cluster register`,
  `wftctl agent install`, and `wftctl cluster map-identity`.
- Quickstart, Installation, Configuration, Administration, and
  Troubleshooting are reorganized around the CLI-first flow: the first-run
  admin precedes cluster registration (so `$WFTCTL_TOKEN` is never used
  before it is defined), registration/install/lifecycle/identity mapping use
  the `wftctl cluster` verbs, plain-HTTP defaults are consistent, and the
  manual REST/psql recipes move to appendices.
- Gate policy packs can be set inline with `gate.policyPacks` (a JSON
  string passed through to the Gate subchart); the manual ConfigMap +
  strategic-patch recipe remains as an appendix for Gate chart 1.0.4.
- Agent guidance documents `cluster.name` as render-required on agent chart
  1.0.3+ (1.0.2 rendered, then crash-looped with `cluster_mismatch`), and
  adds `rolebindingNamespaces` plus CIDR/StorageClass derivation commands.
- Troubleshooting corrects OS-keyring guidance (service `wftctl`, values
  wrapped `go-keyring-base64:`, never extracted; verify with `wftctl
  whoami`) and documents the burned-token re-mint path.

## Notes

- Component set unchanged from 1.1.0: core 1.0.5, gate 1.0.4, gateway
  1.0.1, lens 1.0.1, registry 1.0.2, console 1.0.5, fleet 1.0.2, operator
  1.0.2, studio 1.0.1 (vendored), agent 1.0.2.
- The `wftctl cluster` and `wftctl agent` verbs require a CLI release that
  ships them; install the CLI release matching this chart.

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
