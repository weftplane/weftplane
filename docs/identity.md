# Identity, SSO, and access

Core is the platform's identity and authorization authority. Every request —
from the Console, `wftctl`, the REST API, or a Kubernetes admission webhook —
resolves to a Core principal and is authorized against that principal's role
bindings. This page explains how identity works, how to enable OIDC single
sign-on for the Console and the CLI, how to onboard a team, and how to
troubleshoot the common failures.

Interactive login is **OIDC-only**: Core has no local passwords. There are
exactly three ways a caller becomes authenticated:

- an **OIDC session** created from an IdP ID token (Console SSO, or
  `wftctl login` via the RFC 8628 device flow);
- the **bootstrap token**, a single-use platform-admin credential minted once
  on first start;
- an **API token** issued to a service account for automation.

## 1. How identity works

### 1.1 Core verifies ID tokens itself

Core is a pure OIDC relying party. It does not proxy the IdP or trust a
front-end assertion: on `POST /v1/auth/sessions` it verifies the submitted ID
token against the configured issuer.

Two values configure it (umbrella `core.config.*`, Core env
`CORE_IDP_ISSUER` / `CORE_IDP_AUDIENCE`):

- **Issuer** (`core.config.idpIssuer`) — the exact `iss` claim Core accepts.
  Core fetches `<issuer>/.well-known/openid-configuration` and the `jwks_uri`
  from it, so the issuer must be reachable **from Core** and serve discovery
  and JWKS at that URL. A trailing slash is trimmed before discovery.
- **Audience** (`core.config.idpAudience`, default `wftctl`) — the ID token's
  `aud` claim must contain this value (a string equal to it, or an array that
  includes it). The default matches the CLI's fixed client id; a Console-only
  IdP may set both `core.config.idpAudience` and `console.idp.clientId` to any
  client id, as long as the two values agree.

Core accepts `RS256` and `ES256` signatures, checks `exp`, and rejects an
unknown `kid` (the JWKS is cached for five minutes and refreshed at most once
per cache cycle). A missing issuer makes the OIDC route answer
`503 oidc-unconfigured`; a bad token answers `401 invalid-id-token`.

### 1.2 Just-in-time user provisioning

The first successful ID-token exchange **creates the Core user** from the
token's claims — `sub` is the stable external subject, `email` and `name`
populate the profile. There is no pre-registration step and no invitation
required. A disabled Core user is refused with `403 user-disabled`.

### 1.3 Groups from the IdP

If the ID token carries a `groups` claim (an array of strings), Core syncs it
into Core groups: each claim string becomes (or updates) a group with
`source: oidc` and `name` equal to the claim string, and the member's OIDC
group membership is replaced with the claim's set at session creation.

Many IdPs only emit `groups` when the client asks for the `groups` scope
(Dex does; Keycloak does when the mapper lives on a scope named `groups`).
The Console requests `openid profile email groups`. `wftctl` 1.0.6 requests
`groups` only when the issuer's discovery document advertises it (device flow
and `--browser` PKCE), so group bindings apply to CLI sessions on IdPs that
offer the scope; issuers without it behave as before.

Group membership is evaluated **at session creation only**. A change in the
IdP takes effect at the member's next login; an already-open session keeps the
groups it was minted with. Bind roles to a group when you want team-wide
access that follows IdP membership.

### 1.4 Sessions

A session is created from an ID token and consists of:

- a short-lived **access token** (a signed JWT, valid 15 minutes), sent as
  `Authorization: Bearer …`;
- a **rotating refresh token**: each refresh returns a new refresh token and
  supersedes the old one.

Refresh-token reuse is treated as theft: a superseded token presented outside
the grace window **revokes the whole session family**. Do not run multiple
`wftctl` processes against one keyring session in parallel — each may race a
refresh and trigger the family kill. If you see
`your session was revoked (refresh token reuse detected)`, log in again.

### 1.5 The Console SSO flow

The Console BFF implements authorization code + PKCE (S256):

1. The browser is sent to `console.idp.authorizeUrl` with the client id and
   the redirect URI `<console.url>/auth/callback`.
2. The IdP redirects back to the Console with an authorization code.
3. The BFF exchanges the code at `console.idp.tokenUrl` (server-side, so an
   in-cluster URL is fine), receives the ID token, and calls Core's
   `POST /v1/auth/sessions` to open a session.

`console.idp.authorizeUrl` is browser-facing; `console.idp.tokenUrl` is
BFF-facing. All three of `authorizeUrl`, `tokenUrl`, and `clientId` must be
set together to enable the flow. The IdP must register the redirect URI
**exactly** as `<console.url>/auth/callback`.

