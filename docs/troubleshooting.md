# Troubleshooting

Every entry below comes from a real install failure. The format is
**symptom → cause → fix**. The supported install is the one-command umbrella
chart, which runs two bootstrap hook Jobs (`weftplane-secret-bootstrap` and
`weftplane-db-bootstrap`) as part of the release — most first-install failures
now surface there (or in fail-closed umbrella render validation) rather than
in hand-staged Secrets.
Sections: [install, hooks, and rendering](#1-install-hooks-and-rendering),
[bootstrap tokens and auth](#2-bootstrap-tokens-and-auth),
[admission and policy](#3-admission-and-policy),
[networking and exposure](#4-networking-and-exposure),
[agent and workload clusters](#5-agent-and-workload-clusters),
[data, storage, and API behavior](#6-data-storage-and-api-behavior),
and [benign log noise](#7-benign-log-noise-expected-messages).

## 1. Install, hooks, and rendering

### Render fails: missing NetworkPolicy CIDR keys (default render fails by design)

- **Symptom:** `helm template`, `helm lint`, `helm install`, or `helm upgrade`
  with no values file fails immediately with an error such as
  `gate.enabled=true requires at least one NetworkPolicy egress destination:
  set gate.networkPolicy.allowEgressCIDRs … or opt into any-destination egress
  with gate.networkPolicy.egressAllowAny=true`.
- **Cause:** the umbrella `values.yaml` is fail-closed and intentionally fails
  the default render until cluster-specific NetworkPolicy CIDRs are supplied.
  Required when the component is enabled: Gate `networkPolicy.allowEgressCIDRs`
  (or `egressAllowAny`) and, while `gate.webhook.enabled` (default true),
  `networkPolicy.apiserverIngressCIDRs` (or `apiserverIngressAllowAny`);
  Operator `allowEgressCIDRs` (or `allowAnyEgress`) and
  `apiserverIngressCIDRs` (or `allowAnyApiserverIngress`); Gateway
  `networkPolicy.apiServerCIDR` and/or `apiserverPodCIDRs`; Fleet
  `allowEgressCIDRs` (or `allowAnyEgress`); Core `egress.allowedCIDRs` or
  `allowedPeers` (or `egress.allowAny`); Studio `databaseCIDR`/`databaseCIDRs`
  and `probeCIDR` when enabled; Console SSO IdP source; Ingress TLS plus
  `allowController` and controller source.
- **Fix:** copy the production example, replace every RFC 5737 placeholder CIDR
  (`192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`) and hostname with your
  cluster's real values, and pass it:

  ```sh
  cp chart/weftplane/examples/values-production.yaml my-values.yaml
  # edit my-values.yaml
  helm template weftplane chart/weftplane -n weftplane-system -f my-values.yaml >/dev/null
  helm upgrade weftplane oci://ghcr.io/weftplane/weftplane --version 1.2.6 \
    -n weftplane-system --reuse-values -f my-values.yaml
  ```

  Other render errors from the same validation: a catch-all (`/0`) CIDR is
  rejected unless the owning boolean opt-in is true (`gate`:
  `apiserverIngressAllowAny`/`opsIngressAllowAny`/`egressAllowAny`;
  `operator`: `allowAnyApiserverIngress`/`allowAnyEgress`; `gateway`:
  `providerEgressAllowAny`/`networkPolicy.apiserverAllowAny`; `core`:
  `egress.allowAny`; `fleet`: `allowAnyEgress`; `console`: `idpAllowAny`;
  `studio`: `databaseAllowAny`/`probeAllowAny`). An opt-in must be a real YAML
  boolean — the string `"true"` is rejected. Malformed CIDRs (e.g.
  `1.2.3.4/33`, `2001:db8:::1/64`, `foo/bar`) are rejected with strict syntax
  errors. Core `ingress.publicCIDRs`/`agentCIDRs` reject catch-all outright
  (no opt-in). `core.networkPolicy.egress.allowedPeers` is a trusted raw
  `NetworkPolicyPeer` list with no CIDR validation.

### Secret-bootstrap Job fails (`weftplane-secret-bootstrap`)

- **Symptom:** `helm install`/`helm upgrade` times out with
  `failed pre-install: job failed: BackoffLimitExceeded` (or
  `context deadline exceeded`); the release never reaches `deployed`. The
  `weftplane-secret-bootstrap` Job shows `Failed`.
- **Cause (any one of):**
  1. The hook's digest-pinned images cannot be pulled —
     `alpine/k8s:1.31.4@sha256:…` for kubectl and
     `alpine/openssl:3.5.10@sha256:…` for openssl (§ below).
  2. `bootstrap.secretBootstrap.platformCASecret` points at a Secret that
     does not exist or lacks `ca.crt`/`ca.key`.
  3. The hook ServiceAccount/Role cannot create or update Secrets in the
     namespace — e.g. a restrictive admission policy, a PodSecurity policy
     rejecting the hook's non-root UID 65534/read-only rootfs, or the namespace
     was deleted between Helm's create and the hook. The hook's RBAC is
     minimal: name-scoped `get` on Secrets, unscoped `create` (Kubernetes
     cannot name-scope create), and no patch/delete permissions.
  4. An existing Secret has a shape the hook does not expect. The hook
     **never overwrites** an existing Secret, so a malformed pre-created
     leaf (wrong keys) is left in place and the consumer later fails.
- **Fix:** read the hook pod's logs per container — the Job has
  `fetch-ca`, `material`, and `apply` containers:

  ```sh
  kubectl -n weftplane-system get job weftplane-secret-bootstrap
  kubectl -n weftplane-system logs job/weftplane-secret-bootstrap -c fetch-ca
  kubectl -n weftplane-system logs job/weftplane-secret-bootstrap -c material
  kubectl -n weftplane-system logs job/weftplane-secret-bootstrap -c apply
  ```

  Fix the reported cause (mirror the images, correct the CA Secret, fix
  RBAC), then re-run `helm upgrade --install`. The hook is idempotent: it
  creates only absent Secrets, so a retry does not rotate anything.

### DB-bootstrap Job fails (`weftplane-db-bootstrap`)

- **Symptom:** `helm install`/`helm upgrade` times out; the
  `weftplane-db-bootstrap` Job is `Failed` (backoffLimit is 0 — it does not
  retry on its own). The release is not `deployed`.
- **Cause (any one of):**
  1. `pg_isready` never succeeded within `bootstrap.databaseBootstrap.timeoutSeconds`
     (default 600) — Postgres not yet up, wrong host/port, or a cold managed
     instance. The Job's `activeDeadlineSeconds` is `timeoutSeconds + 180`.
     Helm's own default `--timeout` is 5 minutes, which expires before that
     wait: pass `--timeout 15m` (at least `timeoutSeconds + 180`) on slow
     links or cold managed databases.
  2. The admin credentials are wrong or insufficient. With the embedded
     datastore the hook reads `weftplane-postgres-auth` (key
     `postgres-password`); with `postgresql.enabled=false` it reads
     `externalDatabase.adminSecret` (keys named by
     `adminUsernameKey`/`adminPasswordKey`). The admin must be a superuser,
     or hold `CREATEDB` (the hook creates the database when absent) plus
     `CREATEROLE` (for the `wp_*` roles).
  3. `citext`/`pg_trgm` cannot be installed by that admin.
  4. A pre-existing DSN Secret's user does not match the role the hook
     expects (`wp_core`, `wp_gate`, `wp_gateway`, `wp_lens`, `wp_registry`,
     `wp_studio`) — the hook aborts rather than rewriting credentials.
  5. The external host is unreachable from the release namespace
     (NetworkPolicy, firewall, or TLS required — see the TLS entry in §6).
- **Fix:** read the bootstrap container's log, then correct the input:

  ```sh
  kubectl -n weftplane-system get job weftplane-db-bootstrap
  kubectl -n weftplane-system logs job/weftplane-db-bootstrap -c wait-and-bootstrap
  kubectl -n weftplane-system logs job/weftplane-db-bootstrap -c apply-secrets
  ```

  Raise `bootstrap.databaseBootstrap.timeoutSeconds` and pass a matching
  Helm `--timeout` (e.g. `--timeout 15m`) for slow links or cold managed
  databases, verify the admin Secret, and make sure any DSN Secret
  you pre-created names the role the hook expects. Re-run the upgrade. If
  you disabled `bootstrap.databaseBootstrap.enabled`, the contract is not
  created — see [the datastore appendix](appendix-datastore.md) for the
  manual role/schema SQL.

### Gate webhook `caBundle` empty or webhook on the wrong port — every agent CR write denied

- **Symptom:** immediately after a fresh install or upgrade, every
  `agents.weftplane.io` create/update is rejected (the apiserver cannot
  verify Gate's webhook serving cert or cannot connect); `kubectl get
  validatingwebhookconfiguration weftplane-gate-policy.weftplane.io -o
  jsonpath='{.webhooks[0].clientConfig.caBundle}'` prints nothing, or the
  webhook `clientConfig.service.port` is not 9444.
- **Cause:** the umbrella no longer ships a `gate-vwc-cabundle` hook. Gate
  chart 1.0.8 self-manages the webhook certificate Secret
  `weftplane-gate-webhook-cert` (served on port 9444) and renders the VWC
  `caBundle` via `lookup`/reuse; `gate-serving-tls` remains the API serving
  cert for 9443. This entry applies when the Gate chart is older than 1.0.7,
  the webhook Secret is missing/malformed, or the VWC was hand-patched.
- **Fix:** confirm Gate chart 1.0.7+ (umbrella 1.2.6) and that the webhook
  certificate Secret exists and the VWC points at port 9444 with a non-empty
  `caBundle`; re-run the upgrade if the Secret is absent:

  ```sh
  kubectl -n weftplane-system get secret weftplane-gate-webhook-cert
  kubectl get validatingwebhookconfiguration weftplane-gate-policy.weftplane.io \
    -o jsonpath='{.webhooks[0].clientConfig.service.port}{"\n"}{.webhooks[0].clientConfig.caBundle}{"\n"}'
  kubectl -n weftplane-system get deploy weftplane-gate -o jsonpath='{.spec.template.spec.containers[0].ports}'
  helm upgrade weftplane oci://ghcr.io/weftplane/weftplane --version 1.2.6 \
    -n weftplane-system --reuse-values -f my-values.yaml
  ```

  If the webhook certificate is held by another field manager, delete the
  VWC/Secret only when no other release owns them, or re-apply with
  `--force-conflicts`. A VWC created by an old hook lacks Helm ownership:
  adopt it with Helm 4 `helm upgrade --take-ownership` or ownership
  annotations (`meta.helm.sh/release-name`, `meta.helm.sh/release-namespace`,
  `app.kubernetes.io/managed-by: Helm`), or delete the VWC before upgrading
  (brief admission outage). The VWC has `failurePolicy: Fail`; while old Gate
  pods still lack the `:9444` listener, admissions fail closed until the new
  pod is Ready. Do not delete `weftplane-gate-policy.weftplane.io` on a running
  cluster without expecting admission to fail closed until the upgrade
  recreates it. If `gate.webhook.enabled=false`, there is no VWC by design.

### First install times out with `Progress deadline exceeded` (`--wait`)

- **Symptom:** `helm install … --wait` fails after the timeout with
  `resource Deployment/weftplane-system/weftplane-core not ready … Progress
  deadline exceeded`, several pods sit in `CreateContainerConfigError`
  (`secret "weftplane-core-db" not found`), and the
  `weftplane-db-bootstrap` Job never ran.
- **Cause:** with `--wait`, Helm waits for the release workloads before it
  runs the post-install hooks. Those workloads mount DSN Secrets that the
  post-install `db-bootstrap` hook creates, so the wait can never succeed
  and the hooks are never reached.
- **Fix:** install without `--wait` (the documented command does not use
  it). `helm install` already blocks until the hook Jobs complete. If a
  release was left failed by `--wait`, run `helm upgrade` (no `--wait`)
  against the same chart to run the post-upgrade hooks, or uninstall and
  reinstall without `--wait`.

### `helm upgrade` fails: `conflict … .webhooks[name="policy.weftplane.io"].clientConfig.caBundle`

- **Symptom:** an upgrade of an existing release fails with
  `Apply failed with 1 conflict: conflict with "kubectl-patch" … clientConfig.caBundle`.
- **Cause:** the stored `caBundle` was changed out of band (a manual patch,
  the retired `gate-vwc-cabundle` hook, or another controller) so it differs
  from what Gate chart 1.0.8 renders from its self-managed
  `weftplane-gate-webhook-cert` Secret. Helm 4 applies server-side and
  refuses to overwrite a field owned by another manager.
- **Fix:** Gate chart 1.0.7+ owns the VWC and syncs `caBundle` during the
  upgrade. On an upgrade from an older umbrella, adopt the VWC with Helm 4
  `--take-ownership` (or ownership annotations, or delete the VWC before the
  upgrade), or run `helm upgrade … --force-conflicts` (or remove the old
  hook's field-manager claim by re-creating the VWC — brief admission outage)
  so Helm takes ownership of `caBundle`; then verify port 9444 and a non-empty
  `caBundle`. During the rollout the VWC's `failurePolicy: Fail` rejects
  admissions until the new Gate pod serves `:9444`.

### Hook images fail to pull (`alpine/k8s`, `alpine/openssl`, `postgres`, `registry`)

- **Symptom:** the hook pods are stuck in `ImagePullBackOff`/
  `ErrImagePull`; the install times out. Or the embedded datastore pods
  cannot pull `postgres:17.6-alpine` / `registry:2.8.3`.
- **Cause:** the cluster cannot reach Docker Hub/GHCR (air-gapped or
  restricted egress), or you are pulling through a private mirror that
  requires credentials. **The hook Jobs expose no `imagePullSecrets`
  value** — they rely on node-level pull credentials or an anonymously
  pullable mirror. All hook images, the Postgres image, and the embedded
  registry image are digest-pinned by default; a tag-only override drops the
  digest and re-enables tag drift.
- **Fix:** mirror the images and override every image the hooks and
  embedded datastores use, preserving digests:

  ```sh
  --set bootstrap.secretBootstrap.kubectlImage=<mirror>/alpine/k8s:1.31.4@sha256:<digest> \
  --set bootstrap.secretBootstrap.opensslImage=<mirror>/alpine/openssl:3.5.10@sha256:<digest> \
  --set bootstrap.databaseBootstrap.postgresImage=<mirror>/postgres:17.6-alpine@sha256:<digest> \
  --set bootstrap.databaseBootstrap.kubectlImage=<mirror>/alpine/k8s:1.31.4@sha256:<digest> \
  --set postgresql.image.repository=<mirror>/postgres \
  --set postgresql.image.tag=17.6-alpine \
  --set postgresql.image.digest=sha256:<digest> \
  --set registry.embedded.image.repository=<mirror>/registry \
  --set registry.embedded.image.tag=2.8.3 \
  --set registry.embedded.image.digest=sha256:<digest>
  ```

  For an authenticated mirror, configure node-level image pull credentials
  (the hook Jobs cannot mount a pull Secret), or use an anonymously
  pullable internal mirror.

### Pods stuck `CreateContainerConfigError` on a missing DSN Secret

- **Symptom:** Core, Gate, Gateway, Lens, Registry, or Studio pods never
  start; `kubectl describe pod` shows `CreateContainerConfigError` and a
  `secret "…-db" not found` (or `gateway-db-creds` / `studio-sp`).
- **Cause:** the DB-bootstrap hook did not create the DSN Secret. That
  happens when `bootstrap.databaseBootstrap.enabled=false`, the Job failed
  (previous entry), Studio was enabled without the hook ever running with
  `studio.enabled=true`, or you installed the components individually
  without the umbrella hooks.
- **Fix:** re-run the umbrella install/upgrade with the hooks enabled and
  let the post-install/post-upgrade Job create the Secrets. If you run
  hooks-disabled deliberately, create each DSN Secret yourself with the
  role/password the database contract expects (see
  [the datastore appendix](appendix-datastore.md)). For Studio, enable it
  only after the first-run admin exists and `studio-sp` has been created —
  then the post-upgrade hook creates `studio-db` and `studio-tls`.

### PVCs stay `Pending` — no usable StorageClass

- **Symptom:** `weftplane-postgres-0` never schedules, or the
  `weftplane-oci` Deployment's PVC stays `Pending`; the datastore pods log
  `no persistent volumes available` / `pod has unbound immediate
  PersistentVolumeClaims`.
- **Cause:** the cluster has no default StorageClass, or the class named
  in `postgresql.persistence.storageClassName` /
  `registry.embedded.persistence.storageClassName` does not exist or cannot
  provision `ReadWriteOnce` volumes.
- **Fix:** check what the cluster offers and pin a class that exists:

  ```sh
  kubectl get storageclass
  ```

  ```sh
  --set postgresql.persistence.storageClassName=<class> \
  --set registry.embedded.persistence.storageClassName=<class>
  ```

  On cloud clusters use the block-storage class (for example an EBS-backed
  class on EKS, or a managed disk class on AKS). `persistence.enabled=false`
  is for disposable dev installs only — it loses all state on pod restart.

### The first chart that renders into `weftplane-system` fails: `namespaces "weftplane-system" not found`

- **Symptom:** the first `helm install` of a chart errors with
  `namespaces "weftplane-system" not found`; the immediate retry then
  fails with `cannot reuse a name, still in use`.
- **Cause:** Gate renders its sandboxruns Role there by default, and Core
  renders its sandbox Role there — both are namespaced resources that need
  the namespace to exist. The failed attempt still registers the release
  name, so the retry is rejected until the failed release is removed. The
  umbrella avoids this with `--create-namespace`; per-component installs
  do not.
- **Fix:** create the namespace, remove the failed release, re-install:

  ```sh
  kubectl create namespace weftplane-system
  helm uninstall <release> -n weftplane-system
  # re-run the install command (umbrella: add --create-namespace)
  ```

### Operator release stuck `failed`, pod healthy

- **Symptom:** on the legacy per-component path, `helm status operator`
  reports `failed` — "Job weftplane-operator-webhook-apply … context
  deadline exceeded" — while the operator Deployment is green.
- **Cause:** operator chart **1.0.1** ran the validating-webhook apply as a
  post-install hook Job whose pinned kubectl image has no shell — the Job
  can never start, Helm's hook deadline expires, and the release is marked
  failed (cosmetic: every other resource is deployed and healthy).
- **Fix:** upgrade to chart **1.0.2** or later (the current umbrella ships
  **1.0.6**). The webhook
  configuration ships as a regular chart resource — `helm install` alone
  yields working admission, no post-install step, and the release goes
  `deployed`. The stale `failed` status clears on the next `helm upgrade`.

### `helm uninstall` of a wedged 1.0.1 operator release never completes

- **Symptom:** removing the old release — `helm uninstall operator -n
  weftplane-system` — stalls in the pre-delete phase and never finishes.
- **Cause:** chart **1.0.1** ships a pre-delete hook Job
  (`weftplane-operator-webhook-delete`) that runs `/bin/sh` on the same
  shell-less kubectl image as the install hook — the pod can never start,
  so the pre-delete phase never completes and the uninstall blocks on its
  deadline. That Job exists to delete the hook-applied
  ValidatingWebhookConfiguration — so the VWC survives every removal
  path: it was applied by the hook Job, is not a release resource, and
  the hook that would remove it is the one that cannot run.
- **Fix:** uninstall with hooks disabled, then remove the VWC by hand —
  a leftover pathless VWC with `failurePolicy: Fail` rejects **every**
  `agents.weftplane.io` create/update cluster-wide and collides with the
  chart's own VWC (`resource already exists`, introduced in 1.0.2):

  ```sh
  helm uninstall operator -n weftplane-system --no-hooks
  kubectl delete validatingwebhookconfiguration \
    weftplane-operator-validation.agents.weftplane.io --ignore-not-found
  kubectl -n weftplane-system delete job weftplane-operator-webhook-apply \
                                  weftplane-operator-webhook-delete \
                                  --ignore-not-found
  kubectl -n weftplane-system delete serviceaccount \
    weftplane-operator-webhook-hook --ignore-not-found
  kubectl -n weftplane-system delete configmap \
    weftplane-operator-webhook-vwc --ignore-not-found
  ```

  The two hook Jobs, the `weftplane-operator-webhook-hook`
  ServiceAccount, and the `weftplane-operator-webhook-vwc` ConfigMap are
  hook-created and not release-managed — verify with
  `kubectl -n weftplane-system get jobs,sa,cm | grep webhook` and delete
  what remains. (The ClusterRole and Binding are regular chart resources
  and go with the release.)

### `failed calling webhook … could not find the requested resource`

- **Symptom:** every `agents.weftplane.io` create/update is rejected with
  `Internal error occurred: failed calling webhook "validation.agents.weftplane.io": … the server could not find the requested resource`.
- **Cause:** a ValidatingWebhookConfiguration whose single entry has no
  per-resource path (operator chart 1.0.1's applied-by-hand manifest), or
  none at all, fronting the group with `failurePolicy: Fail`.
- **Fix:** chart 1.0.6+ ships one rule per served CRD path — six of the nine
  `agents.weftplane.io` resources; `agentpolicies`, `agentfleets`, and
  `sandboxruns` are intentionally not webhook-gated (no validator is registered for them, and a rule
  targeting an unserved path would reject every `sandboxrun` write under
  `failurePolicy: Fail`) — and creates the VWC from `helm install`.
  Upgrade; no manual surgery. To confirm:

  ```sh
  kubectl get validatingwebhookconfigurations -o yaml | grep -A2 'resources:'
  ```

### `ImagePullBackOff` from `ghcr.io/weftplane/…`

- **Symptom:** kubelet: `failed to fetch anonymous token … 401 Unauthorized`.
- **Cause:** the image tag does not exist publicly. Charts and images live
  in **different tag spaces** — bare `1.0.11` is the chart tag, the image
  tag is `v1.0.11`. Two special cases: the Console **image** package is
  bare `console` (`ghcr.io/weftplane/console:v1.0.10`), and the Studio image
  tag follows the chart's `appVersion` — Studio is an OCI dependency chart
  1.0.4 (`appVersion: 1.0.4`, `weftplane-studio:v1.0.4`, Core 1.0.10+
  required); there is no vendored Studio chart.
- **Fix:** probe the package anonymously, then pin a tag that exists:

  ```sh
  TOK=$(curl -s "https://ghcr.io/token?scope=repository:weftplane/<package>:pull&service=ghcr.io" | python3 -c 'import sys,json;print(json.load(sys.stdin)["token"])')
  curl -s -H "Authorization: Bearer $TOK" https://ghcr.io/v2/weftplane/<package>/tags/list
  ```

  (A bare `curl https://ghcr.io/v2/...` always 401s — fetch the anonymous
  token first.) Charts and images are public; you should not need
  credentials to pull the released artifacts.

### Helm 4 refuses to adopt a pre-created ServiceAccount

- **Symptom:** `helm install` fails with an ownership/adopt error on a
  ServiceAccount the chart wants to create (e.g. `weftplane-gate`).
- **Cause:** the ServiceAccount already exists (staged by tooling or a
  previous install) and Helm 4 will not adopt it silently.
- **Fix:** `helm upgrade --install --take-ownership`. Adopting does **not**
  clear field-manager ownership on patched fields — see
  [the `.spec.type` conflict](#helm-upgrade-fails-with-a-spectype-field-manager-conflict).

### Upgrade fails: `rendered manifests contain a resource that already exists` for Lens/OCI objects

- **Symptom:** after upgrading the umbrella, Helm reports an ownership
  conflict on `lens-ingest-token`, `weftplane-oci` (Service/Deployment/PVC),
  or an existing resource that a component chart now renders.
- **Cause:** the Lens chart now owns `lens-ingest-token` (`ingestToken.create:
  true`; the secret-bootstrap hook no longer creates it), and the Registry
  chart owns the `weftplane-oci` embedded objects (`registry.embedded.*`).
  Objects created by older umbrella hooks/templates lack Helm ownership
  metadata or conflict on field managers.
- **Fix:** adopt them instead of deleting: add
  `app.kubernetes.io/managed-by: Helm` and
  `meta.helm.sh/release-name`/`meta.helm.sh/release-namespace` labels and
  annotations (or pass `--take-ownership` on Helm 4), then re-run the
  upgrade. Add `--force-conflicts` if only a field manager conflicts.
  `lens-ingest-token` carries `token`, `otlp-bindings`, `query-tokens`,
  `cursor-key`, and (where enabled) `lens-query-token`. When the release name
  and namespace are unchanged, the previous umbrella-rendered `weftplane-oci`
  Service/Deployment/PVC are already owned by the same release, so the
  Registry chart takes them over with no conflict; its PVC now carries
  `helm.sh/resource-policy: keep`. Never delete `lens-ingest-token` (tokens
  rotate) or the `weftplane-oci` PVC (blobs are lost).

### Datastore Service rejected: `spec.ports[0].name: Required value`

- **Symptom:** `kubectl apply` of your own datastore manifests fails on the
  Service.
- **Cause:** multi-port Services require named ports.
- **Fix:** give every port a `name` (e.g. `http`, `tcp-postgres`) and
  re-apply.

### Render-time failures (install/upgrade refuses to render)

| Symptom | Cause |
|---|---|
| Fleet render fails | `replicaCount > 1` without `leaderElection.enabled=true` — and even that combination is unsupported (leader election is not implemented) |
| Agent render fails | `hub.endpoint` missing, or the egress CIDRs missing while `networkPolicy.allowAnyEgress=false` |
| Operator render fails | `watchNamespaces` set without the release namespace; an adapter enabled without digest-pinned images; `workloadCommand` empty |
| Gateway render fails | `gate.clientCertSecret`/`gate.caSecret` missing while `gate.url` is set; `postgres.credentialsSecret` missing while `postgres.host` is set; `leaseKeys.secretName` without `clusterName` |
| Lens render fails | Neither `database.url` nor `database.urlSecret`; structured telemetry missing `otlp.cluster`/`workspaceId` (UUID) or invalid query `scopes`/`class`/`cursorKey` (< 32 chars); query enabled with Console enabled without `console.lens.queryUrl` |
| Core render fails | `database.existingSecret` unset |
| Studio render fails | `studio.enabled=true` without `tls.existingSecret`/`core.url` or without explicit `networkPolicy.databaseCIDR`/`databaseCIDRs` and `probeCIDR`; catch-all database/probe CIDRs without `databaseAllowAny`/`probeAllowAny=true`; executor enabled with `replicaCount != 1` (executor also requires `core.url`, the principal Secret, and `gateway.url`; there is no eval-model setting) |
| Umbrella validation fails — `ingress` | `ingress.enabled=true` without TLS (`tls.secretName`/`certManager.clusterIssuer`) unless `allowPlaintext=true`; without `networkPolicy.allowController=true` plus `controllerNamespace`/`controllerCIDR`; Gateway exposed without `agentTls.secretName` unless `allowPlaintext=true`; catch-all controller CIDR |
| Umbrella validation fails — `istio` | `className=istio` without `ingress.istio.gatewayName`/`gatewayNamespace`; a TLS-terminating backend (Studio, TLS Gateway, TLS Registry) without `ingress.istio.caCertificates` |
| Umbrella validation fails — `console` | Missing `console.console.url`; partial `idp` block; `idp.authorizeUrl` without `core.config.idpIssuer`; `idpCIDR` catch-all without `idpAllowAny=true`; SSO enabled without `idpNamespace`/`idpCIDR`/`idpAllowAny` |
| Umbrella validation fails — `lens` | Structured telemetry missing `otlp.cluster`/`workspaceId` (UUID) or invalid query `scopes`/`class`/`cursorKey` (< 32 chars); query enabled with Console enabled without `console.lens.queryUrl`, or with mismatched `queryTokenSecret`/`queryTokenKey` |
| Umbrella validation fails — network policies | Plain default render fails: Gate `allowEgressCIDRs`/`egressAllowAny` or webhook `apiserverIngressCIDRs`/`apiserverIngressAllowAny` missing; Operator `allowEgressCIDRs`/`allowAnyEgress` or webhook `apiserverIngressCIDRs`/`allowAnyApiserverIngress` missing; Gateway `apiServerCIDR` and `apiserverPodCIDRs` both empty; Fleet `allowEgressCIDRs`/`allowAnyEgress` missing; Core `egress.allowedCIDRs`/`allowedPeers`/`allowAny` all empty. Also: catch-all CIDR without matching `*AllowAny=true` (must be a real boolean, not `"true"`); non-boolean opt-in; `gateway.providerEgress` set without `providerEgressCIDRs`/`providerEgressAllowAny`; `gateway.apiserverPodPorts` non-empty with empty `apiserverPodCIDRs`; Core `ingress.publicCIDRs`/`agentCIDRs` catch-all (no opt-in); malformed CIDR syntax (`1.2.3.4/33`, `2001:db8:::1/64`, `foo/bar`) |
| Umbrella validation fails — registry | `registry.embedded.enabled=true` with any `registry.backend.kind` other than `distribution` |

## 2. Bootstrap tokens and auth

### Bootstrap token is missing or expired

- **Symptom:** the Console pickup or `wftctl login --bootstrap-token`
  rejects the token; `weftplane-core-bootstrap` is absent, or redemption
  returns `invalid`/`expired`.
- **Cause:** the token is single-use and lives for 24 hours; it was already
  redeemed, or the Secret was deleted. Core mints it at first startup, so a
  Core pod that has never booted leaves it absent.
- **Fix:** read it fresh from the Secret (never from logs):

  ```sh
  kubectl -n weftplane-system get secret weftplane-core-bootstrap \
    -o jsonpath='{.data.token}' | base64 -d
  ```

  If it is gone or expired, re-mint through the GitOps path
  (`core.bootstrap.existingSecret` with a `wfp_boot_…` value) and roll
  Core. The umbrella does not re-mint a burned token on its own.

### 401 everywhere on a token you staged yourself

- **Symptom:** every API call 401s; (Core ≥ 1.0.3) the response says the
  token must start with `wfp_boot_`.
- **Cause:** Core **prefix-checks the raw submitted token** before hashing.
  A bare `openssl rand -hex 24` value — however strong — is worthless.
- **Fix:** every bootstrap/admin token you stage must start with
  `wfp_boot_`:

  ```sh
  printf 'wfp_boot_%s' "$(openssl rand -hex 24)" > admin-recovery-token.txt
  chmod 600 admin-recovery-token.txt
  kubectl -n weftplane-system create secret generic weftplane-core-admin-recovery \
    --from-file=token=admin-recovery-token.txt
  rm -f admin-recovery-token.txt
  ```

  Then point the Core chart at it (`core.bootstrap.existingSecret=…`) or
  apply it to the Secret Core already references and roll Core (next
  entry). Tokens minted by Core itself (`weftplane-core-bootstrap`, or the
  token returned by `POST /v1/clusters`) are always prefixed correctly.

### Token works from a file but not from the Secret (or vice versa)

- **Symptom:** the same token authenticates via `wftctl` but 401s from the
  staged Secret.
- **Cause:** a trailing newline. `echo` appends one, and the staged value
  is hashed **raw** (the CLI trims; older Core releases did not).
- **Fix:** write token material with `printf '%s'` (no newline):

  ```sh
  printf '%s' "$TOKEN" > token.txt
  kubectl -n weftplane-system create secret generic <secret> --from-file=token=token.txt
  ```

  Core **1.0.3+** trims whitespace from staged tokens at startup and from
  submitted tokens at the pickup/admin handlers, so a stray newline is
  tolerated there — keep `printf '%s'` anyway; it costs nothing. And after
  changing any Secret **value**, roll the consumer (next entry).

### Changed a Secret value but the pod still uses the old one

- **Symptom:** you updated an `existingSecret` (a DSN, a token, a key) and
  the app still fails auth with the old credential.
- **Cause:** a Secret **value** change does not appear in the Pod spec, and
  `helm upgrade` with an otherwise-unchanged release does **not** restart
  pods. (Setting the value as an env var — `valueFrom` unchanged, secret
  name unchanged — is not a spec change.)
- **Fix:** roll the consumer explicitly:

  ```sh
  kubectl -n weftplane-system rollout restart deploy/weftplane-core
  kubectl -n weftplane-system rollout status  deploy/weftplane-core
  ```

  (By contrast, changing a chart **env var value** — e.g.
  `--set console.pickupDisabled=0` — is a Deployment-spec change and does
  restart.)

### Console has no pickup login

- **Symptom:** the Console login page offers no "Sign in with bootstrap
  token" / session-pickup option.
- **Cause:** pickup is **disabled by default** (`pickupDisabled: "1"`).
  The umbrella no longer carries the insecure overrides; the Console chart
  defaults are secure.
- **Fix:** opt in for dev/local flows with
  `helm upgrade console --set pickupDisabled="0"` (env change — restarts the
  pod), or configure the `idp` block for OIDC login. Confirm with the config
  probe (note the required header):

  ```sh
  kubectl -n weftplane-system run probe --rm -it --image=curlimages/curl --restart=Never -- \
    curl -s -H 'x-weftplane-console: 1' http://weftplane-console/auth/config
  # {"idpEnabled":false,"pickupEnabled":true,"client":"console"}
  ```

### Raw keyring value 401s

- **Symptom:** you read the session credential out of your OS keyring and
  used it as a bearer token; 401.
- **Cause:** `wftctl` stores the session in the OS keyring under the service
  name `wftctl` (not the path you invoked, `./wftctl`), and the stored value
  is **wrapped** (`go-keyring-base64:` prefix) — it is not a bearer token.
  Its access JWT is also short-lived (~15 min) regardless.
- **Fix:** do not extract or reuse keyring values. `wftctl` refreshes them
  transparently via `POST /v1/auth/sessions/refresh` (rotating refresh
  token, old one valid in a grace window). Confirm the session with
  `wftctl whoami`, or mint a proper API token
  ([Configuration §1.1](configuration.md#11-service-accounts-and-tokens)).

### `422 {"subject.type": "unknown subject type"}` on role binding

- **Symptom:** `POST /v1/workspaces/<ws>/role_bindings` rejects the bind.
- **Cause:** `subject.type` must be one of `user`, `group`, or
  `service_account` (not `sa`), and `subject.id` must be the subject's
  **UUID**, not its name.
- **Fix:** `{"scope":"workspace","role":{"name":"…"},"subject":{"type":"service_account","id":"<uuid>"}}`.

### Service account cannot hold admin/approver

- **Symptom:** binding an SA to `admin` or `approver` is rejected.
- **Cause:** platform policy — those roles are human-only.
- **Fix:** grant the SA `publisher` (workspace scope). SA `whoami` returns
  200 with the SA's own bindings (authn-only since Core 1.0.7), and
  workspace-scoped calls (e.g. the projects list) return 200; the rejected
  `admin`/`approver` binding is the signal that the human-only policy is
  working.

### OIDC routes return 503 `oidc-unconfigured`

- **Symptom:** `wftctl login` (device flow) and ID-token exchange fail with
  503.
- **Cause:** no `core.config.idpIssuer` on Core.
- **Fix:** set the issuer, or keep using bootstrap/API-token auth — both
  work without OIDC by design.

### CLI device login fails with `Missing parameter: code_challenge_method`

- **Symptom:** `wftctl login` against a Keycloak client returns HTTP 400
  from the device authorization endpoint with that message.
- **Cause:** the client sets `pkce.code.challenge.method = S256`, but the
  CLI is 1.0.6 or earlier and does not send PKCE.
- **Fix:** upgrade `wftctl` to 1.0.7+, or leave PKCE unset on the client.
  Keycloak 26 with PKCE enforced is the common case; the Console already
  sends PKCE.

### Console returns 502 `idp-exchange-failed` with an in-cluster Keycloak

- **Symptom:** the browser reaches Keycloak and signs in, but the callback
  fails with 502, or Core rejects the ID token while Keycloak itself works.
- **Cause:** Core and the Console BFF cannot reach the issuer hostname.
  With `hostname.strict`, Keycloak advertises its configured hostname; if
  that name resolves only on the workstation, in-cluster fetches fail. A
  Keycloak install's own ingress NetworkPolicy may also block
  `weftplane-system`.
- **Fix:** make the issuer hostname resolve in-cluster (split-horizon DNS
  or a host alias), set `console.networkPolicy.idpNamespace`/`idpPort`, and
  allow `weftplane-system` on the Keycloak service port in Keycloak's
  ingress NetworkPolicy.

### Keycloak rejects a username that exists

- **Symptom:** sign-in says "Invalid username or password" although the
  user exists.
- **Cause:** the realm has **Email as username** enabled, so the stored
  username is the user's email address.
- **Fix:** sign in with the email address, or create users before enabling
  that policy.

## 3. Admission and policy

### Every admission decision denies

- **Symptom:** Gate denies everything, with the deny reason naming the
  record input.
- **Cause:** `registry.url` unset — fail-closed by design. (The umbrella
  wires `registry.url: http://weftplane-registry:8080`; this bites
  per-component installs or a deliberate override.)
- **Fix:** point it at the Registry (in-cluster:
  `http://weftplane-registry:8080`).

### Gate refuses eval/audit/approvals on 9443

- **Symptom:** only the cert-less webhook and `/healthz` answer.
- **Cause:** the serving Secret has no client-CA key (`tls.clientCAKey`
  unset) — the identity-bearing surfaces refuse to serve, loudly logged at
  boot.
- **Fix:** put the client-CA bundle in the serving Secret and set
  `tls.clientCAKey=ca.crt`. The umbrella hook creates
  `gate-serving-tls` with `ca.crt`; a hand-staged Secret must match.

### Every run denies `policy-unavailable`, and the Gateway log is silent

- **Symptom:** all runs 429 with `policy-unavailable`; no error anywhere
  in the Gateway log; boot looked clean.
- **Cause:** a **schemeless** internal URL — `gate.url: host:9443` parses
  with the hostname as the *scheme* and an empty host. The client builds
  fine, then every fetch dies client-side ("unsupported protocol scheme")
  without logging.
- **Fix:** always write the scheme — `https://weftplane-gate:9443`. This
  applies to every internal URL the Gateway dials. The umbrella's defaults
  are already fully qualified; check overrides.

### A `require-approval` resource parks forever

- **Symptom:** the CR sits unrendered; no `PolicyCompliant` condition ever
  appears.
- **Cause:** Gate's condition writer is disabled
  (`conditionWriter.enabled=false`) — writer-off plus a require-approval
  verdict parks by design. Alternatively, the writer is enabled but the
  resource's namespace is not in `conditionWriter.namespaces` (the umbrella
  default is `[]`).
- **Fix:** leave the condition writer enabled (default), add the agent
  namespace to `conditionWriter.namespaces`, and grant the approval via
  Gate's approvals API (or the Console's approvals inbox). For namespaces
  no static list can name (per-run `wp-sbx-*`), set
  `conditionWriter.clusterScoped: true`.

### A release parks `waiting for a policy gate decision (PolicyCompliant absent)`

- **Symptom:** the AgentRelease sits at `type: Ready, status: "False",
  reason: PolicyBlocked`. It **does** exist — `kubectl -n <ns> get
  agentrelease <name> -o yaml` shows it in its namespace. It will not
  show in `wftctl get agents`, which lists releases in **project
  namespaces only**, so a release in a non-project namespace such as
  `wp-demo` won't appear there. This is a checklist, not a hang — the
  release is waiting for Gate, and Gate needs several things.
- **Cause (any one of):**
  1. **The gate chart predates 1.0.3 and ships no
     ValidatingWebhookConfiguration.** Nothing routes the write to Gate,
     so Gate never evaluates and `PolicyCompliant` is never stamped.
     Check `kubectl get validatingwebhookconfigurations
     weftplane-gate-policy.weftplane.io` — absent means upgrade the gate
     chart to 1.0.7.
  2. Gate's condition-writer has **no binding**. The umbrella default
     (`conditionWriter.clusterScoped=false`, `namespaces=[]`) renders
     the ClusterRole but binds it nowhere, so Gate can never stamp until
     you list the agent namespace(s).
  3. Core→Gate advisory eval does **not** stamp anything — the stamp
     comes from Gate's condition writer driven by admission. If Core is
     crash-looping on missing `CORE_GATE_*` material
     (`validateGateChannel` hard-errors at startup: `gate TLS material is
     required in-cluster`), that is a health problem to fix, but it is
     not the stamp path. If the material is present but mismatched,
     Gate's log shows `TLS handshake error … bad certificate` instead.
  4. The artifact cannot be verified: the digest does not exist in the
     OCI backend Gate pulls from (`roots.ociBackend`), or the signature
     does not verify against `roots.keyringFile`. Signature rules deny
     unevaluated — a placeholder digest parks forever.
- **Fix:** check in order:
  - **Policy webhook:** `kubectl get validatingwebhookconfigurations
    weftplane-gate-policy.weftplane.io -o yaml` — present, with
    `failurePolicy: Fail` and a non-empty `clientConfig.caBundle`
    (`kubectl get … -o jsonpath='{.webhooks[0].clientConfig.caBundle}' |
    wc -c` > 0). Absent => gate chart <= 1.0.2; upgrade to 1.0.7 (1.0.3
    first ships the VWC; 1.0.4 adds `sideEffects: NoneOnDryRun`).
  - **Core enforcement-presence probe:** it **always** lists the
    ValidatingWebhookConfigurations and requires one with
    `failurePolicy: Fail` covering `agentreleases` CREATE/UPDATE; only
    the reachability leg varies. With `CORE_GATE_URL` set (the documented
    install) the probe does an HTTPS `GET <gate>:9443/healthz`, verified
    against `CORE_GATE_CA` when set (Core >= 1.0.5 accepts a PEM body or
    a mounted path; 1.0.4 a PEM body only). With `CORE_GATE_CA` empty or
    unparsable the probe keeps the system-root client, so verification
    fails (fail-closed, never skipped). Core <= 1.0.3 verifies the
    platform-CA-signed cert against system roots and reports absent —
    diagnostic evidence: `curl` fails TLS verification (rc=60) while
    `curl -k` → 200; `-k` is **diagnostic only**, never a fix. With
    `CORE_GATE_URL` empty the reachability leg is a TCP dial to the VWC's
    Service endpoint. While it fails, Core's own AgentRelease-creating
    API refuses with 503 `policy-enforcement-absent` (unless the **Core**
    chart sets `config.policyEnforced: "false"` — `POLICY_ENFORCED`; set
    it as a **string** — values file `policyEnforced: "false"` or
    `--set-string config.policyEnforced=false`; a bare
    `--set config.policyEnforced=false` renders no env var and silently
    no-ops — the Operator's `policy.source: none` does not change Core's
    refusal);
    `core_policy_admission_present` is 1 only while the probe passes
    (checked at startup and every 5 minutes — restart the Core pod or
    wait after an upgrade). On a fresh install check the metric and the
    VWC presence above.
  - **Binding:** `kubectl get clusterrolebinding | grep condition-writer`
    — absent means Gate has no namespace binding; add the agent namespace
    to `gate.conditionWriter.namespaces` (or
    `conditionWriter.clusterScoped=true`) and `helm upgrade`.
  - **Gate logs:** `kubectl -n weftplane-system logs deploy/weftplane-gate |
    grep -iE 'admission|eval|stamp|tls'` — admission/evaluation activity,
    no handshake errors.
  - **Core→Gate mTLS (health):** the `core-spoke-clients` Secret carries
    `CORE_GATE_CLIENT_CERT`/`CORE_GATE_CLIENT_KEY`/`CORE_GATE_CA` and
    Core was rolled after staging (a Secret value change is not a
    pod-spec change); check `kubectl -n weftplane-system logs
    deploy/weftplane-core` for the startup error. This fixes Core's
    health, not the stamp path.
  - **Audit write (<= 1.0.2):** a no-rules allow may be denied with
    `audit write failed; denying fail-closed (S2.7)` because nil
    rule/policy IDs hit `NOT NULL text[]` columns; fixed in 1.0.3
    (canonicalized to empty slices, hash-neutral).
  - **Artifact:** the digest exists in the backend (`crane manifest -i
    <backend-host>/<repository>@<digest>` — crane is an optional
    diagnostic; `-i` because the local backend is plain HTTP; the host
    carries no scheme) and the signature verifies (`cosign verify --key
    cosign.pub --allow-insecure-registry <ref>@<digest>`).
  - **Publish record (Core 1.0.11):** if the release is `PolicyBlocked`,
    check whether its digest has a Registry publish record. Publish through
    Core's publish orchestration or the aligned Studio/`wftctl` publish
    flow; without a publish record the release is denied by the baseline
    by design, not because of a misconfiguration. See
    [Administration §7.6](administration.md#76-artifact-publishing).

### A create/update is denied by the Gate webhook

- **Symptom:** the API write fails: `admission webhook
  "policy.weftplane.io" denied the request: policy-pending: denied by
  baseline: …`.
- **Cause:** this is fail-closed by design. The message names the
  failing baseline rule(s) — commonly `gate.baseline.identity-mapped`
  (unmapped Kubernetes principal; see the entry below) or
  `gate.baseline.default-deny` (no matching policy; see the entry
  below). Artifact-bearing releases whose digest has no Registry publish
  record are denied by the baseline by design
  ([Administration §7.6](administration.md#76-artifact-publishing)). A fresh install
  with `registry.url` unset denies every artifact-bearing write
  (pinless-inline definitions are exempt from the digest/publish baseline
  but still need an allow pack). A Gate outage with `failurePolicy: Fail`
  denies matched writes — a call that cannot be delivered (no endpoint,
  TLS failure) is a deny, not a pass.
- **Fix:** read the rule name in the message. For `identity-mapped` or
  `default-deny`, see the dedicated entries below; for a missing publish
  record, publish through Core's publish orchestration or the aligned
  Studio/`wftctl` flow (or use a pinless-inline definition); for an unset
  `registry.url`, point it at the Registry. If Gate
  is down, restore it. If you wire admission out-of-band deliberately,
  install the gate chart with `webhook.enabled=false`. While Core's
  enforcement-presence probe fails, Core's own AgentRelease-creating API
  refuses with 503 `policy-enforcement-absent` (unless the **Core** chart
  sets `config.policyEnforced: "false"` — a string; a bare
  `--set config.policyEnforced=false` silently no-ops — the Operator's
  `policy.source: none` does not change it) — check
  `core_policy_admission_present` and the VWC presence.

### Admission denied `gate.baseline.identity-mapped`

- **Symptom:** every write from kubectl or CI is rejected:
  `admission webhook "policy.weftplane.io" denied the request: denied by
  baseline: gate.baseline.identity-mapped (admission identity
  "system:admin" not resolved via the Core mapping)`.
- **Cause:** Gate resolves the admission identity through Core
  (`ResolveIdentity` → `iam.k8s_identity_mappings`), and this Kubernetes
  principal has no mapping.
- **Fix:** map the principal to an active Core **user** from the CLI:

  ```sh
  K8S_PRINCIPAL=$(kubectl auth whoami -o jsonpath='{.status.userInfo.username}')
  wftctl cluster map-identity --cluster <cluster-name> \
    --principal "$K8S_PRINCIPAL" --user-id <user-uuid>
  ```

  Mappings map Kubernetes principals to Core **users**, not to platform
  roles. `--user-id` takes the Core user **UUID** from `wftctl whoami` →
  `principal.id` (not a username; `--user` is an alias). It must name an
  active Core user (an `iam.users` row — the FK references `iam.users`, so
  Core service-account ids are not valid values). The same mappings are
  available over REST (`GET`/`POST`/`DELETE`
  `/v1/clusters/{name}/identity_mappings`). Any Kubernetes
  principal string (`system:admin`, `system:serviceaccount:<ns>:<name>`) can
  be mapped; use the principal named in the denial message (`system:admin`
  on RKE2, `kubernetes-admin` on kubeadm, `kind-kind` on kind). A row with
  `principal_id` NULL is an explicit deny (deny-wins across all clusters).

  **Manual fallback (no CLI).** Insert the row directly in Postgres:

  ```sh
  kubectl -n weftplane-system exec statefulset/weftplane-postgres -- \
    psql -U postgres -d weftplane -c "insert into iam.k8s_identity_mappings (cluster_name,k8s_principal,principal_id,created_by) values ('<cluster-name>','<k8s-principal>','<user-uuid>','<user-uuid>') on conflict (cluster_name,k8s_principal) do update set principal_id=excluded.principal_id;"
  ```

  The target above is the embedded datastore; adjust it if yours differs
  (for example an external managed Postgres reached with your own client).
  `psql -U postgres` is a superuser connection — the owning app role
  (`wp_core`) can also insert; this direct DB write bypasses Core's audit
  trail. Do not map broad principals (`system:admin`) unless intended —
  anyone who can assume the principal inherits that user's platform RBAC;
  prefer a dedicated service account. Quote substituted values (or use
  `psql -v` variables); the `on conflict … do update` **reassigns** an
  existing mapping silently, so `select` first if unsure.
  The admission wire contract carries no cluster name, so mapping the
  same principal to distinct users across clusters is ambiguous and
  fails closed — use distinct principal strings per cluster if needed.

### Admission denied `gate.baseline.default-deny`

- **Symptom:** a matched CREATE/UPDATE is rejected with
  `denied by policy: gate.baseline.default-deny (no matching policy for
  this action)` — including a pinless-inline `AgentDefinition`.
- **Cause:** no policy pack is loaded, or no rule matches the request.
  The documented install is baseline-only; pinless-inline definitions
  are exempt from the digest/publish baseline only, not from
  default-deny.
- **Fix:** load an allow pack (ConfigMap + Deployment patch + restart;
  [Configuration §4.1](configuration.md#41-policy-packs)). Gate logs
  `policy packs loaded … packs=1`; packs load at startup. The
  out-of-band mount is lost when a chart upgrade replaces the pod
  template — re-apply it.

### `core_policy_admission_present` is 0 / AgentRelease API returns 503 `policy-enforcement-absent`

- **Symptom:** the ops metric `core_policy_admission_present` is 0, and
  Core's own AgentRelease-creating API refuses with 503
  `policy-enforcement-absent` (unless the **Core** chart sets
  `config.policyEnforced: "false"` — a string; a bare
  `--set config.policyEnforced=false` silently no-ops — the Operator's
  `policy.source: none` does not change it).
- **Cause:** Core's §7.9 probe fails. It **always** needs a
  `failurePolicy: Fail` VWC covering `agentreleases` CREATE/UPDATE; the
  reachability leg varies. With `CORE_GATE_URL` set (the documented
  install) the probe does an HTTPS `GET <gate>:9443/healthz`, verified
  against `CORE_GATE_CA` when set — Core >= 1.0.5 accepts a PEM body or a
  mounted path, 1.0.4 a PEM body only; with `CORE_GATE_CA` empty or
  unparsable the system-root client fails verification (fail-closed,
  never skipped). Core <= 1.0.3 verifies the platform-CA-signed Gate
  cert against system roots and reports absent (`curl` rc=60 while
  `curl -k` → 200 is diagnostic evidence only). With `CORE_GATE_URL`
  empty the reachability leg is a TCP dial to the Service endpoint.
- **Fix:** the umbrella ships Core **1.0.11** and stages
  `CORE_GATE_CA` in `core-spoke-clients` via the secret-bootstrap hook;
  verify the Secret carries `CORE_GATE_CA` and that Core was rolled after
  any manual change (a Secret change needs a Core pod restart), and check
  the VWC in both modes. On a hand-staged install, upgrade Core to
  **1.0.11** (chart and image; 1.0.4 fixes the PEM-body trust but not the
  mounted-path shape). The probe runs at startup and every 5 minutes —
  restart the Core pod or wait after the upgrade.

### Core logs it rejects Gate's serving cert (`policyEnforced=false`)

- **Symptom:** Core marks policy enforcement degraded.
- **Cause:** the Gate→Core client leaf is not signed by the client-CA
  bundle in Core's TLS secret, or its SAN/CN does not match the pinned
  identity (`sa/gate`).
- **Fix:** the umbrella hook creates a matching set — if you overrode
  `bootstrap.secretBootstrap.platformCASecret` or hand-staged the
  material, re-mint the leaf against the right CA and subject. The
  easiest recovery is to delete the mismatched leaf Secret and
  `helm upgrade` so the hook re-creates it against the existing platform
  CA, then roll Core and Gate.

## 4. Networking and exposure

### Ingress returns 404

- **Symptom:** `curl https://console.<domain>/` returns the ingress
  controller's default 404 page.
- **Cause:** exposure is **off by default** (`ingress.enabled=false`) — no
  Ingress objects are rendered and clusters resolve nothing. When enabled,
  the Host header may not match a rule, or no controller may be serving the
  class. The umbrella creates one Ingress per enabled public component under
  `ingress.domain` (default `weftplane.local`): `console.`, `core.`,
  `gateway.`, and `studio.` when enabled. With `ingress.className=istio` it
  renders VirtualService + DestinationRule instead (no Ingress objects).
  The registry route is off by default (the Registry API is unauthenticated);
  enable it with `ingress.services.registry.enabled=true`. The chart defaults
  `ingress.className` to `nginx`.
- **Fix:** confirm `ingress.enabled=true` (and TLS/controller/NP validation
  passed), then check the rendered rules and the class:

  ```sh
  kubectl -n weftplane-system get ingress
  kubectl -n weftplane-system describe ingress <name>
  kubectl -n weftplane-system get virtualservice,destinationrule   # className=istio
  kubectl get ingressclass -o wide   # CLASS column
  ```

  If the Ingress `CLASS` column shows `<none>` and `ingress.className` is
  `""`, the controller must claim class-less Ingresses through its default
  IngressClass. ingress-nginx installed from the plain manifests does not
  annotate `nginx` with
  `ingressclass.kubernetes.io/is-default-class: "true"`, and logs
  `Ignoring ingress … does not contain a valid IngressClass` — every host
  404s. Either set `ingress.className` to the controller's class (e.g.
  `nginx`, `alb`, `istio`) or mark the class default:

  ```sh
  kubectl annotate ingressclass nginx \
    ingressclass.kubernetes.io/is-default-class=true
  ```

  Confirm DNS/`/etc/hosts` points the host at the controller. Override a
  host with `ingress.hosts.<component>`. For istio, confirm the Gateway
  named by `ingress.istio.gatewayName` in `ingress.istio.gatewayNamespace`
  exists and is selected by the ingressgateway.

### Ingress returns 502/504

- **Symptom:** the Ingress answers 502 Bad Gateway or 504 Gateway Timeout
  for a component that is healthy in-cluster.
- **Cause (any one of):**
  1. The controller cannot reach the Service — a NetworkPolicy drop.
     The Gateway (`:8443`) and Studio (`:9447`) charts admit only
     in-cluster namespace peers; an ingress controller in another
     namespace, or a cloud load balancer whose traffic originates outside
     every namespace selector, is dropped. Because policies are additive,
     the umbrella only admits controller traffic when
     `ingress.networkPolicy.allowController=true` **and** an explicit
     `ingress.networkPolicy.controllerNamespace` and/or
     `ingress.networkPolicy.controllerCIDR` is set; both are fail-closed
     defaults (render fails if enabled without them, and catch-all CIDRs are
     rejected).
  2. The backend port/protocol is wrong (Studio serves HTTPS on 9447 —
     see the next entry).
  3. A long-running gateway request exceeds the controller timeout (the
     nginx/alb presets set long gateway timeouts; an unrecognized class
     gets no preset).
  4. With `ingress.className=istio`, a missing/mismatched
     `ingress.istio.caCertificates` CA path causes TLS `SIMPLE` verification
     to fail against TLS-terminating backends.
- **Fix:** confirm the component is Ready, its Service has endpoints, and
  the rendered controller-access policy admits the ingress namespace/CIDR
  (check `kubectl -n weftplane-system get networkpolicy`). Set
  `allowController=true` with `controllerNamespace` (preferred) and/or a
  specific `controllerCIDR`. For an unrecognized ingress class, add the
  needed timeout/body-size annotations under `ingress.annotations` /
  `ingress.services.<component>.annotations`.

### Studio, Registry, or TLS-enabled Gateway returns 502 through the Ingress — HTTPS backend

- **Symptom:** the Studio, Registry, or a TLS-enabled Gateway Ingress 502s
  while the pod is healthy; the controller log shows it tried plain HTTP to
  port 9447, 8080, or 8443.
- **Cause:** Studio serves **HTTPS on 9447**, the Registry backend serves
  HTTPS when `registry.tls.secretRef` is set, and Gateway serves **HTTPS on
  8443** when `gateway.agentTls.secretName` is set; the chart does not
  hardcode a controller. With nginx/ALB the preset sets
  `backend-protocol: HTTPS` (nginx keeps `proxy-body-size: "0"` for Registry);
  with **istio** the umbrella renders a DestinationRule (`trafficPolicy` `tls`
  mode `SIMPLE`, SNI, `caCertificates` from `ingress.istio.caCertificates`)
  per TLS backend; with an unidentifiable cluster-default class, set the
  backend-protocol annotation yourself.
- **Fix:** use `ingress.className: nginx` or `alb` (presets applied), or
  add the annotation under `ingress.services.studio.annotations`,
  `ingress.services.registry.annotations`, or
  `ingress.services.gateway.annotations` (e.g.
  `nginx.ingress.kubernetes.io/backend-protocol: HTTPS`). For istio, confirm
  `ingress.istio.caCertificates` points at the CA file inside the
  ingressgateway pod. Do not switch Studio to plain HTTP — the process
  refuses to serve without TLS in-cluster — and keep `agentTls` enabled when
  the Gateway agent listener must serve HTTPS.

### `helm upgrade` fails with a `.spec.type` field-manager conflict

- **Symptom:** upgrading a component fails: field `.spec.type` is owned by
  another manager (your earlier `kubectl patch service …`); even
  `--take-ownership` does not clear it.
- **Cause:** `kubectl patch svc … -p '{"spec":{"type":"NodePort"}}'`
  claims the field under its own field manager; Helm then cannot apply its
  version. Exposure is off by default, so use chart exposure values or a
  Helm-unmanaged Service instead of patching — a manual patch from an
  earlier posture still poisons the object.
- **Fix:** delete the conflicted Service and re-run the upgrade — Helm
  recreates it with clean field ownership (`kubectl -n <ns> delete svc
  <name> --wait=false`; confirm it is gone before re-running — a pinned
  NodePort can take a few seconds to release, and a too-fast upgrade
  fails with `provided port is already allocated`, so wait and retry).
  Patching the field back first does **not** clear the co-ownership (Helm
  refuses a co-owned field even when the values match), and neither does
  `--take-ownership`. Expose through the Ingress, or through chart values
  — `service.type`/`service.nodePort` exist on the Core, Console
  (≥ 1.0.5), and Studio (≥ 1.0.1) charts — or front the release with a
  **dedicated, Helm-unmanaged** Service (a separate manifest/field
  manager). Never `kubectl patch` a chart-owned Service. If a failed
  `helm upgrade` left byproducts in the `default` namespace (a Helm 4
  retry has been observed creating the release's Service, Deployment, and
  NetworkPolicy there), delete exactly those —
  `kubectl -n default get deploy,svc,netpol -o name | grep <release-name>`
  — and nothing else in `default`.

### Console renders blank/broken over plain HTTP

- **Symptom:** the Console SPA fails to load assets when served over
  plain HTTP (non-TLS ingress); browser console shows requests upgraded
  to `https://` and failing.
- **Cause:** the Console sends `upgrade-insecure-requests` in its CSP by
  default — correct for TLS, fatal for plain HTTP. The umbrella keeps the
  secure defaults (`cookieSecure: "1"`, `csp.upgradeInsecureRequests: true`,
  `pickupDisabled: "1"`) and no longer carries insecure override values.
- **Fix:** serve TLS (`ingress.tls`/cert-manager or Istio). For a dev-only
  plaintext exposure, opt in explicitly with `ingress.allowPlaintext=true`
  and set `console.cookieSecure="0"` and
  `console.csp.upgradeInsecureRequests=false` (strings where shown);
  restore the secure defaults before production.

### Operator leader election / Fleet watches stall on DNAT CNIs

- **Symptom:** on clusters whose CNI rewrites service IPs (post-DNAT —
  e.g. the apiserver Service DNATs to `nodeIP:6443`), controllers'
  leader-election and watch calls hang: NetworkPolicies match **post-DNAT**
  destinations, so a `443` rule never matches.
- **Fix:** allow the apiserver **pod port** (6443 on such CNIs) with explicit
  destinations; umbrella defaults are empty/fail-closed:
  - Gate, Operator, Fleet, and Gateway support
    `networkPolicy.apiserverPodPorts: [6443]` (Gate 1.0.7; Operator/Fleet
    1.0.5+; Gateway renders the rule when `leaseKeys.secretName` is set and
    pins destinations with `networkPolicy.apiserverPodCIDRs`). The umbrella
    sets all `apiserverPodPorts` to `[]` and CIDR lists to `[]`; set the
    ports together with the cluster's explicit node/pod CIDRs
    (`gateway.networkPolicy.apiserverPodCIDRs`,
    `gate.networkPolicy.allowEgressCIDRs`/`apiserverPodPorts`,
    `operator.networkPolicy.allowEgressCIDRs`/`apiserverPodPorts`,
    `fleet.networkPolicy.allowEgressCIDRs`/`apiserverPodPorts`). The Gateway
    chart and umbrella fail render if `apiserverPodPorts` is non-empty with
    empty CIDRs; catch-all CIDRs are rejected.
  - Agent: `--set networkPolicy.apiserverPort=6443` (or let `autoDetect`
    derive 6443 from node InternalIP CIDRs; explicit CIDRs default to 443).
  - Gate/Operator/Fleet rules use `allowEgressCIDRs` (catch-all `/0` entries
    require the matching `*AllowAny` boolean opt-in) for post-DNAT
    destinations; Gateway's rule allows only its `apiserverPodCIDRs` (catch-all
    requires `gateway.networkPolicy.apiserverAllowAny=true`). Manual additive
    egress policies from older installs can be reviewed and removed once chart
    values cover the same CIDRs.

### Istio VirtualService/DestinationRule not created, or 503/502 from the gateway

- **Symptom:** `ingress.enabled=true` with `ingress.className=istio` renders
  no VirtualService/DestinationRule, or requests 503/502.
- **Cause:** the umbrella renders VirtualService + DestinationRule (no
  Ingress) only when `ingress.className=istio` and validation passes. The
  Gateway named by `ingress.istio.gatewayName` in `gatewayNamespace` must
  exist; `ingress.istio.caCertificates` must point at a CA file inside the
  ingressgateway pod for any TLS-terminating backend (Studio, Gateway with
  `agentTls`, Registry with TLS). DestinationRules use TLS `SIMPLE` with SNI
  and `caCertificates` (never `insecureSkipVerify`); `attempts: 0` retries
  are used for Core, Gateway, and Studio. Additive NetworkPolicy still
  requires `ingress.networkPolicy.allowController=true` plus a source.
- **Fix:** render and inspect the objects with
  `helm template … -f values.yaml | kubectl apply --dry-run=server -f -` (or
  `kubectl -n weftplane-system get virtualservice,destinationrule`), verify
  the Istio Gateway exists and its hosts match `ingress.hosts.*`/domain, and
  confirm `caCertificates` is mounted in the ingressgateway. Do not disable
  TLS verification; fix the CA path or mount the CA.

### Embedded datastore unreachable after upgrading (default-deny NetworkPolicy)

- **Symptom:** Postgres (5432) or `weftplane-oci` (5000) connections time
  out, kubelet probes fail, or tenant pullers in another namespace cannot
  reach the registry after upgrading.
- **Cause:** the umbrella now renders default-deny datastore
  NetworkPolicies: only consuming components in the release namespace, DNS,
  and configured probe sources are admitted. Because NetworkPolicies are
  additive, sources outside the release namespace (kubelet nodes, tenant
  namespaces) are dropped unless admitted explicitly.
- **Fix:** check `kubectl -n weftplane-system get networkpolicy -o yaml`,
  confirm pod labels/namespace selectors match your components, and add an
  additive NetworkPolicy admitting kubelet/control-plane probe CIDRs and any
  cross-namespace puller sources. Set explicit probe CIDRs rather than
  catch-all (`0.0.0.0/0`) where the chart validates them. Note the Operator
  chart's metrics/probe ingress rule is intentionally open to any source
  (kubelet probes/scrapes), and the Registry chart's own NetworkPolicy default
  egress allows DNS, Postgres, embedded OCI, and external TCP/443 — narrow
  `registry.networkPolicy.egress` in production.

### Agent cannot reach the hub

- **Symptom:** the Agent never connects; the hub endpoint is correct as a
  host but dead.
- **Cause:** the hub is **Core's 9443 listener** (not Fleet, not Core's
  8081). From another cluster it must be reachable as TLS-passthrough
  ingress; the Agent verifies Core's serving cert against the
  `weftplane-platform-ca` ConfigMap — the CA that **signed Core's serving
  cert**, not the agent's own CA.
- **Fix:** point `hub.endpoint` at `core-host:9443` through TLS
  passthrough and distribute the Core-serving-CA bundle as
  `weftplane-platform-ca` (key `ca.crt`) in the agent's namespace. The
  umbrella's `weftplane-platform-ca` Secret holds that `ca.crt`.

## 5. Agent and workload clusters

### Agent fails at install or crash-loops: `cluster_mismatch`

- **Symptom:** on agent chart 1.0.3+ the Helm install/upgrade fails the
  render; on 1.0.2 the Agent pod restarts continuously and logs name
  `cluster_mismatch` (or the name is empty).
- **Cause:** `cluster.name` unset or different from the name the bootstrap
  token was minted for. The chart comment describing a fallback read from
  the bootstrap Secret describes an **unimplemented** fallback.
- **Fix:** set `cluster.name` to the registered name —
  `wftctl agent install --cluster <cluster-name>` derives it; for an explicit
  chart install use `--set cluster.name=<registered-name>`, byte-identical
  to the `wftctl cluster register --name` value.

### Agent server-side-apply fails `Forbidden` into a namespace

- **Symptom:** deliveries into a namespace fail with Forbidden; the agent
  is otherwise healthy.
- **Cause:** the namespace is not covered by `rolebindingNamespaces`. Agent
  chart 1.0.3 auto-detects namespaces with the `wp-` prefix; a namespace
  that does not match needs an explicit entry.
- **Fix:** `wftctl agent install --cluster <cluster-name> --namespace <ns>
  --rolebinding-namespaces <ns-a>,<ns-b>` (or
  `helm upgrade agent --set rolebindingNamespaces={ns-a,ns-b}`).
  The agent's own release namespace is always covered — **do not list it**
  (older charts rendered a second same-named RoleBinding there with a
  different `roleRef`, which server-side-apply rejects over the immutable
  field).

### Agent refuses to boot TLS

- **Symptom:** the Agent exits at boot before connecting.
- **Cause:** the `hub.ca.configMapRef` ConfigMap (default
  `weftplane-platform-ca`, key `ca.crt`) is missing in the agent's
  namespace.
- **Fix:** distribute the hub CA bundle (Core's serving CA) as that
  ConfigMap before install.

### Agent credential lost → cannot re-register

- **Symptom:** the Agent PVC was deleted; re-running with the old
  bootstrap token fails.
- **Cause:** the bootstrap token is **single-use** and burned at first
  registration; the issued credential lives only on the PVC.
- **Fix:** rotate the token and restage it in one step with
  `wftctl cluster rotate-token <cluster-name> --namespace <ns>` (it never
  prints the token), then restart the Agent pod
  (`kubectl -n <ns> rollout restart deploy/weftplane-agent`) so it
  re-registers. If the cluster record itself is unusable,
  `wftctl cluster delete <cluster-name>` (it revokes the agent certificate
  and all bootstrap tokens), then
  `wftctl cluster register --name <cluster-name> --namespace <ns>` again
  (see [Administration §6.3](administration.md#63-register-a-workload-cluster)).
  Give the credential PVC a StorageClass with a dynamic provisioner so this
  cannot recur on reschedule.

### `refreshed CA failed … falling back to pinned bundle` (Agent WARN)

- **Symptom:** the Agent logs this warning periodically.
- **Cause:** designed behavior — the agent's client CA intentionally does
  not trust the CA-rotation endpoint, so it falls back to the pinned
  bundle.
- **Fix:** none; no action.

### `signer key file missing` at Agent boot

- **Symptom:** the Agent exits at boot.
- **Cause:** `signerKeys.secretName` is set but the Secret does not carry
  every key in `signerKeys.keys` (`cosign.pub`, `cosign.next.pub`) —
  fail-closed.
- **Fix:** stage both keys before install/upgrade, or unset
  `signerKeys.secretName` for observe mode (signature-bearing deliveries
  warn and pass).

## 6. Data, storage, and API behavior

### Registry catalog empty / lookups fail after a fresh database

- **Symptom:** the Registry serves but the catalog misbehaves.
- **Cause:** the schema migrations were never applied — the Registry does
  not self-apply them. The umbrella's DB-bootstrap hook applies
  `001_registry_schema.sql` and `002_idempotency.sql` as `wp_registry`, so
  this affects installs with `bootstrap.databaseBootstrap.enabled=false`.
- **Fix:** with the umbrella, keep the DB-bootstrap hook enabled (default)
  and check its log. On a hooks-disabled install, apply
  `migrations/001_registry_schema.sql` and `002_idempotency.sql` from the
  weftplane-registry repo as `wp_registry` before first use.

### External managed Postgres: TLS DSN mismatch

- **Symptom:** components fail to connect to a managed Postgres with
  `no pg_hba.conf entry … no encryption` or an SSL-required error, even
  though the admin bootstrap succeeded.
- **Cause:** the DB-bootstrap hook writes external per-component DSNs with
  `externalDatabase.sslmode` (default `require`, which encrypts but does not
  verify the server certificate). A managed instance that requires
  `verify-full` (certificate-chain verification) — or that the hook was
  pointed at with the wrong mode — rejects them.
- **Fix:** set `externalDatabase.sslmode` to `require` when the instance
  encrypts without certificate verification (use `disable` only for a
  plaintext database). For `verify-full`, pre-create the DSN Secrets
  **before** install with a `postgres://` DSN and the CA mounted in the
  client configuration — the hook writes no `sslrootcert`. The hook creates
  only absent Secrets and reuses the passwords it finds; pre-created
  passwords must be URL-safe because the hook does not percent-decode them.
  Also point `gateway.postgres.host` at the managed host — otherwise the
  Gateway tries the non-existent embedded `weftplane-postgres`. See
  [the datastore appendix](appendix-datastore.md).

### OCI backend auth fails with 401 despite correct-looking credentials

- **Symptom:** the Registry can't authenticate to a self-hosted
  `distribution` backend.
- **Cause:** the `registry:2` image ships no `htpasswd` binary, and
  `apr1`-hashed entries silently fail auth.
- **Fix:** use **bcrypt** entries generated elsewhere (Postgres
  `pgcrypto`: `SELECT 'user:' || crypt('<password>', gen_salt('bf', 12));`),
  and mirror the same credentials into `backend.existingSecret` (keys
  `backend-username`, `backend-password`).

### `GET /v1/clusters` returns 404/405

- **Symptom:** the cluster list route does not exist.
- **Cause:** Core < 1.0.3 had no list route.
- **Fix:** upgrade Core to 1.0.3+ (the umbrella ships 1.0.11) — the route
  returns `[{"id","name","status","lastSeen"}]`. On older cores, verify
  the agent via the `iam.clusters` row (`status=connected`, fresh
  `last_seen_at`) and clean Fleet relay logs.

### Draft publish 400s with an empty body

- **Symptom:** `POST …/publish` with `{}` returns 400.
- **Cause:** the publish call requires the current content hash.
- **Fix:** send `{"revisionHash": "<current>"}`. Note the casing trap: the
  create/get endpoints use snake_case `revision_hash`; the PATCH response
  returns camelCase `revisionHash`.

### Lens rejects usage records: `invalid_release_digest`

- **Symptom:** Lens logs `invalid_release_digest` for some usage records.
- **Cause:** those records carry `run:<id>`-shaped keys where a sha256
  release digest is expected.
- **Fix:** none — the rejection is non-gating; the records are simply not
  metered.

### Lens pod fails at startup after enabling structured telemetry/query

- **Symptom:** the Lens pod is stuck in `ContainerCreating` (or
  `CreateContainerConfigError`) after you enable OTLP or query telemetry;
  the event names a missing key (`otlp-bindings`, `query-tokens`,
  `cursor-key`) in `lens-ingest-token`, or the umbrella render fails on
  `lens.telemetry.*`.
- **Cause:** the Lens chart owns `lens-ingest-token` (`ingestToken.create:
  true`) and renders the structured keys from `lens.telemetry.otlp.*` and
  `lens.telemetry.query.*`; the secret-bootstrap hook no longer creates the
  token. Older values (`lens.otlpBindings`, `lens.queryTokens`,
  `lens.cursorKey`) or a pre-existing Secret rendered before the chart
  upgrade may lack the structured keys.
- **Fix:** move to the structured values in a values file:

  ```yaml
  lens:
    ingestToken:
      create: true
      name: lens-ingest-token
    telemetry:
      otlp:
        enabled: true
        cluster: my-cluster
        workspaceId: <uuid>
      query:
        enabled: true
        class: human
        scopes: [platform]
        cursorKey: <at least 32 chars>
  console:
    lens:
      queryUrl: http://lens-api:9443
      queryTokenSecret: lens-ingest-token
      queryTokenKey: lens-query-token
  ```

  Apply with `helm upgrade --reuse-values -f values.yaml` (the Lens chart
  regenerates `lens-ingest-token`'s structured keys), then restart Lens if
  the Secret changed but the pod spec did not. Validate scopes as `platform`,
  `telemetry.admin`, `workspace:<uuid>`, or `project:<uuid>`; query `class`
  is `human` or `internal`; with Console enabled, `queryUrl` is required.
  Never delete an existing `lens-ingest-token` Secret that predates the
  Lens-owned chart — adopt it into Helm ownership first so tokens are
  preserved (see [Installation §12](installation.md#12-upgrades-and-rollback)).

### `budget-exhausted` on a run that had budget

- **Symptom:** a failed run's `failure_modifier` says `budget-exhausted`
  though the budget was fine.
- **Cause:** the modifier is a catch-all for **any** infer 429 — including
  `policy-unavailable`.
- **Fix:** diagnose from the Gateway/Core logs and the deny reason, not
  from the modifier.

### Studio refuses to serve in-cluster

- **Symptom:** the Studio pod exits at boot.
- **Cause:** the process requires TLS material (`tls.existingSecret`) — a
  plaintext posture is refused in-cluster (fail fast). The umbrella hook
  creates `studio-tls` only when Studio is enabled at install/upgrade
  time.
- **Fix:** enable Studio with `--set studio.enabled=true` after the
  first-run admin exists and with explicit
  `studio.networkPolicy.databaseCIDR` (or `databaseCIDRs`) and
  `studio.networkPolicy.probeCIDR` (the umbrella render fails without them),
  so the pre-upgrade hook creates `studio-tls` and the post-upgrade DB hook
  creates `studio-db`. The Studio chart is the OCI dependency
  `weftplane-studio` 1.0.4 (Core 1.0.10+ required); there is no vendored
  copy. If you run with hooks disabled, stage the TLS Secret (keys `tls.crt`,
  `tls.key`) and set `tls.existingSecret`. `core.url` is also required
  in-cluster (the process fails fast without it).

### Studio pod stuck `CreateContainerConfigError` on `studio-sp`

- **Symptom:** the Studio pod never starts; `kubectl describe` names
  `secret "studio-sp" not found`.
- **Cause:** the Studio service-principal credential is not generated by
  the hooks — it must be created after the first-run admin exists, because
  it is a Core-issued API token for a service account bound in the
  workspace.
- **Fix:** create `studio-sp` with key `credential` after first-run
  onboarding, then enable Studio (or roll it). See
  [Administration](administration.md) for the exact ordering.

### Studio workspace routes return 400 after upgrading to Studio 1.0.2

- **Symptom:** opening workspace/drafts in Studio returns `400 invalid-input`
  (`workspaceId must be a UUID`).
- **Cause:** Studio 1.0.2 requires canonical lowercase UUID workspace paths
  and takes the UUID from the Core `/v1/whoami` binding `workspaceId`. Core
  older than v1.0.9 omits `workspaceId`, so the SPA falls back to the
  workspace display name, which the route guard rejects.
- **Fix:** upgrade Core to 1.0.10+ (umbrella 1.2.6 ships Core 1.0.11) and
  verify the bindings carry `workspaceId`; the server-side legacy display-name
  authz fallback remains, but composition routes still require UUID paths.

### Core exits at boot

- **Symptom:** the Core pod crash-loops at startup.
- **Cause:** one of the in-cluster fail-fasts: `config.registryURL` unset;
  the internal listener configured plaintext (no `tls.existingSecret`);
  `config.fleetURL` set to a plaintext URL; or a DSN Secret is missing.
- **Fix:** set `config.registryURL` (required in-cluster), stage the TLS
  secret, and use `https://` for Fleet. The umbrella defaults all three;
  check overrides and the DB-bootstrap Job for the DSN.

### Runs fail because provider keys are missing

- **Symptom:** inference fails on a fresh install even though the Gateway
  is healthy.
- **Cause:** provider keys live in Secrets named `wp-{workspace}-{provider}`
  in `gateway.keysNamespace` (umbrella default `weftplane-system`) — a fresh
  install starts with **none**.
- **Fix:** add provider keys (Console or Studio), one Secret per
  (workspace, provider) pair.

### Lens exits at boot with exit 1

- **Symptom:** the Lens pod exits immediately.
- **Cause:** `cursorKey` fails re-validation — it must be ≥ 32 characters.
  This applies only when you enable the query API; the umbrella defaults
  `lens.telemetry.query.enabled=false` and `lens.telemetry.otlp.enabled=false`
  (fail-closed), so both APIs are closed by default.
- **Fix:** set a ≥ 32-char random `lens.telemetry.query.cursorKey` alongside
  `lens.telemetry.query.enabled=true`, `class`, and non-empty `scopes`;
  the Lens chart renders the structured keys into `lens-ingest-token`
  (previous entry).

## 7. Benign log noise (expected messages)

| Message | Where | Meaning |
|---|---|---|
| `state persistence load failed; continuing empty` | Fleet, first boot on a fresh DB | Fresh-database first boot; Fleet continues normally. Persists once, never again. |
| `fleet signing disabled; signing key unloadable` | Fleet | The hook-created `weftplane-fleet-signing-key` is missing or not a loadable EC P-256 key; Fleet runs without signing. Recreate the Secret and roll Fleet if signing is required. |
| controller-runtime `log.SetLogger` was called after 30s warning | Core | Cosmetic upstream noise; no functional impact. |
| `refreshed CA failed … falling back to pinned bundle` | Agent | Designed fallback (see §5). |
| `OTLP disabled: no ingest bindings configured` | Lens | No structured OTLP telemetry configured (`lens.telemetry.otlp.enabled=false`) — OTLP is fail-closed until configured ([Configuration §3](configuration.md#3-lens-telemetry)). Usage ingest is unaffected. |
| `/lens/traces` shows "Loading…" forever | Console | No trace data yet (no bindings / no spans) — not an error page. |
| `/admin/projects` shows a "reserved surface" explainer | Console | Reserved surface in this release. |
| Workspace-scoped audit says "Workspace not found" | Console, fresh install | Your user has no workspace binding yet — switch the audit view to Platform scope or bind your user ([Configuration §1.3](configuration.md#13-console-visibility)). |
