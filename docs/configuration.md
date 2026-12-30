# Configuration

Day-1 configuration after the platform is up: workspaces, projects, and
identities; agent runtimes (including bring-your-own images); Lens telemetry
bindings; Gate policy; and the Gateway runtime. The supported install is the
one-command umbrella chart into `weftplane-system` ([Installation](installation.md));
rotation and upgrades live in [Administration](administration.md).

Component values pass through the umbrella chart under their top-level keys —
`core.*`, `gate.*`, `gateway.*`, `lens.*`, `registry.*`, `console.*`,
`fleet.*`, `operator.*`, `studio.*` — alongside the umbrella's own
`postgresql.*`, `ociRegistry.*`, `ingress.*`, and `bootstrap.*` blocks. Apply a
change with:

```sh
helm upgrade weftplane oci://ghcr.io/weftplane/weftplane --version 1.2.5 \
  -n weftplane-system --reuse-values -f my-values.yaml
```

Use `--set` for a single scalar. For JSON-valued keys such as
`lens.queryTokens` and `lens.otlpBindings`, use a values file: Helm's
`--set` comma parsing and `--set-json` type coercion both mangle the JSON
before the chart quotes it (§3.2).

## 1. Workspaces, projects, and roles

A fresh install has **no workspace yet** unless the bootstrap checklist ran:
`wftctl login --bootstrap-token` executes it through Core REST (workspace
`default`, project `default`, and a workspace-admin binding) and prints report
lines such as `workspace default: created`. With Core 1.0.6 and later every
redemption path provisions by default — the CLI login, the Console **Session
pickup**, and the raw REST `POST /v1/auth/bootstrap/session` (whose response
carries `provisioned`). Pass `"provision": false` in a raw REST request to
skip provisioning. On older Core only the CLI runs the checklist; if it did
not run, create the first workspace, project, and role bindings yourself.
With a bearer token from §1.1:

```sh
# Default plain-HTTP ingress; use https:// behind TLS.
CORE_URL=http://core.weftplane.local

# 1. First workspace (platform-admin scope; the name must match
#    ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])$).
curl -s -X POST "$CORE_URL/v1/workspaces" \
  -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
  -d '{"name":"default","displayName":"Default"}'

# 2. First project inside it.
curl -s -X POST "$CORE_URL/v1/workspaces/default/projects" \
  -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
  -d '{"name":"default"}'
```

Workspaces are the tenancy boundary: role bindings, policy packs, budgets,
and telemetry bindings all scope to one.

Workspace administration is available in `wftctl` 1.0.8 through its `iam`
command group (workspaces, projects, role bindings, service accounts, and
API tokens), in the Console 1.0.9 admin surfaces, and through the Core REST
API (all routes under `/v1`, authenticated with an API token or session).
The REST patterns below are the canonical ones every install needs.

### 1.1 Service accounts and tokens

On first start Core mints a single-use, 24-hour admin token (the `wfp_boot_`
prefix) and writes the plaintext only to the `weftplane-core-bootstrap`
Secret (key `token`) in the release namespace:

```sh
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d
```

Redeem it with the CLI (recommended). Set the context first, then pipe the
token to `login` so it never lands in argv or shell history:

```sh
wftctl context set <ctx> server=http://core.weftplane.local workspace=default
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d | wftctl login --bootstrap-token
wftctl whoami
```

`login` runs the bootstrap checklist (workspace `default`, project `default`,
and a workspace-admin binding) and stores a refreshable session in the OS
keyring.

The Console's **Session pickup** accepts the same token (the umbrella enables
pickup by default with `console.pickupDisabled="0"`):

```text
POST /auth/session/pickup
X-Weftplane-Console: 1
{"kind":"bootstrap","token":"<token>"}
```

The `X-Weftplane-Console: 1` header is required by the Console BFF's CSRF
guard (a request without it returns `403 csrf-missing-header`). The token is
single-use: pick one redemption path. With Core 1.0.6 and later the Console
pickup also provisions the default workspace/project/admin binding; on older
Core it does not.

**SSO sign-in.** When an OIDC issuer is configured, members sign in through
the Console's **Sign in with SSO** button (authorization code + PKCE) or
`wftctl login` (RFC 8628 device flow, client id `wftctl`). The first sign-in
JIT-provisions the Core user and syncs the IdP `groups` claim; privileges are
then granted through role bindings (§1.2). Enabling the issuer, registering
the redirect URI, and onboarding a team are covered in
[Identity, SSO, and access](identity.md).

