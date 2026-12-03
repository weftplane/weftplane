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
