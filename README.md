<!-- BEGIN_AUTOMATED_TF_DOCS_BLOCK -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | ~> 6.0 |
| <a name="requirement_local"></a> [local](#requirement\_local) | ~> 2.4 |
| <a name="requirement_tls"></a> [tls](#requirement\_tls) | ~> 4.0 |
## Usage

Basic usage of this module is as follows:

```hcl
  module "ec2" {
    source                      = "../module"
    domain_name                 = "example.com"
    vpc_id                      = "vpc-abcdef123456"
    subnet_id                   = "subnet-abcdef123"
    allow_ingress_ip            = "0.0.0.0/0"
    create_iam_instance_profile = true

    # Architecture: "x86_64" (default) or "arm64" (Graviton).
    # instance_type is resolved automatically unless overridden:
    #   x86_64 → t3.medium, arm64 → t4g.medium
    architecture = "arm64"
    # instance_type = "t3.medium" # uncomment to override the auto-resolved type

    # Web framework: "php" (default), "nodejs", or "static"
    web_framework = "php"
    php_version   = "8.4"

    # Node.js options — only used when web_framework = "nodejs"
    # web_framework  = "nodejs"
    # nodejs_version = "20"
    # upstream_port  = 3000

    # MySQL: set install_mysql = false to skip MySQL entirely.
    # mysql_databases defines which databases and users to create.
    # A random password is generated for each user.
    install_mysql = true
    mysql_databases = [
      { name = "appdb", user = "appuser" },
      { name = "testdb", user = "testuser" },
    ]

    ubuntu_lts_version = "24.04"

    # Off-instance backups (both optional):
    # backup_s3                = { bucket = "my-backup-bucket" } # existing bucket; needs create_iam_instance_profile = true
    # ebs_snapshot_retain_days = 7                  # daily EBS snapshots, kept 7 days

    root_block_device = ({
      encrypted   = true
      volume_type = "gp3"
      throughput  = 200
      volume_size = 50
    })
  }
```

This project provisions an EC2 instance with Nginx, PHP-FPM or Node.js, MySQL, and automated backups in about 5 minutes.
You need [Terraform](https://developer.hashicorp.com/terraform/tutorials/aws-get-started/install-cli) installed to use it.

A full working example is in `terraform/example.com/`. Adjust `main.tf` and `backend.tf`, then run:

```bash
terraform init
terraform apply
```

After apply, an SSH key pair is saved in the current directory. Connect to your instance with:

```bash
ssh <server_ip> -l ubuntu -i example.com.pem
```

The instance configures itself on first boot via an Ansible playbook delivered through EC2 [user data](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/user-data.html#user-data-shell-scripts).

## Ansible provisioning

### PHP (`web_framework = "php"`)
- Supported PHP versions: `8.3`, `8.4`, `8.5` (installed from the `ondrej/php` PPA on Ubuntu 22.04 and 24.04). Ubuntu 26.04 uses its own packages and supports only `8.5`.
- `php.ini` is hardened: uploads enabled, errors hidden, dangerous functions disabled.
- PHP-FPM socket is configured as the Nginx FastCGI upstream.

### Node.js (`web_framework = "nodejs"`)
- Node.js is installed via [nvm](https://github.com/nvm-sh/nvm). The version is controlled by `nodejs_version` (default: `"20"`).
- Nginx is configured as a reverse proxy forwarding requests to `127.0.0.1:<upstream_port>` (default: `3000`).

### Static (`web_framework = "static"`)
- Nginx serves static files directly from `/var/www/vhosts/<domain_name>/`.
- No application runtime is installed.

### MySQL
- Installed when `install_mysql = true` (default).
- Root password is auto-generated and saved to `/root/.my.cnf`.
- Per-database credentials are saved to `/var/www/credentials/<dbname>.env`, readable by the app's group (`www-data`, or `nodeapp` for Node.js).
- Generated passwords are kept in `/root/.mysql-secrets/`, so re-running the playbook does not change them.
- A read-only backup user is created automatically.
- A backup script is placed at `/root/bin/mysql-maint.sh`. `/root/bin/mysql-backup.sh` runs it every night at midnight (UTC) and logs to `/var/log/backup.log`.

### Backups
Local MySQL dumps are kept in `/Backups/mysql/` on the instance. Two optional settings add copies that survive losing the instance:

- **S3** (`backup_s3 = { bucket = "...", prefix = "...", region = "..." }`; `prefix` and `region` are optional): after each nightly dump, `/Backups/mysql/` is synced to `s3://<bucket>/<prefix>/` (default prefix `mysql/<domain_name>`, default region the provider's). The bucket must already exist. The module grants the instance role write access to that prefix only. The sync never deletes from S3, so set a lifecycle rule on the bucket to expire old backups.
- **EBS snapshots** (`ebs_snapshot_retain_days`): a Data Lifecycle Manager policy snapshots all of the instance's volumes daily at `ebs_snapshot_time` (UTC, default `03:00`) and keeps each snapshot for the given number of days.

### Nginx
- Virtual host config is written to `/etc/nginx/conf.d/<domain_name>.conf`.
- Web root is `/var/www/vhosts/<domain_name>/`.
- Security headers, static asset caching, and WordPress hardening rules are included by default.
- After setup, point your DNS to the instance IP and run `certbot --nginx` to issue TLS certificates.

## Debug

If provisioning fails, review the cloud-init log:

```bash
cat /var/log/cloud-init-output.log
```

To re-run the playbook on the instance (safe to repeat; generated passwords are kept):

```bash
cd /root/auto-ec2-setup/ansible
sudo ansible-playbook setup.yml \
  -e @/root/auto-ec2-setup-vars/extra_vars.json \
  -e @/root/auto-ec2-setup-vars/mysql_vars.json
```

## Resources

| Name | Type |
|------|------|
| [aws_dlm_lifecycle_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dlm_lifecycle_policy) | resource |
| [aws_iam_policy.backup_s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_policy) | resource |
| [aws_iam_role.dlm](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy_attachment.dlm](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_key_pair.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/key_pair) | resource |
| [local_file.cloud_pem](https://registry.terraform.io/providers/hashicorp/local/latest/docs/resources/file) | resource |
| [tls_private_key.this](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/resources/private_key) | resource |
| [aws_ami.ubuntu_amd64](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ami) | data source |
| [aws_ami.ubuntu_arm64](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ami) | data source |
| [aws_iam_policy_document.backup_s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.dlm_assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |
## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_allow_ingress_ip"></a> [allow\_ingress\_ip](#input\_allow\_ingress\_ip) | IP address to allow ssh access to | `string` | n/a | yes |
| <a name="input_ansible_repo_ref"></a> [ansible\_repo\_ref](#input\_ansible\_repo\_ref) | Git branch or tag of this repository that the instance clones on first boot to run the Ansible playbook. Pin to a tag for reproducible builds. | `string` | `"main"` | no |
| <a name="input_architecture"></a> [architecture](#input\_architecture) | CPU architecture for the EC2 instance; valid values are x86\_64 and arm64 | `string` | `"x86_64"` | no |
| <a name="input_backup_s3"></a> [backup\_s3](#input\_backup\_s3) | Copy the nightly MySQL backups to an existing S3 bucket. Null disables S3 uploads. Requires create\_iam\_instance\_profile = true and install\_mysql = true. Configure retention with a lifecycle rule on the bucket. | <pre>object({<br/>    bucket = string<br/>    prefix = optional(string) # default: mysql/<domain_name>; no leading/trailing slash<br/>    region = optional(string) # default: the provider's region<br/>  })</pre> | `null` | no |
| <a name="input_create_eip"></a> [create\_eip](#input\_create\_eip) | Whether to allocate an Elastic IP for the instance. Without one, the public IP changes when the instance is stopped and started. | `bool` | `true` | no |
| <a name="input_create_iam_instance_profile"></a> [create\_iam\_instance\_profile](#input\_create\_iam\_instance\_profile) | Determines whether an IAM instance profile is created or to use an existing IAM instance profile | `bool` | `false` | no |
| <a name="input_domain_name"></a> [domain\_name](#input\_domain\_name) | Domain name to init instance for | `string` | n/a | yes |
| <a name="input_ebs_snapshot_retain_days"></a> [ebs\_snapshot\_retain\_days](#input\_ebs\_snapshot\_retain\_days) | Take a daily snapshot of the instance's EBS volumes with Data Lifecycle Manager and keep each one for this many days. 0 disables snapshots. | `number` | `0` | no |
| <a name="input_ebs_snapshot_time"></a> [ebs\_snapshot\_time](#input\_ebs\_snapshot\_time) | Daily EBS snapshot start time, in UTC (HH:MM). | `string` | `"03:00"` | no |
| <a name="input_install_mysql"></a> [install\_mysql](#input\_install\_mysql) | Whether to install MySQL and create databases/users | `bool` | `true` | no |
| <a name="input_instance_type"></a> [instance\_type](#input\_instance\_type) | The instance type | `string` | `"t3.medium"` | no |
| <a name="input_mysql_databases"></a> [mysql\_databases](#input\_mysql\_databases) | List of MySQL databases and users to create. Each entry creates one database<br/>and one user with full privileges on that database. A random 20-character<br/>password is generated for each user and written to<br/>/var/www/credentials/<name>.env on the instance.<br/>Example:<br/>  mysql\_databases = [<br/>    { name = "appdb",   user = "appuser" },<br/>    { name = "testdb",  user = "testuser" }<br/>  ] | <pre>list(object({<br/>    name = string<br/>    user = string<br/>  }))</pre> | `[]` | no |
| <a name="input_nodejs_version"></a> [nodejs\_version](#input\_nodejs\_version) | Node.js version to install via nvm when web\_framework = "nodejs" (e.g. "20" for Node.js 20 LTS) | `string` | `"20"` | no |
| <a name="input_php_version"></a> [php\_version](#input\_php\_version) | PHP version to install (8.3, 8.4 or 8.5). Ubuntu 26.04 uses its own PHP packages, which only provide 8.5. | `string` | `"8.4"` | no |
| <a name="input_root_block_device"></a> [root\_block\_device](#input\_root\_block\_device) | Root block device parameters | `any` | n/a | yes |
| <a name="input_subnet_id"></a> [subnet\_id](#input\_subnet\_id) | VPC subnet id to create the instance in | `string` | n/a | yes |
| <a name="input_ubuntu_lts_version"></a> [ubuntu\_lts\_version](#input\_ubuntu\_lts\_version) | Ubuntu version | `string` | `"24.04"` | no |
| <a name="input_upstream_port"></a> [upstream\_port](#input\_upstream\_port) | Local TCP port that the Node.js process listens on (used when web\_framework = "nodejs") | `number` | `3000` | no |
| <a name="input_vpc_id"></a> [vpc\_id](#input\_vpc\_id) | VPC ID to create instance and security group in | `string` | n/a | yes |
| <a name="input_web_framework"></a> [web\_framework](#input\_web\_framework) | Web framework to configure nginx for; valid values are php, nodejs, and static | `string` | `"php"` | no |
## Outputs

| Name | Description |
|------|-------------|
| <a name="output_backup_s3_uri"></a> [backup\_s3\_uri](#output\_backup\_s3\_uri) | Where nightly MySQL backups are copied, or null when S3 backups are off |
| <a name="output_dlm_policy_id"></a> [dlm\_policy\_id](#output\_dlm\_policy\_id) | Data Lifecycle Manager policy that snapshots the instance daily, or null when off |
| <a name="output_ec2_instance_id"></a> [ec2\_instance\_id](#output\_ec2\_instance\_id) | EC2 instance ID |
| <a name="output_ec2_instance_ip"></a> [ec2\_instance\_ip](#output\_ec2\_instance\_ip) | EC2 public IP |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | EC2 instance security group ID |
| <a name="output_ssh_key_name"></a> [ssh\_key\_name](#output\_ssh\_key\_name) | SSH key name |
<!-- END_AUTOMATED_TF_DOCS_BLOCK -->