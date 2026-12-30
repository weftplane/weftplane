# weftplane (umbrella chart)

[![Chart](https://img.shields.io/badge/chart-1.2.5-blue)](Chart.yaml)
[![Release](https://img.shields.io/github/v/release/weftplane/weftplane?label=release)](https://github.com/weftplane/weftplane/releases/tag/v1.2.5)
[![License](https://img.shields.io/github/license/weftplane/weftplane)](https://github.com/weftplane/weftplane/blob/main/LICENSE)
[![Kubernetes](https://img.shields.io/badge/kubernetes-1.33--1.35-blue)](https://github.com/weftplane/weftplane/blob/main/docs/compatibility.md)

Umbrella Helm chart for the Weftplane platform. One command installs the whole
stack — core, gate, gateway, lens, registry, console, fleet, operator, an
embedded PostgreSQL datastore and an embedded OCI registry — with sane defaults.
Every component can be disabled or overridden. Supported Kubernetes versions:
1.33–1.35 (N-2; 1.36/1.37 validated, not claimed) — see
[Compatibility](https://github.com/weftplane/weftplane/blob/main/docs/compatibility.md).

## Install

```sh
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.5 -n weftplane-system --create-namespace
```

Do not add `--wait` to a first install: workloads mount DSN Secrets created by
the post-install `weftplane-db-bootstrap` hook, so Helm would time out before
that hook runs.

One umbrella release per cluster: the Gate and Operator
ValidatingWebhookConfigurations are cluster-scoped with fixed names, so a
second release in another namespace would collide on them.

The matching CLI is `wftctl` 1.0.8, from the
[weftplane-cli releases](https://github.com/weftplane/weftplane-cli/releases).

The supported default namespace is `weftplane-system` (values that depend on
the namespace — NetworkPolicy peers, the Gate service account — default to it,
matching the component charts). Service URLs use short in-namespace DNS names,
so the defaults also work in another namespace; if you install elsewhere, also
set `console.networkPolicy.coreNamespace`, `fleet.networkPolicy.coreNamespace`,
`gate.gateServiceAccount`, `gateway.lens.ingestNamespace`,
`gateway.postgres.networkNamespace`, `gateway.networkPolicy.gateCoreEgressNamespaces`,
`gateway.networkPolicy.studioIngressNamespaces` and
`studio.networkPolicy.allowedPeerNamespaces` to that namespace. If Core,
Gateway, or Lens run outside the release namespace, also list those namespaces
in `studio.networkPolicy.platformNamespaces`.

## What is installed by default

| Component | Enabled | Notes |
|---|---|---|
| weftplane-core | yes | |
| weftplane-gate | yes | |
| weftplane-gateway | yes | |
| weftplane-lens | yes | |
| weftplane-registry | yes | backend `distribution` → embedded `weftplane-oci` |
| weftplane-console | yes | |
| weftplane-fleet | yes | |
| weftplane-operator | yes | |
| weftplane-studio | no | credential provisioning needs the first-run admin |
| postgresql (embedded) | yes | official `postgres:17.6-alpine` |
| ociRegistry (embedded) | yes | `registry:2.8.3` |
| ingress | yes | console/core/gateway (+studio when enabled); registry Ingress off by default |

## Console SSO / OIDC

| Value | Default | Meaning |
|---|---|---|
| `core.config.idpIssuer` | empty | Exact issuer Core accepts and fetches discovery/JWKS from; empty disables OIDC (bootstrap and API-token auth still work) |
| `core.config.idpAudience` | `wftctl` | Audience the ID token's `aud` must contain; required when `idpIssuer` is set |
| `console.idp.authorizeUrl` | empty | Browser-facing IdP authorize endpoint; set with the next two to enable Console SSO |
| `console.idp.tokenUrl` | empty | BFF-facing token endpoint (server-side exchange; an in-cluster URL is fine) |
| `console.idp.clientId` | `wftctl` | Public client id; `wftctl` is the CLI's fixed client id, so one public client serves Console SSO and `wftctl login` |
| `console.networkPolicy.idpNamespace` | empty | Namespace of an in-cluster IdP for Console egress; empty = any destination (public IdP) |
| `console.networkPolicy.idpPort` | `443` | IdP port for the egress policy; use `8080` for an in-cluster Keycloak or `5556` for Dex |

The IdP redirect URI must be exactly `<console.console.url>/auth/callback`. A
partial configuration fails the render; see the repository's
[Identity, SSO, and access](https://github.com/weftplane/weftplane/blob/main/docs/identity.md)
manual for a Keycloak worked example and a Dex lab alternative.

## Exposure (Ingress)

Ingress is ON by default (no NodePorts). Default hosts are
`<name>.<ingress.domain>` with `ingress.domain=weftplane.local`; override per
host via `ingress.hosts.<name>`.

`ingress.className` defaults to `nginx` (the most common controller; the local
dev cluster installs no ingress controller). Set it to your controller's class name, or to
`""` to defer to the cluster's default IngressClass — that only works when the
controller marks its IngressClass with `ingressclass.kubernetes.io/is-default-class:
"true"`; ingress-nginx installed from the plain manifests does not, and ignores
class-less Ingresses. Controller presets are applied only when
`ingress.className` matches:

- **nginx**: registry `proxy-body-size: "0"`; gateway `proxy-read-timeout: "3600"`,
  `proxy-buffering: "off"`; gateway `backend-protocol: HTTPS` when
  `gateway.agentTls.secretName` is set.
- **alb**: gateway idle timeout
  `alb.ingress.kubernetes.io/load-balancer-attributes: idle_timeout.timeout_seconds=3600`,
  `target-type: ip`, `backend-protocol: HTTP` (HTTPS for gateway when
  `gateway.agentTls.secretName` is set, and always for Studio).
- **istio / other**: supply `ingress.annotations` yourself. Studio requires TLS
  to the pod, as does the Gateway agent listener when
  `gateway.agentTls.secretName` is set: with nginx/ALB set
  `backend-protocol: HTTPS`; with istio add a DestinationRule
  (`trafficPolicy.tls.mode: SIMPLE`, with SNI/caCertificates as appropriate)
  for the `weftplane-studio` Service (when Studio is enabled) and/or the
  `weftplane-gateway` Service (when `gateway.agentTls.secretName` is set) —
  documented, not rendered.

`ingress.className: ""` uses the cluster default class. The registry Ingress
is **off by default** because the Registry API is unauthenticated — enabling
it publishes an anonymous push/pull endpoint; set
`ingress.services.registry.enabled=true` only when external agents must
push/pull, and restrict it with an allowlist annotation or a NetworkPolicy.
OCI pulls still reach the embedded `weftplane-oci:5000` in-cluster. Any other
component can be kept cluster-internal with
`ingress.services.<component>.enabled=false`.

The Gateway (`:8443`) and Studio (`:9447`) ship their own NetworkPolicies that
only admit in-cluster namespace peers. An ingress controller in another
namespace, and especially a cloud load balancer whose traffic originates
outside every namespaceSelector, would be dropped — the symptom is a 504 at
the ingress. The umbrella therefore renders an additive policy
(`<release>-gateway-ingress-access`, plus `-studio-ingress-access` when Studio
is enabled) that admits the controller/LB on exactly those ports; the
component policies still govern all other traffic and egress. Narrow the
source with `ingress.networkPolicy.controllerCIDR` (default `""` = any
source), or disable the supplement with
`ingress.networkPolicy.allowController=false` when a cluster-wide policy
already admits the controller.

## EKS / AKS notes

- **EKS (ALB)**: set `ingress.className: alb` and typically
  `ingress.annotations."alb.ingress.kubernetes.io/scheme": internet-facing`
  and a certificate ARN for TLS. Provide `ingress.tls.secretName` or use
  cert-manager. Storage: set `postgresql.persistence.storageClassName` and
  `ociRegistry.persistence.storageClassName` to an EBS-backed class (e.g. `gp3`).
- **AKS**: set `ingress.className: nginx` (or `webapprouting` if using the
  managed add-on) and use an Azure Disk class for the embedded datastores.
- Both: `ingress.tls.enabled=true` issues per-host `<host>-tls` blocks, or set
  `ingress.tls.secretName` to reuse one wildcard secret. Enable cert-manager
  annotations with `ingress.certManager.enabled=true` and `clusterIssuer`.

## External database

Disable the embedded datastore and point the platform at a managed Postgres:

```sh
--set postgresql.enabled=false \
--set externalDatabase.enabled=true \
--set externalDatabase.host=my-db.example.com \
--set externalDatabase.adminSecret=my-db-admin   # Secret with admin username/password
```

The DB-bootstrap hook reads `externalDatabase.adminSecret` (keys
`adminUsernameKey`/`adminPasswordKey`) to create the `wp_*` roles, the
NOLOGIN roles (`studio`, `lens_writer`, `lens_reader`), schemas and
DSN secrets idempotently. The admin role must be a superuser, or hold
CREATEDB (the hook creates the database when absent) plus CREATEROLE (for the
`wp_*` roles). Also point the Gateway at the external host,
because its chart composes its own DSN from host/port/database:

```sh
--set gateway.postgres.host=my-db.example.com \
--set gateway.postgres.networkNamespace=<namespace-of-the-db-or-leave-any>
```

`ociRegistry.enabled=false` similarly lets you point `registry.backend.url` at
an external OCI registry.

## Disabling components

Each component has an `enabled` flag: `core.enabled`, `gate.enabled`,
`gateway.enabled`, `lens.enabled`, `registry.enabled`, `console.enabled`,
`fleet.enabled`, `operator.enabled`, `studio.enabled`, `postgresql.enabled`,
`ociRegistry.enabled`, `bootstrap.enabled`, `ingress.enabled`.

## Secrets posture

No secret material is stored in `values.yaml` or rendered as literals. A
pre-install/pre-upgrade hook Job (`weftplane-secret-bootstrap`) generates the
platform CA, server/client certs, signing keys and random tokens, and creates
each Secret **only when absent** — it never overwrites an existing Secret. A
post-install/post-upgrade hook Job (`weftplane-db-bootstrap`) creates the
per-component DSN Secrets and the database contract, reusing existing passwords.
A `weftplane-gate-vwc-cabundle` hook (post-install, pre-upgrade, post-upgrade,
and post-rollback) patches the Gate ValidatingWebhookConfiguration's `caBundle`
from the serving Secret, because Helm's render-time lookup is empty on a first
install (the Secret is created by the pre-install hook after rendering); the
pre-upgrade run syncs `caBundle` before Helm's server-side apply so CA rotation
does not conflict. Re-running `helm upgrade` is therefore idempotent. All hook resources carry `hook-delete-policy:
hook-succeeded,before-hook-creation`, so a successful install or upgrade
leaves no hook Job, ServiceAccount, Role or ConfigMap behind; only a failed
hook's Job and logs are kept.

To reuse a pre-provisioned CA, set `bootstrap.secretBootstrap.platformCASecret`
to a Secret holding `ca.crt` and `ca.key`.

## Post-DNAT apiserver egress

Gate chart 1.0.7, Operator/Fleet charts 1.0.5+, and the Gateway chart ship
`networkPolicy.apiserverPodPorts` with default `[6443]` for Calico/Canal
post-DNAT CNIs (Service `:443` DNATs to node `:6443`); the Gateway rule renders
when `leaseKeys.secretName` is set and pins destinations with
`gateway.networkPolicy.apiserverPodCIDRs` (one `ipBlock` per CIDR, IPv4 or
IPv6). The umbrella sets explicit `[6443]` defaults at
`gate.networkPolicy.apiserverPodPorts`,
`operator.networkPolicy.apiserverPodPorts`,
`fleet.networkPolicy.apiserverPodPorts`, and
`gateway.networkPolicy.apiserverPodPorts`, plus
`gateway.networkPolicy.apiserverPodCIDRs: [0.0.0.0/0]` as an explicit
any-destination opt-in so post-DNAT CNIs work out of the box — pin both
Gateway lists to the cluster's node/pod CIDR(s) in production. When
`apiserverPodPorts` is non-empty the Gateway chart fails render if
`apiserverPodCIDRs` is empty; set `apiserverPodPorts: []` on CNIs that
preserve destination port 443 to omit the rule. Gate and Operator/Fleet keep
their existing `apiserverPodPorts` behavior: on post-DNAT CNIs, Gate and
operator `networkPolicy.allowEgressCIDR` must cover node/pod destination IPs,
not just the Service VIP (Gate's `apiserverPodPorts` adds port 6443 to that
existing rule; operator's per-port rule targets `allowEgressCIDR`), and
Fleet's extra port rule allows `0.0.0.0/0` TCP.

## Vendored dependency

`weftplane-studio` chart 1.0.3 is published to GHCR
(`oci://ghcr.io/weftplane/weftplane-studio`). Under `charts/weftplane-studio`
the umbrella vendors chart 1.0.3 verbatim (identical to the published chart):
it carries NetworkPolicy `platformNamespaces`, sandbox TCP 8080 egress,
`config.rateLimitRunStarts`/`rateLimitWrites`/`rateLimitReads`,
`config.retentionDays`, the `weftplane.io/studio` pod label, and the removal of
`executor.evalModel` (eval sessions invoke the candidate's in-sandbox
endpoint). Both use `appVersion: 1.0.3` and default to Studio image `v1.0.3`.
Studio 1.0.3 requires Core 1.0.9+ (`workspaceId` in `/v1/whoami` bindings).
CI/release run `helm dependency build chart/weftplane` before lint/package,
which pulls the eight OCI dependencies and uses the vendored studio chart
as-is.
