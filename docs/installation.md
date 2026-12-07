# Installation

This page walks through a production install of Weftplane **v1.0.1**: prerequisites, datastore provisioning, the per-component Helm charts, cluster registration, and first-run verification. For the deep reference on every values key, secret, and day-2 operation, see [Administration](administration.md).

## 1. Prerequisites

- **Kubernetes 1.33–1.35** — the supported N-2 window. The charts declare no `kubeVersion` constraint, so Helm will not stop you elsewhere, but other versions are not validated.
- **Helm 3.8+** (OCI registry support).
- **Postgres 14+** reachable from the cluster — Core, Registry, Gate, Lens, and the Gateway each take a DSN (the Gateway uses Postgres for its durable usage outbox).
- **`wftctl` 1.0.1** — from the [weftplane-cli v1.0.1 release](https://github.com/weftplane/weftplane-cli/releases/tag/v1.0.1). The release ships seven assets: `checksums.txt` plus `wftctl_1.0.1_{Darwin_arm64,Darwin_x86_64,Linux_arm64,Linux_x86_64}.tar.gz` and two Windows `.zip` archives. Download the archive for your platform, verify against `checksums.txt`, and unpack the `wftctl` binary onto your `PATH`; or `go install github.com/weftplane/weftplane-cli/cmd/wftctl@v1.0.1`. `wftctl version` must print `1.0.1` (and contract `c10-v1`) — a binary printing `dev` is not a release build.
- **An OIDC issuer** (recommended, not required) — without one, bootstrap-token and API-token auth still work.
- **Access to `ghcr.io/weftplane`** — charts and images are published to GHCR and pull **anonymously** (the org is public). Log Helm in (`helm registry login`) only for private mirrors.

### Tag semantics — read this first

Charts and images live in the same GHCR org but in **different tag spaces**:

- **Charts use bare semver:** `--version 1.0.1`. All ten chart package names are the full repository names: `weftplane` (umbrella), `weftplane-core`, `weftplane-registry`, `weftplane-gate`, `weftplane-operator`, `weftplane-fleet`, `weftplane-agent`, `weftplane-gateway`, `weftplane-lens`, `weftplane-console`.
- **Images use a `v`-tag:** `ghcr.io/weftplane/<image>:v1.0.1` (plus `:latest`). Never pull an image at bare `1.0.1` — that tag belongs to the chart. One naming exception: the Console **image** package is bare `console` (`ghcr.io/weftplane/console:v1.0.1`); `weftplane-console` is the chart only.

All component images are multi-arch (linux/amd64 + linux/arm64).

## 2. Datastore provisioning

Charts never take a database password as a plain value — all DSNs are supplied through Secrets (§5 of [Administration](administration.md)). Provision the datastores **before** installing the charts.

### Postgres (required)

One Postgres instance serves all components; each component owns its own schema and its own role, and no component writes to another's schema. The reference pattern:

```sql
-- Owner role: NOLOGIN; app roles inherit it. Component bootstraps run DDL
-- (CREATE TABLE/ALTER at startup), which needs object ownership that a
-- plain GRANT ALL does not provide.
CREATE ROLE wp_ddl NOLOGIN;

CREATE ROLE wp_core     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_gate     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_registry LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_lens     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_gateway  LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
-- Studio is a private platform component; provision its role only if you run it.
CREATE ROLE wp_studio   LOGIN CREATEROLE PASSWORD '<strong-password>' IN ROLE wp_ddl;

-- Bootstraps create their schemas/tables at startup: every app role needs
-- CREATE on the database, not just object grants.
GRANT CREATE ON DATABASE postgres TO wp_core, wp_gate, wp_registry, wp_lens, wp_gateway, wp_studio;
```

Each component gets its DSN via a Secret you stage before install:

| Service | Chart value | Secret key |
|---|---|---|
| Core | `database.existingSecret` (default secret `weftplane-core-db`) | `url` |
| Gate | `postgres.existingSecret` | `url` |
| Registry | `postgres.existingSecret` | `dsn` |
| Lens | `database.urlSecret` (or `database.url`; set exactly one) | `dsn` |
| Gateway | `postgres.host` + `postgres.credentialsSecret` | `username`, `password` |

Use TLS-carrying DSNs in production (`sslmode` values that disable encryption are dev-grade).

### Registry schema migrations

The Registry does **not** self-apply its schema. Before relying on it, apply `migrations/001_registry_schema.sql` and `002_idempotency.sql` from the [weftplane-registry repo](https://github.com/weftplane/weftplane-registry) with your normal migration tooling.

### OCI registry backend (optional)

For production, the Registry runs with `backend.kind=distribution` pointing at an OCI-compliant registry (GHCR, Harbor, ECR, or self-hosted `distribution`) — artifact blobs live there, catalog metadata in Postgres. If you self-host `distribution`:

- Protect it with **bcrypt** htpasswd auth. The `registry:2` image ships no `htpasswd` binary and `apr1` hashes silently fail auth (`401`), so generate the bcrypt entry elsewhere, e.g. with Postgres `pgcrypto`:

  ```sql
  CREATE EXTENSION IF NOT EXISTS pgcrypto;
  SELECT 'registry-user:' || crypt('<strong-password>', gen_salt('bf', 12));
  ```

  Write the output line into the distribution `htpasswd` file, and put the same credentials in the Registry chart's `backend.existingSecret` (keys `backend-username`, `backend-password`).

### ClickHouse (optional)

The reference install provisions a ClickHouse datastore (PVC-backed) alongside Postgres. **No released chart consumes ClickHouse yet** — Lens stores telemetry in Postgres, and a columnar store is a design-direction item. Provision it only if you want the datastore standing ahead of that direction; skipping it is safe.

## 3. Secrets to stage before install

Charts reference pre-provisioned Secrets; private key material is never chart-rendered. The full matrix (every Secret, its keys, and its consumer) is in [Administration §3](administration.md#3-datastores-and-secrets). At minimum, stage per component:

- **Core** — database DSN, ES256 signing key (`pem`, `kid`), TLS secret (`tls.crt`, `tls.key`, client-CA `ca.crt`), spoke-client credentials (supplied as an `extraEnvSecrets` Secret).
- **Gate** — serving TLS secret **with a client-CA key** (without it Gate refuses eval/audit/approval traffic on 9443), Gate→Core client keypair, Core's client-CA bundle, database DSN.
- **Operator** — none (enable `webhook.enabled=true` and `policy.source=gate` for full-platform installs).
- **Fleet** — signing-key Secret (`cosign.key`; **must exist before install** — the volume is always mounted) and `apiTLS` secret **with a client-CA key** (Fleet refuses to boot its TLS listener without one).
- **Agent** — bootstrap-token Secret and the platform-CA ConfigMap (both created by cluster registration, below), plus a PVC-backed StorageClass for its credential.
- **Lens** — database DSN; `queryTokens` and `cursorKey` values (the 9443 query listener never opens without both).
- **Gateway** — `agentTls` secret (8443), the **`internalTls` trio (9443 — required, see §5)**, Gate client cert + Gate serving CA, database credentials, lease keys, provider keys (`wp-{workspace}-{provider}` Secrets in the `keysNamespace`, default `weftplane-keys`).
- **Console** — Lens query-token Secret (key `lens-query-token`).

### Generating key material

All of the private material above is ordinary `openssl` output — no
special tooling. These commands were verified against macOS LibreSSL
(3.x) and current OpenSSL (3.x/4.x) alike. The one rule: keep the
**default named-curve form** for EC keys — never pass
`-param_enc explicit` (explicit parameters), which Go's EC parser
rejects.

**ES256 signing key** (Core `signing.existingSecret`, keys `pem` +
`kid`):

```sh
openssl ecparam -name prime256v1 -genkey -noout -out signing.pem
# -noout drops the EC PARAMETERS preamble: the Secret's `pem` value must
# start with the EC PRIVATE KEY block, or the server-side parse fails.
openssl pkey -pubout -outform DER < signing.pem | openssl sha256 | awk '{print $NF}' | cut -c1-12
```

Derive `kid` from the public key (first 12 hex chars of the SHA-256 of
the pubkey DER) rather than inventing one.

**Self-signed TLS with SANs** (the `tls.*` secrets):

```sh
openssl ecparam -name prime256v1 -genkey -noout -out ca.key
openssl req -x509 -new -key ca.key -out ca.crt -days 3650 -subj "/CN=weftplane-dev-ca"

openssl ecparam -name prime256v1 -genkey -noout -out tls.key
openssl req -new -key tls.key -subj "/CN=weftplane-core" -out tls.csr
printf 'subjectAltName=DNS:weftplane-core,DNS:weftplane-core.weftplane.svc,DNS:localhost,IP:127.0.0.1\n' > san.cnf
openssl x509 -req -in tls.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out tls.crt -days 3650 -extfile san.cnf
```

List every name the cert is served as in `subjectAltName` — the
in-cluster svc FQDN, `localhost`, and any node IPs clients dial.
(`openssl req -addext "subjectAltName=…"` is an alternative to the
extfile where supported.) SANs cannot be added after issuance: a leaf
missing the name a client dials fails verification.

**CA bundles.** A client-CA key (`ca.crt`) is simply the CA
certificate(s) that signed the client leafs; concatenate several CAs
into one bundle file when more than one issues clients.

Store private keys off-repo with `0600` permissions — charts only ever
reference the staged Secret by name.

## 4. Install order

Install in dependency order — **Registry → Gate → Operator (CRDs first) → Core → Fleet → Agent → Lens → Gateway → Console**. The umbrella chart (`oci://ghcr.io/weftplane/weftplane`) installs nothing and is not part of this flow.

## 5. Per-component install

All commands target the current release: charts `--version 1.0.1`, images `v1.0.1`.

### Registry

```sh
helm install registry oci://ghcr.io/weftplane/weftplane-registry \
  --version 1.0.1 -n weftplane \
  --set backend.kind=distribution \
  --set backend.url=<your-oci-backend-url> \
  --set backend.existingSecret=registry-backend \
  --set postgres.existingSecret=registry-db
```

`backend.kind` defaults to `memory` (data lost on restart — dev only). TLS is off by default; set `tls.secretRef` (keys `tls-cert`, `tls-key`) to enable it. Apply the schema migrations (§2) before first use.

### Gate

```sh
helm install gate oci://ghcr.io/weftplane/weftplane-gate \
  --version 1.0.1 -n weftplane \
  --set registry.url=http://weftplane-registry.weftplane.svc.cluster.local:8080 \
  --set core.url=https://weftplane-core.weftplane.svc.cluster.local:9443 \
  --set core.tls.existingSecret=gate-core-client \
  --set core.tls.clientCASecret=core-client-ca \
  --set tls.secretName=gate-serving-tls \
  --set tls.clientCAKey=ca.crt \
  --set policyClients=sa/gateway \
  --set postgres.existingSecret=gate-db \
  --set gateServiceAccount=system:serviceaccount:weftplane:weftplane-gate
```

Fail-closed by design: without `registry.url` every admission decision denies; without the client-CA key on the serving secret, Gate refuses eval/audit/approval traffic on 9443.

### Operator

```sh
helm install operator oci://ghcr.io/weftplane/weftplane-operator \
  --version 1.0.1 -n weftplane \
  --set webhook.enabled=true \
  --set policy.source=gate
```

Ships the **nine** `agents.weftplane.io` CRDs (`agentdefinitions`, `agentfleets`, `agentpolicies`, `agentprompts`, `agentreleases`, `agentskills`, `agentworkflows`, `mcpartifacts`, `sandboxruns`). The kagent and custom-agent adapters default off and fail fast at startup unless their images are digest-pinned.

### Core

```sh
helm install core oci://ghcr.io/weftplane/weftplane-core \
  --version 1.0.1 -n weftplane \
  --set config.registryURL=http://weftplane-registry.weftplane.svc.cluster.local:8080 \
  --set config.gateURL=https://weftplane-gate.weftplane.svc.cluster.local:9443 \
  --set config.fleetURL=https://weftplane-fleet.weftplane.svc.cluster.local:9443 \
  --set config.idpIssuer=<your-oidc-issuer> \
  --set tls.existingSecret=core-tls \
  --set extraEnvSecrets[0]=core-spoke-clients
```

`config.registryURL` is **required in-cluster** (Core fails fast without it); `config.gateURL` must be Gate's **admission** port 9443, not its ops 8081; `config.fleetURL` must be TLS if set.

### Fleet

```sh
helm install fleet oci://ghcr.io/weftplane/weftplane-fleet \
  --version 1.0.1 -n weftplane \
  --set apiTLS.existingSecret=fleet-tls \
  --set networkPolicy.coreNamespace=weftplane
```

Single replica is the supported topology (do not scale Fleet past one). The signing-key Secret must exist before install; Fleet state lives in the `weftplane-fleet-state` ConfigMap.

### Agent (workload clusters)

The Agent's **hub is Core**: `hub.endpoint` points at **Core's internal 9443 listener** (the ConnectRPC + agent hub) — via a TLS-passthrough ingress from the workload cluster to the management cluster. The Agent needs the registration token and the hub CA **before** install, so do [cluster registration](#7-cluster-registration) first.

```sh
kubectl create namespace wp-prod
kubectl -n wp-prod create secret generic weftplane-bootstrap --from-literal=token=<single-use-bootstrap-token>
kubectl -n wp-prod create configmap weftplane-platform-ca --from-file=ca.crt=<hub-ca.pem>

helm install agent oci://ghcr.io/weftplane/weftplane-agent \
  --version 1.0.1 -n wp-prod \
  --set hub.endpoint=<core-host>:9443 \
  --set cluster.name=<cluster-name> \
  --set networkPolicy.apiserverCidr=<apiserver-cidr> \
  --set networkPolicy.hubCidr=<hub-cidr> \
  --set rolebindingNamespaces={wp-prod}
```

Two keys trip everyone:

- **`cluster.name` must be set explicitly.** The chart comment suggesting that an unset name is read from the bootstrap Secret describes an unimplemented fallback — the Agent needs the name at boot. Make it the same name you registered via `POST /v1/clusters`.
- **`hub.endpoint` and the two egress CIDRs are required** (the render fails without them) unless `networkPolicy.allowAnyEgress=true` — pinned egress is the default and recommended posture.

The Agent persists its issued credential to a PVC — a dynamic provisioner is required, because the bootstrap token burns at registration and cannot be re-issued. `rolebindingNamespaces` must list every `wp-*` namespace that will receive delivered work (new namespaces later require a chart upgrade).

### Lens

```sh
helm install lens oci://ghcr.io/weftplane/weftplane-lens \
  --version 1.0.1 -n weftplane \
  --set database.urlSecret=lens-db \
  --set queryTokens=<json> \
  --set cursorKey=<32+-char-random>
```

The 9443 query listener **never opens** unless both `queryTokens` (JSON array of `{token, class, scopes}`) and `cursorKey` (≥ 32 chars) are set — the Console's Lens integration needs one of these platform-scope tokens. The chart renders the shared ingest Secret `lens-ingest-token` by default; the Gateway reads it by name.

### Gateway

```sh
helm install gateway oci://ghcr.io/weftplane/weftplane-gateway \
  --version 1.0.1 -n weftplane \
  --set gate.url=weftplane-gate.weftplane.svc.cluster.local:9443 \
  --set gate.clientCertSecret=gateway-gate-client \
  --set gate.caSecret=gate-serving-ca \
  --set agentTls.secretName=gateway-agent-tls \
  --set internalTls.secretName=gateway-internal-tls \
  --set internalTls.clientCASecret=gateway-internal-ca \
  --set postgres.host=<postgres-host> \
  --set postgres.credentialsSecret=gateway-db-creds \
  --set lens.ingestURL=http://lens-ingest.weftplane.svc.cluster.local:4318/v1/ingest/usage \
  --set lens.ingestTokenSecret=lens-ingest-token \
  --set lens.ingestNamespace=weftplane \
  --set lens.ingestPort=4318
```

**Port 9443 is mTLS-only in v1.0.1.** The internal listener requires the full `internalTls` trio — server cert/key Secret **and** client-CA Secret — and fails fast at startup without all of them (`WFP_INTERNAL_TLS_CERT`, `WFP_INTERNAL_TLS_KEY`, and `WFP_INTERNAL_TLS_CLIENT_CA` must all be set). Do not assume an unconfigured 9443 merely loses mTLS callers: the pod will not serve. The agent-facing 8443 listener behaves differently: leaving `agentTls.secretName` unset renders it plaintext with a loud warning (dev-only posture). Also set `leaseKeys.secretName` and `clusterName` (this cluster's own name) for run-lease tokens, and `lens.ingestURL` as the **full path** including `/v1/ingest/usage`.

### Console

```sh
helm install console oci://ghcr.io/weftplane/weftplane-console \
  --version 1.0.1 -n weftplane \
  --set lens.queryUrl=http://lens-api.weftplane.svc.cluster.local:9443 \
  --set lens.queryTokenSecret=lens-query-token
```

`core.url` defaults to Core's public 8081 listener; the browser never reaches Core directly (the Console backend proxies everything). `ingress.enabled` defaults true (class `nginx`, host `console.weftplane.local`, TLS off) — set `ingress.host` and TLS for production. Set `cookieSecure="0"` only for plain-HTTP demos.

### The umbrella chart is a skeleton

[`oci://ghcr.io/weftplane/weftplane`](https://github.com/weftplane/weftplane/tree/main/chart/weftplane) — and the `chart/weftplane/` in this repo — is a **skeleton by design**: it declares no dependencies, its `templates/` contains only a `NOTES.txt`, and it installs **no resources**. It exists for branding and future composition; the per-component charts above are the supported install path.

## 6. First-run admin

On a fresh install, **Core mints a single-use, 24-hour admin token** (`wfp_boot_` prefix, 256-bit, stored hash-only) and writes the plaintext only to the `weftplane-core-bootstrap` Secret in its own namespace — never to logs or events:

```sh
kubectl -n weftplane get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d   # single use, 24h TTL
wftctl login --bootstrap-token             # token is read at the no-echo prompt
```

`--bootstrap-token` is a boolean flag — the token is read from the prompt (or stdin via `wftctl login --bootstrap-token < token.txt`), never from a command-line argument. The login auto-executes the bootstrap checklist with the token's session — workspace `default` (created, or adopted if it exists), project `default` in it, and the `admin` role granted to `user:bootstrap-admin` (scope `workspace:default`) — then destroys the session; if a step fails, the session is kept and the remaining steps plus the error are printed. GitOps alternative: stage your own token in a Secret and point Core's chart at it via `bootstrap.existingSecret` — same single-use burn semantics. Then create real users and service accounts.

## 7. Cluster registration

To attach a workload cluster, register it from the management plane first:

1. **`POST /v1/clusters`** (Platform-admin scope) creates the cluster and a **single-use bootstrap token in one transaction** — no manual `psql` seeding is needed on v1.0.1.
2. Stage the token in the target namespace as the Secret the Agent chart expects: `cluster.bootstrapSecretRef`, default `weftplane-bootstrap`, key `token` (done in the agent install above).
3. Distribute the hub CA: the `hub.ca.configMapRef` ConfigMap (default `weftplane-platform-ca`, key `ca.crt`) must exist in the target namespace — the Agent refuses to boot TLS without it. There is no in-chart CA automation; distribute with your normal PKI process.
4. Install the Agent chart (§5).

Deleting or retiring the cluster in Core revokes its tokens and certificate immediately. The bootstrap token burns at first registration — if the Agent crashes before persisting its issued credential, mint a fresh token rather than reusing it.

## 8. Smoke checks

```sh
kubectl get crds | grep agents.weftplane.io   # 9 kinds present (incl. mcpartifacts, sandboxruns)
kubectl -n weftplane get pods                 # all Running/Ready
wftctl version                                # 1.0.1, contract c10-v1
wftctl login && wftctl whoami
wftctl get agents                             # the release list (there is no `get releases`)
curl localhost:8081/healthz                   # after port-forward svc/weftplane-core 8081:8081; also /readyz
```

Then apply a minimal `AgentDefinition` + `AgentRelease`: the Operator renders it, Gate stamps `PolicyCompliant`, and `wftctl get agents` shows the release.

## 9. Air-gapped installs

Weftplane ships as standard OCI artifacts — charts and multi-arch images in GHCR — so an offline install uses the same artifacts through a mirror:

1. Mirror the component charts and images from `ghcr.io/weftplane` into your private registry with your standard OCI tooling (the air-gapped scenario S6 in [Architecture](architecture.md) assumes a private OCI registry mirror).
2. Point Helm at the mirror for chart pulls and set each chart's image repository/registry values so pods pull from the mirror. Note the charts' image-pull-credential support differs: core, registry, gate, gateway, lens, and operator accept an `imagePullSecrets` value; fleet, agent, and console do not — deliver node-level credentials or serve those images from the mirror.
3. Pre-provision the Secrets (§3) and the datastore provisioning (§2) in the target environment before install.
4. Distribute PKI out-of-band: mTLS serving certs, client-CA bundles, and the agent's platform-CA ConfigMap (`weftplane-platform-ca`, key `ca.crt`).

There is no dedicated offline-bundle tooling published in the current release — the path above is the documented registry-mirror pattern.

## 10. Local development (T0)

`make local-up` in the [umbrella repo](https://github.com/weftplane/weftplane) boots the whole T0 topology on kind. Prereqs: docker, kind, helm, kubectl, and openssl (macOS LibreSSL is fine — the script only uses default named-curve EC generation). It is fully hermetic: no live-cluster state is assumed, and every Secret is created **only if absent**, so re-runs keep credentials and certs stable.

The script builds the three service images from the sibling repos (`weftplane-core`, `weftplane-registry`, `weftplane-operator`), applies the hermetic dev manifests (postgres-dev, clickhouse-dev, the plain-http `weftplane-oci` backend) plus the **nine** `agents.weftplane.io` CRDs, and installs the core/registry/operator charts with dev images. For a fresh machine it then provisions:

- **Database** — waits for postgres-dev, creates role `wp_core` and database `weftplane_core` (guarded, idempotent), and stages the `weftplane-core-db` Secret (key `url`) with a generated password that is never echoed.
- **Signing key** — mints an ES256 P-256 key into `weftplane-core-signing` (keys `pem` + a `kid` derived from the pubkey).
- **TLS** — mints a dev CA (`CN=weftplane-dev-ca`) and a leaf covering `svc/weftplane-core`'s SANs (in-cluster names, `localhost`, the kind node IP) into `weftplane-core-tls`; it survives re-runs so served certs stay stable.
- **Core wiring** — passes `tls.existingSecret=weftplane-core-tls` and `config.registryURL=http://weftplane-oci.weftplane.svc.cluster.local:5000` on every install/upgrade, and re-pins the hub NodePort 30944 on `svc/weftplane-core` (strategic merge preserves the 8081 ops port).

First-run is the standard §6 flow: retrieve the token Core minted and run `wftctl login --bootstrap-token` — the login auto-executes the setup checklist (workspace `default`, project `default`, admin binding for the bootstrap user) with the token's session. Teardown: `make local-down`. Dev datastores are `emptyDir` and wiped on pod restart — this is a dev topology, not a production path.
