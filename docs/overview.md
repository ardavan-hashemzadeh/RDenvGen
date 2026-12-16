---
title: RDenvGen — engineering documentation
nav_order: 0
permalink: /docs/
---
# RDenvGen — engineering documentation

RDenvGen — the **Research and Development Environment Generator** (pronounced
*'Dev-Gen'*) — is the environment platform: deployment, architecture, and
security guidance written for the people who plan and apply infrastructure.
The landing page at the site root is a brief, non-technical introduction for
other audiences.

## Guides

- [Getting started](getting-started/) — set up AWS state and roles, bootstrap a
  Windows AD environment, and ship it through the GitHub Actions workflows.
- [Architecture](architecture/) — how the Windows AD reference environment is put
  together, from VPC design to bootstrap and delivery.
- [Security](security/) — threat model, least-privilege roles, secret handling,
  and the guardrails that protect production.
- [Lab identity checkout broker](broker/) — how corporate users checkout
  unattributable lab identities, and the Lean v1 designed for GitHub Actions.

## Reference

- [Repository README](https://github.com/{{ site.repository }}) — repository layout and the
  environment lifecycle at a glance.
- [Contributing guide](https://github.com/{{ site.repository }}/blob/main/CONTRIBUTING.md) —
  conventions for adding and documenting environments.
