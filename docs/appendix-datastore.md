# Appendix — Datastore and backend reference manifests

Reference deployments for the two infrastructure pieces
[Installation §2](installation.md#2-datastore-provisioning) leaves to
you: a TLS-enabled PostgreSQL 16 and a self-hosted OCI `distribution`
backend. They are plain manifests — adapt names, sizes, and storage
classes to your environment; everything `<placeholder>` is yours to
fill. The component charts themselves are installed separately
([Installation §6](installation.md#6-per-component-install)).

Both run in a `weftplane-infra` namespace so the datastores are not
mixed with the platform's own namespace:

```sh
kubectl create namespace weftplane-infra
```

## 1. PostgreSQL 16 (TLS)

### 1.1 Server TLS secret

The StatefulSet below mounts a `pg-tls` Secret and starts Postgres with
`ssl=on`. Generate a server leaf for the names clients will dial — the
in-cluster FQDN at minimum (the DSNs use `sslmode=require`, which
**encrypts** the connection; it does **not** verify the server's chain
unless you add `sslrootcert=<path>` with `sslmode=verify-full`):

```sh
# reuse your platform CA, or a dedicated one; the leaf needs the SANs
openssl ecparam -name prime256v1 -genkey -noout -out pg-server.key
openssl req -new -key pg-server.key -subj "/CN=weftplane-postgres" -out pg-server.csr
printf 'subjectAltName=DNS:weftplane-postgres,DNS:weftplane-postgres.weftplane-infra,DNS:weftplane-postgres.weftplane-infra.svc,DNS:weftplane-postgres.weftplane-infra.svc.cluster.local\n' > pg-san.cnf
openssl x509 -req -in pg-server.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out pg-server.crt -days 3650 -extfile pg-san.cnf

kubectl -n weftplane-infra create secret generic pg-tls \
  --from-file=tls.crt=pg-server.crt --from-file=tls.key=pg-server.key --from-file=ca.crt=ca.crt
```

### 1.2 Superuser password

```sh
kubectl -n weftplane-infra create secret generic pg-super \
  --from-literal=password='<strong-password>'
```

### 1.3 StatefulSet

```yaml
apiVersion: v1
kind: Service
metadata:
  name: weftplane-postgres
  namespace: weftplane-infra
  labels:
    app: weftplane-postgres
spec:
  ports:
    - name: pg
      port: 5432
      targetPort: 5432
  selector:
    app: weftplane-postgres
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: weftplane-postgres
  namespace: weftplane-infra
spec:
  serviceName: weftplane-postgres
  replicas: 1
  selector:
    matchLabels:
      app: weftplane-postgres
  template:
    metadata:
      labels:
        app: weftplane-postgres
    spec:
      securityContext:
        fsGroup: 999        # postgres group — volume ownership
      containers:
        - name: postgres
          image: postgres:16
          args:
            - -c
            - ssl=on
            - -c
            - ssl_cert_file=/etc/pg-tls/tls.crt
            - -c
            - ssl_key_file=/etc/pg-tls/tls.key
          env:
            - name: PGDATA
              value: /var/lib/postgresql/data/pgdata
            - name: POSTGRES_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: pg-super
                  key: password
          ports:
            - name: pg
              containerPort: 5432
          volumeMounts:
            - name: data
              mountPath: /var/lib/postgresql/data
            - name: pg-tls
              mountPath: /etc/pg-tls
          readinessProbe:
            exec:
              command: ["pg_isready", "-U", "postgres"]
            initialDelaySeconds: 5
            periodSeconds: 5
      volumes:
        - name: pg-tls
          secret:
            secretName: pg-tls
            defaultMode: 0640
  volumeClaimTemplates:
    - metadata:
        name: data
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 5Gi    # size to your retention needs
```

`fsGroup: 999` matters — the PVC is root-owned on many provisioners and
Postgres (uid 999) refuses to start on an unreadable data directory.

### 1.4 Component roles

Apply against the `postgres` database (the DSNs in §5 target it):

```sql
-- pgcrypto first: the bcrypt hash for the OCI backend's htpasswd
-- (§2) is generated with gen_salt below, and it must exist before
-- that step runs.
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

Role names use **underscores, not hyphens** — a hyphenated role name is
not shell-sourceable (`wp-gate=...` is not a valid assignment), and the
Secret-staging commands in
[Installation §5](installation.md#5-secrets-to-stage-before-install)
build DSNs from these names. Each password is generated once and goes
straight into the matching DSN Secret — the plaintext is never needed
again. The DSNs then point at the in-cluster FQDN, e.g.

```sh
kubectl -n weftplane create secret generic registry-db \
  --from-literal=dsn='postgres://wp_registry:<strong-password>@weftplane-postgres.weftplane-infra.svc.cluster.local:5432/postgres?sslmode=require'
```

## 2. Self-hosted OCI backend (distribution)

The Registry chart's `backend.kind=distribution` needs an
OCI-compliant registry for artifact blobs
([Installation §2](installation.md#2-datastore-provisioning)). The
`registry:2` image ships no `htpasswd` binary and its `apr1` hash
support silently fails auth, so generate a **bcrypt** entry with the
`pgcrypto` extension provisioned above:

```sh
# bcrypt entry for the registry's own user (cost 12)
HASH=$(kubectl -n weftplane-infra exec weftplane-postgres-0 -- \
  env PGPASSWORD='<superuser-password>' psql -U postgres -d postgres -tAc \
  "SELECT 'registry-user:' || crypt('<strong-password>', gen_salt('bf', 12));")
printf '%s\n' "$HASH" > htpasswd
kubectl -n weftplane-infra create secret generic oci-backend-htpasswd --from-file=htpasswd=htpasswd
```

The **same** username/password pair goes into the Registry chart's
`backend.existingSecret` (keys `backend-username`, `backend-password`):

```sh
kubectl -n weftplane create secret generic registry-backend \
  --from-literal=backend-username=registry-user \
  --from-literal=backend-password='<strong-password>'
```

```yaml
apiVersion: v1
kind: Service
metadata:
  name: weftplane-oci-backend
  namespace: weftplane-infra
  labels:
    app: weftplane-oci-backend
spec:
  ports:
    - name: http
      port: 5000
      targetPort: 5000
  selector:
    app: weftplane-oci-backend
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: weftplane-oci-backend
  namespace: weftplane-infra
spec:
  replicas: 1
  selector:
    matchLabels:
      app: weftplane-oci-backend
  template:
    metadata:
      labels:
        app: weftplane-oci-backend
    spec:
      containers:
        - name: distribution
          image: registry:2
          env:
            - name: REGISTRY_AUTH
              value: htpasswd
            - name: REGISTRY_AUTH_HTPASSWD_REALM
              value: basic-realm
            - name: REGISTRY_AUTH_HTPASSWD_PATH
              value: /auth/htpasswd
          ports:
            - name: http
              containerPort: 5000
          volumeMounts:
            - name: htpasswd
              mountPath: /auth
            - name: data
              mountPath: /var/lib/registry
      volumes:
        - name: htpasswd
          secret:
            secretName: oci-backend-htpasswd
        - name: data
          emptyDir: {}      # swap for a PVC in production — blobs are lost on restart otherwise
```

The Registry chart then points at it:

```sh
--set backend.kind=distribution \
--set backend.url=http://weftplane-oci-backend.weftplane-infra.svc.cluster.local:5000 \
--set backend.existingSecret=registry-backend
```

This backend is the OCI source Gate resolves pulls from
(`roots.ociBackend`, Installation §6.2); artifact publishing is not
implemented on v1.0.x (see the limitation box in
[Installation §10](installation.md#10-smoke-checks)).
