# Contributing

Thanks for your interest in contributing to weftplane.

## Trunk-based development

- `main` is the single integration branch and is kept releasable at all times.
- Work lands via short-lived branches or direct commits to `main`; release tags are `vX.Y.Z`.

## Conventional Commits (required)

All commit subjects MUST follow [Conventional Commits](https://www.conventionalcommits.org/):

```
<type>(<optional scope>)!: <subject>
```

Allowed types: `feat`, `fix`, `docs`, `chore`, `refactor`, `test`, `ci`, `build`, `perf`, `revert`. This is enforced by CI.

## DCO sign-off (required)

All commits MUST carry a `Signed-off-by:` line certifying that you wrote the change or have the right to submit it under the [Developer Certificate of Origin](https://developercertificate.org/). Use:

```
git commit -s
```

## Support channels

- **Usage questions:** GitHub Discussions (the intended Q&A channel once public promotion opens). Until then, contact the maintainers listed in [MAINTAINERS.md](MAINTAINERS.md).
- **Bug reports and feature requests:** GitHub Issues (the intended tracker once public promotion opens; until then, contact the maintainers listed in [MAINTAINERS.md](MAINTAINERS.md)). Include component versions (`wftctl version`, `helm list -n weftplane-system`), Kubernetes and CNI details, and reproduction steps.
- **Security vulnerabilities:** report privately via GitHub private vulnerability reporting — see [SECURITY.md](SECURITY.md). Do not open a public issue.
- **Commercial support:** none is offered.

## License

This project is licensed under [Apache-2.0](LICENSE). By contributing, you agree that your contributions are licensed under the Apache License 2.0.
