# RDenvGen

RDenvGen — the **Research and Development Environment Generator** (pronounced
"Dev-Gen": drop the hard "R-D" and read it as *dev-gen* — dev environments at
dev velocity) — the environment platform on OpenTofu and GitHub Actions.

A generic, secure platform for creating and managing multiple production
environments with OpenTofu and GitHub Actions. Each environment lives in its own
root under [`environments/`](./environments/) and is picked up automatically by
the CI/CD workflows once it carries a small [`ci.env.json`](./templates/environment/ci.env.json.example) manifest. RDenvGen empowers teams to provision, run, and retire environments on their own using open, standard tooling — no vendor lock-in.

Risky labs never share your corporate identities: each environment gets its own
isolated identity domain with auto-generated lab users, separate break-glass
access, and credentials that are destroyed when the environment is retired. The
checkout broker (`lab-checkout` / `lab-reclaim` workflows + the `lab-registry`
action) turns a corporate GitHub identity into a short-lived, unattributable
lab identity with logged checkout. See [`docs/broker.md`](./docs/broker.md).

The initial environment in [`environments/windows-ad`](./environments/windows-ad/README.md) contains two domain controllers and two domain-joined Windows member servers across two Availability Zones. All Windows instances are private and are administered through AWS Systems Manager Session Manager; there is no public RDP access.

## Repository layout

```text
.
├── .github/workflows/       # PR plan, merge-to-main apply, drift, lab broker
├── .github/actions/         # Environment discovery, tofu runner, lab registry
├── docs/                    # Pages site source: marketing landing + docs
├── environments/
│   └── windows-ad/          # Example: AWS VPC, Windows AD forest, and operations
└── templates/environment/   # Scaffold for adding a new environment
```

## Published site (GitHub Pages)

The `docs/` folder is the Jekyll source for one Pages site serving two
audiences:

- **Marketing landing page** (`docs/index.md`) — **RDenvGen** brand homepage at
  the site root that presents the platform and links to the engineering docs.
- **Engineering documentation** (`docs/architecture.md`,
  `docs/getting-started.md`, `docs/security.md`, `docs/overview.md`,
  `docs/broker.md`) — serious, engineer-facing guides published under
  `/docs/...` (for example `/docs/getting-started/`), with the docs landing at
  `/docs/`.

Deployment is handled by [`.github/workflows/pages.yml`](./.github/workflows/pages.yml).

## How the workflows discover environments

The [`list-environments`](./.github/actions/list-environments/action.yml) composite action enumerates every directory under `environments/` that contains a `ci.env.json` manifest and emits their names. The plan and apply workflows use that list as a job matrix, so **adding a new environment is purely a data addition** — no workflow edits required. See [`docs/getting-started.md`](./docs/getting-started.md) for how to add one.

## Lifecycle

1. A pull request changing `environments/` runs formatting and validation for every managed environment. Same-repository pull requests also run an AWS-backed plan for each environment; plans with changes are commented on the pull request. Fork pull requests do not receive AWS credentials.
2. Merging reviewed changes to `main` runs a fresh plan and apply for every managed environment. Each environment plans first and uploads the plan; the apply job is gated on the GitHub environment (default `production`) and applies that exact plan, so required reviewers approve the plan that will land. Each environment plans and applies independently and is serialized per-environment to protect its own state.
3. A daily drift-detection workflow plans every environment and opens an `Infrastructure drift: <environment>` issue when the plan detects out-of-band changes; it never applies. A clean plan auto-closes the open drift issue.
4. Teardown is a deliberate, manual, review-gated action: the `decommission.yml` workflow plans `-destroy`, uploads the plan, and only applies it after GitHub-environment approval. There is no automatic or one-click destroy path. Protect the production GitHub environment and review every infrastructure deletion.

Start with the [deployment guide](./docs/getting-started.md), [architecture](./docs/architecture.md), and [security guidance](./docs/security.md). This is a starting implementation, not a substitute for your organization's AD, backup, network, and change-management review.
