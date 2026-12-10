# Troubleshooting

Every entry below comes from a real install failure. The format is
**symptom → cause → fix**. Sections: [install and rendering](#1-install-and-rendering),
[bootstrap tokens and auth](#2-bootstrap-tokens-and-auth),
[admission and policy](#3-admission-and-policy),
[networking and exposure](#4-networking-and-exposure),
[agent and workload clusters](#5-agent-and-workload-clusters),
[data, storage, and API behavior](#6-data-storage-and-api-behavior),
and [benign log noise](#7-benign-log-noise-expected-messages).

## 1. Install and rendering

### Operator release stuck `failed`, pod healthy

- **Symptom:** `helm status operator` reports `failed` — "Job
  weftplane-operator-webhook-apply … context deadline exceeded" — while
  `kubectl -n weftplane rollout status deploy/weftplane-operator` is green.
- **Cause:** operator chart **1.0.1** ran the validating-webhook apply as a
  post-install hook Job whose pinned kubectl image has no shell — the Job
  can never start, Helm's hook deadline expires, and the release is marked
  failed (cosmetic: every other resource is deployed and healthy).
- **Fix:** upgrade to chart **1.0.2**. The webhook configuration ships as a
  regular chart resource — `helm install` alone yields working admission,
  no post-install step, and the release goes `deployed`. The stale `failed`
  status clears on the next `helm upgrade`.

### `helm uninstall` of a wedged 1.0.1 operator release never completes

- **Symptom:** removing the old release — `helm uninstall operator -n
  weftplane` — stalls in the pre-delete phase and never finishes.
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
  `agents.weftplane.io` create/update cluster-wide and collides with
  chart 1.0.2's own VWC (`resource already exists`):

  ```sh
  helm uninstall operator -n weftplane --no-hooks
  kubectl delete validatingwebhookconfiguration \
    weftplane-operator-validation.agents.weftplane.io --ignore-not-found
  kubectl -n weftplane delete job weftplane-operator-webhook-apply \
                                  weftplane-operator-webhook-delete \
                                  --ignore-not-found
  kubectl -n weftplane delete serviceaccount \
    weftplane-operator-webhook-hook --ignore-not-found
  kubectl -n weftplane delete configmap \
    weftplane-operator-webhook-vwc --ignore-not-found
  ```

  The two hook Jobs, the `weftplane-operator-webhook-hook`
  ServiceAccount, and the `weftplane-operator-webhook-vwc` ConfigMap are
  hook-created and not release-managed — verify with
  `kubectl -n weftplane get jobs,sa,cm | grep webhook` and delete what
  remains. (The ClusterRole and Binding are regular chart resources and
  go with the release.)

### `failed calling webhook … could not find the requested resource`

- **Symptom:** every `agents.weftplane.io` create/update is rejected with
  `Internal error occurred: failed calling webhook "validation.agents.weftplane.io": … the server could not find the requested resource`.
- **Cause:** a ValidatingWebhookConfiguration whose single entry has no
  per-resource path (operator chart 1.0.1's applied-by-hand manifest), or
  none at all, fronting the group with `failurePolicy: Fail`.
- **Fix:** chart 1.0.2 ships one rule per served CRD path — eight of the
  nine `agents.weftplane.io` resources; `sandboxruns` is intentionally
  not webhook-gated (no validator is registered for it, and a rule
  targeting an unserved path would reject every `sandboxrun` write under
  `failurePolicy: Fail`) — and creates the VWC from `helm install`.
  Upgrade; no manual surgery. To confirm:

  ```sh
  kubectl get validatingwebhookconfigurations -o yaml | grep -A2 'resources:'
  ```

### `ImagePullBackOff` from `ghcr.io/weftplane/…`

- **Symptom:** kubelet: `failed to fetch anonymous token … 401 Unauthorized`.
- **Cause:** the image tag does not exist publicly. The charts and images
  live in **different tag spaces** — bare `1.0.1` is the chart tag, the
  image tag is `v1.0.1`. Two special cases: the Console **image** package
  is bare `console` (`ghcr.io/weftplane/console:v1.0.5`), and the Studio
  image is `ghcr.io/weftplane/weftplane-studio:v1.0.0` (the chart is 1.0.1;
  its default image tag stays `v1.0.0`).
- **Fix:** probe the package anonymously, then pin a tag that exists:

  ```sh
  TOK=$(curl -s "https://ghcr.io/token?scope=repository:weftplane/<package>:pull&service=ghcr.io" | python3 -c 'import sys,json;print(json.load(sys.stdin)["token"])')
  curl -s -H "Authorization: Bearer $TOK" https://ghcr.io/v2/weftplane/<package>/tags/list
  ```

  (A bare `curl https://ghcr.io/v2/...` always 401s — fetch the anonymous
  token first.)

### Helm 4 refuses to adopt a pre-created ServiceAccount

- **Symptom:** `helm install gate …` fails with an ownership/adopt error on
  `weftplane-gate`.
- **Cause:** the ServiceAccount already exists (staged by tooling or a
  previous install) and Helm 4 will not adopt it silently.
- **Fix:** `helm upgrade --take-ownership` (or install with it). Adopting
  does **not** clear field-manager ownership on patched fields — see
  [the `.spec.type` conflict](#helm-upgrade-fails-with-a-spectype-field-manager-conflict).

### Datastore Service rejected: `spec.ports[0].name: Required value`

- **Symptom:** `kubectl apply` of your datastore manifests fails on the
  Service.
- **Cause:** multi-port Services require named ports.
- **Fix:** give every port a `name` (e.g. `http`, `tcp-postgres`) and
  re-apply.

### The first chart that renders into `weftplane-system` fails: `namespaces "weftplane-system" not found`

- **Symptom:** the first `helm install` of any chart errors with
  `namespaces "weftplane-system" not found`; the immediate retry then
  fails with `cannot reuse a name, still in use`.
- **Cause:** Gate renders its sandboxruns Role there by default (§6.2);
  Core renders its sandbox Role there (§6.4) — both are namespaced
  resources that need the namespace to exist. The failed attempt still
  registers the release name, so the retry is rejected until the failed
  release is removed.
- **Fix:** create both namespaces, remove the failed release, re-install:

  ```sh
  kubectl create namespace weftplane
  kubectl create namespace weftplane-system
  helm uninstall <release> -n weftplane
  # re-run the install command
  ```

### Render-time failures (install/upgrade refuses to render)

| Symptom | Cause |
|---|---|
| Fleet render fails | `replicaCount > 1` without `leaderElection.enabled=true` — and even that combination is unsupported (leader election is not implemented) |
| Agent render fails | `hub.endpoint` missing, `cluster.name` missing, or the egress CIDRs missing while `networkPolicy.allowAnyEgress=false` |
| Operator render fails | `watchNamespaces` set without the release namespace; an adapter enabled without digest-pinned images; `workloadCommand` empty |
| Gateway render fails | `gate.clientCertSecret`/`gate.caSecret` missing while `gate.url` is set; `postgres.credentialsSecret` missing while `postgres.host` is set; `leaseKeys.secretName` without `clusterName` |
| Lens render fails | Neither `database.url` nor `database.urlSecret`; `queryTokens`/`cursorKey` inconsistent |
| Core render fails | `database.existingSecret` unset |

## 2. Bootstrap tokens and auth

### 401 everywhere on a token you staged yourself

- **Symptom:** every API call 401s; (core ≥ 1.0.3) the response says the
  token must start with `wfp_boot_`.
- **Cause:** Core **prefix-checks the raw submitted token** before hashing.
  A bare `openssl rand -hex 24` value — however strong — is worthless.
- **Fix:** every bootstrap/admin token you stage must start with
  `wfp_boot_`:

  ```sh
  kubectl -n weftplane create secret generic weftplane-core-admin-recovery \
    --from-literal=token="wfp_boot_$(openssl rand -hex 24)"
  ```

  Then point the Core chart at it (`--set bootstrap.existingSecret=…`) or
  apply it to the secret Core already references and roll Core (next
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
  kubectl -n weftplane create secret generic <secret> --from-file=token=token.txt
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
  kubectl -n weftplane rollout restart deploy/weftplane-core
  kubectl -n weftplane rollout status  deploy/weftplane-core
  ```

  (By contrast, changing a chart **env var value** — e.g.
  `--set pickupDisabled=0` — is a Deployment-spec change and does restart.)

### Console has no pickup login

- **Symptom:** the Console login page offers no "Sign in with bootstrap
  token" / session-pickup option.
- **Cause:** chart default `pickupDisabled: "1"` — pickup is disabled in
  the shipped posture.
- **Fix:** `helm upgrade console --set pickupDisabled=0` (env change —
  restarts the pod), or configure the `idp` block for OIDC login instead.
  Confirm with the config probe (note the required header):

  ```sh
  kubectl -n weftplane run probe --rm -it --image=curlimages/curl --restart=Never -- \
    curl -s -H 'x-weftplane-console: 1' http://weftplane-console/auth/config
  # {"idpEnabled":false,"pickupEnabled":true,"client":"console"}
  ```

### Raw keyring value 401s

- **Symptom:** you extracted the session credential from your OS keyring
  and used it as a bearer token; 401.
- **Cause:** `wftctl` stores it **wrapped** (`go-keyring-base64:` prefix);
  and its access JWT is short-lived (~15–60 min) regardless.
- **Fix:** do not use the keyring value directly. Use `wftctl` (it
  refreshes transparently via `POST /v1/auth/sessions/refresh` — rotating
  refresh token, old one valid in a grace window), or mint a proper API
  token ([Configuration §1.1](configuration.md#1-workspaces-projects-and-roles)).

### `422 {"subject.type": "unknown subject type"}` on role binding

- **Symptom:** `POST /v1/workspaces/<ws>/role_bindings` rejects the bind.
- **Cause:** `subject.type` must be one of `user`, `group`, or
  `service_account` (not `sa`), and `subject.id` must be the subject's
  **UUID**, not its name.
- **Fix:** `{"scope":"workspace","role":{"name":"…"},"subject":{"type":"service_account","id":"<uuid>"}}`.

### Service account cannot hold admin/approver

- **Symptom:** binding an SA to `admin` or `approver` is rejected.
- **Cause:** platform policy — those roles are human-only.
- **Fix:** grant the SA `publisher` (workspace scope). Verification that
  this is working: SA `whoami` → 403 on platform surfaces is **expected**;
  workspace-scoped calls (e.g. the projects list) return 200.

### OIDC routes return 503 `oidc-unconfigured`

- **Symptom:** `wftctl login` (device flow) and ID-token exchange fail with
  503.
- **Cause:** no `config.idpIssuer` on Core.
- **Fix:** set the issuer, or keep using bootstrap/API-token auth — both
  work without OIDC by design.

## 3. Admission and policy

### Every admission decision denies

- **Symptom:** Gate denies everything, with the deny reason naming the
  record input.
- **Cause:** `registry.url` unset — fail-closed by design.
- **Fix:** point it at the Registry (in-cluster:
  `http://weftplane-registry.weftplane.svc.cluster.local:8080`).

### Gate refuses eval/audit/approvals on 9443

- **Symptom:** only the cert-less webhook and `/healthz` answer.
- **Cause:** the serving Secret has no client-CA key (`tls.clientCAKey`
  unset) — the identity-bearing surfaces refuse to serve, loudly logged at
  boot.
- **Fix:** put the client-CA bundle in the serving Secret and set
  `tls.clientCAKey=ca.crt`.

### Every run denies `policy-unavailable`, and the Gateway log is silent

- **Symptom:** all runs 429 with `policy-unavailable`; no error anywhere
  in the Gateway log; boot looked clean.
- **Cause:** a **schemeless** internal URL — `gate.url: host:9443` parses
  with the hostname as the *scheme* and an empty host. The client builds
  fine, then every fetch dies client-side ("unsupported protocol scheme")
  without logging.
- **Fix:** always write the scheme — `https://weftplane-gate.…:9443`. This
  applies to every internal URL the Gateway dials.

### A `require-approval` resource parks forever

- **Symptom:** the CR sits unrendered; no `PolicyCompliant` condition ever
  appears.
- **Cause:** Gate's condition writer is disabled (`conditionWriter.enabled=false`)
  — writer-off plus a require-approval verdict parks by design.
- **Fix:** leave the condition writer enabled (default), and grant the
  approval via Gate's approvals API (or the Console's approvals inbox).
  For namespaces no static list can name (per-run `wp-sbx-*`), set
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
     chart to 1.0.3 (§4.4).
  2. Gate's condition-writer has **no binding**. The chart default
     (`conditionWriter.clusterScoped=false`, `namespaces=[]`) renders
     the ClusterRole but binds it nowhere, so Gate can never stamp.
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
    wc -c` > 0). Absent => gate chart <= 1.0.2; upgrade to 1.0.4 (1.0.3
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
    — absent means Gate was installed without
    `conditionWriter.clusterScoped=true` (§6.2); `helm upgrade` the
    release to add it.
  - **Gate logs:** `kubectl -n weftplane logs deploy/weftplane-gate |
    grep -iE 'admission|eval|stamp|tls'` — admission/evaluation activity,
    no handshake errors.
  - **Core→Gate mTLS (health):** the `core-spoke-clients` Secret carries
    `CORE_GATE_CLIENT_CERT`/`CORE_GATE_CLIENT_KEY`/`CORE_GATE_CA` and
    Core was rolled after staging (a Secret value change is not a
    pod-spec change); check `kubectl -n weftplane logs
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
  - **Publish record (v1.0.x):** if the release is `PolicyBlocked`,
    check whether its digest has a Registry publish record. On v1.0.x
    there is no supported way to create one (see the publish limitation
    in [Installation §10](installation.md#10-smoke-checks)), so parking
    is fail-closed by design — not a misconfiguration.

### A create/update is denied by the Gate webhook

- **Symptom:** the API write fails: `admission webhook
  "policy.weftplane.io" denied the request: policy-pending: denied by
  baseline: …`.
- **Cause:** this is fail-closed by design. The message names the
  failing baseline rule(s) — commonly `gate.baseline.identity-mapped`
  (unmapped Kubernetes principal; see the entry below) or
  `gate.baseline.default-deny` (no matching policy; see the entry
  below). Artifact-bearing releases whose digest has no Registry publish
  record are expected to be denied on v1.0.x (the publish limitation,
  [Installation §10](installation.md#10-smoke-checks)). A fresh install
  with `registry.url` unset denies every artifact-bearing write
  (pinless-inline definitions are exempt from the digest/publish baseline
  but still need an allow pack). A Gate outage with `failurePolicy: Fail`
  denies matched writes — a call that cannot be delivered (no endpoint,
  TLS failure) is a deny, not a pass.
- **Fix:** read the rule name in the message. For `identity-mapped` or
  `default-deny`, see the dedicated entries below; for a missing publish
  record, use a pinless-inline definition until publish orchestration
  ships; for an unset `registry.url`, point it at the Registry. If Gate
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
  principal has no mapping. v1.0.x Core has **no REST or CLI endpoint**
  for mappings.
- **Fix:** insert the mapping row directly in Postgres. `principal_id`
  must be an active Core **user** (an `iam.users` row — the FK references
  `iam.users`, so Core service-account ids are not valid values) — take
  the id from `GET /v1/whoami` → `principal.id`. Any Kubernetes principal
  string (`system:admin`, `system:serviceaccount:<ns>:<name>`) can be
  mapped to it; use the principal named in the denial message
  (`system:admin` on RKE2, `kubernetes-admin` on kubeadm, `kind-kind` on
  kind). A row with `principal_id` NULL is an explicit deny (deny-wins
  across all clusters):
  ```sh
  kubectl -n weftplane-infra exec statefulset/weftplane-postgres -- \
    psql -U postgres -d postgres -c "insert into iam.k8s_identity_mappings (cluster_name,k8s_principal,principal_id,created_by) values ('<cluster-name>','<k8s-principal>','<user-uuid>','<user-uuid>') on conflict (cluster_name,k8s_principal) do update set principal_id=excluded.principal_id;"
  ```
  The target above is the Appendix datastore; adjust it if yours differs.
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
- **Fix:** upgrade Core to **1.0.5** (chart and image; 1.0.4 fixes the
  PEM-body trust but not the mounted-path shape), ensure
  `CORE_GATE_CA` is staged in `core-spoke-clients` (a Secret change
  needs a Core pod restart), and check the VWC in both modes. The probe
  runs at startup and every 5 minutes — restart the Core pod or wait
  after the upgrade.

### Core logs it rejects Gate's serving cert (`policyEnforced=false`)

- **Symptom:** Core marks policy enforcement degraded.
- **Cause:** the Gate→Core client leaf is not signed by the client-CA
  bundle in Core's TLS secret, or its SAN/CN does not match the pinned
  identity (`sa/gate`).
- **Fix:** re-mint the leaf against the right CA and subject (see the
  client-leaf recipe in
  [Installation §4](installation.md#4-generating-key-material)) — mind the
  escaped-slash CN below.

## 4. Networking and exposure

### `helm upgrade` fails with a `.spec.type` field-manager conflict

- **Symptom:** upgrading Core or Console fails: field `.spec.type` is
  owned by another manager (your earlier `kubectl patch service …`); even
  `--take-ownership` does not clear it.
- **Cause:** `kubectl patch svc … -p '{"spec":{"type":"NodePort"}}'`
  claims the field under its own field manager; Helm then cannot apply its
  version.
- **Fix:** delete the conflicted Service and re-run the upgrade — Helm
  recreates it with clean field ownership (`kubectl -n <ns> delete svc
  <name> --wait=false`; confirm it is gone before re-running — a pinned
  NodePort can take a few seconds to release, and a too-fast upgrade
  fails with `provided port is already allocated`, so wait and retry).
  Patching the field back first does **not**
  clear the co-ownership (Helm refuses a co-owned field even when the
  values match), and neither does `--take-ownership`. Then expose
  through chart values — `service.type`/`service.nodePort` exist on the
  Core, Console (≥ 1.0.5), and Studio (≥ 1.0.1) charts — or front the
  release with a **dedicated, Helm-unmanaged** Service (a separate
  manifest/field-manager). Never `kubectl patch` a chart-owned Service.
  If a failed `helm upgrade` left byproducts in the `default` namespace
  (a Helm 4 retry has been observed creating the release's Service,
  Deployment, and NetworkPolicy there), delete exactly those —
  `kubectl -n default get deploy,svc,netpol -o name | grep <release-name>`
  — and nothing else in `default`.

### Console renders blank/broken over plain HTTP

- **Symptom:** the Console SPA fails to load assets when served over
  plain HTTP (NodePort, non-TLS ingress); browser console shows requests
  upgraded to `https://` and failing.
- **Cause:** the Console sends `upgrade-insecure-requests` in its CSP by
  default — correct for TLS, fatal for plain HTTP.
- **Fix:** console chart ≥ 1.0.5: `--set csp.upgradeInsecureRequests=false`
  for plain-HTTP exposure (leave the default `true` behind TLS). For TLS
  exposure set `ingress.tls` and keep the default.

### Studio NodePort dead from outside the cluster

- **Symptom:** `service.type=NodePort` (or a NodePort pinned on the
  Studio Service) is unreachable from outside the node; inside works.
- **Cause:** the Studio NetworkPolicy admits the API port (9447) only from
  the release namespace (plus `allowedPeerNamespaces`) — external sources
  are not admitted, and the chart has no ingress-CIDR knob for the API
  port.
- **Fix:** apply a small additive NetworkPolicy admitting your ingress
  source to the Studio pods on 9447 (label-select the Studio pods), or
  route through an ingress controller whose namespace you list in
  `networkPolicy.allowedPeerNamespaces`.

### Operator leader election / Fleet watches stall on DNAT CNIs

- **Symptom:** on clusters whose CNI rewrites service IPs (post-DNAT —
  e.g. the apiserver Service DNATs to `nodeIP:6443`), controllers'
  leader-election and watch calls hang: NetworkPolicies match **post-DNAT**
  destinations, so a `443` rule never matches.
- **Fix:** allow the apiserver **pod port** (6443 on such CNIs):
  - Gate ships `networkPolicy.apiserverPodPorts: [6443]` natively.
  - Agent: `--set networkPolicy.apiserverPort=6443`.
  - Operator/Fleet: add a small additive egress NetworkPolicy allowing
    egress to the apiserver on 6443.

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
  `weftplane-platform-ca` (key `ca.crt`) in the agent's namespace.

## 5. Agent and workload clusters

### Agent crash-loops at registration: `cluster_mismatch`

- **Symptom:** the Agent pod restarts continuously; logs name
  `cluster_mismatch` (or the name is empty).
- **Cause:** `cluster.name` unset or different from the name the bootstrap
  token was minted for. The chart comment describing a fallback read from
  the bootstrap Secret describes an **unimplemented** fallback.
- **Fix:** `--set cluster.name=<registered-name>` — byte-identical to the
  `POST /v1/clusters` name.

### Agent server-side-apply fails `Forbidden` into a `wp-*` namespace

- **Symptom:** deliveries into a namespace fail with Forbidden; the agent
  is otherwise healthy.
- **Cause:** the namespace is not in `rolebindingNamespaces` — the agent
  never creates RoleBindings itself.
- **Fix:** `helm upgrade agent --set rolebindingNamespaces={wp-a,wp-b}`.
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
- **Fix:** mint a fresh token (`POST /v1/clusters` with a new name, or
  delete the old cluster's rows from Core's datastore — there is no
  delete API, Installation §8 — and re-register the same name), restage
  `weftplane-bootstrap`, and reinstall. Give the credential PVC a
  StorageClass with a dynamic provisioner so this cannot recur on
  reschedule.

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
  not self-apply them.
- **Fix:** apply `migrations/001_registry_schema.sql` and
  `002_idempotency.sql` from the weftplane-registry repo before first use.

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
- **Fix:** upgrade Core to 1.0.3+ — the route returns
  `[{"id","name","status","lastSeen"}]`. On older cores, verify the agent
  via the `iam.clusters` row (`status=connected`, fresh `last_seen_at`)
  and clean Fleet relay logs.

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
  plaintext posture is refused in-cluster (fail fast).
- **Fix:** stage the TLS Secret (keys `tls.crt`, `tls.key`) and set
  `tls.existingSecret`. Also required in-cluster: `core.url` (the process
  fails fast without it) and `database.existingSecret` for durable state.

### Core exits at boot

- **Symptom:** the Core pod crash-loops at startup.
- **Cause:** one of the in-cluster fail-fasts: `config.registryURL` unset;
  the internal listener configured plaintext (no `tls.existingSecret`);
  `config.fleetURL` set to a plaintext URL.
- **Fix:** set `config.registryURL` (required in-cluster), stage the TLS
  secret, and use `https://` for Fleet.

### Runs fail because provider keys are missing

- **Symptom:** inference fails on a fresh install even though the Gateway
  is healthy.
- **Cause:** provider keys live in Secrets named `wp-{workspace}-{provider}`
  in `keysNamespace` (default `weftplane-keys`) — a fresh install starts
  with **none**.
- **Fix:** add provider keys (Console or Studio), one Secret per
  (workspace, provider) pair.

### Lens exits at boot with exit 1

- **Symptom:** the Lens pod exits immediately.
- **Cause:** `cursorKey` fails re-validation — it must be ≥ 32 characters.
- **Fix:** set a ≥ 32-char random `cursorKey`.

## 7. Benign log noise (expected messages)

| Message | Where | Meaning |
|---|---|---|
| `state persistence load failed; continuing empty` | Fleet, first boot on a fresh DB | Fresh-database first boot; Fleet continues normally. Persists once, never again. |
| controller-runtime `log.SetLogger` was called after 30s warning | Core | Cosmetic upstream noise; no functional impact. |
| `refreshed CA failed … falling back to pinned bundle` | Agent | Designed fallback (see §5). |
| `OTLP disabled: no ingest bindings configured` | Lens | No `otlpBindings` set — OTLP is fail-closed until configured ([Configuration §3](configuration.md#3-lens-telemetry)). Usage ingest is unaffected. |
| `/lens/traces` shows "Loading…" forever | Console | No trace data yet (no bindings / no spans) — not an error page. |
| `/admin/projects` shows a "reserved surface" explainer | Console | Reserved surface in this release. |
| Workspace-scoped audit says "Workspace not found" | Console, fresh install | Your user has no workspace binding yet — switch the audit view to Platform scope or bind your user ([Configuration §1.3](configuration.md#13-console-visibility)). |