Or redeem it over Core's REST API and receive a short-lived access token.
On Core 1.0.6 and later this path provisions the default workspace, project,
and admin binding too, unless you pass `"provision": false`. The default
ingress is plain HTTP; use `https://` behind TLS:

```sh
CORE_URL=http://core.weftplane.local
# Read the token into a 0600 file and build the body from it, so it stays
# out of argv and shell history:
kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d > boot-token.txt
chmod 600 boot-token.txt
python3 -c 'import json,sys;print(json.dumps({"token":open(sys.argv[1]).read().strip(),"client":"cli"}))' boot-token.txt > bootstrap.json
curl -s -X POST "$CORE_URL/v1/auth/bootstrap/session" \
  -H 'Content-Type: application/json' --data @bootstrap.json
rm -f boot-token.txt bootstrap.json
# -> {"accessToken":"…","refreshToken":"…","provisioned":true}
```

To skip provisioning, add `"provision": false` to the JSON body. The returned
access token is short-lived; export it as `$WFTCTL_TOKEN` for the REST calls
below. (The Console's default origin is `http://console.weftplane.local` with
plain-HTTP ingress and `console.cookieSecure="0"`,
`console.csp.upgradeInsecureRequests=false`; for a TLS production posture set
`ingress.tls.enabled=true`, `console.cookieSecure="1"`, and
`console.csp.upgradeInsecureRequests=true`.)

Create a service account, then issue it an API token (tokens carry
mandatory expiry — default 90 days, capped at 365):

```sh
# 1. Create the service account — workspace is in the path, not the body.
curl -X POST "$CORE_URL/v1/workspaces/<workspace>/service_accounts" \
  -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
  -d '{"name":"<sa-name>"}'

# 2. Mint its API token (default expiry 90 days, max 365).
curl -X POST "$CORE_URL/v1/workspaces/<workspace>/service_accounts/<sa-uuid>/tokens" \
  -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
  -d '{"name":"<token-name>"}'
# -> {"token":"wfp_…", ...} — shown once, never re-emitted; store 0600.
```

