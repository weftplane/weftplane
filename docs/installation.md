# Installation

This page is the complete install manual for a third-party user bringing
Weftplane onto **their own** Kubernetes cluster: prerequisites, datastore
provisioning, every secret to stage, a chart-by-chart walkthrough with
verification at each step, exposure, cluster registration, and smoke
checks. The compressed happy path is [Quickstart](quickstart.md); the
cross-referenced deep reference is [Administration](administration.md).

## 1. Prerequisites

- **Kubernetes 1.33–1.35** — the supported N-2 window; newer clusters
  through 1.37 have been validated but are not claimed as supported. The
  charts declare no `kubeVersion` constraint, so Helm will not stop you
  elsewhere, but older versions are not validated.
- **Helm 3.8+** (OCI registry support).
- **Postgres 14+** reachable from the cluster — Core, Registry, Gate,
  Lens, Studio, and the Gateway each take a DSN (the Gateway uses Postgres
  for its durable usage outbox). A complete reference deployment
  (TLS-enabled StatefulSet, role SQL, self-hosted OCI backend) is in
  [the appendix](appendix-datastore.md).
- **`cosign`** (v2+) — generates the Gate `roots` keyring and the Fleet
  signing key in §5. It is not used by the §10 smoke path on v1.0.x —
  artifact publishing is not implemented (see the limitation box in
  §10).
