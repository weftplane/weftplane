# weftplane (umbrella chart)

Umbrella Helm chart for the Weftplane platform. Skeleton: it declares no dependencies and installs no resources yet — **per-component charts are the supported install path for v1.0.0; umbrella composition lands post-GA** (see [docs/design-platform.md](../../docs/design-platform.md)).

Component charts are published from their own repos to `oci://ghcr.io/weftplane/<chart-name>` (same name as the repo's image, e.g. `weftplane-core`) via OCI:

```sh
helm pull oci://ghcr.io/weftplane/weftplane-core --version 1.0.0
```

```sh
helm lint chart/weftplane
```
