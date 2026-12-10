# Configuration

Day-1 configuration after the charts are up: workspaces, projects, and
identities; agent runtimes (including bring-your-own images); Lens telemetry
bindings; and Gate policy. Install mechanics live in
[Installation](installation.md); rotation and upgrades live in
[Administration](administration.md).

## 1. Workspaces, projects, and roles

A fresh install has workspace `default` with project `default` (created by
the bootstrap checklist during first login — see
[Installation §9](installation.md#9-first-run-admin)). Workspaces are the
tenancy boundary: role bindings, policy packs, budgets, and telemetry
bindings all scope to one.

Workspace administration is **not** in `wftctl` — manage it through the
Core REST API (all routes under `/v1`, authenticated with an API token or
session) or the Console. The patterns below are the ones every install
needs.

### 1.1 Service accounts and tokens

Create a service account, then issue it an API token (tokens carry
mandatory expiry — default 90 days, capped at 365).

The curls below send `$WFTCTL_TOKEN` — a platform-admin bearer token
exported in your shell. On a fresh install the bootstrap token is the
only unauthenticated credential: redeem it once at
`POST /v1/auth/bootstrap/session` with body
`{"token":"<wfp_boot_…>","client":"cli"}` and export the returned
`accessToken` (short-lived; the redemption burns the single-use token,
so use it for REST calls or `wftctl login --bootstrap-token`, not
both). Service accounts cannot hold `admin` or `approver` (human-only
roles), so there is no durable platform-admin service-account token —
platform-admin operations use a human session or the bootstrap-redeemed
access token. Durable automation uses a workspace-scoped service account
bound `publisher` (below). `wftctl`'s interactive session JWT is
keyring-wrapped and cannot be pasted as a bearer token.

```sh
# 1. Create the service account — workspace is in the path, not the body.
curl -X POST https://<core-address>/v1/workspaces/<workspace>/service_accounts \
  -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
  -d '{"name":"<sa-name>"}'

# 2. Mint its API token (default expiry 90 days, max 365).
curl -X POST https://<core-address>/v1/workspaces/<workspace>/service_accounts/<sa-uuid>/tokens \
  -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
  -d '{"name":"<token-name>"}'
# -> {"token":"wfp_…", ...} — shown once, never re-emitted; store 0600.
```

The create response carries the account's **UUID** — keep it; role bindings
want the UUID, not the name. Bind it to a role (§1.2) before minting;
`token.create` is what lands in the audit log. `wftctl login` sessions
are separate: `wftctl` persists a wrapped credential in your OS keyring and
refreshes its short-lived access JWT (15–60 min) automatically — never paste
the raw keyring value as a bearer token (it is wrapped; see
[Troubleshooting](troubleshooting.md#raw-keyring-value-401s)).

### 1.2 Role bindings

Bind a subject to a role in a workspace:

```sh
curl -X POST https://<core-address>/v1/workspaces/<workspace>/role_bindings \
  -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
  -d '{"scope":"workspace","role":{"name":"publisher"},"subject":{"type":"service_account","id":"<sa-uuid>"}}'
```

Two rules reject malformed binds with a 422:

- `subject.type` is `user`, `group`, or `service_account` (not `sa`).
- `subject.id` is the subject's **UUID**, not its name.

One more constraint is policy, not syntax: **service accounts cannot hold
`admin` or `approver`** — those roles are human-only. Grant a service
account `publisher` (workspace scope) for automation; `whoami` as a service
account returns 403 on platform surfaces (expected) while workspace-scoped
calls succeed.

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

Registration mints the cluster record and a **single-use `wfp_abt_`
agent-bootstrap token in one transaction** (distinct from the admin
`wfp_boot_` token):

```sh
curl -X POST https://<core-address>/v1/clusters \
  -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
  -d '{"name":"<cluster-name>"}'
```

List clusters and check their connection status at any time:

```sh
curl -H "Authorization: Bearer $WFTCTL_TOKEN" https://<core-address>/v1/clusters
# [{"id":"…","name":"<cluster-name>","status":"connected","lastSeen":"…"}]
```

`status` flips to `connected` once the Agent's control stream is up, with
`lastSeen` refreshing as the agent heartbeats. The full staging +
install procedure is [Installation §8](installation.md#8-cluster-registration-and-the-agent);
the bootstrap token burns at first registration — if the Agent crashes
before persisting its credential, mint a fresh token rather than reusing it.

### 2.2 Bring your own agent runtime

The Operator's custom-agent adapter renders releases onto **your** runtime
image instead of a bundled one. The contract your image must implement:

1. **Digest pin.** Set `adapters.customAgent.runtimeImage` (and
   `pullerImage`) to an index digest — `name@sha256:<64 hex>`. A floating
   tag fail-fasts the Operator at startup; the same single runtime pin is
   shared with the kadapter's Harness workload image and the sandbox lane
   (`sandbox.enabled`), and is rotated together.
2. **Bootstrap descriptor.** The runtime receives its bootstrap bundle via
   the `KAGENT_BOOTSTRAP_JSON` environment variable — a descriptor carrying
   the control-plane URL, revision, and content sha256. Load (or fetch,
   30-second budget) the bundle — config JSON plus agent card — into
   durable storage (the conventional path is `/data/kagent/bootstrap`).
3. **Readiness.** Serve `GET /readyz` on **port 8081, hardcoded** — the
   wakeup probe gates Ready on it. After ready, serve your agent's A2A
   contract (the shipped runtime serves A2A v0.3.0 on 8080).
4. **Command.** `adapters.kagent.harness.workloadCommand` is required and
   non-empty (render-time CEL rule): it must be a valid command inside your
   runtime image. `workloadArgs` overrides args; `env` carries non-secret
   literals only — a credential-shaped env name fails the render, and
   secrets always ride Secret references.

Reserved env names in the actor environment (`KAGENT_CONFIG_JSON`,
`KAGENT_AGENT_CARD_JSON`, `SSL_CERT_FILE`, …) are owned by the platform —
an actor gets at most 32 env vars, so budget accordingly.

For the kagent adapter instead, the Substrate (WorkerPool + Harness) is an
external prerequisite the chart does not install — deploy it with the
kagent CLI or your own tooling, then point `adapters.kagent` at it.

## 3. Lens telemetry

### 3.1 OTLP trace ingest bindings

OTLP ingest is **fail-closed until you configure bindings** — a fresh
install logs `OTLP disabled: no ingest bindings configured` and the
Console's Lens pages stay empty (that is "no data", not an error; usage-v1
ingest is live by default regardless).

A binding says: a sender presenting `<token>` may ingest spans for cluster
`<cluster-name>`, attributed to workspace `<workspace-uuid>`. Set the
`otlpBindings` chart value to a JSON array:

```sh
helm upgrade lens oci://ghcr.io/weftplane/weftplane-lens \
  --version 1.0.1 -n weftplane --reuse-values \
  --set otlpBindings='[{"token":"<ingest-token>","cluster":"<cluster-name>","workspace_id":"<workspace-uuid>"}]'
```

- The value renders into the shared `lens-ingest-token` Secret under the
  `otlp-bindings` key (token material never lands in the Deployment spec).
- Use a dedicated long random token per binding (any string) — senders
  present it as the bearer on OTLP requests. The shared usage-ingest token
  in the same Secret (`token` key) is what the **Gateway** uses for usage
  records; bindings are for OTLP senders such as agent instrumentation or
  a collector.
- The ingest listeners are `lens-ingest:4318` (OTLP/HTTP; `POST
  /v1/traces`) and `4317` (OTLP/gRPC). A quick probe after configuring:

  ```sh
  kubectl -n weftplane port-forward svc/lens-ingest 4318:4318
  curl -s -X POST localhost:4318/v1/traces \
    -H "Authorization: Bearer <ingest-token>" -H 'Content-Type: application/json' \
    --data-binary @test-traces.otlp.json     # 200 = binding accepted
  ```

- Changing `otlpBindings` is a Secret-key change under an unchanged
  Deployment spec — restart the Lens pods afterwards or the new binding
  set is not picked up (see
  [Administration §7.1](administration.md#71-upgrades)).

### 3.2 Query tokens (Console integration)

The 9443 query API opens only when **both** `queryTokens` (JSON array of
`{"token","class","scopes"}`) and `cursorKey` (≥ 32 chars) are set. The
token grammar fails closed at Lens load: `class` is `human` (bearer
callers such as the Console's backend) or `internal` (mTLS service
callers), and each scope is `platform`, `workspace:{uuid}`, or
`project:{uuid}` — a bare `*` is rejected. Pass the array as an
escaped-comma `--set` string (the working form is in
[Installation §6.6](installation.md#66-lens)); `--set-json` fails because
the template pipes the raw string through `| quote`. The
Console's Lens integration needs one platform-scope query token — stage it
as the Secret named by the Console chart's `lens.queryTokenSecret` (default
key `lens-query-token`); the token stays in the Console backend and the SPA
never sees it.

## 4. Gate policy

Policy evaluation for deploys is Gate's evaluation pipeline; with
`policy.source=gate` the Operator renders a release only once Gate has
stamped `PolicyCompliant=True` on it (the default `none` runs a
standalone Operator with no policy evaluation — an explicit trade-off the
chart warns about). Two validating webhooks are in play: the Operator's
schema webhook (chart >= 1.0.2) validates CR schema and pinning only and
does **not** evaluate policy; Gate's policy webhook (chart >= 1.0.3)
evaluates policy and denies fail-closed at the API boundary. Both are
described in §4.3.

### 4.1 Policy packs

Gate loads policy packs from the file named by `policyPacksFile` — a JSON
array of `{"name", "mode", "rules": [...]}`. The chart wires that value
as the `GATE_POLICIES_FILE` env var only — it does not mount a file. To
use packs in this release, add a ConfigMap-backed volume and mount to
the Gate Deployment yourself (or bake the file into an image). The
documented install is baseline-only; signature enforcement additionally
needs such a pack plus the `roots` material (§4.2). Modes observed in
practice:

- `deny` — hard-deny matching resources.
- `require-approval` — matching resources park until an approval is
  granted (Gate's approvals inbox; the Console surfaces it).
- `hard` with a signature mode (e.g. cosign) — matching resources must
  carry a valid signature.

Absent a pack, the baseline invariants plus default-deny enforce. The
fail-closed rule is absolute: **a rule that cannot be evaluated denies** —
an unevaluable policy is never a pass.

### 4.2 Signature-verification trust roots

Signature rules additionally need the `roots` block: a cosign keyring
file, Rekor/Fulcio bundles, an identity allowlist, and OCI pull
credentials (`roots.existingSecret` mounts them). Without the needed root
material the signature rule denies unevaluated — configure roots before
turning on signature modes.

### 4.3 Where policy attaches

- **Admission (operator schema webhook)**: the Operator's validating
  webhook (operator chart >= 1.0.2, `webhook.enabled=true` — see
  [Installation §6.3](installation.md#63-operator)) covers **eight** of
  the nine `agents.weftplane.io` kinds (`sandboxruns` is not gated),
  excludes `weftplane-system` and the operator release namespace, and
  validates CR schema, digest pinning, referentials, and
  placeholder/variable consistency. `failurePolicy` defaults to `Fail`.
  It does **not** evaluate policy.
- **Admission (Gate policy webhook)**: gate chart >= 1.0.3 ships
  `weftplane-gate-policy.weftplane.io` (`webhook.enabled=true` +
  `tls.secretName`), matching CREATE/UPDATE on `agentreleases`,
  `agentdefinitions`, and `mcpartifacts` in all namespaces,
  `failurePolicy: Fail`. It evaluates policy and denies fail-closed at
  the API boundary — the object is never created, and the denial message
  carries the prefix `policy-pending: denied by baseline: …`. Gate
  <= 1.0.2 ships no such webhook, so writes are accepted but never
  evaluated.
- **Status**: on allow, Gate's condition writer stamps `PolicyCompliant`
  (`reason: PolicyAllowed`) on the CR status **after** admission — on by
  default; the stamp is asynchronous. Writer-off plus a
  `require-approval` verdict parks forever. With `policy.source=gate` the
  Operator waits for `PolicyCompliant=True` and parks the resource
  `Ready=False, reason=PolicyBlocked` when the condition is absent.
- **Runtime**: compiled policy distributes over mTLS to `policyClients`
  principals (default `sa/gateway`) — the Gateway pulls the compiled
  document for run-lease evaluation. Entries are byte-exact principal
  strings (`sa/gateway` or a full SPIFFE URI) and only mount when a
  client CA is configured on Gate's serving secret.
- **Sandbox contexts**: namespaces labeled `weftplane.io/sandbox=true`
  evaluate under a sandbox context (baseline rules enforced, approval
  workflows skipped) when `namespaceClass.enabled=true` — off by default,
  which leaves the class unresolved and approvals enforced everywhere.

## 5. Gateway runtime

- **Provider keys** live in dedicated Secrets named
  `wp-{workspace}-{provider}` in the `keysNamespace` (default
  `weftplane-keys`), labeled `weftplane.io/gateway-credential` and
  `workspace-id`. The Gateway reads them at request time; rotating a key
  is a Secret update. A fresh install starts with none — add provider keys
  before runs can infer.
- **Model profiles referencing `provider: Gateway`** render against
  `adapters.kagent.gatewayEndpoint` (the Gateway's OpenAI-compatible
  endpoint). An empty value fail-closes every such profile at render.
- **Rate limits** are per-replica, chart-exposed under `rateLimits`
  (defaults: 600 model req/workspace, 120/release, 400k tokens/min, 10
  concurrent/release, 200/workspace, 300 MCP req/workspace, 60/release,
  120 A2A req/workspace, 30 token exchanges/caller).
- **Body capture** is off by default (`bodyCaptureDefault=false`) —
  request/response bodies may contain prompts and tool output; enable
  deliberately, per route.
- **Egress** is allowlisted by `providerEgress` (default: the major model
  provider API hosts); air-gapped installs mirror those endpoints.
- **Internal URLs must carry schemes.** A schemeless `gate.url`
  (`host:9443`) parses without error but every policy fetch dies
  client-side with zero logs — always write `https://…` (see
  [Troubleshooting](troubleshooting.md#every-run-denies-policy-unavailable-and-the-gateway-log-is-silent)).
