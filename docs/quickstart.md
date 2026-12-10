# Quickstart

The happy path from zero to a working Weftplane: one management cluster, one
Postgres, nine Helm releases, a logged-in admin, and one attached workload
cluster. Every command is copy-pasteable — replace `<placeholders>` and the
few `<strong-password>` / `<32+-char-random>` values with your own. The full
value surface, verification detail, and air-gap notes are in
[Installation](installation.md); day-2 operation is in
[Administration](administration.md).

Assumptions for this path (all adjustable in [Installation](installation.md)):

- Everything installs into the namespace `weftplane`; workload clusters use
  `wp-*` namespaces. The datastores can live in a `weftplane-infra`
  namespace of their own — a complete reference deployment (TLS Postgres
  16 + a self-hosted OCI backend) is in
  [Appendix: Datastore and backend reference](appendix-datastore.md).
- One Postgres 14+ instance serves all components (each component owns its
  own schema and role).
- A Linux/macOS shell with `kubectl`, `helm` 3.8+, `openssl`, and `wftctl`
  1.0.2 on `PATH`, pointed at your cluster.

## 1. Provision the datastore

One Postgres instance, one owner role, one login role per component:

```sql
CREATE EXTENSION IF NOT EXISTS pgcrypto;   -- needed for the backend htpasswd below

CREATE ROLE wp_ddl NOLOGIN;
CREATE ROLE wp_core     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_gate     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_registry LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_lens     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_gateway  LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_studio   LOGIN CREATEROLE PASSWORD '<strong-password>' IN ROLE wp_ddl;
GRANT CREATE ON DATABASE postgres TO wp_core, wp_gate, wp_registry, wp_lens, wp_gateway, wp_studio;
```

