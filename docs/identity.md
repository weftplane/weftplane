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
The Console requests `openid profile email groups`. `wftctl` 1.0.9 requests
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
a device code whose lifetime exceeds 900 seconds. `wftctl` 1.0.7 and later
send PKCE S256 on the device authorization request when the issuer advertises
it (Keycloak does), which is required by clients that enforce PKCE; 1.0.6 and
earlier send no PKCE. `wftctl login --browser` uses authorization code + PKCE
over a loopback redirect instead (it falls back to the device flow if it
cannot bind a loopback listener). `--print-code` prints the approval screen
immediately for headless use. The resulting ID token is exchanged at Core
exactly as the Console's is.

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
| `console.networkPolicy.idpNamespace` | Namespace of an in-cluster IdP for the Console's egress policy. Fail-closed: when empty, set `idpCIDR`; otherwise the render fails. |
| `console.networkPolicy.idpCIDR` | External IdP CIDR allowlist for Console egress. Catch-all CIDRs are rejected unless `idpAllowAny=true`. |
| `console.networkPolicy.idpAllowAny` | Explicit opt-in to any IdP destination (for IdPs with unpinned egress IPs). Default `false`. |
| `console.networkPolicy.idpPort` | IdP port for the egress policy. Default `443`; use `8080` for an in-cluster Keycloak or `5556` for Dex. |
| `console.cookieSecure` / `console.csp.upgradeInsecureRequests` | Console chart defaults are secure (`"1"` / `true`); keep them behind TLS. Plain-HTTP dev installs must opt out explicitly. |

