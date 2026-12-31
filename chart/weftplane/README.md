# weftplane (umbrella chart)

[![Chart](https://img.shields.io/badge/chart-1.2.6-blue)](Chart.yaml)
[![Release](https://img.shields.io/github/v/release/weftplane/weftplane?label=release)](https://github.com/weftplane/weftplane/releases/tag/v1.2.6)
[![License](https://img.shields.io/github/license/weftplane/weftplane)](https://github.com/weftplane/weftplane/blob/main/LICENSE)
[![Kubernetes](https://img.shields.io/badge/kubernetes-1.33--1.35-blue)](https://github.com/weftplane/weftplane/blob/main/docs/compatibility.md)

Umbrella Helm chart for the Weftplane platform. One Helm release installs the
whole stack — core, gate, gateway, lens, registry, console, fleet, operator, an
embedded PostgreSQL datastore, an embedded OCI registry (rendered by the
Registry chart), and optional exposure — once the cluster-specific values
described below are supplied. Every component can be disabled or overridden.
Supported Kubernetes versions: 1.33–1.35 (N-2; 1.36/1.37 validated, not
claimed) — see
[Compatibility](https://github.com/weftplane/weftplane/blob/main/docs/compatibility.md).

The umbrella's `values.yaml` is deliberately thin: it carries only
umbrella-owned wiring (service URLs, TLS/Secret/namespace names,
cross-component selectors, validation defaults, and the explicit cross-chart
overrides) while component defaults — image tags/digests, ports, resources,
persistence sizes, NetworkPolicy allow-list defaults, and telemetry/executor
defaults — live in each component chart and are inherited unless overridden.
Cluster-specific leaves — ingress/TLS/controller, IdP issuer/audience and
egress, Gateway provider/apiserver egress, Operator/Fleet/apiserver egress,
Studio enablement and CIDRs, registry persistence, Lens telemetry — are shown
with comments in [`examples/values-production.yaml`](examples/values-production.yaml),
whose CIDRs are RFC 5737 documentation placeholders that must be replaced. The
chart also ships a permissive [`values.schema.json`](values.schema.json).

## Install

A plain `helm install`/`helm template` with no values file **fails by design**.
The fail-closed validation in `templates/validate.yaml` stops the render with an
actionable error naming the missing NetworkPolicy CIDR keys (for example
`gate.networkPolicy.allowEgressCIDRs`,
`operator.networkPolicy.apiserverIngressCIDRs`,
`gateway.networkPolicy.apiServerCIDR`/`apiserverPodCIDRs`, and
`fleet.networkPolicy.allowEgressCIDRs`). Required keys when a component is
enabled:

| Component | Required NetworkPolicy values |
|---|---|
| `gate` (enabled by default) | `gate.networkPolicy.allowEgressCIDRs` non-empty or `egressAllowAny=true`; while `gate.webhook.enabled` (default true), `gate.networkPolicy.apiserverIngressCIDRs` non-empty or `apiserverIngressAllowAny=true` |
| `operator` (enabled by default) | `operator.networkPolicy.allowEgressCIDRs` non-empty or `allowAnyEgress=true`; while `operator.webhook.enabled` (default true), `operator.networkPolicy.apiserverIngressCIDRs` non-empty or `allowAnyApiserverIngress=true` |
| `gateway` (enabled by default) | `gateway.networkPolicy.apiServerCIDR` and/or `apiserverPodCIDRs` non-empty (`apiserverAllowAny` only permits catch-all entries and does not satisfy this) |
| `fleet` (enabled by default) | `fleet.networkPolicy.allowEgressCIDRs` non-empty or `allowAnyEgress=true` |
| `core` (enabled by default) | `core.networkPolicy.egress.allowedCIDRs` or `allowedPeers` non-empty, or `allowAny=true` |
| `console` with SSO | `console.networkPolicy.idpNamespace` or `idpCIDR` non-empty, or `idpAllowAny=true` (unless `networkPolicy.profile=open`) |
| `studio` (disabled by default) | `studio.networkPolicy.databaseCIDR` or `databaseCIDRs`, and `probeCIDR` |
| `gateway.providerEgress` non-empty | `gateway.providerEgressCIDRs` non-empty or `providerEgressAllowAny=true` |
| `ingress.enabled=true` | TLS, `allowController=true`, and `controllerNamespace` and/or `controllerCIDR` |

Escape hatch: setting `networkPolicy.enabled=false` for a component
(`gate`, `operator`, `gateway`, `fleet`, `core`, `studio`, `console`, `lens`,
`registry`) disables that chart's NetworkPolicy (including registry's
embedded OCI policy) and skips its required-CIDR and catch-all validation
where present, in both the umbrella and the component chart. The value must be a
real boolean: a null or non-boolean value (for example `enabled: null` or
`--set-json gate.networkPolicy.enabled=null`) fails the render in the
component chart (and in umbrella `validate.yaml` for gate, operator, gateway,
fleet, core, studio, and console) instead of silently dropping the policy. Use the escape hatch only when a
cluster-wide default-deny NetworkPolicy already governs the namespace; the
umbrella's additive ingress-access rules for that component are omitted too.

Start from the production example, replace every RFC 5737 documentation
placeholder (`192.0.2.0/24` node/pod CIDR, `198.51.100.0/24` kube-apiserver
Service VIP and controller/LB CIDR, `203.0.113.0/24` external IdP/provider
CIDRs) plus hostnames, Secret names, and storage class with your cluster's real
values, then install:

```sh
cp examples/values-production.yaml my-values.yaml
# edit my-values.yaml: replace every placeholder CIDR, hostname, and Secret name
helm install weftplane oci://ghcr.io/weftplane/weftplane \
  --version 1.2.6 -n weftplane-system --create-namespace -f my-values.yaml
```

To render the published example as-is (its placeholders are valid CIDRs and it
does not use catch-alls):

```sh
helm template weftplane chart/weftplane -n weftplane-system \
  -f chart/weftplane/examples/values-production.yaml >/dev/null
```

Do not add `--wait` to a first install: workloads mount DSN Secrets created by
the post-install `weftplane-db-bootstrap` hook, so Helm would time out before
that hook runs.

One umbrella release per cluster: the Gate and Operator
ValidatingWebhookConfigurations are cluster-scoped with fixed names, so a
second release in another namespace would collide on them.

The matching CLI is `wftctl` 1.0.9, from the
[weftplane-cli releases](https://github.com/weftplane/weftplane-cli/releases).

The supported default namespace is `weftplane-system` (values that depend on
the namespace — NetworkPolicy peers, the Gate service account, Gateway key and
credential namespaces — default to it, matching the component charts). Service
URLs use short in-namespace DNS names, so the defaults also work in another
namespace; if you install elsewhere, also set
`console.networkPolicy.coreNamespace`, `fleet.networkPolicy.coreNamespace`,
`gate.gateServiceAccount`, `gateway.keysNamespace`,
`gateway.lens.ingestNamespace`, `gateway.postgres.networkNamespace`,
`gateway.networkPolicy.gateCoreEgressNamespaces`,
`gateway.networkPolicy.studioIngressNamespaces` and
`studio.networkPolicy.allowedPeerNamespaces` to that namespace. If Core,
Gateway, or Lens run outside the release namespace, also list those namespaces
in `studio.networkPolicy.platformNamespaces`; Studio's Core/Gateway/Lens egress
peers use `studio.networkPolicy.corePodLabels`/`gatewayPodLabels`/`lensPodLabels`
(the umbrella sets these to `app.kubernetes.io/name: core` / `gateway` /
`lens`, matching the subchart aliases). `console.lens.egressNamespace`
defaults to `""`, which falls back to the release namespace; set it only if
Lens runs elsewhere.

## What is installed

| Component | Enabled | Notes |
|---|---|---|
| weftplane-core | yes | |
| weftplane-gate | yes | self-manages its webhook cert (`weftplane-gate-webhook-cert`, port 9444) |
| weftplane-gateway | yes | `keysNamespace: weftplane-system`; `agentTls.secretName` empty until exposure needs it |
| weftplane-lens | yes | self-provisions `lens-ingest-token` (`ingestToken.create: true`); telemetry opt-in off |
| weftplane-registry | yes | backend `distribution` → embedded `weftplane-oci` via `registry.embedded.*` |
| weftplane-console | yes | secure defaults; bootstrap-token pickup disabled (`pickupDisabled` stays chart default `"1"`) |
| weftplane-fleet | yes | fail-closed NetworkPolicy CIDRs |
| weftplane-operator | yes | fail-closed NetworkPolicy CIDRs; webhook enabled |
| weftplane-studio | no | OCI dependency chart 1.0.4; enabling requires explicit NetworkPolicy CIDRs |
| postgresql (embedded) | yes | digest-pinned official `postgres:17.6-alpine` |
| registry.embedded (embedded OCI) | yes | `weftplane-oci` Service/Deployment/PVC rendered by the Registry chart plus `weftplane-registry-oci-networkpolicy` when `registry.networkPolicy.enabled` is true (registry pod and `registry.networkPolicy.ociIngressPeers` on TCP 5000); digest-pinned `registry:2.8.3` |
| ingress | no | fail-closed default; nginx/alb Ingress or in-chart Istio VirtualService + DestinationRule when enabled |

## Fail-closed validation

`templates/validate.yaml` fails the render with a specific message when a
cluster-specific choice is missing or unsafe. **A plain `helm template` with
the chart defaults fails by design** with an error naming the missing CIDR
keys — the required values are listed under [Install](#install). An explicit `null` drops the chart default along with the key, so it is not
equivalent to omitting the key: every component chart's boolean guard rejects
`networkPolicy.enabled: null` (and non-boolean values). The `*AllowAny`
opt-ins are type-checked only while `networkPolicy.enabled=true` (null fails
for Console/Gate/Gateway/Operator/Fleet/Core; Studio's `databaseAllowAny`/
`probeAllowAny` treat null as false); under `networkPolicy.enabled=false`
they are not validated. Feature-specific rules:

| Feature | Required values |
|---|---|
| `ingress.enabled=true` (Kubernetes Ingress or Istio) | TLS (`ingress.tls.enabled=true` + `ingress.tls.secretName`, or `ingress.certManager.enabled=true` + `clusterIssuer`) unless `ingress.allowPlaintext=true`; and `ingress.networkPolicy.allowController=true` plus `controllerNamespace` and/or `controllerCIDR` (catch-all CIDRs rejected) |
| Exposing Gateway via ingress | `gateway.agentTls.secretName` (or `ingress.allowPlaintext=true`) |
| `ingress.className=istio` | `ingress.istio.gatewayName` and `gatewayNamespace`; `ingress.istio.caCertificates` when a TLS backend (Studio, TLS Gateway, TLS Registry) is exposed. `caCertificates` must point to a CA file already mounted in the ingressgateway pod (e.g. Secret `istio-ingressgateway-ca-certs` at `/etc/istio/ingressgateway-ca-certs/ca.crt`); the chart cannot create or mount it |
| Console SSO / IdP | `console.idp.authorizeUrl`, `tokenUrl`, `clientId` together, plus `core.config.idpIssuer` (and `idpAudience`); Console IdP egress needs `console.networkPolicy.idpNamespace` or `idpCIDR` (or explicit `idpAllowAny=true`) unless `networkPolicy.profile=open` |
| `studio.enabled=true` | `studio.networkPolicy.databaseCIDR` or `databaseCIDRs`, and `probeCIDR` |
| `gateway.providerEgress` non-empty | `gateway.providerEgressCIDRs` or `providerEgressAllowAny=true`; catch-all CIDRs refused unless `providerEgressAllowAny=true` |
| `gateway.networkPolicy.apiserverPodPorts` non-empty | `gateway.networkPolicy.apiserverPodCIDRs` |
| Component NetworkPolicy CIDR lists | Empty by default; catch-all `0.0.0.0/0` / `::/0` (any prefix length 0) is rejected unless the matching boolean `*AllowAny` flag is explicitly true |
| Core ingress CIDRs | `core.networkPolicy.ingress.publicCIDRs` and `agentCIDRs` validated strictly; catch-all rejected with no opt-in flag |
| Lens telemetry | `lens.telemetry.otlp` needs `cluster` and a UUID `workspaceId`; `lens.telemetry.query` needs a valid `class` and non-empty valid scopes, and a `cursorKey` of at least 32 chars when set |
| Lens query with Console | `console.lens.queryUrl`, `queryTokenSecret == lens.ingestToken.name`, and `queryTokenKey == lens-query-token` |
| Registry embedded | `registry.backend.kind=distribution` |

### NetworkPolicy CIDR and opt-in key reference

| Component | CIDR keys | Catch-all opt-in (must be a real YAML boolean) |
|---|---|---|
| Core egress | `core.networkPolicy.egress.allowedCIDRs` and raw `allowedPeers` | `core.networkPolicy.egress.allowAny` (does not gate `allowedPeers`) |
| Core ingress | `publicCIDRs`, `agentCIDRs` | none — catch-all always rejected |
| Gate | `apiserverIngressCIDRs`, `opsIngressCIDRs`, `allowEgressCIDRs` | `apiserverIngressAllowAny`, `opsIngressAllowAny`, `egressAllowAny` |
| Gateway | `providerEgressCIDRs`, `apiServerCIDR`, `apiserverPodCIDRs` | `providerEgressAllowAny`, `networkPolicy.apiserverAllowAny` |
| Operator | `allowEgressCIDRs`, `apiserverIngressCIDRs` | `allowAnyEgress`, `allowAnyApiserverIngress` |
| Fleet | `allowEgressCIDRs` | `allowAnyEgress` |
| Console | `idpCIDR` | `idpAllowAny` |
| Studio | `databaseCIDR`, `databaseCIDRs`, `probeCIDR` | `databaseAllowAny`, `probeAllowAny` |

The old singular keys (`gate.networkPolicy.apiserverIngressCIDR`,
`opsIngressCIDR`, `allowEgressCIDR`; `operator.networkPolicy.allowEgressCIDR`,
`apiserverIngressCIDR`) are ignored by the current subcharts; see the
upgrade migration in
[Installation](https://github.com/weftplane/weftplane/blob/main/docs/installation.md#upgrading-from-125).

**Intentionally open rules and raw passthroughs.** The Operator's metrics/probe
ingress rule is open to any source so kubelet probes and scrapes work — it is
not fail-closed. `core.networkPolicy.egress.allowedPeers` is a trusted raw
`NetworkPolicyPeer` list passed through verbatim (no CIDR validation). The
Registry chart's own NetworkPolicy default egress allows DNS, Postgres, the
embedded OCI registry, and external TCP/443; narrow `registry.networkPolicy.egress`
in production if you do not need arbitrary HTTPS egress.

## Console SSO / OIDC

| Value | Default | Meaning |
|---|---|---|
| `core.config.idpIssuer` | empty | Exact issuer Core accepts and fetches discovery/JWKS from; empty disables OIDC (bootstrap and API-token auth still work) |
| `core.config.idpAudience` | `wftctl` | Audience the ID token's `aud` must contain; required when `idpIssuer` is set |
| `console.idp.authorizeUrl` | empty | Browser-facing IdP authorize endpoint; set with the next two to enable Console SSO |
| `console.idp.tokenUrl` | empty | BFF-facing token endpoint (server-side exchange; an in-cluster URL is fine) |
| `console.idp.clientId` | `wftctl` | Public client id; `wftctl` is the CLI's fixed client id, so one public client serves Console SSO and `wftctl login` |
| `console.networkPolicy.idpNamespace` | empty | Namespace of an in-cluster IdP for Console egress; fails render when empty unless `idpCIDR` or `idpAllowAny` is set |
| `console.networkPolicy.idpCIDR` | `[]` | External IdP CIDR allowlist for Console egress; catch-all rejected unless `idpAllowAny=true` |
| `console.networkPolicy.idpAllowAny` | `false` | Explicit opt-in to any IdP destination |
| `console.networkPolicy.idpPort` | `443` | IdP port for the egress policy; use `8080` for an in-cluster Keycloak or `5556` for Dex |

The IdP redirect URI must be exactly `<console.console.url>/auth/callback`. A
partial configuration fails the render; see the repository's
[Identity, SSO, and access](https://github.com/weftplane/weftplane/blob/main/docs/identity.md)
manual for a Keycloak worked example and a Dex lab alternative.

Console defaults are secure: the chart's own defaults apply (`cookieSecure="1"`,
CSP `upgradeInsecureRequests=true`, `pickupDisabled="1"`). For plain-HTTP local
development, opt out explicitly with `console.cookieSecure="0"` and
`console.csp.upgradeInsecureRequests=false`; enable bootstrap-token pickup
explicitly with `console.pickupDisabled="0"`.

## Lens telemetry and token wiring

Lens's chart owns its ingest/query Secret: the Lens chart defaults
`ingestToken.create: true` with name `lens-ingest-token` (the umbrella carries
no `lens.ingestToken` override), and the Lens chart renders `token`, `otlp-bindings`, `query-tokens`, `cursor-key`, and — only when
query is enabled — `lens-query-token`. Values are reused across upgrades via
lookup; rotating tokens requires deleting the Secret and running `helm upgrade`
(never delete and recreate casually: it rotates all tokens).

Structured values (defaults closed):

```yaml
lens:
  telemetry:
    otlp:
      enabled: false
      token: ""              # empty generates/reuses the stored token
      cluster: ""
      workspaceId: ""        # UUID
    query:
      enabled: false
      token: ""              # empty generates/reuses the stored token
      class: human           # human | internal
      scopes: [platform]     # platform | telemetry.admin | workspace:<uuid> | project:<uuid>
      cursorKey: ""          # empty generates/reuses a >=32-char key
```

Gateway consumes `gateway.lens.ingestTokenSecret: lens-ingest-token`; Console
query wiring is `console.lens.queryUrl`, `queryTokenSecret:
lens-ingest-token`, and `queryTokenKey: lens-query-token`.

**Upgrade/adoption note:** existing clusters whose `weftplane-secret-bootstrap`
hook created `lens-ingest-token` (including only the `token` key) must adopt
that Secret into Helm ownership/metadata (labels `app.kubernetes.io/managed-by:
Helm`, annotations `meta.helm.sh/release-name` / `meta.helm.sh/release-namespace`,
or Helm 4 `--take-ownership`) before upgrading so the Lens chart can manage it.
Do not delete it: deletion rotates tokens and requires rolling Gateway/Console.

## Exposure (Ingress or Istio)

Exposure is **off by default** (`ingress.enabled=false`, no NodePorts). When
enabled, default hosts are `<name>.<ingress.domain>` with
`ingress.domain=weftplane.local`; override per host via `ingress.hosts.<name>`.

`ingress.className` defaults to `nginx`. Set it to your controller's class
name, or `""` to defer to the cluster's default IngressClass (only works when
the controller marks its IngressClass with
`ingressclass.kubernetes.io/is-default-class: "true"`; ingress-nginx installed
from plain manifests does not). Controller presets apply only when
`ingress.className` matches:

- **nginx**: registry `proxy-body-size: "0"` (plus `backend-protocol: HTTPS`
  when `registry.tls.secretRef` is set); gateway `proxy-read-timeout: "3600"`,
  `proxy-buffering: "off"`; gateway `backend-protocol: HTTPS` when
  `gateway.agentTls.secretName` is set; Studio always HTTPS.
- **alb**: gateway idle timeout
  `alb.ingress.kubernetes.io/load-balancer-attributes: idle_timeout.timeout_seconds=3600`,
  `target-type: ip`, `backend-protocol: HTTP` (HTTPS for gateway when
  `gateway.agentTls.secretName` is set, for Registry when
  `registry.tls.secretRef` is set, and always for Studio).
- **istio**: see below.
- **other / cluster default**: supply `ingress.annotations` yourself; TLS
  backends (Studio, TLS Gateway, TLS Registry) need a backend-protocol
  annotation.

TLS is required when ingress is enabled unless `ingress.allowPlaintext=true`
(explicit dev-only opt-in). Set `ingress.tls.enabled=true` with
`ingress.tls.secretName` (or leave it empty to use per-host `<host>-tls`), or
enable cert-manager annotations via `ingress.certManager.enabled=true` and
`clusterIssuer`. With TLS, use `https://` and a certificate valid for the host.

### Istio exposure

When `ingress.enabled=true` and `ingress.className=istio`, the umbrella renders
Istio `VirtualService` and `DestinationRule` resources for the enabled public
components (console, core, registry when its service is enabled, gateway, and
Studio when enabled) instead of Kubernetes `Ingress` resources. Values live
under `ingress.istio.*`:

| Value | Default | Meaning |
|---|---|---|
| `ingress.istio.gatewayName` | `weftplane-gateway` | Istio Gateway name referenced by each VirtualService (required) |
| `ingress.istio.gatewayNamespace` | `istio-system` | Istio Gateway namespace (required) |
| `ingress.istio.caCertificates` | `/etc/istio/ingressgateway-ca-certs/ca.crt` | CA certificate path inside the ingressgateway pod; required whenever a TLS-terminating backend (Studio, TLS Gateway, TLS Registry) is exposed. The CA file must already be mounted in the ingressgateway pod (e.g. Secret `istio-ingressgateway-ca-certs` mounted at `/etc/istio/ingressgateway-ca-certs/ca.crt`); the chart cannot create or mount it |

Each VirtualService attaches to `<gatewayNamespace>/<gatewayName>`, routes its
configured host to the component Service, and disables retries for core,
gateway, and Studio (`retries.attempts: 0`). Backends that terminate TLS —
Studio (always), Gateway when `gateway.agentTls.secretName` is set, and
Registry when `registry.tls.secretRef` is set — get a DestinationRule with
`trafficPolicy.tls.mode: SIMPLE`, `caCertificates`, and SNI set to the Service
DNS name. `insecureSkipVerify` is never rendered. The Istio Gateway itself and
its TLS certificate are cluster/Ingress-gateway infrastructure and are not
rendered by this chart; `ingress.tls.*` still satisfies the TLS validation and
is used by the Kubernetes Ingress path.

### Registry exposure and controller access

The registry Ingress is **off by default** because the Registry API is
unauthenticated — enabling it publishes an anonymous push/pull endpoint; set
`ingress.services.registry.enabled=true` only when external agents must
push/pull, and restrict it with an allowlist annotation or a NetworkPolicy.
When `registry.tls.secretRef` is set, the embedded Registry serves HTTPS and the
nginx/ALB presets automatically switch the registry backend protocol to HTTPS
(Istio gets a DestinationRule with TLS SIMPLE). OCI pulls still reach the
embedded `weftplane-oci:5000` in-cluster. Any other component can be kept
cluster-internal with `ingress.services.<component>.enabled=false`.

Component NetworkPolicies are fail-closed. When ingress is enabled the
umbrella requires `ingress.networkPolicy.allowController=true` plus
`controllerNamespace` and/or `controllerCIDR` (catch-all rejected) and renders
additive ingress-access policies for core, registry, gateway, and Studio
(`<release>-core-ingress-access`, `-registry-ingress-access`,
`-gateway-ingress-access`, `-studio-ingress-access`) admitting the controller
on exactly those public ports. Expose the Gateway only with
`gateway.agentTls.secretName` set (or explicit `ingress.allowPlaintext=true`).

## Datastore NetworkPolicies

The umbrella renders default-deny ingress/egress NetworkPolicies for the
embedded datastores:

- Postgres (`<release>-postgres-networkpolicy`): pods labeled
  `app.kubernetes.io/name: weftplane-postgres`; egress DNS only; ingress TCP
  5432 from the enabled component pods (core, gate, gateway, registry, fleet,
  lens, Studio when enabled) and the DB-bootstrap hook pod (`component:
  db-bootstrap`). No other destinations are admitted.
- Embedded OCI registry (`<release>-oci-networkpolicy`): pods labeled
  `app.kubernetes.io/name: weftplane-oci`; egress DNS only; ingress TCP 5000
  from the registry, gate, and operator pods. The Registry chart also renders
  its own `weftplane-registry-oci-networkpolicy` for the same pods when
  `registry.embedded.enabled` and `registry.networkPolicy.enabled` are true
  (ingress TCP 5000 from the registry pod plus
  `registry.networkPolicy.ociIngressPeers`; egress DNS only); the two policies
  are additive.
- Core egress: `core.networkPolicy.egress.allowedPeers` defaults to all pods in
  the release namespace on the chart's allowed ports (443/5432/6443/8080/9443);
  external destinations (IdP, node CIDRs) are pinned via `allowedCIDRs` in the
  example.

If your CNI filters kubelet probes through NetworkPolicy, or tenant agent
pullers run outside the release namespace, add an explicit additive policy for
those peers. See [Troubleshooting](https://github.com/weftplane/weftplane/blob/main/docs/troubleshooting.md).

## EKS / AKS notes

- **EKS (ALB)**: set `ingress.className: alb` and typically
  `ingress.annotations."alb.ingress.kubernetes.io/scheme": internet-facing`
  and a certificate ARN for TLS. Provide `ingress.tls.secretName` or use
  cert-manager. Storage: set `postgresql.persistence.storageClassName` and
  `registry.embedded.persistence.storageClassName` to an EBS-backed class
  (e.g. `gp3`).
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
NOLOGIN roles (`studio`, `lens_writer`, `lens_reader`), schemas and DSN
Secrets idempotently. The admin role must be a superuser, or hold CREATEDB
(the hook creates the database when absent) plus CREATEROLE (for the `wp_*`
roles). Also point the Gateway at the external host, because its chart
composes its own DSN from host/port/database:

```sh
--set gateway.postgres.host=my-db.example.com \
--set gateway.postgres.networkNamespace=<namespace-of-the-db-or-leave-any>
```

## Embedded OCI registry and external backends

The umbrella no longer templates its own `oci-registry.yaml`. The Registry
chart's `registry.embedded.*` rendering owns `weftplane-oci` (Service on port
5000, Deployment, PVC) with the same resource names/labels plus its own
`weftplane-registry-oci-networkpolicy` (when embedded and
`registry.networkPolicy.enabled` are true), and the umbrella wires
`registry.backend.kind: distribution` and `registry.backend.url:
http://weftplane-oci:5000`. Resize storage with
`registry.embedded.persistence.size` / `storageClassName` (and
`postgresql.persistence.*`).

To use an external OCI backend, set `registry.embedded.enabled=false` and point
`registry.backend.url` (+ `registry.backend.existingSecret` if authenticated).

**Upgrade/adoption note:** existing clusters where the previous umbrella release's
`oci-registry.yaml` rendered `weftplane-oci` (Service, Deployment, PVC) under the
same release name and namespace already have those objects Helm-owned by that
release, so the Registry subchart takes over the same names without conflict.
The PVC now carries `helm.sh/resource-policy: keep` and survives uninstall;
never delete it (destroying blobs). A different release name/namespace requires
adopting/annotating the objects first. See [Installation](https://github.com/weftplane/weftplane/blob/main/docs/installation.md#upgrading-from-125).

## Gate webhook certificate

The umbrella does not run a `gate-vwc-cabundle` hook. Gate chart 1.0.8
self-manages its webhook serving certificate as the
`weftplane-gate-webhook-cert` Secret (`tls.crt`, `tls.key`, `ca.crt`), mounts
it at `/etc/weftplane-gate/webhook-tls`, serves webhooks on the dedicated
HTTPS port 9444, and renders the `caBundle` into its ValidatingWebhookConfiguration
`weftplane-gate-policy.weftplane.io` from that certificate (non-empty on first
install). The hook-created `gate-serving-tls` Secret remains Gate's API serving
certificate. No umbrella bootstrap hook creates or patches the VWC `caBundle`.
On upgrade from an older release whose umbrella hook created the VWC, adopt the
VWC (Helm 4 `--take-ownership` or ownership annotations) or delete it before
upgrading; because `failurePolicy: Fail`, matched writes are denied during the
rollout while old Gate pods (no `:9444` listener) are replaced — plan a
maintenance window and verify the new Gate pods are Ready.

## Disabling components

Each component has an `enabled` flag: `core.enabled`, `gate.enabled`,
`gateway.enabled`, `lens.enabled`, `registry.enabled`, `console.enabled`,
`fleet.enabled`, `operator.enabled`, `studio.enabled`, `postgresql.enabled`,
`registry.embedded.enabled`, `bootstrap.enabled`, `ingress.enabled`.

## Secrets posture and hooks

No secret material is stored in `values.yaml` or rendered as literals. A
pre-install/pre-upgrade hook Job (`weftplane-secret-bootstrap`) generates the
platform CA, server/client certs and ES256 signing keys, creating each Secret
**only when absent** — it never overwrites an existing Secret. A
post-install/post-upgrade hook Job (`weftplane-db-bootstrap`) creates the
per-component DSN Secrets and the database contract, reusing existing
passwords. Gate's chart renders its own webhook cert; Lens's chart renders
`lens-ingest-token`. Re-running `helm upgrade` is therefore idempotent. All
hook resources carry `hook-delete-policy: hook-succeeded,before-hook-creation`,
so a successful install or upgrade leaves no hook Job, ServiceAccount, Role or
ConfigMap behind; only a failed hook's Job and logs are kept.

Hook hardening:

- Every hook image is digest-pinned by default (`alpine/k8s:1.31.4`,
  `alpine/openssl:3.5.10`, `postgres:17.6-alpine` multi-arch index digests) and
  overridable under `bootstrap.secretBootstrap.*` /
  `bootstrap.databaseBootstrap.*`; override with `tag@sha256:…` refs in
  air-gapped mirrors. The embedded Postgres image is pinned with
  `postgresql.image.digest`.
- Hook pods run non-root (UID/GID 65534), `allowPrivilegeEscalation: false`,
  `capabilities.drop: ["ALL"]`, `seccompProfile: RuntimeDefault`, and a
  read-only root filesystem with writable `/tmp` and work `emptyDir`s only.
- Hook Roles scope `get` to `resourceNames`; `create` cannot be name-scoped in
  Kubernetes RBAC (documented in the template) and `patch`/`delete` verbs
  unused by the scripts were removed.
- The old `weftplane-gate-vwc-cabundle` hook is deleted.

To reuse a pre-provisioned CA, set `bootstrap.secretBootstrap.platformCASecret`
to a Secret holding `ca.crt` and `ca.key`.

## Post-DNAT apiserver egress

Default NetworkPolicy allowlists are fail-closed (empty CIDRs, `*AllowAny`
false). For Calico/Canal post-DNAT CNIs, where the apiserver Service `:443`
DNATs to node `:6443`, set `networkPolicy.apiserverPodPorts: [6443]` and pin
the matching CIDRs in your values:

- Gate: `gate.networkPolicy.apiserverIngressCIDRs`, `opsIngressCIDRs`,
  `allowEgressCIDRs`, `apiserverPodPorts`, and the catch-all opt-ins
  `apiserverIngressAllowAny`, `opsIngressAllowAny`, `egressAllowAny`.
- Gateway: `gateway.networkPolicy.apiserverPodPorts`,
  `apiserverPodCIDRs`, `apiServerCIDR`, `apiserverAllowAny`, plus
  `providerEgress`, `providerEgressCIDRs`, and `providerEgressAllowAny`.
- Operator: `operator.networkPolicy.allowEgressCIDRs`, `apiserverIngressCIDRs`,
  `apiserverPodPorts`, and the opt-ins `allowAnyEgress`,
  `allowAnyApiserverIngress`.
- Fleet: `fleet.networkPolicy.allowEgressCIDRs`, `allowAnyEgress`, and
  `apiserverPodPorts`.
- Core: `core.networkPolicy.egress.allowedCIDRs` (plus raw `allowedPeers`) and
  `egress.allowAny`; ingress `publicCIDRs`/`agentCIDRs` reject catch-alls.
- Console: `console.networkPolicy.idpCIDR` / `idpNamespace` and `idpAllowAny`.
- Studio: `studio.networkPolicy.databaseCIDR`/`databaseCIDRs` and `probeCIDR`,
  with `databaseAllowAny` / `probeAllowAny` for catch-alls; the umbrella sets
  `corePodLabels`/`gatewayPodLabels`/`lensPodLabels` to the subchart-aliased
  labels (`app.kubernetes.io/name: core` / `gateway` / `lens`) for Studio's
  Core/Gateway/Lens egress peers.

The Gateway chart fails render if `apiserverPodPorts` is non-empty while
`apiserverPodCIDRs` is empty. Set `apiserverPodPorts: []` on CNIs that preserve
destination port 443 to omit the rule. `gateway.providerEgress` is empty by
default; a non-empty list requires `providerEgressCIDRs` or explicit
`providerEgressAllowAny: true`, and catch-all CIDRs are rejected otherwise.
The [production example](examples/values-production.yaml) pins concrete
node/pod CIDRs.

## Registry chart NetworkPolicy caveat

The Registry chart's own NetworkPolicy default egress allows DNS, Postgres, the
embedded OCI registry, and external TCP/443. If your environment requires
fully pinned egress, narrow `registry.networkPolicy.egress` in production (or
add an additive NetworkPolicy); the umbrella datastore policy covers only
`weftplane-oci`.

## Validation and CI

Local validation:

```sh
helm dependency build chart/weftplane
helm lint chart/weftplane -f chart/weftplane/examples/values-production.yaml
helm template weftplane chart/weftplane -n weftplane-system \
  -f chart/weftplane/examples/values-production.yaml >/dev/null
# Expected to fail with the missing-CIDR validation error:
helm template weftplane chart/weftplane -n weftplane-system >/dev/null
```

CI (`.github/workflows/ci.yml`, pinned actions/tools) validates the schema,
lints the chart with the production example, asserts that a plain default
render fails on missing CIDR keys, renders production-example values and the
Istio path, runs fail-closed render smoke checks (missing egress/webhook
ingress/destination, catch-all without opt-in, non-boolean opt-ins, malformed
CIDRs), checks `Chart.lock`/`charts` drift via `helm dependency build` +
`git diff --exit-code`, runs `kubeconform -strict -ignore-missing-schemas` on
the rendered example manifests (pinned container digest), and lints PR
titles/commit subjects; `.github/workflows/docs.yml` builds the docs site with
`mkdocs build --strict` on pull requests.

## Dependencies

All nine component charts are OCI dependencies from `oci://ghcr.io/weftplane`.
`Chart.lock` pins the dependency chart versions and the OCI provenance digests
of the chart artifacts. Container image digests are pinned separately: hook
images, `postgresql.image.digest`, and the Registry chart default (embedded
`registry:2.8.3` digest) carry digest pins, while component `image.digest`
values default to `""` (tag-pinned) unless set in your values:

- `weftplane-core` 1.0.11
- `weftplane-gate` 1.0.8
- `weftplane-gateway` 1.0.3
- `weftplane-lens` 1.0.3
- `weftplane-registry` 1.0.4
- `weftplane-console` 1.0.10
- `weftplane-fleet` 1.0.6
- `weftplane-operator` 1.0.6
- `weftplane-studio` 1.0.4 — `oci://ghcr.io/weftplane/weftplane-studio`, alias
  `studio`, condition `studio.enabled`

Studio is not vendored: there is no `charts/weftplane-studio/` directory; the
chart is pulled as the OCI dependency above. The umbrella sets
`studio.networkPolicy.corePodLabels`, `gatewayPodLabels`, and `lensPodLabels`
to `{app.kubernetes.io/name: core}`, `{app.kubernetes.io/name: gateway}`, and
`{app.kubernetes.io/name: lens}` so the Studio chart's NetworkPolicy egress
peers match the subchart-aliased pods (no supplemental umbrella egress policy
is rendered). Studio 1.0.4 requires Core 1.0.10+.