### 1.6 The CLI device flow

`wftctl login` performs the RFC 8628 device authorization flow with the fixed
public client id `wftctl`:

```sh
wftctl context set <ctx> server=http://core.weftplane.local issuer=<issuer>
wftctl login                       # uses the context issuer
wftctl login --issuer <issuer>     # one-off override
wftctl whoami
```

The CLI discovers the IdP from `<issuer>/.well-known/openid-configuration`
and requires the IdP to advertise a `device_authorization_endpoint`. It refuses
a device code whose lifetime exceeds 900 seconds. `wftctl login --browser`
uses authorization code + PKCE over a loopback redirect instead (it falls back
to the device flow if it cannot bind a loopback listener). The resulting ID
token is exchanged at Core exactly as the Console's is.

The issuer the CLI uses must be the **same issuer Core verifies**, because
Core matches `iss` exactly. The CLI must also be able to reach that URL; see
[Issuer reachability](#42-issuer-reachability).

## 2. Privileges: roles, scopes, and subjects

Authorization is **deny-by-default**: an action with no matching allow rule is
denied at every enforcement point (Core API, Gate admission, Gateway runtime,
control stream).

### 2.1 Scopes

A role binding targets one scope:

| Scope | Binding route | Grants |
|---|---|---|
| platform | `POST /v1/platform/role_bindings` | platform-wide actions (IAM management, users, clusters) |
| workspace | `POST /v1/workspaces/{workspace}/role_bindings` | actions within one workspace |
| project | `POST /v1/workspaces/{workspace}/projects/{project}/role_bindings` | actions within one project |

Resource-scoped bindings also exist for individual releases/artifacts; the
three scopes above cover normal team onboarding.

### 2.2 Built-in roles

The built-in role names are `admin`, `publisher`, `deployer`, `approver`,
`viewer`, and `auditor`. Their permission sets (deny-by-default):

| Action | admin | publisher | deployer | approver | viewer |
|---|---|---|---|---|---|
| workspace.read / project.read | yes | yes | yes | yes | yes |
| workspace.create / platform bindings / users / clusters | platform admin only | — | — | — | — |
| project.create · IAM bindings/roles · service accounts · API tokens · webhooks · workspace audit | yes | — | — | — | — |
| artifact.read | yes | yes | yes | yes | yes |
| artifact.publish | yes | yes | — | — | — |
| release.read / events.read | yes | yes | yes | yes | yes |
| release.write (deploy/scale/rollback/delete) | yes | — | yes | — | — |
| logs.read | yes | yes | yes | yes | — |
| approval.decide | yes | — | — | yes | — |
| audit.read (workspace) | yes | — | — | — | — |

`GET /v1/whoami` is authn-only and not role-gated: any authenticated
principal — user or service account — receives its own bindings.

`auditor` is a separate built-in: it can read audit, Gate decisions, and
verification reports, and has **no write actions**. The workspace `admin` role
is human-only in the sense that service accounts may never hold it; `approver`
is likewise human-only. `admin` at **platform** scope is the platform-admin
role, granted to the bootstrap user at redemption.

### 2.3 Custom roles

A workspace can define custom roles as explicit rule sets:

```sh
curl -s -X POST "$CORE_URL/v1/workspaces/default/roles" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d '{"name":"release-reader","rules":[
        {"action":"release.read","effect":"allow"},
        {"action":"artifact.read","effect":"allow"},
        {"action":"audit.read","effect":"deny"}
      ]}'
```

A custom role is pinned at a version and bound like a built-in
(`role.customRoleId` instead of `role.name`). **Deny rules win over allow
rules**, including over an `admin` allow — a custom-role deny is the supported
break-glass freeze. Actions must come from the Core permission vocabulary;
unknown actions are rejected with `422`.

### 2.4 Subjects

A binding's `subject.type` is one of `user`, `group`, or `service_account`
(not `sa`), and `subject.id` is the subject's **UUID**, never its name.
A group binding grants every current member of that Core group the role;
membership is refreshed at each member's login.

### 2.5 The bootstrap token

On a fresh install Core mints a single-use, 24-hour platform-admin token
(`wfp_boot_` prefix, stored hash-only) and writes the plaintext only to the
`weftplane-core-bootstrap` Secret. It is a **one-time** credential: redeem it
once, through one path (CLI, Console pickup, or REST), and never share it.
With Core 1.0.6 and later every redemption path provisions workspace
`default`, project `default`, a workspace-admin binding for the redeeming
principal, and the platform-admin binding. After redemption it is burned; the
platform-admin identity it created is what you use for team onboarding.

## 3. Team onboarding

The flow is the same for every member: they sign in once so Core provisions
their user, then an admin binds them to roles.

### 3.1 Get an admin bearer token for REST

Workspace and platform administration is Core REST (there are no `wftctl`
verbs for users, groups, or bindings). The `wftctl` keyring stores a wrapped
credential that must never be pasted as a bearer token, so obtain a
short-lived admin access token by redeeming the bootstrap token over REST.
Keep the token material out of argv and shell history:

```sh
CORE_URL=http://core.weftplane.local

kubectl -n weftplane-system get secret weftplane-core-bootstrap \
  -o jsonpath='{.data.token}' | base64 -d > boot-token.txt
chmod 600 boot-token.txt
python3 -c 'import json,sys;print(json.dumps({"token":open(sys.argv[1]).read().strip(),"client":"cli"}))' boot-token.txt > bootstrap.json

curl -s -X POST "$CORE_URL/v1/auth/bootstrap/session" \
  -H 'Content-Type: application/json' --data @bootstrap.json > session.json
chmod 600 session.json
rm -f boot-token.txt bootstrap.json

ADMIN_TOKEN=$(python3 -c 'import json;print(json.load(open("session.json"))["accessToken"])')
```

Shell history stores the literal `$ADMIN_TOKEN`, not its value, but `curl -H
"Authorization: Bearer $ADMIN_TOKEN"` expands the token into the process argv
(visible to other local users via `ps`) and any audit/log of the command. On a
shared host, pass the header from a 0600 file instead (`curl -H @admin-headers.txt`,
with the file containing `Authorization: Bearer <token>`), and delete it when
done.

The response also carries a rotating `refreshToken`; refresh with
`POST /v1/auth/sessions/refresh` (body `{"refreshToken":"…"}`) when the access
token expires. `wftctl` sessions refresh automatically for CLI verbs. The
bootstrap token itself is single-use, so keep `session.json` until you have
finished the admin work.

Redeeming over REST counts as the first run: on Core 1.0.6 and later it also
provisions workspace `default`, project `default`, and the workspace-admin
binding. If you already redeemed the token with
`wftctl login --bootstrap-token` or Console pickup, it is burned and this call
returns `401`; re-mint a replacement through the GitOps path in
[Administration §6.1](administration.md#61-first-run-admin-bootstrap-token),
or do the REST onboarding before the CLI login. A platform-admin binding is
created for the bootstrap identity either way, so the bearer token is
sufficient for `/v1/users`, `/v1/groups`, and platform role bindings.

### 3.2 Member signs in once

Have each member sign in through the Console (SSO button) or the CLI
(`wftctl login --issuer <issuer>`). That first sign-in creates the Core user
and syncs their `groups` claim.

### 3.3 Find the user UUID

```sh
# Platform-admin only. The response is {"items":[{id,email,displayName,…}]}.
curl -s "$CORE_URL/v1/users?limit=100" \
  -H "Authorization: Bearer $ADMIN_TOKEN" | python3 -m json.tool

# Or extract one user's UUID by email:
USER_ID=$(curl -s "$CORE_URL/v1/users?limit=100" \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  | python3 -c 'import json,sys;print(next(u["id"] for u in json.load(sys.stdin)["items"] if u.get("email")=="alice@example.com"))')
```

Use the UUID — not the email or display name — in every binding.

### 3.4 Grant workspace and project roles

Bind a user to a workspace role:

```sh
curl -s -X POST "$CORE_URL/v1/workspaces/default/role_bindings" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d "{\"scope\":\"workspace\",\"role\":{\"name\":\"publisher\"},\"subject\":{\"type\":\"user\",\"id\":\"$USER_ID\"}}"
```

Bind a project role:

```sh
curl -s -X POST "$CORE_URL/v1/workspaces/default/projects/default/role_bindings" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d '{"scope":"project","role":{"name":"deployer"},"subject":{"type":"user","id":"<user-uuid>"}}'
```

Grant platform admin (platform scope, platform-admin caller only):

```sh
curl -s -X POST "$CORE_URL/v1/platform/role_bindings" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d '{"scope":"platform","role":{"name":"admin"},"subject":{"type":"user","id":"<user-uuid>"}}'
```

A malformed bind is rejected with `422`: `subject.type` must be `user`,
`group`, or `service_account`, and `subject.id` must be a UUID. Service
accounts cannot hold `admin` or `approver`.

### 3.5 Grant team-wide access with a group binding

If the IdP emits a `groups` claim (for example `weftplane-team`), bind the
Core group once and every member inherits the role at their next login:

```sh
# Find the Core group UUID (source "oidc", name = the claim string).
GROUP_ID=$(curl -s "$CORE_URL/v1/groups?limit=100" \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  | python3 -c 'import json,sys;print(next(g["id"] for g in json.load(sys.stdin)["items"] if g.get("name")=="weftplane-team"))')

curl -s -X POST "$CORE_URL/v1/workspaces/default/role_bindings" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d "{\"scope\":\"workspace\",\"role\":{\"name\":\"deployer\"},\"subject\":{\"type\":\"group\",\"id\":\"$GROUP_ID\"}}"
```

The group appears after its first member signs in. Removing a member from the
IdP group takes effect at that member's next login.

### 3.6 Service accounts and API tokens for automation

Service accounts are workspace-scoped, start with no bindings, and can never
hold `admin` or `approver` or perform IAM management. Create one, bind it, and
mint a scoped API token:

```sh
# 1. Create the service account (workspace is in the path, not the body).
SA_ID=$(curl -s -X POST "$CORE_URL/v1/workspaces/default/service_accounts" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d '{"name":"ci-publisher"}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["id"])')

# 2. Bind it to a workspace role.
curl -s -X POST "$CORE_URL/v1/workspaces/default/role_bindings" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d "{\"scope\":\"workspace\",\"role\":{\"name\":\"publisher\"},\"subject\":{\"type\":\"service_account\",\"id\":\"$SA_ID\"}}"

# 3. Mint an API token. Default expiry is 90 days; the maximum is 365.
curl -s -X POST "$CORE_URL/v1/workspaces/default/service_accounts/$SA_ID/tokens" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d '{"name":"ci-publisher-token"}' > sa-token.json
chmod 600 sa-token.json
# -> {"id":…,"name":…,"tokenPrefix":…,"token":"wfp_…","expiresAt":…}
# The token is shown once and never re-emitted; store it 0600.
```

API tokens carry a mandatory expiry and are the credential for automation
calling the Core REST API. Do not use a human session token in a pipeline.

### 3.7 Map Kubernetes identities for Gate

Gate resolves each admission request's Kubernetes principal through Core
(`iam.k8s_identity_mappings`). An unmapped principal is denied fail-closed
with `gate.baseline.identity-mapped`. Map the principal to an active Core
**user** (not to a platform role):

```sh
K8S_PRINCIPAL=$(kubectl auth whoami -o jsonpath='{.status.userInfo.username}')

wftctl cluster map-identity --cluster <cluster-name> \
  --principal "$K8S_PRINCIPAL" --user-id "$USER_ID"
```

`--user-id` takes the Core user UUID from `GET /v1/users` or `wftctl whoami`
→ `principal.id`; service-account ids are not valid values (the FK references
`iam.users`). A mapping with `principal_id` NULL is an explicit deny that wins
for that principal. See [Installation §8](installation.md#map-kubernetes-identities-required-before-agent-crs-are-admitted)
for the cautions and the SQL fallback.

## 4. Enabling SSO

### 4.1 Umbrella values

Set these values in a values file and upgrade. The defaults leave SSO off;
bootstrap-token and API-token auth keep working.

| Value | Meaning |
|---|---|
| `core.config.idpIssuer` | Exact issuer Core accepts and fetches discovery/JWKS from. Must be reachable from Core. |
| `core.config.idpAudience` | Audience the ID token's `aud` must contain. Default `wftctl` (the CLI's fixed client id). |
| `console.idp.authorizeUrl` | Browser-facing authorization endpoint. Enables Console SSO when set with the next two. |
| `console.idp.tokenUrl` | BFF-facing token endpoint (server-side exchange). |
| `console.idp.clientId` | Public client id registered with the IdP. Default `wftctl`, matching the CLI so one client serves both. |
| `console.console.url` | Public Console origin; the IdP redirect URI must be exactly `<console.url>/auth/callback`. |
| `console.networkPolicy.idpNamespace` | Namespace of an in-cluster IdP for the Console's egress policy. Empty = any destination (public IdP). |
| `console.networkPolicy.idpPort` | IdP port for the egress policy. Default `443`; use `5556` for Dex. |
| `console.cookieSecure` / `console.csp.upgradeInsecureRequests` | Set `"1"` / `true` behind TLS. |

A partial `console.idp` configuration fails the render: setting
`authorizeUrl` without `tokenUrl` and `clientId`, or without
`core.config.idpIssuer`, aborts `helm install`/`upgrade` with an actionable
message.

### 4.2 Issuer reachability

Four parties reach the IdP, and the URLs they use need not be identical — only
the **issuer string** must match Core's `core.config.idpIssuer` exactly:

- **Core** must reach the issuer URL for discovery and JWKS.
- **The browser** must reach `console.idp.authorizeUrl`.
- **The Console BFF** must reach `console.idp.tokenUrl`.
- **The CLI** must reach the issuer URL for the device flow.

A common split: an in-cluster issuer URL (for Core and the BFF) plus a public
ingress URL for the browser's authorize endpoint. This works for Console SSO.
The CLI is different: because Core matches `iss` exactly, the CLI must reach
the **issuer** URL, not the public authorize URL. If the issuer is an
in-cluster Service name, run the CLI where that name resolves (inside the
cluster), or expose the IdP under one URL that resolves both in-cluster and
from your workstation (split-horizon DNS) and use that single URL as the
issuer everywhere.

### 4.3 Redirect URI

Register exactly `<console.url>/auth/callback` with the IdP — for example
`http://console.weftplane.local/auth/callback`. A trailing slash, a different
port, or a different scheme is a different URI and the IdP will refuse the
authorization request. If `console.url` is the default
`http://console.weftplane.local`, register that; if you change the Ingress
host or enable TLS, update `console.url` and re-register the redirect URI.

### 4.4 Audience semantics

Core accepts an ID token when `aud` contains `core.config.idpAudience`. How
`aud` is populated is IdP-specific:

- **Dex** sets `aud` to the client id. Set `core.config.idpAudience` equal to
  `console.idp.clientId`.
- **Keycloak** puts the client id in `aud` by default; add an audience mapper
  if you want a custom audience value, then set `core.config.idpAudience` to
  match.
- If one client serves both the Console and the CLI, use its id for both
  `console.idp.clientId` and `core.config.idpAudience`.

The CLI's device flow always presents the client id `wftctl`; there is no CLI
flag to change it. To support both Console SSO and CLI login against one IdP,
register **one public client with id `wftctl`** and leave the umbrella defaults
in place: `console.idp.clientId: wftctl` and `core.config.idpAudience: wftctl`.
For a Console-only deployment, any client id works — set both values to it so
they agree.

### 4.5 TLS and cookies

The umbrella's Console defaults (`cookieSecure="0"`, CSP upgrade off) are for
the plain-HTTP quickstart. Behind TLS, set `ingress.tls.enabled=true`,
`console.cookieSecure="1"`, and `console.csp.upgradeInsecureRequests=true`,
and use an `https://` `console.url` with a matching `https://` redirect URI.

### 4.6 The CLI client id

`wftctl` always uses the fixed public client id `wftctl`; it is not
configurable. Register that client (or share one public client id as above)
with the IdP. The IdP must advertise a `device_authorization_endpoint` for the
default flow; otherwise use `wftctl login --browser`. `wftctl` 1.0.6 requests
the `groups` scope only when the issuer's discovery advertises it, so IdP group
bindings apply to CLI sessions where the scope exists. CLIs 1.0.0–1.0.4 request
`openid offline_access` and do not request `groups`.

## 5. Dex worked example

Dex is a lightweight reference/test IdP that supports static clients, a
password DB, and the RFC 8628 device flow for public clients. It is suitable
for a lab or an air-gapped evaluation; for production, use your organization's
IdP (see [Keycloak notes](#6-keycloak-notes)). Use **Dex v2.46.0 or later**:
static-password `groups` requires v2.45.0+, and v2.46 also fixes the device-flow
callback path for issuers with a path prefix such as `/dex`. The manifests
below deploy Dex in `weftplane-system` with an in-cluster issuer and a public
ingress for the browser.

Dex passwords are **bcrypt hashes in the config**, not plaintext. Generate a
hash without putting the password in shell history:

```sh
read -r -s DEX_PASSWORD          # no echo
htpasswd -bnBC 10 "" "$DEX_PASSWORD" | tr -d ':\n'
unset DEX_PASSWORD
```

Paste the resulting `$2y$…` string into `staticPasswords[].hash` below.
`htpasswd -b` requires the password on argv (there is no stdin-only batch mode
for the bcrypt format Dex expects), so the plaintext is briefly visible in the
local process list. Run this on a trusted workstation, not a shared host, and
`unset` the variable immediately (as above).

### 5.1 Dex manifests

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: dex
data:
  config.yaml: |
    issuer: http://dex.weftplane-system.svc.cluster.local:5556/dex
    storage:
      type: memory
    web:
      http: 0.0.0.0:5556
    oauth2:
      skipApprovalScreen: true
      grantTypes:
        - authorization_code
        - refresh_token
        - urn:ietf:params:oauth:grant-type:device_code
      responseTypes: ["code"]
    enablePasswordDB: true
    staticClients:
      - id: wftctl
        name: Weftplane
        public: true
        redirectURIs:
          - http://console.weftplane.local/auth/callback
    staticPasswords:
      - email: admin@weftplane.local
        hash: "<bcrypt-hash>"
        username: admin
        userID: "0e5b3d9f-1c2a-4f6b-9a7d-2c8e4b1f6a3d"
        groups:
          - platform-admins
          - team-a
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: dex
spec:
  replicas: 1
  selector:
    matchLabels:
      app: dex
  template:
    metadata:
      labels:
        app: dex
    spec:
      containers:
        - name: dex
          image: ghcr.io/dexidp/dex:v2.46.0
          args: ["serve", "/etc/dex/config.yaml"]
          ports:
            - containerPort: 5556
          volumeMounts:
            - name: config
              mountPath: /etc/dex
          readinessProbe:
            httpGet:
              path: /dex/healthz
              port: 5556
      volumes:
        - name: config
          configMap:
            name: dex
---
apiVersion: v1
kind: Service
metadata:
  name: dex
spec:
  selector:
    app: dex
  ports:
    - name: http
      port: 5556
      targetPort: 5556
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: dex
spec:
  ingressClassName: nginx
  rules:
    - host: dex.weftplane.local
      http:
        paths:
          - path: /dex
            pathType: Prefix
            backend:
              service:
                name: dex
                port:
                  number: 5556
```

Apply the manifests and wait for Dex to be ready:

```sh
kubectl -n weftplane-system apply -f dex.yaml
kubectl -n weftplane-system rollout status deploy/dex
```

### 5.2 Enable SSO in the umbrella

Save this as `sso-values.yaml`. The issuer is the in-cluster URL Core verifies;
the browser-facing authorize URL is the ingress URL; the BFF exchanges tokens
at the in-cluster token URL. Because Dex sets `aud` to the client id, the
audience and client id are both `wftctl` — one public client serves Console SSO
and CLI device login.

```yaml
core:
  config:
    idpIssuer: http://dex.weftplane-system.svc.cluster.local:5556/dex
    idpAudience: wftctl
console:
  console:
    url: http://console.weftplane.local
  idp:
    authorizeUrl: http://dex.weftplane.local/dex/auth
    tokenUrl: http://dex.weftplane-system.svc.cluster.local:5556/dex/token
    clientId: wftctl
  networkPolicy:
    idpNamespace: weftplane-system
    idpPort: 5556
```

```sh
helm upgrade weftplane oci://ghcr.io/weftplane/weftplane --version 1.2.2 \
  -n weftplane-system --reuse-values -f sso-values.yaml
```

Add `dex.weftplane.local` to your `/etc/hosts` (point it at the ingress
address) so the browser can reach the authorize URL.

### 5.3 First sign-in and admin grant

Open `http://console.weftplane.local`, choose **Sign in with SSO**, and log in
with the Dex static user. The login form field is the **email**
(`admin@weftplane.local`) — Dex's password DB is keyed by email, not username.
The first sign-in provisions the Core user; that user starts with no platform
privileges.

Dex v2.45.0+ honors `staticPasswords[].groups` and includes them in the ID
token when the client requests the `groups` scope. The Console requests
`openid profile email groups`, and `wftctl` 1.0.6 requests it when advertised,
so the example above creates the Core groups `platform-admins` and `team-a` on
first login. Bind `platform-admins` once to grant team-wide access (§3.5):

```sh
GROUP_ID=$(curl -s "$CORE_URL/v1/groups?limit=100" \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  | python3 -c 'import json,sys;print(next(g["id"] for g in json.load(sys.stdin)["items"] if g.get("name")=="platform-admins"))')

curl -s -X POST "$CORE_URL/v1/workspaces/default/role_bindings" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d "{\"scope\":\"workspace\",\"role\":{\"name\":\"deployer\"},\"subject\":{\"type\":\"group\",\"id\":\"$GROUP_ID\"}}"
```

To make the Dex admin a platform admin, redeem the bootstrap token for an
admin access token (§3.1), find the user's UUID (§3.3), then bind platform
`admin`:

```sh
curl -s -X POST "$CORE_URL/v1/platform/role_bindings" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d '{"scope":"platform","role":{"name":"admin"},"subject":{"type":"user","id":"<dex-user-uuid>"}}'
```

### 5.4 CLI device login

The CLI must reach the issuer URL for the device flow. With the in-cluster
issuer above, run `wftctl` where
`dex.weftplane-system.svc.cluster.local` resolves (inside the cluster), or
switch Dex to a single issuer URL that resolves both in-cluster and from your
workstation (split-horizon DNS) and use that URL in all three places — Core's
issuer, the browser authorize URL, and the CLI.

```sh
wftctl context set weftplane server=http://core.weftplane.local \
  workspace=default issuer=http://dex.weftplane-system.svc.cluster.local:5556/dex
wftctl login
wftctl whoami
```

`wftctl` presents client id `wftctl`; the Dex client above is public, so no
client secret is involved, and the device flow uses no redirect URI. When
prompted, open the device verification URI, which is `<issuer>/device` (here
`http://dex.weftplane-system.svc.cluster.local:5556/dex/device`), and enter the
code. That URI is **browser-facing**: with the in-cluster issuer above, an
outside browser cannot resolve `dex.weftplane-system.svc.cluster.local`, so
either reach it through the public ingress (`http://dex.weftplane.local/dex/device`)
or port-forward Dex, or use the split-horizon/public-issuer option below. Dex
2.33 and later support the RFC 8628 device flow; if an older build does not
advertise `device_authorization_endpoint`, upgrade Dex. The `--browser` PKCE
flow needs a registered loopback redirect URI, which Dex's exact-match redirect
list makes awkward — prefer the device flow.

If the CLI runs outside the cluster and the issuer is in-cluster, either run
`wftctl` in-cluster or switch Dex to a single **publicly resolvable** issuer
URL (split-horizon DNS or a hosts entry) that Core can also resolve, and use
that exact string for `core.config.idpIssuer`, the browser authorize URL, and
the CLI. Core requires an exact `iss` match, so the issuer string must be
identical everywhere.

## 6. Keycloak notes

- **Client.** Create a public client (Client authentication off) with
  Standard flow enabled and PKCE (`S256`) enforced. Set the valid redirect URI
  to exactly `<console.url>/auth/callback` (for example
  `https://console.example.com/auth/callback`). Set `console.idp.clientId` to
  the client id, `console.idp.tokenUrl` to
  `https://<keycloak>/realms/<realm>/protocol/openid-connect/token`, and
  `console.idp.authorizeUrl` to
  `https://<keycloak>/realms/<realm>/protocol/openid-connect/auth`. All three
  IdP values plus a non-empty `console.console.url` are required; otherwise the
  Console reports `idpEnabled:false` and SSO is silently off.
- **Issuer.** `core.config.idpIssuer` is
  `https://<keycloak>/realms/<realm>` (Keycloak's issuer includes the realm
  path). Pin Keycloak's `--hostname` to the public issuer URL exactly, so the
  advertised `iss` never depends on the request host. Core must be able to
  reach the issuer for discovery and JWKS; with an in-cluster Keycloak, use the
  in-cluster URL as the issuer and a public URL for
  `console.idp.authorizeUrl`, or split-horizon DNS.
- **Audience.** Keycloak's ID token `aud` is the client id by default. Either
  set `core.config.idpAudience` to the client id, or add an **Audience**
  mapper on the `wftctl` client with `id.token.claim` true and your configured
  audience as an extra audience (then set `core.config.idpAudience` to that
  value).
- **Groups.** Create a client scope named `groups` (dedicated, or added as a
  default scope on the client) with an **oidc-group-membership-mapper**:
  claim name `groups`, `id.token.claim` true, and "Full group path" off
  (`full.path: false`). Because the scope is named `groups`, `wftctl` 1.0.6's
  conditional request resolves and the CLI's ID token carries the plain group
  names. Core syncs them with `source: oidc`.
- **CLI.** Enable the Device Authorization Grant on a public client with id
  `wftctl`, or share the Console's client id as described in
  [Audience semantics](#44-audience-semantics). `wftctl login --issuer
  https://<keycloak>/realms/<realm>` must be able to reach Keycloak.
- **Split DNS.** If Keycloak runs in-cluster under a public hostname, make
  that hostname resolve to the in-cluster Service for Core and to the ingress
  for browsers and the CLI.

## 7. Verification and troubleshooting

Check that the Console sees its IdP configuration:

```sh
curl -s -H 'x-weftplane-console: 1' http://console.weftplane.local/auth/config
# {"idpEnabled":true,"pickupEnabled":true,"client":"console"}
```

`idpEnabled` is true only when `console.idp.authorizeUrl`, `console.idp.tokenUrl`,
and `console.idp.clientId` are all set **and** `console.console.url` is
non-empty (the redirect URI is `<console.url>/auth/callback`). If any is
missing, `idpEnabled` is false and SSO is silently off. Then:

```sh
# Core's readiness (unrelated to OIDC, but confirms the pod is serving).
curl -s http://core.weftplane.local/readyz

# CLI login and identity.
wftctl login --issuer <issuer>
wftctl whoami
```

| Symptom | Cause and fix |
|---|---|
| `503 oidc-unconfigured` from Core | `core.config.idpIssuer` is empty. Set it to the exact issuer URL. |
| `401 invalid-id-token` | `iss` does not match `core.config.idpIssuer` exactly, `aud` does not contain `core.config.idpAudience`, the token is expired, or the signature/JWKS fetch failed. Check the issuer string byte-for-byte and the audience mapping. |
| Console returns `502 idp-exchange-failed` | The BFF could not reach `console.idp.tokenUrl`. Use an in-cluster URL and set `console.networkPolicy.idpNamespace`/`idpPort` for an in-cluster IdP. |
| IdP says "invalid redirect URI" | The registered redirect URI is not exactly `<console.url>/auth/callback`. Check scheme, host, port, and trailing slash. |
| Browser reaches the authorize URL but the Console never gets a session | `console.idp.tokenUrl` or `clientId` is wrong, or the client is confidential and requires a secret the BFF does not send. Use a public client with PKCE. |
| CLI: `issuer … does not advertise device_authorization_endpoint` | The IdP does not support the device flow, or the issuer URL is wrong. Upgrade the IdP (Dex 2.33+) or use an IdP that supports RFC 8628; `--browser` PKCE needs a registered loopback redirect URI. |
| CLI: `no issuer configured for context` | Set `issuer=<url>` in `wftctl context set`, or pass `--issuer`. |
| CLI cannot reach the issuer | The issuer is an in-cluster name. Run the CLI in-cluster, or expose the IdP under a URL that resolves everywhere and use that as the issuer. |
| CLI session has no groups | The IdP does not advertise the `groups` scope, so `wftctl` does not request it. Expose a `groups` scope with a group mapper (Dex v2.45.0+ static groups or a group-capable connector; Keycloak scope named `groups`). |
| Groups are not effective mid-session | Group membership is evaluated at session creation; the member must log in again. |
| `your session was revoked (refresh token reuse detected)` | Parallel processes raced a refresh. Log in again; do not run authenticated CLI commands concurrently. |
| Console SSO enabled but bootstrap pickup still needed | The bootstrap token remains valid for CLI/API first-run even when Console SSO is on. Redeem it through one path only. |

The Console's **Session pickup** form (bootstrap token) remains available
whenever `console.pickupDisabled="0"`, including alongside SSO. It is the
first-run path for a platform with no users yet.

## 8. Security notes

- **The bootstrap token is a one-time platform-admin credential.** It is
  single-use and expires 24 hours after minting. Never share it, never put it
  in argv, and pick exactly one redemption path.
- **One session per member.** Each human uses their own IdP identity; do not
  share sessions or keyring stores. Automation uses a service account and its
  own scoped API token.
- **No local passwords.** Core stores no password hashes; interactive login is
  OIDC only. A Dex password DB is a test convenience, not a production
  identity store.
- **Group changes apply at the next login.** Bind groups for team-wide access,
  but expect membership changes to take effect at the member's next session.
- **Refresh-token reuse revokes the family.** Do not run authenticated
  `wftctl` commands concurrently against one session.
- **Service accounts are not people.** They cannot hold `admin` or `approver`,
  cannot manage IAM, and should be bound to the narrowest role that does the
  job.
- **Audit everything.** Binding changes and token creation are audited
  (`binding.create`, `token.create`, …). A direct database write bypasses the
  audit trail; use the REST API.
- **Rotate and revoke.** Disable a departed user with
  `PATCH /v1/users/{id}` body `{"status":"disabled"}` (platform admin); revoke
  a leaked API token with
  `DELETE /v1/workspaces/{ws}/service_accounts/{sa}/tokens/{tokenId}`. Tokens
  carry mandatory expiry (default 90 days, maximum 365).