The create response carries the account's **UUID** — keep it; role bindings
want the UUID, not the name. Bind it to a role (§1.2) before minting;
`token.create` is what lands in the audit log. `wftctl login` sessions
are separate: `wftctl` persists a wrapped credential in your OS keyring and
refreshes its short-lived access JWT (15 min) automatically — never paste
the raw keyring value as a bearer token (it is wrapped; see
[Troubleshooting](troubleshooting.md#raw-keyring-value-401s)).

> **Credential hygiene.** Keep tokens and passwords out of shell history and
> process argv: stage them in files with mode `0600` and pass those files
> (`--from-file`, `--patch-file`, `--data @file`), or read them from stdin.
> Inline `--from-literal`, `-p '{"..."}'`, and
> `-d "{\"...token\":\"$TOKEN\"}"` expose the value to `ps` and to your shell
> history.

### 1.2 Role bindings

Bind a subject to a role in a workspace:

```sh
curl -X POST "$CORE_URL/v1/workspaces/<workspace>/role_bindings" \
  -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
  -d '{"scope":"workspace","role":{"name":"publisher"},"subject":{"type":"service_account","id":"<sa-uuid>"}}'
```

Two rules reject malformed binds with a 422:

- `subject.type` is `user`, `group`, or `service_account` (not `sa`).
- `subject.id` is the subject's **UUID**, not its name.

One more constraint is policy, not syntax: **service accounts cannot hold
`admin` or `approver`** — those roles are human-only. Grant a service
account `publisher` (workspace scope) for automation. `GET /v1/whoami` is
authn-only, so an SA API token gets 200 with the SA's own bindings, and
workspace-scoped calls succeed.

### 1.3 Console visibility

The Console's audit view defaults to workspace scope. On a brand-new
install your human user may not be bound to any workspace yet — the
workspace-scoped audit then reports "Workspace not found". Switch the audit
view to **Platform** scope, or bind your user to a workspace, and the real
entries (`workspace.create`, `project.create`, `binding.create`,
`service_account.create`, `token.create`, …) render. `/admin/projects` is a
reserved surface with explainer text in this release.

## 2. Agents

### 2.1 Register a workload cluster

The umbrella chart installs the management plane; the **Agent** chart is not
part of it and is installed in each workload cluster
([Installation §9](installation.md#9-cluster-registration-and-the-agent)).
Registration mints the cluster record and a **single-use `wfp_abt_`
agent-bootstrap token in one transaction** (distinct from the admin
`wfp_boot_` token), and stages the token in the target namespace:

```sh
wftctl cluster register --name <cluster-name> --namespace <ns>
```

The cluster name must be byte-identical to the Agent chart's `cluster.name`.
Then install the Agent with one command:

```sh
wftctl agent install --cluster <cluster-name> --namespace <ns>
```

`agent install` installs the Agent chart with the hub endpoint, the platform
CA, the egress CIDRs, and the credential StorageClass (`--name` is an alias
for `--cluster`; `--chart-version` defaults to 1.0.3 in `wftctl` 1.0.8 — a
known lag behind the current Agent chart 1.0.5 — so pass
`--chart-version 1.0.5` for the current Agent chart release). If the bootstrap token
was already burned (409), it rotates the token and continues, so
register→install is safe. From a remote hub cluster it cannot derive the
management-plane CIDRs: pass `--platform-kubeconfig <path>` (or explicit
`--hub-cidr`/`--apiserver-cidr`) and pre-stage the hub CA. `--rolebinding-namespaces`
overrides the auto-detected `wp-*` namespaces; `--print` mints and stages
nothing (it warns), and `--from-cluster` reads an existing bootstrap Secret
via kubectl. The explicit Helm path is in
[Installation §9](installation.md#9-cluster-registration-and-the-agent).

List clusters and check their connection status at any time:

```sh
wftctl cluster list
# NAME            STATUS       LAST SEEN
# <cluster-name>  connected    …
```

`status` flips to `connected` once the Agent's control stream is up, with
`lastSeen` refreshing as the agent heartbeats. The Agent verifies Core's
serving cert against the platform CA: `wftctl agent install` copies `ca.crt`
from the management cluster's `weftplane-platform-ca` Secret into a ConfigMap
named `weftplane-platform-ca` (key `ca.crt`) in the Agent's namespace.

**Identity mapping.** Gate resolves admission identities through Core
(`iam.k8s_identity_mappings`). Map the Kubernetes principal to an active Core
**user** — mappings are principal→user, not principal→platform-role:

```sh
K8S_PRINCIPAL=$(kubectl auth whoami -o jsonpath='{.status.userInfo.username}')

wftctl cluster map-identity --cluster <cluster-name> \
  --principal "$K8S_PRINCIPAL" --user-id <user-uuid>
```

`--user-id` takes the Core user **UUID** from `wftctl whoami` →
`principal.id`, not a username (`--user` is an alias for the same flag). The
same mappings are available over REST: `GET`/`POST`/`DELETE`
`/v1/clusters/{name}/identity_mappings`. An unmapped write is denied with
`gate.baseline.identity-mapped`. The manual Postgres fallback is in
[Installation §8](installation.md#map-kubernetes-identities-required-before-agent-crs-are-admitted).

**Cluster lifecycle.**

```sh
wftctl cluster rotate-token <cluster-name> --namespace <ns>  # rotate + restage the Secret
wftctl cluster delete <cluster-name>                        # revokes the agent cert and bootstrap tokens
```

`rotate-token` rotates the token **and restages it into the bootstrap Secret**
in the target namespace; it never prints the token. Restart the Agent pod
afterward so it re-registers with the replacement. `delete` revokes the
Agent's certificate and every bootstrap token for that cluster (propagation
to the control-stream hub within 60 seconds) and asks for confirmation
(`--yes` skips it). Deleting a cluster does not uninstall the Agent release in
the workload cluster.

### 2.2 Bring your own agent runtime

The Operator's custom-agent adapter renders releases onto **your** runtime
image instead of a bundled one. In the umbrella, set these under
`operator.adapters.*` (for example
`--set operator.adapters.customAgent.enabled=true`). The contract your image
must implement:

1. **Digest pin.** Set `operator.adapters.customAgent.runtimeImage` (and
   `pullerImage`) to an index digest — `name@sha256:<64 hex>`. A floating
   tag fail-fasts the Operator at startup; the same single runtime pin is
   shared with the kadapter's Harness workload image and the sandbox lane
   (`operator.sandbox.enabled`), and is rotated together. The operator
   release publishes matching operator/agent-runtime/bundle-puller images at
   `v1.0.5` (for example `ghcr.io/weftplane/bundle-puller:v1.0.5`); resolve
   its index digest with
   `docker buildx imagetools inspect ghcr.io/weftplane/bundle-puller:v1.0.5`
   and pin that digest.
2. **Bootstrap descriptor.** The runtime receives its bootstrap bundle via
   the `KAGENT_BOOTSTRAP_JSON` environment variable — a descriptor carrying
   the control-plane URL, revision, and content sha256. Load (or fetch,
   30-second budget) the bundle — config JSON plus agent card — into
   durable storage (the conventional path is `/data/kagent/bootstrap`).
3. **Readiness.** Serve `GET /readyz` on **port 8081, hardcoded** — the
   wakeup probe gates Ready on it. After ready, serve your agent's A2A
   contract (the shipped runtime serves A2A v0.3.0 on 8080).
4. **Command.** `operator.adapters.kagent.harness.workloadCommand` is
   required and non-empty (render-time CEL rule): it must be a valid command
   inside your runtime image. `workloadArgs` overrides args; `env` carries
   non-secret literals only — a credential-shaped env name fails the render,
   and secrets always ride Secret references.

Reserved env names in the actor environment (`KAGENT_CONFIG_JSON`,
`KAGENT_AGENT_CARD_JSON`, `SSL_CERT_FILE`, …) are owned by the platform —
an actor gets at most 32 env vars, so budget accordingly.

For the kagent adapter instead, the Substrate (WorkerPool + Harness) is an
external prerequisite the chart does not install — deploy it with the
kagent CLI or your own tooling, then point `operator.adapters.kagent` at it.

## 3. Lens telemetry

### 3.1 OTLP trace ingest bindings

OTLP ingest is **fail-closed until you configure bindings** — a fresh
install logs `OTLP disabled: no ingest bindings configured` and the
Console's Lens pages stay empty (that is "no data", not an error; usage-v1
ingest is live by default regardless).

A binding says: a sender presenting `<token>` may ingest spans for cluster
`<cluster-name>`, attributed to workspace `<workspace-uuid>`. In the umbrella
the usage-ingest token is created by the secret-bootstrap hook
(`lens-ingest-token`, key `token`). The Lens chart is installed with
`lens.ingestToken.create=false`, so it does **not** render the Secret: to
add bindings you must put the `otlp-bindings` key into that Secret yourself,
and set `lens.otlpBindings` so the Deployment mounts it.

Put the bindings JSON in a values file (Helm's `--set` comma parser corrupts
it):

```yaml
# my-values.yaml
lens:
  otlpBindings: '[{"token":"<ingest-token>","cluster":"<cluster-name>","workspace_id":"<workspace-uuid>"}]'
```

```sh
helm upgrade weftplane oci://ghcr.io/weftplane/weftplane --version 1.2.5 \
  -n weftplane-system --reuse-values -f my-values.yaml

# The chart mounts key `otlp-bindings` from lens-ingest-token; the hook does
# not create that key, so add it (valid JSON, same value as above). Put the
# merge patch in a 0600 file so the token stays out of argv and shell history:
cat > lens-otlp-patch.json <<'EOF'
{"stringData":{"otlp-bindings":"[{\"token\":\"<ingest-token>\",\"cluster\":\"<cluster-name>\",\"workspace_id\":\"<workspace-uuid>\"}]"}}
EOF
chmod 600 lens-otlp-patch.json
kubectl -n weftplane-system patch secret lens-ingest-token \
  --type merge --patch-file lens-otlp-patch.json
rm -f lens-otlp-patch.json

kubectl -n weftplane-system rollout restart deploy/weftplane-lens
```

- Use a dedicated long random token per binding (any string) — senders
  present it as the bearer on OTLP requests. The shared usage-ingest token
  in the same Secret (`token` key) is what the **Gateway** uses for usage
  records; bindings are for OTLP senders such as agent instrumentation or
  a collector.
- The ingest listeners are `lens-ingest:4318` (OTLP/HTTP; `POST
  /v1/traces`) and `4317` (OTLP/gRPC). A quick probe after configuring:

  ```sh
  kubectl -n weftplane-system port-forward svc/lens-ingest 4318:4318
  curl -s -X POST localhost:4318/v1/traces \
    -H "Authorization: Bearer <ingest-token>" -H 'Content-Type: application/json' \
    --data-binary @test-traces.otlp.json     # 200 = binding accepted
  ```

- Changing bindings is a Secret-key change under an unchanged Deployment
  spec — restart the Lens pods afterwards or the new binding set is not
  picked up (see [Administration](administration.md)).

### 3.2 Query tokens (Console integration)

The 9443 query API opens only when **both** `lens.queryTokens` (JSON array
of `{"token","class","scopes"}`) and `lens.cursorKey` (≥ 32 chars) are set.
The token grammar fails closed at Lens load: `class` is `human` (bearer
callers such as the Console's backend) or `internal` (non-human/service
callers, token-gated and plaintext in-cluster — mTLS wiring for this class
is not implemented in Lens 1.0.2), and each scope is `platform`,
`workspace:{uuid}`, or `project:{uuid}` — a bare `*` is rejected.

As with OTLP bindings, the umbrella installs Lens with
`lens.ingestToken.create=false`, so the chart does not render the Secret's
`query-tokens` and `cursor-key` keys. Use a values file and add both keys to
`lens-ingest-token`:

```yaml
# my-values.yaml
lens:
  queryTokens: '[{"token":"<query-token>","class":"human","scopes":["platform"]}]'
  cursorKey: "<32+-char-random>"
```

```sh
helm upgrade weftplane oci://ghcr.io/weftplane/weftplane --version 1.2.5 \
  -n weftplane-system --reuse-values -f my-values.yaml

cat > lens-query-patch.json <<'EOF'
{"stringData":{"query-tokens":"[{\"token\":\"<query-token>\",\"class\":\"human\",\"scopes\":[\"platform\"]}]","cursor-key":"<32+-char-random>"}}
EOF
chmod 600 lens-query-patch.json
kubectl -n weftplane-system patch secret lens-ingest-token \
  --type merge --patch-file lens-query-patch.json
rm -f lens-query-patch.json

kubectl -n weftplane-system rollout restart deploy/weftplane-lens
```

Do **not** pass these through `--set` or `--set-json`: the chart quotes the
value as a string, and Helm's comma/type parsing turns it into invalid JSON
or a Go map representation.

The Console's Lens integration needs one platform-scope query token. Point
the Console at the query API and give it a Secret carrying that token under
the key `lens-query-token` (the chart's default `console.lens.queryTokenKey`):

```sh
--set console.lens.queryUrl=http://lens-api:9443 \
--set console.lens.queryTokenSecret=lens-query-token \
--set console.lens.egressNamespace=weftplane-system
```

`console.lens.egressNamespace` defaults to `lens` in the Console chart, so
set it to the release namespace or the Console→Lens NetworkPolicy blocks the
query path. The token stays in the Console backend; the SPA never sees it.

## 4. Gate policy

Policy evaluation for deploys is Gate's evaluation pipeline. The umbrella
sets `operator.policy.source=gate`, so the Operator renders a release only
once Gate has stamped `PolicyCompliant=True` on it (the Operator chart's
standalone `none` mode runs no policy evaluation — an explicit trade-off).
Two validating webhooks are in play: the Operator's schema webhook (the
umbrella sets `operator.webhook.enabled=true`; the Operator chart's own
default is `false`) validates CR schema and pinning only and does **not**
evaluate policy; Gate's policy webhook (gate chart
1.0.3+, wired by the umbrella through the hook-created serving secret)
evaluates policy and denies fail-closed at the API boundary. Both are
described in §4.3.

### 4.1 Policy packs

Gate loads policy packs at startup from a JSON array of
`{"name", "mode", "rules": [...]}`. Gate chart 1.0.7 renders inline
`gate.policyPacks` as a ConfigMap named `gate-packs` (key `packs.json`),
mounts it at `/etc/weftplane-gate/policies`, and sets
`GATE_POLICIES_FILE=/etc/weftplane-gate/policies/packs.json`; the umbrella
passes `gate.policyPacks` straight through to the Gate subchart. The
documented install is baseline-only: absent a pack (or a matching rule),
every matched CREATE/UPDATE that passes the baseline is denied by
`gate.baseline.default-deny (no matching policy for this action)` —
including pinless-inline `AgentDefinition`s, which are exempt from the
digest/publish baseline only. An artifact-bearing write with no Registry
record is refused earlier by the baseline's publish-committed /
not-tombstoned / deploy-visible rules.

Use a values file — Helm's `--set` comma parsing mangles the JSON:

```yaml
# my-values.yaml — allows AgentDefinition writes in wp-demo (the smoke in
# Installation §10).
gate:
  policyPacks: '[{"name":"allow-demo-definitions","mode":"hard","rules":[{"id":"gate.allow.demo-agentdefinitions","expression":"request.kind == \"AgentDefinition\" && request.namespace == \"wp-demo\"","action":"allow","severity":"info","message":"demo: definitions in wp-demo allowed"}]}]'
```

```sh
helm upgrade weftplane oci://ghcr.io/weftplane/weftplane --version 1.2.5 \
  -n weftplane-system --reuse-values -f my-values.yaml
```

Packs load at startup; a checksum annotation on the Gate pod template rolls
the Deployment on upgrade, so the new packs take effect without a manual
restart.

Rule ids are reverse-DNS dotted. `mode` is `hard` (the verdict is
enforced) or `audit` (evaluated and recorded without blocking); a rule's
`action` is `allow`, `deny`, or `require-approval` (a match parks until
an approval is granted via Gate's approvals inbox — the Console surfaces
it). The CEL environment exposes `request{operation, kind, namespace,
name, username, object}`, `artifact{...}`, `quota{...}`, `now`, and the
`wp.*` builtins. Gate logs `policy packs loaded … packs=N`.

#### Appendix: out-of-band ConfigMap mount (gate chart 1.0.4)

Gate chart 1.0.4 accepts only `gate.policyPacksFile` (an env var) and mounts
no file. It is not part of this release; if you are pinned to it, add a
ConfigMap-backed volume to the Gate Deployment yourself. Save the pack as
`packs.json` (the same JSON as above):

```sh
kubectl -n weftplane-system create configmap gate-packs --from-file=packs.json=packs.json
kubectl -n weftplane-system patch deployment weftplane-gate --type strategic -p '{"spec":{"template":{"spec":{"volumes":[{"name":"gate-policies","configMap":{"name":"gate-packs"}}],"containers":[{"name":"gate","env":[{"name":"GATE_POLICIES_FILE","value":"/etc/weftplane-gate/policies/packs.json"}],"volumeMounts":[{"name":"gate-policies","mountPath":"/etc/weftplane-gate/policies","readOnly":true}]}]}}}}'
```

Packs load at **startup** — restart the Deployment after edits. This
out-of-band mount is lost when a chart upgrade replaces the pod template;
re-apply it. Remove it with a strategic `$patch: delete` for the env, volume,
and volumeMount, then delete the ConfigMap:

```sh
kubectl -n weftplane-system patch deployment weftplane-gate --type strategic -p '{"spec":{"template":{"spec":{"volumes":[{"name":"gate-policies","$patch":"delete"}],"containers":[{"name":"gate","env":[{"name":"GATE_POLICIES_FILE","$patch":"delete"}],"volumeMounts":[{"name":"gate-policies","$patch":"delete"}]}]}}}}'
kubectl -n weftplane-system delete configmap gate-packs
```

Signature enforcement additionally needs the `roots` material (§4.2).
The fail-closed rule is absolute: **a rule that cannot be evaluated
denies** — an unevaluable policy is never a pass.

### 4.2 Signature-verification trust roots

Signature rules additionally need the `roots` block under `gate.roots`: a
cosign keyring file (`keyringFile`), Rekor/Fulcio bundles, an identity
allowlist, and OCI pull credentials (`gate.roots.ociCredentialsSecret` mounts
them; keys `username`/`password`). `roots.existingSecret` is reserved for the
keyring/Rekor/Fulcio material, not OCI pull credentials. The umbrella does
not wire roots by default — without
the needed root material the signature rule denies unevaluated. Configure
roots before turning on signature modes.

### 4.3 Where policy attaches

- **Admission (operator schema webhook)**: the Operator's validating
  webhook (operator chart 1.0.5; the umbrella sets
  `operator.webhook.enabled=true`, the chart default is `false`)
  covers **eight** of the nine `agents.weftplane.io` kinds (`sandboxruns` is
  not gated), excludes `weftplane-system` and the operator release namespace,
  and validates CR schema, digest pinning, referentials, and
  placeholder/variable consistency. `failurePolicy` defaults to `Fail`.
  It does **not** evaluate policy.
- **Admission (Gate policy webhook)**: gate chart 1.0.3+ ships
  `weftplane-gate-policy.weftplane.io` (`webhook.enabled=true` +
  `gate.tls.secretName` — the umbrella wires `gate-serving-tls`),
  matching CREATE/UPDATE on `agentreleases`, `agentdefinitions`, and
  `mcpartifacts` in all namespaces, `failurePolicy: Fail`, and
  `sideEffects: NoneOnDryRun` (gate 1.0.4+). It evaluates policy and denies
  fail-closed at the API boundary — the object is never created. Gate
  resolves the admission identity through Core
  (`iam.k8s_identity_mappings`): an unmapped principal is denied
  `gate.baseline.identity-mapped` (see [Installation](installation.md)),
  and absent a matching allow policy the denial is
  `gate.baseline.default-deny` (packs, §4.1). The denial message shape
  names the failing rule: `denied by baseline: …` (or `policy-pending:
  denied by baseline: …` while a publish record is pending),
  `denied by policy: gate.baseline.default-deny (no matching policy for
  this action)`, or `denied by policy: <rule ids>` for a pack rule
  denial. Gate <= 1.0.2 ships no such webhook, so writes are accepted
  but never evaluated. Gate's NetworkPolicy (`gate.networkPolicy.enabled=true`)
  admits the apiserver to port 9443 from `gate.networkPolicy.apiserverIngressCIDR`,
  which defaults to all sources — pin it to your control-plane CIDR in
  production.
- **Core enforcement-presence probe (§7.9)**: Core **always** lists the
  ValidatingWebhookConfigurations and requires one with `failurePolicy:
  Fail` covering `agentreleases` CREATE/UPDATE; only the reachability leg
  varies. With `CORE_GATE_URL` set (the umbrella wires
  `core.config.gateURL=https://weftplane-gate:9443`), Core issues an HTTPS
  `GET <gate>:9443/healthz`, verified against `CORE_GATE_CA` when set (the
  decide-channel PEM; **Core 1.0.5** accepts a PEM body or a mounted-Secret
  path, 1.0.4 a PEM body only). With `CORE_GATE_CA` empty or unparsable the
  probe keeps the system-root client — verification then fails (fail-closed,
  never an insecure skip). Core <= 1.0.3 verifies the platform-CA-signed
  cert against system roots and reports absent. With `CORE_GATE_URL` empty,
  the reachability leg is a TCP dial to the VWC's Service endpoint.
  `core_policy_admission_present` is 1 only while the probe passes; it runs
  at startup and every 5 minutes. While it fails, Core's own
  AgentRelease-creating API refuses with 503 `policy-enforcement-absent`
  unless the **Core** chart sets `core.config.policyEnforced: "false"`
  (`POLICY_ENFORCED`) — the documented standalone bypass, set as a
  **string** (values file `policyEnforced: "false"` or
  `--set-string core.config.policyEnforced=false`; a bare
  `--set core.config.policyEnforced=false` is boolean false and renders
  no env var — silent no-op). The Operator chart's `policy.source: none`
  only skips its own render gate; it does not change Core's refusal.
- **Status**: on allow, Gate's condition writer stamps `PolicyCompliant`
  (`reason: PolicyAllowed`) on the CR status **after** admission — on by
  default; the stamp is asynchronous. The umbrella default is
  `gate.conditionWriter.namespaces=[]`, which binds the writer's Role
  nowhere: add each namespace you onboard agents in
  (`--set gate.conditionWriter.namespaces={wp-demo,wp-prod}`). For
  operator-materialized per-run namespaces (`wp-sbx-*`) that no static list
  can name, set `gate.conditionWriter.clusterScoped=true` instead. Writer-off
  plus a `require-approval` verdict parks forever. With
  `operator.policy.source=gate` the Operator waits for `PolicyCompliant=True`
  and parks the resource `Ready=False, reason=PolicyBlocked` when the
  condition is absent.
- **Runtime**: compiled policy distributes over mTLS to `gate.policyClients`
  principals (default `sa/gateway`) — the Gateway pulls the compiled
  document for run-lease evaluation. Entries are byte-exact principal
  strings (`sa/gateway` or a full SPIFFE URI) and only mount when a
  client CA is configured on Gate's serving secret (the umbrella's
  `gate-serving-tls` carries `ca.crt`).
- **Sandbox contexts**: namespaces labeled `weftplane.io/sandbox=true`
  evaluate under a sandbox context (baseline rules enforced, approval
  workflows skipped) when `gate.namespaceClass.enabled=true` — off by
  default, which leaves the class unresolved and approvals enforced
  everywhere.

## 5. Gateway runtime

- **Provider keys** live in dedicated Secrets named
  `wp-{workspace}-{provider}` in the `gateway.keysNamespace` (default
  `weftplane-keys`), labeled `weftplane.io/gateway-credential` and
  `workspace-id`. The Gateway reads them at request time; rotating a key
  is a Secret update. A fresh install starts with none — add provider keys
  before runs can infer.
- **Model profiles referencing `provider: Gateway`** render against
  `operator.adapters.kagent.gatewayEndpoint` (the Gateway's
  OpenAI-compatible endpoint). An empty value fail-closes every such
  profile at render.
- **Rate limits** are per-replica, chart-exposed under `gateway.rateLimits`
  (defaults: 600 model req/workspace, 120/release, 400k tokens/min, 10
  concurrent/release, 200/workspace, 300 MCP req/workspace, 60/release,
  120 A2A req/workspace, 30 token exchanges/caller). The MCP and A2A defaults
  apply to the live A2A/MCP routes in Gateway 1.0.2.
- **Body capture** is off by default (`gateway.bodyCaptureDefault=false`) —
  request/response bodies may contain prompts and tool output; enable
  deliberately, per route.
- **Egress** is governed by the Gateway's NetworkPolicy, which allows **any**
  destination on port 443 whenever `gateway.providerEgress` is non-empty. The
  `providerEgress` list (default: the major model-provider API hosts) is
  informational — it documents the intended provider endpoints for air-gap
  mirroring; it is **not** an enforcement allowlist. The umbrella sets
  `gateway.networkPolicy.apiserverPodPorts: [6443]` and pins its destinations
  with `gateway.networkPolicy.apiserverPodCIDRs: [0.0.0.0/0]` (one `ipBlock`
  per CIDR, IPv4 or IPv6), rendered only when `leaseKeys.secretName` is set,
  so post-DNAT CNIs (Calico/Canal Service `:443` → node `:6443`) reach the
  apiserver. `[0.0.0.0/0]` is an explicit any-destination opt-in — pin it to
  the cluster's node/pod CIDR(s) in production. The gateway chart fails
  render if `apiserverPodPorts` is non-empty and `apiserverPodCIDRs` is empty;
  `apiserverPodPorts: []` opts out on CNIs that preserve 443. Restrict egress
  with an upstream egress proxy or a cluster-level policy.
- **Internal URLs must carry schemes.** A schemeless `gate.url`
  (`host:9443`) parses without error but every policy fetch dies
  client-side with zero logs — always write `https://…` (see
  [Troubleshooting](troubleshooting.md#every-run-denies-policy-unavailable-and-the-gateway-log-is-silent)).
- **Umbrella wiring.** The umbrella sets
  `gateway.gate.url=https://weftplane-gate:9443`,
  `gateway.lens.ingestURL=http://lens-ingest:4318/v1/ingest/usage`, and
  `gateway.postgres.host=weftplane-postgres` (embedded Postgres). The
  internal 9443 listener is mTLS-only and gets its server cert and client CA
  from the bootstrap hook (`gateway-internal-tls` +
  `gateway-internal-client-ca`). The agent-facing 8443 listener is plaintext
  in-cluster by default (`gateway.agentTls.secretName=""`); the umbrella's
  Ingress terminates TLS for external callers. Set
  `gateway.agentTls.secretName` to a serving secret if you need TLS on 8443
  directly; nginx/ALB presets then switch the Gateway backend to `HTTPS`, while
  with istio you must add a DestinationRule (`trafficPolicy.tls.mode: SIMPLE`,
  with SNI/caCertificates as appropriate) for the Gateway Service — the same
  requirement as Studio, and the chart does not render one.
