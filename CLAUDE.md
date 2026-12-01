# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A Terraform module (`terraform/module/`) that launches a single Ubuntu EC2 web server. The server then configures itself on first boot with an Ansible role (`ansible/web/`), which installs Nginx plus PHP-FPM, Node.js (via nvm) or plain static hosting, and optionally MySQL with nightly backups. `terraform/example.com/` is the reference caller.

## Commands

There is no build or test suite. Validate changes with:

```bash
# Terraform
terraform fmt -recursive terraform/
terraform -chdir=terraform/example.com init
terraform -chdir=terraform/example.com validate
terraform -chdir=terraform/example.com plan

# Ansible syntax check (the role runs against localhost on the instance)
ansible-playbook ansible/setup.yml --syntax-check

# Regenerate README (from the repo root; output path is set in the config)
terraform-docs -c .terraform-docs.yml terraform/module

# Syntax-check every Ansible task file (catches unknown modules; ansible-lint does not)
tests/ansible-syntax-check.sh
ansible-lint --profile min ansible/
```

CI (`.github/workflows/ci.yml`) runs all of the above plus tflint, shellcheck and a check that README.md matches terraform-docs output.

End-to-end test on AWS (`tests/e2e/`, run locally with your own AWS credentials; deliberately not in CI so GitHub gets no AWS access): deploys one instance per case in `tests/e2e/main.tf`, then `run.sh` runs `check.sh` on each over SSM and prints PASS/FAIL lines. The instances clone the playbook from GitHub, so push the branch first:

```bash
cd tests/e2e
terraform init
terraform apply -var vpc_id=... -var subnet_id=... -var ansible_repo_ref=<pushed-branch>
./run.sh                      # results in tests/e2e/results/
terraform destroy -var vpc_id=... -var subnet_id=...
```

When adding a module variable or playbook feature, add a case or check there.

To debug a real deployment, SSH in (`ssh <ip> -l ubuntu -i <domain>.pem`) and read `/var/log/cloud-init-output.log`.

## How the pieces connect

1. `terraform/module/locals.tf` renders `cloud_init.sh.tpl` with `templatefile()`, turning module variables into two JSON blobs: `extra_vars_json` (domain, framework, versions) and `mysql_databases`.
2. That script becomes the instance's `user_data`. On boot it installs Ansible, **clones this repo from GitHub at `var.ansible_repo_ref` (default `main`)**, writes the JSON blobs to `/root/auto-ec2-setup-vars/*.json` (kept so the playbook can be re-run) and runs `ansible-playbook setup.yml --extra-vars @...`.
3. `ansible/web/tasks/main.yml` dispatches on `web_framework` and `install_mysql`. `nginx.yml` picks the vhost template by name: `templates/nginx-{{ web_framework }}.conf.j2`.

So:
- **Ansible changes only take effect on new instances after they are pushed to GitHub on the ref the instance clones (`main` by default).** The playbook is never uploaded from the local checkout, so local edits or edits on `main` alone won't reach instances.
- A new Terraform variable that Ansible needs must be added in three places: `variables.tf`, the `templatefile()` vars / `extra_vars_json` in `locals.tf`, and the Ansible tasks or templates. Node.js-only vars are sent as `null` unless `web_framework == "nodejs"`. The `set_fact` defaults in `tasks/main.yml` are the fallback for those.
- A new `web_framework` value needs: the validation list in `variables.tf`, a `nginx-<name>.conf.j2` template, and a branch in `tasks/main.yml` if it needs a runtime.
- Backups: `files_backup` (tar.gz of web roots), `backup_volume` (separate EBS volume at `/Backups`) and `backup_s3` (`<prefix>/mysql/`, `<prefix>/files/`) are all opt-in; the instance only gets S3 delete rights under `files/`, and S3 expiry of files is by object age, never by mirroring local state (an empty replacement volume must not wipe history).
- MySQL passwords come from Ansible's `password` lookup backed by files in `/root/.mysql-secrets/`, so re-running the playbook keeps them. Don't switch back to `/dev/null`: with the `caching_sha2_password` plugin, `mysql_user` re-applies the password on every run.

## Gotchas

- `instance_type` defaults to `"t3.medium"`, and `locals.tf` treats that value as "not set". It then picks `t4g.medium` when `architecture = "arm64"`, so you can't explicitly request `t3.medium` on arm64.
- The module writes the private key to `<domain_name>.pem` in the caller's working directory (`*.pem` is gitignored).
- `ubuntu_lts_version` maps to a codename in `variables.tf` (`ubuntu_codenames`). Supporting a new release means adding it to both the validation list and the map.
- Test-config caveat: a module `source` given as an absolute path is *copied* into `.terraform/modules` at init, so edits aren't picked up until `terraform get -update`. Relative paths (`../module`) are read in place.
- Names derived from `domain_name` have AWS length limits: the IAM role/instance-profile prefix is truncated to 37 chars in `main.tf`; `backup.tf` truncates its own prefixes to 38.
- `README.md` is generated: everything between the `BEGIN/END_AUTOMATED_TF_DOCS_BLOCK` markers comes from the `content:` field in `.terraform-docs.yml`. Edit the YAML and regenerate rather than editing the README directly.
