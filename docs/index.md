# Weftplane

Weftplane is a Kubernetes-native AI agent infrastructure platform: the control fabric that sits above agent runtimes (kagent first, others via adapters) and below the humans and machines that discover, compose, deploy, govern, and operate agents.

It is **not** an agent framework and **not** a chatbot.

## Where to start

- [Platform design](design-platform.md) — architecture truth: component boundaries, domain model, cross-cutting decisions, interface contract index.

## Status

v1.0.0. The per-component Helm charts are the supported install path; the umbrella chart is a skeleton by design and installs no resources (umbrella composition lands post-GA).