- **`wftctl` 1.0.2** — from the
  [weftplane-cli v1.0.2 release](https://github.com/weftplane/weftplane-cli/releases/tag/v1.0.2)
  (per-platform archives with `checksums.txt`; or `go install
  github.com/weftplane/weftplane-cli/cmd/wftctl@v1.0.2`).
  `wftctl version` must print a release number — a binary printing `dev`
  is not a release build.
- **An OIDC issuer** (recommended, not required) — without one,
  bootstrap-token and API-token auth still work.
- **Access to `ghcr.io/weftplane`** — charts and images are published to
  GHCR and pull **anonymously** (the org is public). Log Helm in
  (`helm registry login`) only for private mirrors.

### 1.1 Component versions (current release set)

Components version independently; the table below is the set this manual
was written against. Charts and images are published together — a chart's
default image tag is its `appVersion`.

| Chart (`oci://ghcr.io/weftplane/<chart>`) | Chart | Image (`ghcr.io/weftplane/<image>`) |
|---|---|---|
| `weftplane-registry` | 1.0.2 | `weftplane-registry:v1.0.2` |
| `weftplane-gate` | 1.0.4 | `weftplane-gate:v1.0.4` |
| `weftplane-operator` | 1.0.2 | `weftplane-operator:v1.0.2` |
| `weftplane-core` | 1.0.5 | `weftplane-core:v1.0.5` |
| `weftplane-fleet` | 1.0.2 | `weftplane-fleet:v1.0.2` |
| `weftplane-agent` | 1.0.2 | `weftplane-agent:v1.0.2` |
| `weftplane-gateway` | 1.0.1 | `weftplane-gateway:v1.0.1` |
| `weftplane-lens` | 1.0.1 | `weftplane-lens:v1.0.1` |
| `weftplane-console` | 1.0.5 | `console:v1.0.5` |
| `weftplane-studio` | 1.0.1 | `weftplane-studio:v1.0.0` |

All component images are multi-arch (linux/amd64 + linux/arm64).

### 1.2 Tag semantics — read this first

Charts and images live in the same GHCR org but in **different tag
spaces**:

- **Charts use bare semver:** `--version 1.0.2`. Chart package names are
  the full repository names: `weftplane-core`, `weftplane-registry`,
  `weftplane-gate`, `weftplane-operator`, `weftplane-fleet`,
  `weftplane-agent`, `weftplane-gateway`, `weftplane-lens`,
  `weftplane-console`, `weftplane-studio` — and the umbrella chart
  `weftplane`. The Lens **chart** is `weftplane-lens` (no suffix).
- **Images use a `v`-tag:** `ghcr.io/weftplane/<image>:v1.0.2`. Never
  pull an image at bare `1.0.2` — that tag belongs to the chart. One
  naming exception: the Console **image** package is bare `console`
  (`ghcr.io/weftplane/console:v1.0.5`); `weftplane-console` is the chart
  only. The Studio chart 1.0.1's default image tag is `v1.0.0` — the
  Studio image has no `v1.0.1`.

## 2. Datastore provisioning

Charts never take a database password as a plain value — all DSNs are
supplied through Secrets (§5). Provision the datastores **before**
installing the charts. If you are standing the datastores up from
scratch on the cluster itself, a complete tested reference — a
TLS-enabled Postgres 16 StatefulSet, the role SQL, and a self-hosted
OCI `distribution` backend — is in
[Appendix: Datastore and backend reference](appendix-datastore.md).

### Postgres (required)

One Postgres instance serves all components; each component owns its own
schema and its own role, and no component writes to another's schema. The
reference pattern:

```sql
-- pgcrypto FIRST: the bcrypt hash for the OCI backend's htpasswd
-- (below) is generated with gen_salt, which needs the extension.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Owner role: NOLOGIN; app roles inherit it. Component bootstraps run DDL
-- (CREATE TABLE/ALTER at startup), which needs object ownership that a
-- plain GRANT ALL does not provide.
CREATE ROLE wp_ddl NOLOGIN;

CREATE ROLE wp_core     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_gate     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_registry LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_lens     LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
CREATE ROLE wp_gateway  LOGIN PASSWORD '<strong-password>' IN ROLE wp_ddl;
-- Studio owns the `studio` schema; CREATEROLE lets its migration provision
-- the `studio` NOLOGIN role on first boot. Provision it only if you run Studio.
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
| Studio | `database.existingSecret` | `url` |

Use TLS-carrying DSNs in production (`sslmode` values that disable
encryption are dev-grade).

### Registry schema migrations

The Registry does **not** self-apply its schema. Before relying on it,
apply `migrations/001_registry_schema.sql` and `002_idempotency.sql` from
the [weftplane-registry repo](https://github.com/weftplane/weftplane-registry)
with your normal migration tooling.

### OCI registry backend (optional)

For production, the Registry runs with `backend.kind=distribution`
pointing at an OCI-compliant registry (GHCR, Harbor, ECR, or self-hosted
`distribution`) — artifact blobs live there, catalog metadata in Postgres.
If you self-host `distribution`:

- Protect it with **bcrypt** htpasswd auth. The `registry:2` image ships
  no `htpasswd` binary and `apr1` hashes silently fail auth (`401`), so
  generate the bcrypt entry elsewhere, e.g. with Postgres `pgcrypto`:

  ```sql
  CREATE EXTENSION IF NOT EXISTS pgcrypto;
  SELECT 'registry-user:' || crypt('<strong-password>', gen_salt('bf', 12));
  ```

  Write the output line into the distribution `htpasswd` file, and put
  the same credentials in the Registry chart's `backend.existingSecret`
  (keys `backend-username`, `backend-password`).

### ClickHouse (optional)

The reference install provisions a ClickHouse datastore (PVC-backed)
alongside Postgres. **No released chart consumes ClickHouse yet** — Lens
stores telemetry in Postgres, and a columnar store is a design-direction
item. Provision it only if you want the datastore standing ahead of that
direction; skipping it is safe. If you do, name every port on its
Services — multi-port Services without named ports are rejected by the
API server.

## 3. Install order

Create the namespaces **before** the first install — the charts apply
RBAC into `weftplane-system` even when the release itself lands in
`weftplane`:

```sh
kubectl create namespace weftplane
kubectl create namespace weftplane-system
```

Skipping this fails the first chart that renders namespaced RBAC into
`weftplane-system` — Gate (§6.2), whose sandboxruns Role lands there by
default — with `namespaces "weftplane-system" not found` — and because
the failed release name stays registered, the immediate re-install is
rejected with
`cannot reuse a name, still in use`. Recover with
`helm uninstall <release> -n weftplane` before re-installing
([Troubleshooting §1](troubleshooting.md#the-first-chart-that-renders-into-weftplane-system-fails-namespaces-weftplane-system-not-found)).

Install in dependency order — **Registry → Gate → Operator (CRDs first) →
Core → Fleet → Lens → Gateway → Console → Studio**, then the Agent on each
workload cluster (§8 — it needs a registration token first). The umbrella
chart (`oci://ghcr.io/weftplane/weftplane`) installs nothing and is not
part of this flow.

## 4. Generating key material

All of the private material is ordinary `openssl` output — no special
tooling. These commands were verified against macOS LibreSSL (3.x) and
current OpenSSL (3.x/4.x) alike. Two rules:

- Keep the **default named-curve form** for EC keys — never pass
  `-param_enc explicit` (explicit parameters), which Go's EC parser
  rejects.
- Platform **client** leafs use the `sa/<component>` CN convention
  (`sa/gate`, `sa/gateway`, `sa/core`) — callers are pinned byte-exactly
  by that subject. A slash inside `-subj` must be escaped, or openssl
  fails with `Missing '=' after RDN type string`:

  ```sh
  openssl ecparam -name prime256v1 -genkey -noout -out gate.key
  openssl req -new -key gate.key -subj "/CN=sa\/gate" -out gate.csr   # escaped

  # Core's own client leaf — Core dials Gate's 9443 with it (staged as
  # CORE_GATE_CLIENT_CERT, §5), so its CN is pinned byte-exactly too:
  openssl ecparam -name prime256v1 -genkey -noout -out client-gate.key
  openssl req -new -key client-gate.key -subj "/CN=sa\/core" -out client-gate.csr
  ```

**ES256 signing key** (Core `signing.existingSecret`, keys `pem` + `kid`):

```sh
openssl ecparam -name prime256v1 -genkey -noout -out signing.pem
# -noout drops the EC PARAMETERS preamble: the Secret's `pem` value must
# start with the EC PRIVATE KEY block, or the server-side parse fails.
openssl pkey -pubout -outform DER < signing.pem | openssl sha256 | awk '{print $NF}' | cut -c1-12 > kid.txt
```

Derive `kid` from the public key (first 12 hex chars of the SHA-256 of
the pubkey DER) rather than inventing one.

**Self-signed TLS with SANs** (the `tls.*` secrets):

```sh
openssl ecparam -name prime256v1 -genkey -noout -out ca.key
openssl req -x509 -new -key ca.key -out ca.crt -days 3650 -subj "/CN=weftplane-ca"

openssl ecparam -name prime256v1 -genkey -noout -out tls.key
openssl req -new -key tls.key -subj "/CN=weftplane-core" -out tls.csr
printf 'subjectAltName=DNS:weftplane-core,DNS:weftplane-core.weftplane.svc,DNS:weftplane-core.weftplane.svc.cluster.local,DNS:localhost,IP:127.0.0.1\n' > san.cnf
openssl x509 -req -in tls.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out tls.crt -days 3650 -extfile san.cnf

# sign the client leafs with the same CA (no SANs needed on client leafs)
openssl x509 -req -in client-gate.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out client-gate.crt -days 3650
openssl x509 -req -in gate.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out gate.crt -days 3650
```

List every name the cert is served as in `subjectAltName` — the
in-cluster svc FQDN **including the `.cluster.local` suffix** (the
workload-cluster Agent dials the hub at exactly
`weftplane-core.weftplane.svc.cluster.local`; a Core leaf without that
SAN is refused by every Agent until reissued), `localhost`, and any node
IPs clients dial. (`openssl req -addext "subjectAltName=…"` is an
alternative to the extfile where supported.) SANs cannot be added after
issuance: a leaf missing the name a client dials fails verification —
reissue the leaf, replace the Secret, and roll the consumer.

**Agent-issuing CA** (Core env keys `CORE_AGENT_CA_CERT` /
`CORE_AGENT_CA_KEY`): Core signs each workload-cluster agent's issued
credential with this CA, and hub registration fails without it. One
self-signed CA is enough:

```sh
openssl ecparam -name prime256v1 -genkey -noout -out agent-ca.key
openssl req -x509 -new -key agent-ca.key -out agent-ca.crt -days 3650 -subj "/CN=weftplane-agent-ca"
chmod 600 agent-ca.key
```

**CA bundles.** A client-CA key (`ca.crt`) is simply the CA
certificate(s) that signed the client leafs; concatenate several CAs into
one bundle file when more than one issues clients.

Store private keys off-repo with `0600` permissions — charts only ever
reference the staged Secret by name.

## 5. Secrets to stage before install

Charts reference pre-provisioned Secrets; private key material is never
chart-rendered. Two exceptions are created by their owning component:
Core writes the bootstrap Secret itself, and the Lens chart renders the
shared ingest-token Secret. At minimum, stage per component:

- **Core** — database DSN, ES256 signing key (`pem`, `kid`), TLS secret
  (`tls.crt`, `tls.key`, client-CA `ca.crt`), and a **spoke-client env
  Secret** wired via `extraEnvSecrets`: every key in that Secret is
  injected as an env var of the same name, and the binary requires the
  full set at boot.

  ```sh
  kubectl -n weftplane create secret generic weftplane-core-db \
    --from-literal=url='postgres://wp_core:<strong-password>@<postgres-host>:5432/postgres?sslmode=require'
  kubectl -n weftplane create secret generic weftplane-core-signing \
    --from-file=pem=signing.pem --from-literal=kid="$(cat kid.txt)"
  kubectl -n weftplane create secret generic weftplane-core-tls \
    --from-file=tls.crt=tls.crt --from-file=tls.key=tls.key --from-file=ca.crt=ca.crt
  ```

  ```sh
  kubectl -n weftplane create secret generic core-spoke-clients \
    --from-literal=CORE_GATE_CLIENT_CERT="$(cat client-gate.crt)" \
    --from-literal=CORE_GATE_CLIENT_KEY="$(cat client-gate.key)" \
    --from-literal=CORE_GATE_CA="$(cat ca.crt)" \
    --from-literal=CORE_AGENT_CA_CERT="$(cat agent-ca.crt)" \
    --from-literal=CORE_AGENT_CA_KEY="$(cat agent-ca.key)" \
    --from-literal=CORE_FLEET_CLIENT_CERT="$(cat client-gate.crt)" \
    --from-literal=CORE_FLEET_CLIENT_KEY="$(cat client-gate.key)" \
    --from-literal=CORE_FLEET_CA="$(cat ca.crt)"
  ```

  | Secret key | Purpose |
  |---|---|
  | `CORE_GATE_CLIENT_CERT` / `CORE_GATE_CLIENT_KEY` | The client keypair Core presents when dialing Gate's 9443 — issue it with CN `sa/core` (§2). Do **not** confuse it with `tls.clientIdentity` (default `sa/gate`): that value is the identity Core expects **Gate's own** client cert to carry when Gate dials Core |
  | `CORE_GATE_CA` | The CA that signed Gate's serving cert — Core verifies it |
  | `CORE_AGENT_CA_CERT` / `CORE_AGENT_CA_KEY` | The agent-issuing CA (§4) — **hub registration fails without it** |
  | `CORE_FLEET_CLIENT_CERT` / `CORE_FLEET_CLIENT_KEY` | Core's client leaf toward Fleet's 9443 — Fleet pins the caller to CN `sa/core`, so reuse the `client-gate` leaf |
  | `CORE_FLEET_CA` | The CA that signed Fleet's serving cert — Core verifies it |

  The Fleet relay URL is chart-wired (`config.fleetURL` renders to the
  `CORE_FLEET_URL` env var), but the **TLS material is secret-carried and
  mandatory in-cluster**: with `config.fleetURL` set, Core refuses to
  start without `CORE_FLEET_CLIENT_CERT`/`CORE_FLEET_CLIENT_KEY`/`CORE_FLEET_CA`
  — it will not dial the relay plaintext. **Quote the bracket** when
  wiring the Secret — zsh glob-mangles an unquoted
  `extraEnvSecrets[0]` (`--set 'extraEnvSecrets[0]=core-spoke-clients'`).
- **Registry** — DSN Secret (`dsn`, default `registry-db`) and
  backend-credentials Secret (keys `backend-username`,
  `backend-password`, default `registry-backend`); apply the schema
  migrations (§2) before first use.

  ```sh
  kubectl -n weftplane create secret generic registry-db \
    --from-literal=dsn='postgres://wp_registry:<strong-password>@<postgres-host>:5432/postgres?sslmode=require'
  kubectl -n weftplane create secret generic registry-backend \
    --from-literal=backend-username=<backend-username> \
    --from-literal=backend-password=<strong-password>
  ```
- **Gate** — serving TLS secret **with a client-CA key** (without it Gate
  refuses eval/audit/approval traffic on 9443), Gate→Core client keypair
  (CN `sa/gate`), Core's client-CA bundle, database DSN, and — for
  signature-verification policy rules, only if your packs include one
  (Configuration §4.1–4.2; on v1.0.x no artifact-bearing release can
  pass the baseline publish rule — see §10) — the **`roots` trust
  material**: a cosign keyring Secret
  (`keyring.pem`) and an OCI-credentials Secret (keys `username`,
  `password`) for Gate's own pulls from your OCI backend.

  ```sh
  kubectl -n weftplane create secret generic gate-core-client \
    --from-file=tls.crt=gate.crt --from-file=tls.key=gate.key
  kubectl -n weftplane create secret generic core-client-ca \
    --from-file=ca.crt=ca.crt
  ```

  ```sh
  # Gate's cosign roots — the SAME keypair Fleet signs releases with
  # (Fleet bullet below). Gate's loader wants PUBLIC KEY PEM blocks, and
  # cosign.pub is exactly that; keyring.pem is cosign.pub by another name.
  COSIGN_PASSWORD='' cosign generate-key-pair        # writes cosign.key + cosign.pub
  kubectl -n weftplane create secret generic gate-roots \
    --from-file=keyring.pem=cosign.pub
  kubectl -n weftplane create secret generic gate-oci-creds \
    --from-literal=username=<backend-username> --from-literal=password=<strong-password>
  ```

  `gate-oci-creds` carries the same backend user/pass as
  `registry-backend`.

  ```sh
  # Gate serving TLS — SANs for the names Core and the Gateway dial;
  # ca.crt is the client-CA key Gate verifies callers against
  openssl ecparam -name prime256v1 -genkey -noout -out gate-serving.key
  openssl req -new -key gate-serving.key -subj "/CN=weftplane-gate" -out gate-serving.csr
  printf 'subjectAltName=DNS:weftplane-gate,DNS:weftplane-gate.weftplane.svc,DNS:weftplane-gate.weftplane.svc.cluster.local\n' > gate-serving-san.cnf
  openssl x509 -req -in gate-serving.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out gate-serving.crt -days 3650 -extfile gate-serving-san.cnf
  kubectl -n weftplane create secret generic gate-serving-tls \
    --from-file=tls.crt=gate-serving.crt --from-file=tls.key=gate-serving.key --from-file=ca.crt=ca.crt
  kubectl -n weftplane create secret generic gate-db \
    --from-literal=url='postgres://wp_gate:<strong-password>@<postgres-host>:5432/postgres?sslmode=require'
  ```
- **Operator** — none (enable `webhook.enabled=true` and
  `policy.source=gate` for full-platform installs).
- **Fleet** — signing-key Secret (`cosign.key`; **must exist before
  install** — the volume is always mounted) and `apiTLS` secret **with a
  client-CA key** (Fleet refuses to boot its TLS listener without one).

  ```sh
  # Fleet serving TLS — Fleet refuses to boot its listener without the client CA
  openssl ecparam -name prime256v1 -genkey -noout -out fleet.key
  openssl req -new -key fleet.key -subj "/CN=weftplane-fleet" -out fleet.csr
  printf 'subjectAltName=DNS:weftplane-fleet,DNS:weftplane-fleet.weftplane.svc,DNS:weftplane-fleet.weftplane.svc.cluster.local\n' > fleet-san.cnf
  openssl x509 -req -in fleet.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out fleet.crt -days 3650 -extfile fleet-san.cnf
  kubectl -n weftplane create secret generic fleet-tls \
    --from-file=tls.crt=fleet.crt --from-file=tls.key=fleet.key --from-file=ca.crt=ca.crt
  ```

  ```sh
  kubectl -n weftplane create secret generic weftplane-fleet-signing-key \
    --from-file=cosign.key=cosign.key
  ```

  The same keypair's public half is `gate-roots`' `keyring.pem` — Fleet
  signs, Gate verifies.
- **Lens** — database DSN; `queryTokens` and `cursorKey` values (the
  9443 query listener never opens without both).

  ```sh
  kubectl -n weftplane create secret generic lens-db \
    --from-literal=dsn='postgres://wp_lens:<strong-password>@<postgres-host>:5432/postgres?sslmode=require'
  ```
- **Gateway** — `agentTls` secret (8443), the **`internalTls` trio
  (9443 — required, see §6.7)**, Gate client cert + Gate serving CA,
  database credentials, lease keys, provider keys (`wp-{workspace}-{provider}`
  Secrets in the `keysNamespace`, default `weftplane-keys`).

  ```sh
  # gateway→gate client leaf (CN sa/gateway — Gate's policyClients pins it)
  openssl ecparam -name prime256v1 -genkey -noout -out gateway-gate.key
  openssl req -new -key gateway-gate.key -subj "/CN=sa\/gateway" -out gateway-gate.csr
  openssl x509 -req -in gateway-gate.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out gateway-gate.crt -days 3650
  kubectl -n weftplane create secret generic gateway-gate-client \
    --from-file=tls.crt=gateway-gate.crt --from-file=tls.key=gateway-gate.key
  kubectl -n weftplane create secret generic gate-serving-ca --from-file=ca.crt=ca.crt

  # serving leaf for BOTH listeners — 8443 (agents) and 9443 (internal mTLS);
  # add any external names/IPs agents dial through your exposure
  openssl ecparam -name prime256v1 -genkey -noout -out gateway.key
  openssl req -new -key gateway.key -subj "/CN=weftplane-gateway" -out gateway.csr
  printf 'subjectAltName=DNS:weftplane-gateway,DNS:weftplane-gateway.weftplane.svc,DNS:weftplane-gateway.weftplane.svc.cluster.local\n' > gateway-san.cnf
  openssl x509 -req -in gateway.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out gateway.crt -days 3650 -extfile gateway-san.cnf
  kubectl -n weftplane create secret generic gateway-agent-tls \
    --from-file=tls.crt=gateway.crt --from-file=tls.key=gateway.key
  kubectl -n weftplane create secret generic gateway-internal-tls \
    --from-file=tls.crt=gateway.crt --from-file=tls.key=gateway.key
  kubectl -n weftplane create secret generic gateway-internal-ca --from-file=ca.crt=ca.crt

  kubectl -n weftplane create secret generic gateway-db-creds \
    --from-literal=username=wp_gateway --from-literal=password='<strong-password>'

  # lease signing key (ES256) — current.pem
  openssl ecparam -name prime256v1 -genkey -noout -out current.pem
  kubectl -n weftplane create secret generic gateway-lease-keys --from-file=current.pem=current.pem
  ```
- **Console** — Lens query-token Secret (key `lens-query-token`).

  ```sh
  kubectl -n weftplane create secret generic lens-query-token \
    --from-literal=lens-query-token='<query-token>'
  ```
- **Studio** — database DSN, TLS secret (`tls.crt`, `tls.key`), and the
  `sa/studio` service-principal credential (key `credential`). The
  credential is a **Core-issued API token** (`wfp_…` prefix) for a
  service account bound in the workspace — there is **no
  register-with-Core API**, so a locally generated random value is
  useless. Mint it with the REST calls below (CLI v1.0.2 has no `iam`
  commands); `jq` extracts the `id` and `token` fields.

  ```sh
  openssl ecparam -name prime256v1 -genkey -noout -out studio.key
  openssl req -new -key studio.key -subj "/CN=weftplane-studio" -out studio.csr
  printf 'subjectAltName=DNS:weftplane-studio,DNS:weftplane-studio.weftplane.svc,DNS:weftplane-studio.weftplane.svc.cluster.local\n' > studio-san.cnf
  openssl x509 -req -in studio.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out studio.crt -days 3650 -extfile studio-san.cnf
  kubectl -n weftplane create secret generic studio-tls \
    --from-file=tls.crt=studio.crt --from-file=tls.key=studio.key
  kubectl -n weftplane create secret generic studio-db \
    --from-literal=url='postgres://wp_studio:<strong-password>@<postgres-host>:5432/postgres?sslmode=require'

  # 1. Create the Studio service account (the response carries its id).
  SA_ID=$(curl -s -X POST https://<core-address>/v1/workspaces/<workspace>/service_accounts \
    -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
    -d '{"name":"studio"}' | jq -r .id)

  # 2. Bind it: publisher covers workspace.read, project.read, artifact.read,
  #    artifact.publish, release.read, events.read, logs.read — the catalog
  #    reads Studio needs (/v1/artifacts, /v1/resolve, /v1/whoami). An SA
  #    cannot hold admin or approver.
  curl -X POST https://<core-address>/v1/workspaces/<workspace>/role_bindings \
    -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
    -d '{"scope":"workspace","role":{"name":"publisher"},"subject":{"type":"service_account","id":"'"$SA_ID"'"}}'

  # 2b. When Studio's executor is enabled (executor.enabled=true), bind author
  #     as well: the executor POSTs /v1/sandboxes as the same Studio service
  #     principal, so it needs sandbox.read/sandbox.write (plus artifact.read).
  #     publisher alone gets 403 policy-denied on sandbox calls.
  curl -X POST https://<core-address>/v1/workspaces/<workspace>/role_bindings \
    -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
    -d '{"scope":"workspace","role":{"name":"author"},"subject":{"type":"service_account","id":"'"$SA_ID"'"}}'

  # 3. Mint the API token (default TTL 90 days, max 365; optional expiresAt).
  STUDIO_TOKEN=$(curl -s -X POST https://<core-address>/v1/workspaces/<workspace>/service_accounts/$SA_ID/tokens \
    -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
    -d '{"name":"studio"}' | jq -r .token)

  # 4. Stage it: key `credential`, rendered as a secretKeyRef env var.
  kubectl -n weftplane create secret generic studio-principal \
    --from-literal=credential="$STUDIO_TOKEN"
  ```

  Point the chart at it with
  `core.servicePrincipal.existingSecret=studio-principal` (key
  `credential`, §6.9). Never echo `$STUDIO_TOKEN`; it is a live
  credential.
- **Agent** — bootstrap-token Secret and the platform-CA ConfigMap (both
  created by cluster registration, §8), plus a PVC-backed StorageClass
  for its credential.

### Token material: `wfp_boot_` and no trailing newline

Two rules for any token **you** stage (bootstrap/admin tokens; cluster
registration tokens arrive pre-minted and only need faithful staging).
Pre-minted agent-bootstrap tokens carry the `wfp_abt_` prefix — stage
them verbatim; rule 1 below applies to tokens **you** mint
(admin/bootstrap):

1. **The prefix is mandatory.** Core prefix-checks the raw submitted
   token before hashing: a staged token must start with `wfp_boot_`
   (`wfp_boot_<token>`). A bare `openssl rand -hex` value 401s even
   though it is a fine token. (Core 1.0.3+ returns a 401 that says so.)
2. **Write it without a trailing newline** — `echo` appends one, and
   hash-compared values are compared raw. Core 1.0.3+ trims staged and
   submitted tokens, but older releases do not; `printf '%s'` is the
   safe habit:

   ```sh
   printf 'wfp_boot_%s' "$(openssl rand -hex 24)" > token.txt   # no newline
   kubectl -n weftplane create secret generic weftplane-core-admin-recovery \
     --from-file=token=token.txt
   ```

After changing any staged Secret's **value**, restart the consumer
Deployment — a Secret value change is not a pod-spec change and Helm will
not roll it for you ([Troubleshooting §2](troubleshooting.md#changed-a-secret-value-but-the-pod-still-uses-the-old-one)).

## 6. Per-component install

Install into namespace `weftplane` (the commands assume it; adjust for
your layout). Every section ends with a **Verify** — run it before
moving on.

**Release names and resource names.** The gate, lens, gateway, console,
and studio charts name their resources `<release>-<chart>` (Helm's
fullname helper) — a release named `gate` would render
`gate-weftplane-gate` and miss every cross-chart URL and Verify below.
The commands therefore pin `--set fullnameOverride=weftplane-<name>`.
**Do not sprinkle the override elsewhere**: fleet and the Operator name
resources independently of the release name, and the registry and core
charts pin their fullname in-chart. The Verify blocks assume these
names.

**After any staged Secret's value changes**, roll the consumer before
trusting the Verify output:
`kubectl -n weftplane rollout restart deploy/<fullname>` — a Secret
value change is not a pod-spec change and Helm will not roll it (§7.1
rules in [Administration](administration.md#71-upgrades)).

### 6.1 Registry

```sh
helm install registry oci://ghcr.io/weftplane/weftplane-registry \
  --version 1.0.2 -n weftplane \
  --set backend.kind=distribution \
  --set backend.url=<your-oci-backend-url> \
  --set backend.existingSecret=registry-backend \
  --set postgres.existingSecret=registry-db
```

| Value | Default | Notes |
|---|---|---|
| `backend.kind` | `memory` | `distribution` for production — in-memory loses the catalog on restart |
| `backend.url` / `backend.existingSecret` | `""` | OCI backend URL; credentials Secret (keys `backend-username`, `backend-password`) |
| `postgres.existingSecret` | `""` | DSN Secret, key `dsn` |
| `tls.secretRef` | `""` | Set to serve TLS on the registry port (keys `tls-cert`, `tls-key`) |
| `service.type` / `service.port` | `ClusterIP` / `8080` | Service posture |
| `imagePullSecrets` | `[]` | For private mirrors |

Apply the schema migrations (§2) before first use. The chart pins
`fullnameOverride: weftplane-registry` — cross-chart service references
assume that name whatever release name you use.

**Verify:**

```sh
kubectl -n weftplane rollout status deploy/weftplane-registry
kubectl -n weftplane logs deploy/weftplane-registry | tail -5   # no migration complaints
```

### 6.2 Gate

```sh
helm install gate oci://ghcr.io/weftplane/weftplane-gate \
  --version 1.0.4 -n weftplane \
  --set fullnameOverride=weftplane-gate \
  --set registry.url=http://weftplane-registry.weftplane.svc.cluster.local:8080 \
  --set core.url=https://weftplane-core.weftplane.svc.cluster.local:9443 \
  --set core.tls.existingSecret=gate-core-client \
  --set core.tls.clientCASecret=core-client-ca \
  --set tls.secretName=gate-serving-tls \
  --set tls.clientCAKey=ca.crt \
  --set webhook.enabled=true \
  --set conditionWriter.clusterScoped=true \
  --set roots.existingSecret=gate-roots \
  --set roots.keyringFile=/etc/weftplane-gate/roots/keyring.pem \
  --set roots.ociBackend=<your-oci-backend-url> \
  --set roots.ociCredentialsSecret=gate-oci-creds \
  --set policyClients=sa/gateway \
  --set postgres.existingSecret=gate-db
```

| Value | Default | Notes |
|---|---|---|
| `registry.url` | `""` | **Fail-closed without it:** every evaluation denies |
| `core.url` | `""` | Core's **policy-decision** port 9443 — not its ops 8081 |
| `core.tls.existingSecret` / `core.tls.clientCASecret` | `""` | `sa/gate` client keypair; the CA verifying Core's serving cert |
| `tls.secretName` / `tls.clientCAKey` | `""` / `""` | Serving cert/key + client-CA key in the same Secret — without the client-CA key, eval/audit/approvals refuse to serve |
| `webhook.enabled` | `true` | Ships the design-gate §5.1 ValidatingWebhookConfiguration for `agents.weftplane.io` writes; requires `tls.secretName`; set `false` only when admission is wired out-of-band |
| `policyPacksFile` | `""` | JSON policy packs ([Configuration §4](configuration.md#4-gate-policy)) |
| `policyClients` | `sa/gateway` | Byte-exact principals allowed to pull compiled policy |
| `postgres.existingSecret` | `""` | A configured-but-unreachable Postgres fails startup |
| `apiserverPodPorts` | `[6443]` | Post-DNAT apiserver pod port — keep the default on DNAT CNIs |
| `networkPolicy.apiserverIngressCIDR` | `0.0.0.0/0` | **Pin it.** The NetworkPolicy on admission port 9443 admits the apiserver from this CIDR; the default admits every source, so anything that can reach the pod IP can post an admission review (including a forged `dryRun` one, which returns an untraced verdict). Set your control-plane/apiserver CIDR. `allowReleaseNamespace: true` additionally admits Gate's own release namespace so Core/Gateway/Console can call the mTLS surfaces; disable it when those peers live elsewhere and name them in `networkPolicy.allowedPeerNamespaces` |
| `conditionWriter.enabled` | `true` | Stamps `PolicyCompliant` on CR status |
| `conditionWriter.clusterScoped` | `false` | **Set `true` for full-platform installs.** The default renders the condition-writer ClusterRole with **no binding** (`namespaces=[]`), and no static per-namespace list can name the operator-materialized `wp-sbx-*` namespaces — releases then park `PolicyBlocked` forever. Cluster-scoped binds one ClusterRoleBinding; the role's verbs are minimal (get on the three kinds, writes on status subresources only) |
| `roots.existingSecret` / `.keyringFile` | `""` | Cosign keyring mounted at `/etc/weftplane-gate/roots`; without it signature rules **deny unevaluated** (a smoke release under a pack with a signature rule never stamps) |
| `roots.ociBackend` / `.ociCredentialsSecret` | `""` | The OCI backend Gate pulls signatures/blobs from (keys `username`, `password`) — your distribution backend ([Appendix](appendix-datastore.md)) or mirror |

Gate **>= 1.0.3** ships `weftplane-gate-policy.weftplane.io` as a regular
chart resource whenever `webhook.enabled` (default true) and
`tls.secretName` are set — no hook, no `kubectl` step. It matches
CREATE/UPDATE on `agentreleases`, `agentdefinitions`, and `mcpartifacts`
in `agents.weftplane.io/v1alpha1`, scope `*`, and posts to `/admission` on
the admission port (9443) with `failurePolicy: Fail`. Gate **>= 1.0.4**
declares `sideEffects: NoneOnDryRun` and skips its writes (decision row,
approval binding, condition stamp, runtime-document compile) on
server-side dry runs; 1.0.3 declared `None` while still writing.
Its `caBundle` is copied from key `ca.crt` in the `tls.secretName`
Secret, so **stage that Secret before install** (§5). The owner
annotation `weftplane.io/webhook-owner: gate` identifies the config as
Gate-owned (design-gate §5.1) but is **not** what Core's probe keys on.
Core's §7.9 enforcement-presence probe **always** lists the
ValidatingWebhookConfigurations and requires one with `failurePolicy:
Fail` covering CREATE/UPDATE on `agents.weftplane.io/v1alpha1`
`agentreleases`; only the reachability leg depends on configuration. With
`CORE_GATE_URL` set (the documented install) it issues an HTTPS
`GET <gate>:9443/healthz`, verified against `CORE_GATE_CA` when that is
set (the same PEM the decide channel uses; **Core >= 1.0.5** also
accepts a mounted-Secret path there, 1.0.4 accepts a PEM body only).
With `CORE_GATE_CA` empty or unparsable the probe keeps the system-root
client — verification then fails, which is fail-closed, never an
insecure skip. Core <= 1.0.3 verifies the platform-CA-signed Gate cert
with a default client and reports enforcement absent even on a correct
install. With `CORE_GATE_URL` empty, the reachability leg is instead a
TCP dial to the VWC's Service endpoint. The ops metric
`core_policy_admission_present` is 1 only while the probe passes; the
probe runs at startup and every 5 minutes (restart the Core pod, or
wait, after an upgrade). While it fails, Core's own
AgentRelease-creating API refuses with 503 `policy-enforcement-absent`
unless the **Core** chart sets `config.policyEnforced: "false"`
(`POLICY_ENFORCED`) — the documented standalone bypass. Set it as a
**string** (values file `policyEnforced: "false"`, or
`--set-string config.policyEnforced=false`): a bare
`--set config.policyEnforced=false` parses as boolean false and the
chart's `with` guard renders no env var — the bypass silently no-ops. The Operator
chart's `policy.source: none` only skips the Operator's own render gate;
it does **not** change Core's refusal. A Gate outage denies matched
writes: with `failurePolicy: Fail`, a webhook call that cannot be
delivered (no Ready endpoint, TLS handshake failure) denies — the
documented fail-closed posture.

> **Upgrade note.** If a `weftplane-gate-policy.weftplane.io`
> ValidatingWebhookConfiguration already exists from an out-of-band
> wiring, Helm refuses to adopt a resource it does not own. Do not delete
> it — deleting opens a fail-open window (matched writes are admitted
> unevaluated until Helm re-creates the VWC, and a failed upgrade leaves
> the gap). Adopt it, then upgrade:
>
> ```sh
> kubectl annotate validatingwebhookconfiguration weftplane-gate-policy.weftplane.io \
>   meta.helm.sh/release-name=gate meta.helm.sh/release-namespace=weftplane
> kubectl label validatingwebhookconfiguration weftplane-gate-policy.weftplane.io \
>   app.kubernetes.io/managed-by=Helm
> ```
>
> (`gate`/`weftplane` are this manual's release name and namespace.)
> If you instead delete-and-upgrade, do it atomically inside a
> maintenance window and treat the gap as accepted.

Charts **<= 1.0.2** render no VWC: writes are accepted by the operator's
schema webhook but never evaluated, so every gated resource parks
`PolicyBlocked`. Upgrade to 1.0.3 or later (1.0.4 is the current cut and
also declares `sideEffects: NoneOnDryRun`).

**Verify:**

```sh
kubectl -n weftplane rollout status deploy/weftplane-gate
kubectl get clusterrolebinding | grep condition-writer   # present — no binding means releases park PolicyBlocked
kubectl get validatingwebhookconfigurations weftplane-gate-policy.weftplane.io   # present; failurePolicy Fail
kubectl get validatingwebhookconfigurations weftplane-gate-policy.weftplane.io \
  -o jsonpath='{.webhooks[0].clientConfig.caBundle}' | wc -c   # > 0
kubectl -n weftplane logs deploy/weftplane-gate | grep -i 'refus'   # empty = good
```

### 6.3 Operator

```sh
helm install operator oci://ghcr.io/weftplane/weftplane-operator \
  --version 1.0.2 -n weftplane \
  --set webhook.enabled=true \
  --set policy.source=gate
```

| Value | Default | Notes |
|---|---|---|
| `webhook.enabled` | `false` | **Required `true` for full-platform installs** — the default is for standalone Operator-only deployments |
| `webhook.failurePolicy` | `Fail` | Admission fails closed when the webhook is down |
| `webhook.port` / `webhook.certValidityDays` | `9443` / `365` | Serving port; generated cert lifetime |
| `webhook.namespaceExclude` | `weftplane-system` | Also excludes the release namespace (deadlock avoidance) |
| `policy.source` | `none` | `gate` for full-platform installs |
| `adapters.customAgent.enabled` | `false` | Requires `pullerImage` + `runtimeImage` **digest-pinned** — fail-fast otherwise |
| `adapters.kagent.enabled` | `false` | Substrate is an external prerequisite (installed via the kagent CLI). Enabling it also **requires** `adapters.customAgent.runtimeImage` digest-pinned (the shared runtime pin; the default Harness reuses it) and a non-empty `adapters.kagent.harness.workloadCommand` — the render fails otherwise |
| `sandbox.enabled` | `false` | Cluster-scoped only; needs the shared runtime pin + `gatewayEndpoint` |
| `watchNamespaces` | `[]` | Empty = cluster-scoped; if set it **must** include the release namespace |
| `crdUpgrade.enabled` | `true` | Pre-upgrade CRD schema-diff gate (refuses removing/re-typed fields) |
| `imagePullSecrets` | `[]` | For private mirrors |

Chart 1.0.2 ships admission **complete from `helm install` alone**: the
serving cert Secret and the ValidatingWebhookConfiguration render as
regular chart resources (no post-install hook, no `kubectl` steps), the
VWC carries one rule per served path across **eight** of the nine
`agents.weftplane.io` CRDs (`agentdefinitions`, `agentfleets`,
`agentpolicies`, `agentprompts`, `agentreleases`, `agentskills`,
`agentworkflows`, `mcpartifacts`) — `sandboxruns` is intentionally not
webhook-gated (schema validation only; no validator is registered for
it, and a rule targeting an unserved path would reject every
`sandboxrun` write) — and it survives `helm upgrade`/rollback.

The serving-cert Secret (`weftplane-operator-webhook-cert` — the chart's
fullname, independent of the release name) is the source of
truth: upgrades **reuse** the stored CA pair, so admission never gaps
mid-roll. Deliberate CA rotation = delete that Secret, then upgrade —
the chart mints a fresh pair and updates the VWC's `caBundle` in the
same apply.

**Verify:**

```sh
kubectl -n weftplane rollout status deploy/weftplane-operator
kubectl get crds | grep -c agents.weftplane.io    # 9
kubectl get validatingwebhookconfigurations       # the operator's VWC is listed
helm list -n weftplane | grep operator            # status deployed (1.0.1 left it 'failed')
```

### 6.4 Core

```sh
helm install core oci://ghcr.io/weftplane/weftplane-core \
  --version 1.0.5 -n weftplane \
  --set config.registryURL=http://weftplane-registry.weftplane.svc.cluster.local:8080 \
  --set config.gateURL=https://weftplane-gate.weftplane.svc.cluster.local:9443 \
  --set config.fleetURL=https://weftplane-fleet.weftplane.svc.cluster.local:9443 \
  --set config.idpIssuer=<your-oidc-issuer> \
  --set tls.existingSecret=weftplane-core-tls \
  --set 'extraEnvSecrets[0]=core-spoke-clients'
```

| Value | Default | Notes |
|---|---|---|
| `config.registryURL` | `""` | **Required in-cluster** — Core fails fast without it |
| `config.gateURL` | `""` | Gate's policy 9443 listener (eval/approvals/policy distribution), not ops 8081; unreachable = advisory pre-check records unavailable (proceeds) |
| `config.fleetURL` | `""` | Arms the Fleet relay; must be TLS in-cluster |
| `config.idpIssuer` / `config.idpAudience` | `""` / `weftplane-core` | OIDC; without it, OIDC routes 503 but bootstrap/API-token auth work |
| `tls.existingSecret` | `""` | Server cert/key + client CA — **unset fails fast in-cluster** (plaintext internal listener is dev-only) |
| `service.type` / `service.port` | `ClusterIP` / `8081` | Public listener; the internal 9443 rides the same Service |
| `database.existingSecret` / `database.secretKey` | `weftplane-core-db` / `url` | DSN Secret |
| `signing.existingSecret` / `signing.pemKey`, `signing.kidKey` | `weftplane-core-signing` / `pem`, `kid` | ES256 signer |
| `bootstrap.existingSecret` / `bootstrap.secretKey` | `""` / `token` | BYO first-run token (§9); Core mints one by default |
| `extraEnvSecrets` | `[]` | Spoke-client env Secret (§5 matrix — `CORE_GATE_*`, `CORE_AGENT_CA_*`); rotation keys `CORE_VERIFY_PEM_<kid>`. **Quote the bracket in zsh** |

The chart pins `fullnameOverride: weftplane-core` — cross-chart service
references assume that name whatever release name you use. Core 1.0.3
added `GET /v1/clusters` (returns
`[{id, name, status, lastSeen}]` — used to verify agent connections in
§8) and trims whitespace on staged and submitted tokens. Core 1.0.4
fixes the §7.9 enforcement-presence probe: with `CORE_GATE_URL` set, the
probe's `GET /healthz` now trusts `CORE_GATE_CA` instead of system roots,
so a platform-CA-signed Gate cert no longer reads as enforcement absent.
Core 1.0.5 completes it: `CORE_GATE_CA` is accepted as a PEM body (1.0.4)
**or** a mounted-Secret file path (1.0.5), matching the decide channel.

**Verify:**

```sh
kubectl -n weftplane rollout status deploy/weftplane-core
kubectl -n weftplane port-forward svc/weftplane-core 8081:8081 &
curl -s localhost:8081/healthz && curl -s localhost:8081/readyz
```

### 6.5 Fleet

```sh
helm install fleet oci://ghcr.io/weftplane/weftplane-fleet \
  --version 1.0.2 -n weftplane \
  --set apiTLS.existingSecret=fleet-tls \
  --set networkPolicy.coreNamespace=weftplane
```

| Value | Default | Notes |
|---|---|---|
| `replicaCount` | `1` | **Single replica is the supported topology** — do not scale past one |
| `apiTLS.existingSecret` | `""` | Server cert/key + client CA (`ca.crt`) — Fleet refuses to boot its TLS listener without a client CA |
| `signingKey.secretName` | `weftplane-fleet-signing-key` | Key `cosign.key` — **must exist before install** (the volume is always mounted) |
| `networkPolicy.coreNamespace` | `weftplane-system` | Set to the namespace Core actually runs in |
| `fleetNamespace` | `""` (release namespace) | Where AgentFleet CRs live |

**Verify:**

```sh
kubectl -n weftplane rollout status deploy/weftplane-fleet
kubectl -n weftplane logs deploy/weftplane-fleet | head -20   # boot log; "state persistence load failed" on a fresh DB is benign
```

### 6.6 Lens

```sh
helm install lens oci://ghcr.io/weftplane/weftplane-lens \
  --version 1.0.1 -n weftplane \
  --set fullnameOverride=weftplane-lens \
  --set database.urlSecret=lens-db \
  --set 'queryTokens=[{"token":"<query-token>"\,"class":"human"\,"scopes":["platform"]}]' \
  --set cursorKey=<32+-char-random>
```

**`queryTokens` syntax.** Helm's set-parser eats bare commas, so every
comma in the JSON must be escaped `\,` exactly as shown (single-quote
the whole value); `--set-json` does **not** work — the template pipes
the raw string through `| quote`, and a typed JSON array renders as
garbage. Token grammar (fail-closed at Lens load): `class` is `human`
(bearer callers such as the Console's backend) or `internal` (mTLS
service callers); each scope is `platform`, `workspace:{uuid}`, or
`project:{uuid}` — a bare `*` is rejected. The Console's
`lens.queryTokenSecret` must carry a token present in this array.

| Value | Default | Notes |
|---|---|---|
| `database.urlSecret` / `database.url` | `""` | Set exactly one (`url` silently wins if both) |
| `queryTokens` | `""` | JSON array of `{token, class, scopes}` — **escaped-comma `--set` form above**; the 9443 query API **never opens** without it |
| `cursorKey` | `""` | ≥ 32 chars; re-validated at load (exit 1 otherwise) |
| `otlpBindings` | `""` | JSON `[{token, cluster, workspace_id}]` — **OTLP is fail-closed until set** ([Configuration §3](configuration.md#3-lens-telemetry)) |
| `ingestToken.create` / `.name` | `true` / `lens-ingest-token` | The shared ingest Secret the Gateway reads by name |
| `service.type` | `ClusterIP` | Services `lens-ingest` (4318/4317) and `lens-api` (9443, 8081) |

**Verify:**

```sh
kubectl -n weftplane rollout status deploy/weftplane-lens
kubectl -n weftplane logs deploy/weftplane-lens | grep -i otlp
# 'OTLP disabled: no ingest bindings configured' is EXPECTED until you set otlpBindings
```

### 6.7 Gateway

```sh
helm install gateway oci://ghcr.io/weftplane/weftplane-gateway \
  --version 1.0.1 -n weftplane \
  --set fullnameOverride=weftplane-gateway \
  --set gate.url=https://weftplane-gate.weftplane.svc.cluster.local:9443 \
  --set gate.clientCertSecret=gateway-gate-client \
  --set gate.caSecret=gate-serving-ca \
  --set agentTls.secretName=gateway-agent-tls \
  --set internalTls.secretName=gateway-internal-tls \
  --set internalTls.clientCASecret=gateway-internal-ca \
  --set postgres.host=<postgres-host> \
  --set postgres.database=postgres \
  --set postgres.credentialsSecret=gateway-db-creds \
  --set lens.ingestURL=http://lens-ingest.weftplane.svc.cluster.local:4318/v1/ingest/usage \
  --set lens.ingestTokenSecret=lens-ingest-token \
  --set lens.ingestNamespace=weftplane \
  --set lens.ingestPort=4318 \
  --set 'networkPolicy.gateCoreEgressNamespaces[0]=weftplane' \
  --set 'networkPolicy.studioIngressNamespaces[0]=weftplane' \
  --set clusterName=<this-clusters-name> \
  --set leaseKeys.secretName=gateway-lease-keys
```

| Value | Default | Notes |
|---|---|---|
| `gate.url` | `""` | **Always with a scheme** — a schemeless `host:9443` parses, then every policy fetch dies silently ([Troubleshooting §3](troubleshooting.md#every-run-denies-policy-unavailable-and-the-gateway-log-is-silent)) |
| `gate.clientCertSecret` / `gate.caSecret` | `""` | CN-only `sa/gateway` leaf; the CA verifying Gate's serving cert |
| `internalTls.secretName` + `internalTls.clientCASecret` | `""` | **The trio is required — 9443 is mTLS-only and the pod fails fast without it** |
| `agentTls.secretName` | `""` | 8443 agent listener; unset renders plaintext (dev posture — logs a loud warning, does not fail) |
| `postgres.host` + `postgres.credentialsSecret` | `""` | Durable budgets/leases; unset = in-memory (lost on restart) |
| `postgres.database` | *(derived)* | **Set it explicitly** — when empty the binary derives the database name from the username (`wp_gateway`), which does not exist → CrashLoop with `database "wp_gateway" does not exist` |
| `leaseKeys.secretName` + `clusterName` | `""` | Run-lease signing; `clusterName` must name **this** cluster |
| `lens.ingestURL` | `""` | **Full path** including `/v1/ingest/usage` |
| `keysNamespace` | `weftplane-keys` | Where `wp-{workspace}-{provider}` provider-key Secrets live |
| `networkPolicy.gateCoreEgressNamespaces` | `[weftplane-system]` | Namespaces the gateway may reach Gate/Core on :9443. **A co-located install (everything in `weftplane`) must set this to `weftplane`** — the chart cannot know where the control plane lives; left at the default, policy fetches are NetworkPolicy-denied |
| `networkPolicy.studioIngressNamespaces` | `[]` | Studio's run/judge surfaces dial the token-auth listener (:8443) from the Studio namespace — **list it (`weftplane` here) whenever Studio `executor.enabled`/run surfaces are used**, else NetworkPolicy-denied |
| `replicaCount` | `2` | With a PDB `minAvailable: 1` |
| `service.type` | `ClusterIP` | Ports 8443 / 9443 / 8081 |

**Verify:**

```sh
kubectl -n weftplane rollout status deploy/weftplane-gateway
kubectl -n weftplane get pods -l app.kubernetes.io/name=weftplane-gateway
# If it CrashLoopBackOffs: the internalTls trio is incomplete — see Troubleshooting §4
```

### 6.8 Console

```sh
helm install console oci://ghcr.io/weftplane/weftplane-console \
  --version 1.0.5 -n weftplane \
  --set fullnameOverride=weftplane-console \
  --set lens.queryUrl=http://lens-api.weftplane.svc.cluster.local:9443 \
  --set lens.egressNamespace=weftplane \
  --set lens.queryTokenSecret=lens-query-token
```

| Value | Default | Notes |
|---|---|---|
| `core.url` | in-cluster Core 8081 | The browser never reaches Core directly — the BFF proxies everything |
| `lens.queryUrl` / `lens.queryTokenSecret` | `""` | Empty `queryUrl` = `/v1/lens/*` routes 503; the platform-scope token stays server-side |
| `lens.egressNamespace` / `.egressPort` | `lens` / `9443` | NetworkPolicy egress target for the Lens query listener (used when `queryUrl` is set). **Set it to Lens's namespace (`weftplane` here)** — the chart default `lens` leaves `/v1/lens/*` NetworkPolicy-blocked |
| `service.type` | `ClusterIP` | **New in 1.0.5** — set `NodePort` (+ `service.nodePort` to pin) for direct exposure |
| `service.nodePort` | `""` | Optional static NodePort when `service.type=NodePort` |
| `csp.upgradeInsecureRequests` | `true` | **New in 1.0.5** — set `false` for plain-HTTP exposure (else the SPA's assets upgrade to HTTPS and die) |
| `ingress.enabled` / `.className` / `.host` / `.tls` | `true` / `nginx` / `console.weftplane.local` / `false` | Set `host` + TLS for production |
| `pickupDisabled` | `"1"` | Set `"0"` to enable the session-pickup login (bootstrap-token / demo flows) |
| `idp.authorizeUrl` / `.tokenUrl` / `.clientId` | `""` | Authorization-code + PKCE; empty disables browser login |
| `cookieSecure` | `"1"` | `"0"` only for plain-HTTP demos |
| `networkPolicy.profile` | `core` | `core` = DNS + Core egress to `coreNamespace:corePort`, + Lens egress to `lens.egressNamespace:egressPort` when `lens.queryUrl` is set, + :443 any-destination when `idp.authorizeUrl` is set |

**Verify:**

```sh
kubectl -n weftplane rollout status deploy/weftplane-console
kubectl -n weftplane run probe --rm -it --image=curlimages/curl --restart=Never -- \
  curl -s -H 'x-weftplane-console: 1' http://weftplane-console/auth/config
# {"idpEnabled":…,"pickupEnabled":…,"client":"console"} — the header is required
```

### 6.9 Studio

Studio (the agent authoring studio — drafts, evalsets, runs, grading) is
an optional add-on that sits on no deploy/inference critical path. One
Deployment serves the TLS REST API on **9447** (`/openapi.json`) and the
unauthenticated ops surface on **8082**. Its chart is 1.0.1; the default
image tag is `v1.0.0`.

```sh
helm install studio oci://ghcr.io/weftplane/weftplane-studio \
  --version 1.0.1 -n weftplane \
  --set fullnameOverride=weftplane-studio \
  --set tls.existingSecret=studio-tls \
  --set database.existingSecret=studio-db \
  --set core.url=http://weftplane-core.weftplane.svc.cluster.local:8081 \
  --set core.servicePrincipal.existingSecret=studio-principal
```

| Value | Default | Notes |
|---|---|---|
| `tls.existingSecret` | `""` | **Required in-cluster** — the process refuses to serve without TLS material |
| `database.existingSecret` / `.secretKey` | `""` / `url` | DSN role `wp_studio`; the first boot's migrations create the `studio` schema (+ the `studio` NOLOGIN role when the connecting role has CREATEROLE) |
| `core.url` | `""` | **Required in-cluster** (authn fails fast without it) |
| `core.servicePrincipal.existingSecret` / `.key` | `""` / `credential` | The `sa/studio` credential for Core/Gateway calls |
| `gateway.url` | `""` | Token exchange + infer; unset = run/judge surfaces disabled |
| `executor.enabled` / `.evalModel` | `false` / `""` | Enabling requires core.url + principal + gateway.url; the run driver is single-writer — **keep `replicaCount: 1` when enabled** |
| `service.type` / `service.nodePort` | `ClusterIP` / `""` | **New in 1.0.1** — pin a NodePort for direct exposure (mind the NetworkPolicy, §7) |
| `config.pickupEnabled` | `true` | Operator token-pickup flow on `POST /auth/login` |
| `networkPolicy.databaseCIDR` / `.probeCIDR` / `.allowedPeerNamespaces` | wide defaults | Pin the Postgres CIDR and the kubelet probe CIDR in production; list the console/ingress namespace for API-port ingress |

**Verify:**

```sh
kubectl -n weftplane rollout status deploy/weftplane-studio
kubectl -n weftplane logs deploy/weftplane-studio | tail -5   # migrations applied, no fail-fast
```

## 7. Exposure

How to make the user-facing surfaces reachable, without fighting Helm:

- **Chart values, not `kubectl patch`.** The Core, Console, and Studio
  charts all take `service.type` (Console and Studio ≥ their 1.0.5/1.0.1
  releases also take `service.nodePort` for a pinned port). If you
  `kubectl patch svc … -p '{"spec":{"type":"NodePort"}}'`, the later
  `helm upgrade` **fails** on the `.spec.type` field-manager conflict —
  and `--take-ownership` does not clear it. Patch back to `ClusterIP`,
  upgrade, and expose via chart values — or front the release with a
  **dedicated, Helm-unmanaged** Service.
- **Console.** `ingress.enabled=true` (class `nginx`, host
  `console.weftplane.local`) is the production path — set
  `ingress.host` and TLS. Behind plain HTTP (demo NodePorts): set
  `csp.upgradeInsecureRequests=false` and `cookieSecure="0"`, else the
  SPA's own CSP upgrades its assets to HTTPS and the page never loads.
- **Studio.** `service.type=NodePort` + `service.nodePort` works, but the
  shipped NetworkPolicy admits the 9447 API port only from the release
  namespace (plus `allowedPeerNamespaces`) — admit your ingress source
  with an additive NetworkPolicy or list your ingress namespace in
  `allowedPeerNamespaces`, or the NodePort is dead from outside.
- **Core.** `service.type=NodePort` exposes the public 8081 (and the
  internal 9443 — do not expose 9443 to untrusted networks). For
  `wftctl` from outside, prefer an ingress on 8081 with
  `config.trustedProxyHops=1`.
- **The agent hub (Core 9443) for workload clusters** is exposed as
  **TLS-passthrough** ingress — the Agent verifies Core's serving cert,
  so the passthrough must not terminate TLS (§8).

## 8. Cluster registration and the Agent

To attach a workload cluster, register it from the management plane
**first** — the Agent needs the token and the hub CA before install:

1. **Register** (Platform-admin scope). This creates the cluster and a
   **single-use `wfp_abt_` agent-bootstrap token in one transaction** —
   distinct from the first-run admin `wfp_boot_` token (§9); no manual
   database seeding. The curl uses `$WFTCTL_TOKEN`, a
   platform-admin bearer token exported in your shell —
   [Configuration §1.1](configuration.md#11-service-accounts-and-tokens)
   shows how to obtain one.

   ```sh
   curl -X POST https://<core-address>/v1/clusters \
     -H "Authorization: Bearer $WFTCTL_TOKEN" -H 'Content-Type: application/json' \
     -d '{"name":"<cluster-name>"}'
   # {"id":"…","name":"<cluster-name>","status":"registered","bootstrapToken":"wfp_abt_…"}
   ```

2. **Stage the token** in the target namespace — key `token`, written
   without a trailing newline (§5):

   ```sh
   printf '%s' '<bootstrapToken-from-response>' > bootstrap-token.txt
   kubectl create namespace wp-prod
   kubectl -n wp-prod create secret generic weftplane-bootstrap \
     --from-file=token=bootstrap-token.txt
   ```

3. **Distribute the hub CA**: the ConfigMap `weftplane-platform-ca` (key
   `ca.crt`) must exist in the target namespace — the Agent refuses to
   boot TLS without it. This is **Core's serving CA** (the hub is Core's
   9443 listener). There is no in-chart CA automation; distribute with
   your normal PKI process.

   ```sh
   kubectl -n wp-prod create configmap weftplane-platform-ca \
     --from-file=ca.crt=<core-serving-ca.pem>
   ```

4. **Install the Agent** in the workload cluster:

   ```sh
   helm install agent oci://ghcr.io/weftplane/weftplane-agent \
     --version 1.0.2 -n wp-prod \
     --set hub.endpoint=<core-host>:9443 \
     --set cluster.name=<cluster-name> \
     --set networkPolicy.apiserverCidr=<apiserver-cidr> \
     --set networkPolicy.hubCidr=<hub-cidr>
   ```

   | Value | Default | Notes |
   |---|---|---|
   | `hub.endpoint` | — (required) | **Core's 9443**, via TLS-passthrough ingress |
   | `cluster.name` | — (required) | **Byte-identical to the registered name** — the unset-name fallback is not implemented; a mismatch crash-loops with `cluster_mismatch` |
   | `networkPolicy.apiserverCidr` / `.hubCidr` | — (required) | Pinned egress is the default posture; `allowAnyEgress=true` skips them (dev only) |
   | `networkPolicy.apiserverPort` | `443` | On DNAT CNIs set `6443` |
   | `cluster.bootstrapSecretRef` | `weftplane-bootstrap` / `token` | The staged token |
   | `hub.ca.configMapRef` | `weftplane-platform-ca` / `ca.crt` | The staged CA |
   | `rolebindingNamespaces` | `[]` | Every **other** `wp-*` namespace that will receive delivered work; the release namespace is always covered — do not list it (a duplicate same-named RoleBinding with a different `roleRef` is rejected by server-side apply) |
   | `credentials.storageClass` | cluster default | **A dynamic provisioner is required** — the credential must survive rescheduling; the bootstrap token cannot be re-issued |
   | `signerKeys.secretName` | `""` (observe mode) | Set to enforce signatures (keys `cosign.pub`, `cosign.next.pub`) |
   | `capabilities` | `[log-proxy]` | Pods' log streaming for managed `wp-*` namespaces |

5. **Verify** the connection — the cluster flips to `connected` with a
   fresh `lastSeen` once the control stream is up:

   ```sh
   kubectl -n wp-prod rollout status deploy/weftplane-agent
   kubectl -n wp-prod logs deploy/weftplane-agent | grep 'control stream'
   curl -H "Authorization: Bearer $WFTCTL_TOKEN" https://<core-address>/v1/clusters
   # [{"id":"…","name":"<cluster-name>","status":"connected","lastSeen":"…"}]
   ```

**There is no cluster delete or deregister API in the current
release** — the delete routes return 404, and re-`POST`ing an existing
cluster name returns `409`. The working paths:

- **Rotate an agent's bootstrap credential**: There is no re-issue API
  for a registered cluster's bootstrap token — a fresh registration
  under a **new** cluster name mints a new `wfp_abt_` token. If the
  Agent has not yet persisted its issued credential, re-register under a
  new name, restage the `weftplane-bootstrap` Secret, and restart the
  Agent Deployment.
- **Re-register**: use a **new** cluster name — the old name is taken
  until its record is gone.
- **Decommission**: remove the cluster's record from Core's datastore
  directly (the storage backing it — a PVC in the reference deployment);
  the cluster is datastore rows (`iam.clusters` plus its
  `iam.agent_bootstrap_tokens` rows), not a Kubernetes object — there is
  no finalizer; delete the rows directly.

The bootstrap token burns at first registration — if the Agent crashes
before persisting its issued credential, mint a fresh `wfp_abt_` token
(re-register under a new name) rather than reusing it. New receiving
`wp-*` namespaces require a chart upgrade
(`rolebindingNamespaces` is install-time).

One `wftctl` note for multi-cluster users: **sessions are keyed on the
kubeconfig `--context` name, not on `--server`** — a second
`wftctl login` under the same context silently overwrites the stored
session. Use a distinct context per platform.

## 9. First-run admin

On a fresh install, **Core mints a single-use, 24-hour admin token**
(`wfp_boot_` prefix, 256-bit, stored hash-only) and writes the plaintext
only to the `weftplane-core-bootstrap` Secret in its own namespace —
never to logs or events:

```sh
kubectl -n weftplane get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d   # single use, 24h TTL
wftctl login --bootstrap-token             # token is read at the no-echo prompt
```

`--bootstrap-token` is a boolean flag — the token is read from the prompt
(or stdin via `wftctl login --bootstrap-token < token.txt`), never from a
command-line argument. The login **redeems** the token — Core burns it
atomically at redemption (`POST /v1/auth/bootstrap/session`) **before**
the checklist runs, so a successful redemption cannot be reused — then
executes the bootstrap checklist via REST: workspace `default` (created,
or adopted if it exists), project `default` in it, and the `admin` role
granted to the session's own principal (scope `workspace:default`).

The login then **persists the refreshable admin session in the OS
keyring** — it does **not** destroy the session. That session is your
working admin credential (`wftctl logout` revokes it). If a checklist
step fails, the session is still persisted and the remaining steps are
printed, so you can finish them by hand. CLI 1.0.2 has **no `iam`
commands**, so any remaining checklist steps must be completed via the
Core REST API ([Configuration §1](configuration.md#1-workspaces-projects-and-roles)).

**REST alternative (when you need a bearer token).** Instead of
`wftctl login --bootstrap-token`, redeem the token directly and export
the access token:

```sh
TOKENS=$(curl -s -X POST https://<core-address>/v1/auth/bootstrap/session \
  -H 'Content-Type: application/json' --data @- <<'EOF'
{"token":"<wfp_boot_…>","client":"cli"}
EOF
)
export WFTCTL_TOKEN=$(echo "$TOKENS" | jq -r .accessToken)   # 15 min; refresh with refreshToken
```

The access token is short-lived (15 minutes); refresh it with
`POST /v1/auth/sessions/refresh` body `{"refreshToken":"<wfp_srt_…>"}`.
The bootstrap token is single-use — **pick one path**: redeem via REST
**or** run `wftctl login --bootstrap-token`, never both.

GitOps alternative: stage your own token (prefix `wfp_boot_`, `printf
'%s'` — §5) in a Secret and point Core's chart at it via
`bootstrap.existingSecret` — same single-use burn semantics; restart Core
after changing the Secret's value. Then create real users and service
accounts ([Configuration §1](configuration.md#1-workspaces-projects-and-roles)).

### Map Kubernetes identities (required before agent CRs are admitted)

Gate resolves each admission request's Kubernetes identity through Core
(`ResolveIdentity` → `iam.k8s_identity_mappings`). An unmapped write is
denied at admission:

```text
admission webhook "policy.weftplane.io" denied the request: denied by baseline: gate.baseline.identity-mapped (admission identity "system:admin" not resolved via the Core mapping)
```

v1.0.x Core has **no REST or CLI endpoint** for these mappings — an
administrator inserts the row directly in Postgres. Schema `iam`, table
`k8s_identity_mappings`, primary key `(cluster_name, k8s_principal)`,
columns `principal_id uuid references iam.users(id)` and
`created_by uuid not null`. The mapped `principal_id` **must be an
active Core USER** (an `iam.users` row) — the FK references `iam.users`,
so Core service-account ids (`iam.service_accounts`) are not valid
values. Any Kubernetes principal string (`system:admin`,
`system:serviceaccount:<ns>:<name>`) can be mapped to that user id; take
the id from `GET /v1/whoami` → `principal.id`. A row with
`principal_id` NULL is an **explicit deny**: `LookupK8sIdentity` treats
it as deny-wins for that principal across all clusters, even when another
row would resolve an active user.

```sh
kubectl -n weftplane-infra exec statefulset/weftplane-postgres -- \
  psql -U postgres -d postgres -c "insert into iam.k8s_identity_mappings (cluster_name,k8s_principal,principal_id,created_by) values ('<cluster-name>','<k8s-principal>','<user-uuid>','<user-uuid>') on conflict (cluster_name,k8s_principal) do update set principal_id=excluded.principal_id;"
```

The target above is the Appendix datastore (StatefulSet
`weftplane-postgres` in `weftplane-infra`); adjust namespace and workload
to your datastore if it differs (e.g., a Deployment, or an external
Postgres reached with `psql`). `cluster_name` is
organizational — resolution is by principal — so keep the mappings for
one principal consistent. The admission wire contract carries **no
cluster name**, so mapping the same Kubernetes principal to distinct
users on different clusters is ambiguous and fails closed; use distinct
principal strings per cluster if you need that.

Three cautions before running the insert:

- **Privilege.** `psql -U postgres` is a superuser connection. The
  owning application role (`wp_core`, created `IN ROLE wp_ddl`) can also
  insert into `iam.*`; prefer it where you have its credential. Note that
  this direct DB write **bypasses Core's audit trail** — record who
  granted the mapping and why in your change log.
- **Least privilege.** Do not map a broad principal (`system:admin`,
  cluster-admin) to a Core user unless that is genuinely intended: anyone
  who can assume the principal inherits that user's platform RBAC.
  Prefer a dedicated service account (`system:serviceaccount:<ns>:<name>`)
  per automation identity.
- **Quoting and upsert.** The `<cluster-name>`/`<user-uuid>` placeholders
  are interpolated into the SQL string; quote values that contain special
  characters, or pass them as psql variables (`psql -v cluster=… -v
  principal=…` with `:'cluster'` in the statement). `on conflict … do
  update` **reassigns** an existing mapping silently — verify with a
  `select` first if the principal may already be mapped.

## 10. Smoke checks

```sh
kubectl get crds | grep agents.weftplane.io   # 9 kinds present (incl. mcpartifacts, sandboxruns)
kubectl -n weftplane get pods                 # all Running/Ready
wftctl version                                # 1.0.2
wftctl whoami
wftctl get agents                             # the release list (there is no `get releases`)
curl localhost:8081/healthz                   # after port-forward svc/weftplane-core 8081:8081; also /readyz
curl -H "Authorization: Bearer $WFTCTL_TOKEN" https://<core-address>/v1/clusters
```

Then prove the control loop end-to-end. Two prerequisites apply on a
baseline-only install:

- **Identity mapping** (§9) — otherwise Gate denies every write with
  `gate.baseline.identity-mapped`.
- **An allow policy pack** — absent a pack (or a matching rule), every
  matched CREATE/UPDATE that passes the baseline is denied by
  `gate.baseline.default-deny`, including pinless-inline
  `AgentDefinition`s (they are exempt from the digest/publish baseline
  only; an artifact-bearing write with no Registry record is refused
  earlier by the baseline's publish-committed / not-tombstoned /
  deploy-visible rules). Load the demo allow pack from
  [Configuration §4.1](configuration.md#41-policy-packs) — ConfigMap,
  Deployment patch, restart — before applying.

On v1.0.x there is **no supported artifact-publish path** (see the
limitation box below), so the end-to-end proof is a **pinless-inline**
`AgentDefinition` — no `spec.release` and no artifact reference.

**1. The success path: a pinless-inline definition.** With the §9
identity mapping in place and the demo allow pack loaded, the Operator's
schema validating webhook admits the apply (schema/pin validation only);
Gate's policy webhook (gate >= 1.0.3) then evaluates it. The pack allows
`AgentDefinition` in `wp-demo`, so Gate records an allow and the
condition writer stamps `PolicyCompliant` on the CR status **after**
admission — wait a few seconds for the stamp.

```sh
kubectl create namespace wp-demo
```

```yaml
apiVersion: agents.weftplane.io/v1alpha1
kind: AgentDefinition
metadata:
  name: smoke-inline
  namespace: wp-demo
spec:
  instructions:
    inline: "You are a smoke-test agent. Reply with a single word: pong."
  modelProfile:
    provider: Gateway
    model: <model-name>
```

```sh
kubectl apply -f smoke-inline.yaml
kubectl -n wp-demo get agentdefinition smoke-inline -o yaml
```

The status excerpt proving the Gate decision:

```yaml
status:
  conditions:
    - type: PolicyCompliant
      status: "True"
      reason: PolicyAllowed
      # message, lastTransitionTime omitted
```

Without the allow pack, the same apply is rejected at admission with
`denied by policy: gate.baseline.default-deny (no matching policy for
this action)` — never created, never stamped.

`PolicyCompliant=True` with reason `PolicyAllowed` on a digestless,
pinless inline definition proves the operator → Gate chain end-to-end:
admission ran, policy evaluated, and the decision landed on the resource
(the stamp is asynchronous — it lands a few seconds after admission).
Rendering it into a runtime object still needs an adapter enabled on the
Operator — with none (the default) the `SyncFailed` condition carries
`AdapterMissing`, while admission and stamping still work
(Administration §4.5).

**2. The fail-closed path: an artifact-bearing release with no publish
record.** Generate a syntactically valid digest that the Registry has
never published, then apply a release that references it. The digest
appears **twice** and both are admission-enforced: `spec.artifact.digest`
(pattern `^sha256:[0-9a-f]{64}$`) and the digest annotation
(`annotations.weftplane.io/digest` is canonical; the legacy
`weftplane.io/digest` is also accepted), which must carry the same
value. The `AgentRelease` grammar forbids a port inside `repository`.

```sh
DIGEST="sha256:$(openssl rand -hex 32)"   # valid shape, no publish record
echo "$DIGEST"   # paste into both places below
```

```yaml
apiVersion: agents.weftplane.io/v1alpha1
kind: AgentRelease
metadata:
  name: smoke-release
  namespace: wp-demo
  annotations:
    annotations.weftplane.io/digest: "<digest-from-DIGEST>"
spec:
  definitionRef:
    name: smoke-inline
  artifact:
    repository: <registry-host>/smoke-agent
    digest: "<digest-from-DIGEST>"
    version: "0.1.0"
```

```sh
kubectl apply -f smoke-release.yaml
```

With gate **>= 1.0.3**, the apply is **rejected at admission** by
kube-apiserver — the release is never created, so there is no object to
park. The error is the policy webhook's denial:

```text
Error from server: error when creating "smoke-release.yaml": admission webhook "policy.weftplane.io" denied the request: policy-pending: denied by baseline: gate.baseline.publish-committed (artifact digest unknown or stale in the Registry view (staleSeconds=0)); gate.baseline.not-tombstoned (tombstone state unknown: Registry view unavailable); gate.baseline.deploy-visible (visibility unknown: Registry view unavailable)
```

Gate's baseline denies on three rules at once here: `publish-committed`
(no Registry publish record for the digest), `not-tombstoned` (tombstone
state unknown because the Registry view is unavailable), and
`deploy-visible` (visibility unknown for the same reason). **This refusal
is correct fail-closed behaviour, not a bug** — the artifact-bearing
release is refused at the API boundary.

On gate **< 1.0.3** (no policy webhook) the same apply is accepted by the
operator's schema webhook (which checks schema and digest pinning, not the
Registry catalog), Gate never sees the write, and the Operator parks the
release `Ready=False, reason=PolicyBlocked` because `PolicyCompliant` is
absent. Upgrade the gate chart to 1.0.4 — the current cut (1.0.3 first
ships the webhook; 1.0.4 also fixes the dry-run write).

Either way, the operator webhook validates schema/pinning only — it does
**not** evaluate policy; the policy verdict comes from Gate
([Troubleshooting §3](troubleshooting.md#a-release-parks-waiting-for-a-policy-gate-decision-policycompliant-absent)).

> **Known limitation on v1.0.x**
>
> `wftctl publish` targets Core's publish orchestration
> (`POST /v1/workspaces/{ws}/publish/sessions`, design-core.md §6.3), which is
> not implemented in Core v1.0.x (verified through v1.0.5) — the command
> fails with a 404 before a
> session exists. The Registry's push plan names a host-less repository
> while the CLI requires a host-qualified ref, and the Registry issues no
> push credentials. A direct docker push creates blobs but no publish
> record. The Registry also requires a workspace→backend mapping row in
> `registry.workspace_backends` keyed by the Core workspace UUID, and
> v1.0.x ships neither an API to create it (`UpsertWorkspace` has no
> caller) nor a chart seed — a publish attempt otherwise fails
> `422 "no backend mapping for workspace"`. Therefore artifact-bearing
> AgentReleases cannot reach
> `PolicyCompliant` until publish orchestration ships; plan agent
> rollouts around pinless-inline definitions in the meantime.

Anything else refusing to boot is almost certainly in
[Troubleshooting](troubleshooting.md).

## 11. Air-gapped installs

Weftplane ships as standard OCI artifacts — charts and multi-arch images
in GHCR — so an offline install uses the same artifacts through a mirror:

1. Mirror the component charts and images from `ghcr.io/weftplane` into
   your private registry with your standard OCI tooling (the air-gapped
   scenario S6 in [Architecture](architecture.md) assumes a private OCI
   registry mirror).
2. Point Helm at the mirror for chart pulls and set each chart's image
   repository/registry values so pods pull from the mirror. Note the
   charts' image-pull-credential support differs: core, registry, gate,
   gateway, lens, operator, and studio accept an `imagePullSecrets`
   value; fleet, agent, and console do not — deliver node-level
   credentials or serve those images from the mirror.
3. Pre-provision the Secrets (§5) and the datastore provisioning (§2) in
   the target environment before install.
4. Distribute PKI out-of-band: mTLS serving certs, client-CA bundles,
   and the agent's platform-CA ConfigMap (`weftplane-platform-ca`, key
   `ca.crt`).
5. Mirror the Gateway's provider egress endpoints (`providerEgress`) if
   agents must reach model APIs through the mirror.

There is no dedicated offline-bundle tooling published in the current
release — the path above is the documented registry-mirror pattern.

## 12. Local development (T0)

`make local-up` in the [umbrella repo](https://github.com/weftplane/weftplane)
boots the whole T0 topology on kind. Prereqs: docker, kind, helm,
kubectl, and openssl (macOS LibreSSL is fine — the script only uses
default named-curve EC generation). It is fully hermetic: no live-cluster
state is assumed, and every Secret is created **only if absent**, so
re-runs keep credentials and certs stable.

The script builds the service images from the sibling repos, applies the
hermetic dev manifests (postgres-dev, clickhouse-dev, the plain-http
`weftplane-oci` backend) plus the **nine** `agents.weftplane.io` CRDs,
and installs the core/registry/operator charts with dev images — staging
the database role, the `weftplane-core-db` Secret (password never
echoed), the ES256 signing key, and a dev CA + leaf for Core's SANs on
the way.

First-run is the standard §9 flow: retrieve the token Core minted and
run `wftctl login --bootstrap-token`. Teardown: `make local-down`. Dev
datastores are `emptyDir` and wiped on pod restart — this is a dev
topology, not a production path.