A partial `console.idp` configuration fails the render: setting
`authorizeUrl` without `tokenUrl` and `clientId`, or without
`core.config.idpIssuer`, aborts `helm install`/`upgrade` with an actionable
message. Enabling Console SSO also requires an IdP egress source
(`idpNamespace`, `idpCIDR`, or explicit `idpAllowAny=true`) unless
`console.networkPolicy.profile=open`. `idpAllowAny` must be a real YAML
boolean; a catch-all `idpCIDR` is rejected unless it is true. The umbrella
also fails a plain default render until the required component NetworkPolicy
CIDR keys are supplied via a values file (see
[Installation §3](installation.md#3-one-command-install)).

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

Keycloak with `hostname.strict` advertises the configured hostname, so an
in-cluster Keycloak addressed by an external name needs that name to resolve
inside the cluster too — split-horizon DNS or an equivalent host alias — for
Core's discovery/JWKS fetch and the BFF's token exchange. The browser must
also resolve the same hostname to reach the authorization endpoint. If the
Keycloak install ships its own ingress NetworkPolicy, allow the
`weftplane-system` namespace on the Keycloak service port; otherwise both
fetches time out even though DNS resolves.

### 4.3 Redirect URI

Register exactly `<console.url>/auth/callback` with the IdP — for example
`https://console.weftplane.example.com/auth/callback` (or
`http://console.weftplane.local/auth/callback` for a plain-HTTP dev install).
A trailing slash, a different port, or a different scheme is a different URI
and the IdP will refuse the authorization request. The umbrella's
`console.console.url` defaults to `https://console.weftplane.local`; register
exactly the URL you set, and update it and re-register the redirect URI when
you change the Ingress host, scheme, or TLS.

### 4.4 Audience semantics

Core accepts an ID token when `aud` contains `core.config.idpAudience`. How
`aud` is populated is IdP-specific:

- **Keycloak** puts the client id in `aud` by default; add an audience mapper
  if you want a custom audience value, then set `core.config.idpAudience` to
  match.
- **Dex** sets `aud` to the client id. Set `core.config.idpAudience` equal to
  `console.idp.clientId`.
- If one client serves both the Console and the CLI, use its id for both
  `console.idp.clientId` and `core.config.idpAudience`.

The CLI's device flow always presents the client id `wftctl`; there is no CLI
flag to change it. To support both Console SSO and CLI login against one IdP,
register **one public client with id `wftctl`** and leave the umbrella defaults
in place: `console.idp.clientId: wftctl` and `core.config.idpAudience: wftctl`.
For a Console-only deployment, any client id works — set both values to it so
they agree.

### 4.5 TLS and cookies

The umbrella no longer overrides Console security settings; the Console
chart's secure defaults apply (`cookieSecure="1"`, CSP
`upgradeInsecureRequests=true`, bootstrap-token pickup disabled). Behind TLS,
use an `https://` `console.url` with a matching `https://` redirect URI. Only
for a plain-HTTP dev install opt out explicitly with
`console.cookieSecure="0"` and `console.csp.upgradeInsecureRequests=false`.

### 4.6 The CLI client id

`wftctl` always uses the fixed public client id `wftctl`; it is not
configurable. Register that client (or share one public client id as above)
with the IdP. The IdP must advertise a `device_authorization_endpoint` for the
default flow; otherwise use `wftctl login --browser`. `wftctl` 1.0.9 requests
the `groups` scope only when the issuer's discovery advertises it, so IdP group
bindings apply to CLI sessions where the scope exists. CLIs 1.0.0–1.0.4 request
`openid offline_access` and do not request `groups`.

`wftctl` 1.0.7 and later send PKCE S256 on the device authorization request
when discovery advertises `code_challenge_methods_supported` (Keycloak does),
and send the matching `code_verifier` when polling the token endpoint. This is
required when the client enforces PKCE — for example a Keycloak client with
`pkce.code.challenge.method = S256`. Earlier CLI builds omit PKCE and fail
against such a client with `Missing parameter: code_challenge_method`; either
upgrade to 1.0.7+ or leave PKCE unset on the client. `wftctl login
--print-code` prints the approval screen immediately rather than buffering it
until after polling, which makes headless login usable.

## 5. Keycloak worked example

Keycloak is the reference IdP for Weftplane: the platform is a generic OIDC
relying party, so an existing realm needs only a public client, a `groups`
scope, and the umbrella's issuer/endpoint values. There is no
Weftplane-specific Keycloak code or plugin. The example below uses realm
`homelab` and issuer `https://keycloak.example.com/realms/homelab`.

Validated against Keycloak 26.8.2 with Core 1.0.11: Console
authorization-code + PKCE, CLI device flow with PKCE, just-in-time user
provisioning, and `groups` sync all work against an unmodified realm.

### 5.1 Client and group scope

Create one **public** client (Client authentication **Off**) named `wftctl`.
It serves both Console SSO and the CLI, whose client id is fixed:

- **Standard flow:** Enabled.
- **Device Authorization Grant:** Enabled (Advanced settings →
  `oauth2.device.authorization.grant.enabled`).
- **PKCE:** `pkce.code.challenge.method = S256`. Keycloak then requires PKCE
  on both the authorization-code and device authorization requests; CLI
  builds from 1.0.7 send it automatically (see §4.6).
- **Valid redirect URIs:** exactly `<console.url>/auth/callback` — for
  example `https://console.weftplane.example.com/auth/callback` (or
  `http://console.weftplane.local/auth/callback` for a plain-HTTP dev
  install). The device flow uses no redirect URI, so no extra entry is needed.
- **Audience:** leave the default. Keycloak's ID token `aud` contains the
  client id, so `core.config.idpAudience: wftctl` matches.

Then create a realm **client scope** named `groups` (Clients → Client
scopes → Create) with an **oidc-group-membership-mapper**:

- Claim name: `groups`
- Add to ID token: On
- Add to access token / userinfo: optional
- Full group path: Off (`full.path: false`), so Core receives plain names
  such as `platform-admins`, not `/platform-admins`.

Assign the scope as a **default** client scope on `wftctl`. Creating the
scope named `groups` also makes it appear in discovery's
`scopes_supported`, which is what makes `wftctl` request it (§1.3).

If the realm's **Email as username** policy is on, the sign-in username is
the user's email address, not the short username.

### 5.2 Enable SSO in the umbrella

```yaml
core:
  config:
    idpIssuer: https://keycloak.example.com/realms/homelab
    idpAudience: wftctl
console:
  console:
    url: https://console.weftplane.example.com   # match ingress/TLS
  idp:
    authorizeUrl: https://keycloak.example.com/realms/homelab/protocol/openid-connect/auth
    tokenUrl: https://keycloak.example.com/realms/homelab/protocol/openid-connect/token
    clientId: wftctl
  networkPolicy:
    # Public IdP: pin its egress CIDRs. Use idpAllowAny: true only when the
    # IdP's addresses cannot be pinned.
    idpCIDR: [203.0.113.0/24]
    idpPort: 443
```

For an in-cluster Keycloak, set `idpNamespace: keycloak` and `idpPort:
8080` instead (and drop `idpCIDR`).

```sh
helm upgrade weftplane oci://ghcr.io/weftplane/weftplane --version 1.2.6 \
  -n weftplane-system --reuse-values -f sso-values.yaml
```

The issuer is Keycloak's realm URL exactly. With `hostname.strict` set,
Keycloak advertises the configured hostname; when HTTP is enabled and no
port is pinned, the advertised issuer carries the port actually used — for
example `http://keycloak.homelab.lan:8080/realms/homelab`. An ingress that
forwards the standard port (80/443) yields an issuer with no port, for
example `http://keycloak.homelab.lan/realms/homelab`; match that string
instead. Use the advertised string everywhere: Core's issuer, the Console
endpoints, and the CLI.

Four reachability paths matter (§4.2):

- Core must reach the issuer URL for discovery and JWKS.
- The browser must reach `console.idp.authorizeUrl`.
- The Console BFF must reach `console.idp.tokenUrl`.
- The CLI must reach the issuer URL.

For an in-cluster Keycloak addressed by an external hostname, make that
hostname resolve inside the cluster (split-horizon DNS or an equivalent
host alias) for Core and the BFF. Also allow the traffic. If Core and the
BFF connect to the Keycloak service directly, set
`console.networkPolicy.idpNamespace`/`idpPort` and allow the
`weftplane-system` namespace on the Keycloak service port. If they reach
Keycloak through an ingress controller (common when the browser uses the
same hostname on port 80/443), allow the controller's namespace — for
example `kube-system` — on the Keycloak service port, and set
`console.networkPolicy.idpNamespace` to the controller's namespace and
`idpPort` to its backend port; the policy matches the port after service
DNAT, not the ingress port. Without these, Console token exchange fails
with `502 idp-exchange-failed` and Core's JWKS fetch times out.

### 5.3 First sign-in and admin grant

Open your Console origin (`https://console.weftplane.example.com` above; use `http://console.weftplane.local` only for a plain-HTTP dev install with explicit overrides), choose **Sign in with SSO**, and log
in with a Keycloak user. The first sign-in JIT-provisions the Core user; it
starts with no platform privileges. If the user is in a Keycloak group and
the `groups` scope is assigned, Core creates the matching `source: oidc`
group at the same time.

Bind `platform-admins` once to grant team-wide access (§3.5):

```sh
GROUP_ID=$(curl -s "$CORE_URL/v1/groups?limit=100" \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  | python3 -c 'import json,sys;print(next(g["id"] for g in json.load(sys.stdin)["items"] if g.get("name")=="platform-admins"))')

curl -s -X POST "$CORE_URL/v1/workspaces/default/role_bindings" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d "{\"scope\":\"workspace\",\"role\":{\"name\":\"deployer\"},\"subject\":{\"type\":\"group\",\"id\":\"$GROUP_ID\"}}"
```

To make the first Keycloak user a platform admin, redeem the bootstrap token
for an admin access token (§3.1), find the user's UUID (§3.3), then bind
platform `admin`:

```sh
curl -s -X POST "$CORE_URL/v1/platform/role_bindings" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d '{"scope":"platform","role":{"name":"admin"},"subject":{"type":"user","id":"<keycloak-user-uuid>"}}'
```

### 5.4 CLI device login

```sh
wftctl context set weftplane server=http://core.weftplane.local \
  workspace=default issuer=https://keycloak.example.com/realms/homelab
wftctl login --print-code   # headless/SSH; omit --print-code to open a browser
wftctl whoami
```

The CLI presents client id `wftctl`; the client is public, so no secret is
involved. On Keycloak the default flow uses the Device Authorization Grant:
open the verification URI it prints, sign in, and approve the request. The
CLI sends PKCE S256 on the device authorization request when discovery
advertises it (Keycloak does), which is required when the client enforces
PKCE.

`--print-code` prints the approval screen immediately and does not open a
browser, so the user code is visible while the CLI polls. If the browser
cannot resolve the issuer hostname, the device verification URI will not
open; use split-horizon DNS (or a hosts entry) so the issuer hostname
resolves on the workstation as well.

## 6. Dex lab alternative

Dex is a lightweight reference IdP for air-gapped labs; it is not required
and is not the target integration. Use **Dex v2.46.0 or later**
(static-password `groups` needs v2.45.0+). Dex redirects the browser to
`<issuer>/device/callback` during the device flow, so its issuer must be
**one URL that resolves for Core, the CLI, and the browser** — split-horizon
DNS, not separate in-cluster and public issuer strings.

Dex passwords are bcrypt hashes in the config, not plaintext:

```sh
read -r -s DEX_PASSWORD          # no echo
htpasswd -bnBC 10 "" "$DEX_PASSWORD" | tr -d ':\n'
unset DEX_PASSWORD
```

Paste the resulting `$2y$…` string into `staticPasswords[].hash`.
`htpasswd -b` takes the password on argv, so run this on a trusted
workstation and unset the variable immediately.

### 6.1 Dex manifests

The client must register **both** redirect URIs: the Console callback and
Dex's device callback derived from the issuer. For issuer
`http://dex.weftplane.local/dex` that is
`http://dex.weftplane.local/dex/device/callback`. Omitting the second URI
makes the device flow fail with "Unregistered redirect_uri".

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: dex
data:
  config.yaml: |
    issuer: http://dex.weftplane.local/dex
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
          - http://dex.weftplane.local/dex/device/callback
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

### 6.2 Enable SSO in the umbrella

```yaml
core:
  config:
    idpIssuer: http://dex.weftplane.local/dex
    idpAudience: wftctl
console:
  console:
    url: https://console.weftplane.example.com
  idp:
    authorizeUrl: https://dex.weftplane.local/dex/auth
    tokenUrl: https://dex.weftplane.local/dex/token
    clientId: wftctl
  networkPolicy:
    # Lab-only opt-in: the BFF reaches the Dex ingress, not a Dex pod.
    # Pin idpCIDR to the ingress/LB source CIDRs instead if they are stable.
    idpAllowAny: true
    idpPort: 443
```

```sh
helm upgrade weftplane oci://ghcr.io/weftplane/weftplane --version 1.2.6 \
  -n weftplane-system --reuse-values -f sso-values.yaml
```

For Core and the CLI, `dex.weftplane.local` must resolve in-cluster (split
DNS) and on the workstation (hosts entry or DNS). The umbrella charts do not
ship a `hostAliases` value; use the cluster's DNS configuration.

### 6.3 First sign-in and CLI

The Dex password DB is keyed by email: the login form field is
`admin@weftplane.local`. Dex v2.45.0+ emits `staticPasswords[].groups` when
the client requests the `groups` scope; the Console requests
`openid profile email groups`, and `wftctl` 1.0.9 requests it when discovery
advertises it. The Core bindings example in §5.3 applies unchanged.

```sh
wftctl context set weftplane server=https://core.weftplane.example.com \
  workspace=default issuer=https://dex.weftplane.local/dex
wftctl login
wftctl whoami
```


## 7. Verification and troubleshooting

Check that the Console sees its IdP configuration:

```sh
curl -s -H 'x-weftplane-console: 1' https://console.weftplane.example.com/auth/config
# {"idpEnabled":true,"pickupEnabled":false,"client":"console"}
```
(Use your Console origin; bootstrap-token pickup reports `pickupEnabled: true`
only when you explicitly set `console.pickupDisabled="0"`.)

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
| Console returns `502 idp-exchange-failed` | The BFF could not reach `console.idp.tokenUrl`. Use an in-cluster URL and set `console.networkPolicy.idpNamespace`/`idpPort` for an in-cluster IdP. With an in-cluster Keycloak addressed by an external hostname, also make the hostname resolve inside the cluster and allow the namespace that actually connects to Keycloak — `weftplane-system` for direct service access, or the ingress controller's namespace (for example `kube-system`) when traffic goes through an ingress — on the Keycloak service port; set `idpPort` to the post-DNAT backend port. |
| IdP says "invalid redirect URI" | The registered redirect URI is not exactly `<console.url>/auth/callback`. Check scheme, host, port, and trailing slash. |
| Browser reaches the authorize URL but the Console never gets a session | `console.idp.tokenUrl` or `clientId` is wrong, or the client is confidential and requires a secret the BFF does not send. Use a public client with PKCE. |
| Keycloak rejects the username at sign-in | The realm has **Email as username** enabled, so the stored username is the email address. Sign in with the email, or create the user with the short username before that policy applies. |
| Keycloak login works but Core rejects the ID token | The issuer hostname does not resolve in-cluster, or the Keycloak NetworkPolicy blocks the connecting namespace (`weftplane-system`, or the ingress controller's namespace when traffic is proxied). The issuer must match byte-for-byte and be reachable from Core for discovery and JWKS. |
| CLI: `issuer … does not advertise device_authorization_endpoint` | The IdP does not support the device flow, or the issuer URL is wrong. Enable it on the client (Keycloak: Device Authorization Grant; Dex 2.33+) or use an IdP that supports RFC 8628; `--browser` PKCE needs a registered loopback redirect URI. |
| CLI: `Missing parameter: code_challenge_method` | The Keycloak client enforces PKCE (`pkce.code.challenge.method = S256`) and the CLI is 1.0.6 or earlier, which does not send PKCE. Upgrade `wftctl` to 1.0.7+, or leave PKCE unset on the client. |
| CLI: `no issuer configured for context` | Set `issuer=<url>` in `wftctl context set`, or pass `--issuer`. |
| CLI cannot reach the issuer | The issuer is an in-cluster name. Run the CLI in-cluster, or expose the IdP under a URL that resolves everywhere and use that as the issuer. |
| CLI session has no groups | The IdP does not advertise the `groups` scope, so `wftctl` does not request it. Expose a `groups` scope with a group mapper (Dex v2.45.0+ static groups or a group-capable connector; Keycloak scope named `groups`). |
| Groups are not effective mid-session | Group membership is evaluated at session creation; the member must log in again. |
| `your session was revoked (refresh token reuse detected)` | Parallel processes raced a refresh. Log in again; do not run authenticated CLI commands concurrently. |
| Console SSO enabled but bootstrap pickup still needed | The bootstrap token remains valid for CLI/API first-run even when Console SSO is on. Redeem it through one path only. |

The Console's **Session pickup** form (bootstrap token) is disabled by default
(the Console chart's `pickupDisabled="1"`; the umbrella no longer overrides it).
Enable it explicitly with `console.pickupDisabled="0"` when needed, including
alongside SSO. The CLI bootstrap-token login and raw REST redemption always
remain available as the first-run path for a platform with no users yet.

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
