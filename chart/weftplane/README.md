# weftplane (umbrella chart)

Umbrella Helm chart for the Weftplane platform. Skeleton: it declares no dependencies and installs no resources — **per-component charts are the supported install path** (see the [installation guide](https://weftplane.github.io/weftplane/installation/)).

Component charts are published from their own repos to `oci://ghcr.io/weftplane/<chart-name>` — chart package names are the full repository names (`weftplane-core`, …, `weftplane-console`); the bare `console` package is the Console **image** only — via OCI:

```sh
helm pull oci://ghcr.io/weftplane/weftplane-core --version 1.0.1
```

```sh
helm lint chart/weftplane
```