Apply the Registry schema by hand (the server does not self-apply it):
`migrations/001_registry_schema.sql` and `002_idempotency.sql` from the
[weftplane-registry repo](https://github.com/weftplane/weftplane-registry).

## 2. Generate key material

```sh
# ES256 signing key for Core (kid = first 12 hex of SHA-256 over the pubkey DER)
openssl ecparam -name prime256v1 -genkey -noout -out signing.pem
openssl pkey -pubout -outform DER < signing.pem | openssl sha256 | awk '{print $NF}' | cut -c1-12 > kid.txt

# A CA and a leaf covering every name Core is served as — the Agent
# dials the in-cluster FQDN, so the .cluster.local SAN is not optional
openssl ecparam -name prime256v1 -genkey -noout -out ca.key
openssl req -x509 -new -key ca.key -out ca.crt -days 3650 -subj "/CN=weftplane-ca"
openssl ecparam -name prime256v1 -genkey -noout -out core.key
openssl req -new -key core.key -subj "/CN=weftplane-core" -out core.csr
printf 'subjectAltName=DNS:weftplane-core,DNS:weftplane-core.weftplane.svc,DNS:weftplane-core.weftplane.svc.cluster.local,DNS:localhost,IP:127.0.0.1\n' > san.cnf
openssl x509 -req -in core.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out core.crt -days 3650 -extfile san.cnf

# Agent-issuing CA — Core signs each workload agent's credential with it
openssl ecparam -name prime256v1 -genkey -noout -out agent-ca.key
openssl req -x509 -new -key agent-ca.key -out agent-ca.crt -days 3650 -subj "/CN=weftplane-agent-ca"

# Core's client leaf for Gate mTLS — staged as CORE_GATE_CLIENT_CERT;
# its CN is pinned byte-exactly (Core dials Gate as sa/core)
openssl ecparam -name prime256v1 -genkey -noout -out client-gate.key
openssl req -new -key client-gate.key -subj "/CN=sa\/core" -out client-gate.csr
openssl x509 -req -in client-gate.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out client-gate.crt -days 3650
```

```sh
# Gate's client leaf (Gate dials Core as sa/gate; staged as gate-core-client)
openssl ecparam -name prime256v1 -genkey -noout -out gate.key
openssl req -new -key gate.key -subj "/CN=sa\/gate" -out gate.csr
openssl x509 -req -in gate.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out gate.crt -days 3650
```

The remaining secrets follow the same recipes — client leafs (CN
`sa/<component>`: `sa/core` for Core→Gate, `sa/gate` for Gate→Core,
`sa/gateway` for Gateway→Gate; escape the slash, `-subj "/CN=sa\/core"`),
per-component TLS, and the full matrix (every Secret, its keys, and which
chart consumes it) is in
[Installation §5](installation.md#5-secrets-to-stage-before-install).

## 3. Stage the secrets

DSNs and key material ride pre-provisioned Secrets; charts never take a
password as a plain value. Write token material with `printf '%s'` —
`echo` appends a newline, and hash-checked values are compared raw
(Core 1.0.3+ trims, older releases do not):

```sh
kubectl create namespace weftplane
kubectl create namespace weftplane-system   # charts render namespaced RBAC here (Gate's sandboxruns Role, Core's sandbox Role) — create it first

kubectl -n weftplane create secret generic weftplane-core-db \
  --from-literal=url='postgres://wp_core:<strong-password>@<postgres-host>:5432/postgres?sslmode=require'
kubectl -n weftplane create secret generic weftplane-core-signing \
  --from-file=pem=signing.pem --from-literal=kid="$(cat kid.txt)"
kubectl -n weftplane create secret generic weftplane-core-tls \
  --from-file=tls.crt=core.crt --from-file=tls.key=core.key --from-file=ca.crt=ca.crt
kubectl -n weftplane create secret generic core-spoke-clients \
  --from-literal=CORE_GATE_CLIENT_CERT="$(cat client-gate.crt)" \
  --from-literal=CORE_GATE_CLIENT_KEY="$(cat client-gate.key)" \
  --from-literal=CORE_GATE_CA="$(cat ca.crt)" \
  --from-literal=CORE_AGENT_CA_CERT="$(cat agent-ca.crt)" \
  --from-literal=CORE_AGENT_CA_KEY="$(cat agent-ca.key)" \
  --from-literal=CORE_FLEET_CLIENT_CERT="$(cat client-gate.crt)" \
  --from-literal=CORE_FLEET_CLIENT_KEY="$(cat client-gate.key)" \
  --from-literal=CORE_FLEET_CA="$(cat ca.crt)"

kubectl -n weftplane create secret generic registry-db \
  --from-literal=dsn='postgres://wp_registry:<strong-password>@<postgres-host>:5432/postgres?sslmode=require'
kubectl -n weftplane create secret generic registry-backend \
  --from-literal=backend-username=<backend-username> \
  --from-literal=backend-password=<strong-password>
```

Stage the remaining components' secrets the same way (`*-db` DSNs, Gate
and Fleet serving TLS, the Gate→Core client pair `gate-core-client` +
Core's client-CA bundle `core-client-ca`, the Fleet signing-key Secret
`weftplane-fleet-signing-key`, the Gateway `internalTls` trio, Gate's
cosign roots (`gate-roots` + `gate-oci-creds` — the same backend
credentials; keypair recipe in §5) — the exact list is
[Installation §5](installation.md#5-secrets-to-stage-before-install).

The complete copy-pasteable staging commands for every remaining Secret
(serving TLS leaves, DSNs, lease keys, the Lens query token, the Studio
principal) are in Installation §5.

## 4. Install the charts (in order)

```sh
helm install registry oci://ghcr.io/weftplane/weftplane-registry \
  --version 1.0.2 -n weftplane \
  --set backend.kind=distribution --set backend.url=<your-oci-backend-url> \
  --set backend.existingSecret=registry-backend --set postgres.existingSecret=registry-db

helm install gate oci://ghcr.io/weftplane/weftplane-gate \
  --version 1.0.4 -n weftplane \
  --set fullnameOverride=weftplane-gate \
  --set registry.url=http://weftplane-registry.weftplane.svc.cluster.local:8080 \
  --set core.url=https://weftplane-core.weftplane.svc.cluster.local:9443 \
  --set core.tls.existingSecret=gate-core-client --set core.tls.clientCASecret=core-client-ca \
  --set tls.secretName=gate-serving-tls --set tls.clientCAKey=ca.crt \
  --set conditionWriter.clusterScoped=true \
  --set roots.existingSecret=gate-roots --set roots.keyringFile=/etc/weftplane-gate/roots/keyring.pem \
  --set roots.ociBackend=<your-oci-backend-url> --set roots.ociCredentialsSecret=gate-oci-creds \
  --set postgres.existingSecret=gate-db

helm install operator oci://ghcr.io/weftplane/weftplane-operator \
  --version 1.0.2 -n weftplane --set webhook.enabled=true --set policy.source=gate

helm install core oci://ghcr.io/weftplane/weftplane-core \
  --version 1.0.5 -n weftplane \
  --set config.registryURL=http://weftplane-registry.weftplane.svc.cluster.local:8080 \
  --set config.gateURL=https://weftplane-gate.weftplane.svc.cluster.local:9443 \
  --set config.fleetURL=https://weftplane-fleet.weftplane.svc.cluster.local:9443 \
  --set tls.existingSecret=weftplane-core-tls \
  --set 'extraEnvSecrets[0]=core-spoke-clients'

helm install fleet oci://ghcr.io/weftplane/weftplane-fleet \
  --version 1.0.2 -n weftplane \
  --set apiTLS.existingSecret=fleet-tls --set networkPolicy.coreNamespace=weftplane

helm install lens oci://ghcr.io/weftplane/weftplane-lens \
  --version 1.0.1 -n weftplane \
  --set fullnameOverride=weftplane-lens \
  --set database.urlSecret=lens-db \
  --set 'queryTokens=[{"token":"<query-token>"\,"class":"human"\,"scopes":["platform"]}]' \
  --set cursorKey=<32+-char-random>

helm install gateway oci://ghcr.io/weftplane/weftplane-gateway \
  --version 1.0.1 -n weftplane \
  --set fullnameOverride=weftplane-gateway \
  --set gate.url=https://weftplane-gate.weftplane.svc.cluster.local:9443 \
  --set gate.clientCertSecret=gateway-gate-client --set gate.caSecret=gate-serving-ca \
  --set agentTls.secretName=gateway-agent-tls \
  --set internalTls.secretName=gateway-internal-tls --set internalTls.clientCASecret=gateway-internal-ca \
  --set postgres.host=<postgres-host> --set postgres.database=postgres \
  --set postgres.credentialsSecret=gateway-db-creds \
  --set 'networkPolicy.gateCoreEgressNamespaces[0]=weftplane' \
  --set clusterName=<this-clusters-name> --set leaseKeys.secretName=gateway-lease-keys

helm install console oci://ghcr.io/weftplane/weftplane-console \
  --version 1.0.5 -n weftplane \
  --set fullnameOverride=weftplane-console \
  --set lens.queryUrl=http://lens-api.weftplane.svc.cluster.local:9443 \
  --set lens.egressNamespace=weftplane \
  --set lens.queryTokenSecret=lens-query-token

helm install studio oci://ghcr.io/weftplane/weftplane-studio \
  --version 1.0.1 -n weftplane \
  --set fullnameOverride=weftplane-studio \
  --set tls.existingSecret=studio-tls --set database.existingSecret=studio-db \
  --set core.url=http://weftplane-core.weftplane.svc.cluster.local:8081 \
  --set core.servicePrincipal.existingSecret=studio-principal
```

Verify each release before moving to the next — the per-chart checks are in
[Installation §6](installation.md#6-per-component-install). At minimum:

```sh
kubectl get crds | grep -c agents.weftplane.io        # 9
helm list -n weftplane                                # all releases deployed
kubectl -n weftplane get pods                         # all Running/Ready
kubectl get validatingwebhookconfigurations           # both: the operator's schema VWC and weftplane-gate-policy.weftplane.io
```

## 5. First-run admin

Core mints a single-use, 24-hour admin token (`wfp_boot_` prefix) into the
`weftplane-core-bootstrap` Secret. For the REST calls in §6 you need a
bearer token, so redeem it over the API and run the bootstrap checklist
(workspace `default`, project `default`, admin binding for the session
principal) with the returned access token:

```sh
kubectl -n weftplane port-forward svc/weftplane-core 8081:8081 &
CORE=http://localhost:8081
BOOT_TOKEN=$(kubectl -n weftplane get secret weftplane-core-bootstrap -o jsonpath='{.data.token}' | base64 -d)   # single use, 24h TTL
TOKENS=$(curl -s -X POST "$CORE/v1/auth/bootstrap/session" -H 'Content-Type: application/json' --data @- <<EOF
{"token":"$BOOT_TOKEN","client":"cli"}
EOF
)
export WFTCTL_TOKEN=$(echo "$TOKENS" | jq -r .accessToken)
# checklist: workspace default, project default, admin binding for the session principal
curl -s -X POST "$CORE/v1/workspaces" -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' -d '{"name":"default"}'          # 409 = exists, adopt
curl -s -X POST "$CORE/v1/workspaces/default/projects" -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' -d '{"name":"default"}'
P=$(curl -s "$CORE/v1/whoami" -H "Authorization: Bearer $WFTCTL_TOKEN")
curl -s -X POST "$CORE/v1/workspaces/default/role_bindings" -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
  -d "{\"scope\":\"workspace\",\"role\":{\"name\":\"admin\"},\"subject\":{\"type\":\"$(echo "$P" | jq -r .principal.type)\",\"id\":\"$(echo "$P" | jq -r .principal.id)\"}}"
```

The bootstrap token is **single-use** and burned at redemption — do
**not** also run `wftctl login --bootstrap-token` afterwards. CLI
alternative: `wftctl login --bootstrap-token` performs the same checklist
and stores a refreshable session in the OS keyring (choose one path; use
it when you drive everything with `wftctl` and don't need a REST bearer).
The access token is short-lived (15 min); refresh with
`POST /v1/auth/sessions/refresh` body `{"refreshToken":"…"}` using the
refresh token returned alongside it. The bootstrap token itself is burned
at first redemption and cannot be redeemed again; a lost session needs a
freshly staged token ([Installation §9](installation.md#9-first-run-admin))
and a Core restart.

**Required next: map the Kubernetes identity.** Gate resolves the
admission identity through Core (`iam.k8s_identity_mappings`); an
unmapped write is denied with `gate.baseline.identity-mapped (admission
identity "system:admin" not resolved via the Core mapping)`. v1.0.x has
no REST or CLI endpoint for mappings, so insert the row directly in
Postgres. `principal_id` must be an active Core **user** — the
`principal.id` from `GET /v1/whoami` (the `$P` variable above), not a
service account (the FK references `iam.users`). Use the principal named
in the denial message for `k8s_principal` — `system:admin` on RKE2,
`kubernetes-admin` on kubeadm, `kind-kind` on kind:

```sh
kubectl -n weftplane-infra exec statefulset/weftplane-postgres -- \
  psql -U postgres -d postgres -c "insert into iam.k8s_identity_mappings (cluster_name,k8s_principal,principal_id,created_by) values ('<cluster-name>','<k8s-principal>','<user-uuid>','<user-uuid>') on conflict (cluster_name,k8s_principal) do update set principal_id=excluded.principal_id;"
```

That target is the Appendix datastore; adjust it if yours differs.
`psql -U postgres` is a superuser connection (the owning app role
`wp_core` can also insert); this direct DB write bypasses Core's audit
trail. Do not map a broad principal (`system:admin`) unless intended —
anyone who can assume it inherits that user's platform RBAC; prefer a
dedicated service account. Quote substituted values (or use `psql -v`),
and note the `on conflict … do update` reassigns silently. The
admission wire contract carries no cluster name, so mapping the same
Kubernetes principal to distinct users across clusters is ambiguous and
fails closed — use distinct principal strings per cluster if you need
that.

The Console's session-pickup login is disabled by chart default; enable it
with `--set pickupDisabled=0` (or configure OIDC) if you plan to log in
through the browser. For plain-HTTP (non-TLS) exposure of the Console, also
set `--set csp.upgradeInsecureRequests=false` — see
[Installation §7](installation.md#7-exposure).

## 6. Attach a workload cluster

1. Register it (Platform-admin scope) — the response carries a single-use
   `wfp_abt_` agent-bootstrap token. The curl uses `$WFTCTL_TOKEN`, the
   platform-admin bearer exported in §5. In these curls `<core-address>`
   is your exposed API endpoint (a TLS-terminating ingress/LB in front of
   Core's 8081); for the local quickstart use `$CORE`
   (`http://localhost:8081`):

   ```sh
   curl -X POST https://<core-address>/v1/clusters \
     -H "Authorization: Bearer $WFTCTL_TOKEN" \
     -H 'Content-Type: application/json' \
     -d '{"name":"<cluster-name>"}'
   ```

2. Stage the token and the hub CA in the target namespace, then install the
   Agent (steps and required values in
   [Installation §8](installation.md#8-cluster-registration-and-the-agent)).
3. Watch it connect:

   ```sh
   curl -H "Authorization: Bearer $WFTCTL_TOKEN" https://<core-address>/v1/clusters
   # [{"id":"...","name":"<cluster-name>","status":"connected","lastSeen":"..."}]
   ```

## 7. Smoke check the loop

```sh
wftctl get agents          # releases in project namespaces only (there is no `get releases`)
curl localhost:8081/healthz   # after kubectl -n weftplane port-forward svc/weftplane-core 8081:8081
```

The §5 port-forward on 8081 may still be running in the background —
reuse it, or re-open it with the command above.

Then prove the loop with a **pinless-inline `AgentDefinition`** — no
artifact reference. Two prerequisites apply on a baseline-only install:
complete the §5 identity mapping, and load the demo allow pack from
[Configuration §4.1](configuration.md#41-policy-packs) (ConfigMap +
Deployment patch + restart). Absent a matching policy, every matched
CREATE/UPDATE that passes the baseline is denied by
`gate.baseline.default-deny` — including pinless-inline definitions,
which are exempt from the digest/publish baseline only (artifact-bearing
writes with no Registry record are refused earlier by the baseline's
publish-committed rules).

With the pack loaded, on gate >= 1.0.3 the Operator's schema webhook
admits the apply and Gate's policy webhook evaluates it; Gate's condition
writer then stamps `PolicyCompliant=True` with `reason: PolicyAllowed` on
the CR status (the stamp is asynchronous — wait a few seconds). Prove it
with `kubectl -n wp-demo get agentdefinition smoke-inline -o yaml`. Use
`kubectl` for this check: `wftctl get agents` lists releases in project
namespaces only, so a definition-only smoke adds no row there — and a
release in `wp-demo` (not a project namespace) won't appear either.

An artifact-bearing release whose digest has no Registry publish record
is **admission-DENIED** on gate >= 1.0.3 — never created, no object to
park — with the baseline denial:

```text
Error from server: error when creating "smoke-release.yaml": admission webhook "policy.weftplane.io" denied the request: policy-pending: denied by baseline: gate.baseline.publish-committed (artifact digest unknown or stale in the Registry view (staleSeconds=0)); gate.baseline.not-tombstoned (tombstone state unknown: Registry view unavailable); gate.baseline.deploy-visible (visibility unknown: Registry view unavailable)
```

On older gate charts (<= 1.0.2, no policy webhook) the same apply is
accepted and then parks `Ready=False, reason=PolicyBlocked`. Either way
artifact-bearing releases cannot reach `PolicyCompliant` on v1.0.x —
publish orchestration is not implemented; see the limitation box in
[Installation §10](installation.md#10-smoke-checks). Rendering into a
runtime object additionally needs an Operator adapter enabled
(Administration §4.5) — with none, the release's `SyncFailed` condition
carries `AdapterMissing` while listing and stamping still work. A release
that parks is the
[Troubleshooting §3](troubleshooting.md#a-release-parks-waiting-for-a-policy-gate-decision-policycompliant-absent)
checklist; a create/update denied at admission is the Gate-webhook entry
there too.

Where to go next: [Installation](installation.md) for the complete value
surface and production posture, [Configuration](configuration.md) for
workspaces, agents, telemetry, and policy, and
[Troubleshooting](troubleshooting.md) when something refuses to boot.
