# Contributing

- Keep each managed environment self-contained under `environments/`. A directory is only picked up by CI/CD if it contains a `ci.env.json` manifest; copy the scaffold from `templates/environment/`.
- Document resource scope, network exposure, operational dependencies, recovery, and cost.
- Prefer private resources and do not add public administration ports.
- In every `environments/*/ci.env.json` manifest, store only non-secret values (region, AMI ID, CIDR, Secrets Manager ARNs). Never commit password values or reusable credentials.
- Never commit credentials, generated plans, OpenTofu state, or Terraform provider caches.
- Run `tofu fmt -check -recursive`, `tofu init -backend=false`, and `tofu validate` for changed configurations.
- Keep production changes review-gated. The only teardown path is the manual, review-gated `decommission.yml` workflow (typed confirmation + GitHub-environment approval of an actual `-destroy` plan). Do not add automatic destroy workflows or remove deletion safeguards without an approved decommission plan.
- Pin third-party GitHub actions and runner images to fixed commits; do not float `@v1`-style tags for anything that gets production write permissions.
- Commit the generated `.terraform.lock.hcl` in every environment root so provider versions are reproducible between plan and apply (run `tofu init -backend=false` and commit the lock file when adding providers).
