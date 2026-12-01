# End-to-end test: deploys one instance per case, then tests/e2e/run.sh checks
# each over SSM. Run it locally with your own AWS credentials:
#
#   cd tests/e2e
#   terraform init
#   terraform apply -var vpc_id=... -var subnet_id=... -var ansible_repo_ref=<branch>
#   ./run.sh
#   terraform destroy -var vpc_id=... -var subnet_id=...
#
# The ref must be pushed to GitHub: instances clone the playbook from there.

terraform {
  required_version = ">= 1.9"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "vpc_id" {
  type        = string
  description = "VPC for the test instances"
}

variable "subnet_id" {
  type        = string
  description = "Public subnet (instances need outbound internet to clone the repo and install packages)"
}

variable "ansible_repo_ref" {
  type        = string
  description = "Branch or tag the instances clone the playbook from"
  default     = "main"
}

variable "run_id" {
  type        = string
  description = "Makes resource names unique per run (key pair names must be unique)"
  default     = "local"
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Purpose = "auto-ec2-setup-e2e"
      RunId   = var.run_id
    }
  }
}

# An existing volume, to test backup_volume = { volume_id = ... }
data "aws_subnet" "this" {
  id = var.subnet_id
}

resource "aws_ebs_volume" "existing_backup" {
  availability_zone = data.aws_subnet.this.availability_zone
  size              = 5
  type              = "gp3"
  encrypted         = true
  tags              = { Name = "e2e-existing-backup-${var.run_id}" }
}

resource "aws_s3_bucket" "backups" {
  bucket_prefix = "auto-ec2-e2e-"
  force_destroy = true
}

locals {
  defaults = {
    architecture             = "x86_64"
    instance_type            = "t3.medium"
    ubuntu_lts_version       = "24.04"
    web_framework            = "php"
    php_version              = "8.4"
    nodejs_version           = "20"
    upstream_port            = 3000
    install_mysql            = true
    mysql_databases          = []
    backup_s3                = false
    ebs_snapshot_retain_days = 0
    files_backup             = null
    backup_volume            = null
  }

  # One instance per case. Together they cover every web_framework, every
  # supported Ubuntu release, both architectures and every PHP version.
  cases = {
    php84-u24-arm = merge(local.defaults, {
      architecture             = "arm64"
      mysql_databases          = [{ name = "appdb", user = "appuser" }, { name = "testdb", user = "testuser" }]
      backup_s3                = true
      ebs_snapshot_retain_days = 1
      files_backup             = { retain_days = 3, exclude = ["*.skip"] }
      backup_volume            = { size = 10 }
    })
    php85-u24-arm = merge(local.defaults, {
      architecture    = "arm64"
      php_version     = "8.5"
      mysql_databases = [{ name = "shop", user = "shopuser" }]
    })
    php85-u26-x86 = merge(local.defaults, {
      ubuntu_lts_version = "26.04"
      php_version        = "8.5"
    })
    php83-u22-arm = merge(local.defaults, {
      architecture       = "arm64"
      instance_type      = "t4g.small"
      ubuntu_lts_version = "22.04"
      php_version        = "8.3"
      mysql_databases    = [{ name = "wp", user = "wpuser" }]
    })
    node22-u26-arm = merge(local.defaults, {
      architecture       = "arm64"
      ubuntu_lts_version = "26.04"
      web_framework      = "nodejs"
      nodejs_version     = "22"
      upstream_port      = 5000
      install_mysql      = false
    })
    static-u22-x86 = merge(local.defaults, {
      instance_type      = "t3.small"
      ubuntu_lts_version = "22.04"
      web_framework      = "static"
      install_mysql      = false
      backup_s3          = true
      files_backup       = {}
      backup_volume      = { volume_id = aws_ebs_volume.existing_backup.id }
    })
  }
}

module "case" {
  source   = "../../terraform/module"
  for_each = local.cases

  domain_name                 = "e2e-${each.key}-${var.run_id}" # e2e- prefix makes test resources easy to spot
  vpc_id                      = var.vpc_id
  subnet_id                   = var.subnet_id
  allow_ingress_ip            = "127.0.0.1/32" # no SSH; checks run over SSM
  create_iam_instance_profile = true
  create_eip                  = false # Elastic IPs are a scarce per-region quota
  ansible_repo_ref            = var.ansible_repo_ref
  root_block_device           = { encrypted = true, volume_type = "gp3", volume_size = 20 }

  architecture             = each.value.architecture
  instance_type            = each.value.instance_type
  ubuntu_lts_version       = each.value.ubuntu_lts_version
  web_framework            = each.value.web_framework
  php_version              = each.value.php_version
  nodejs_version           = each.value.nodejs_version
  upstream_port            = each.value.upstream_port
  install_mysql            = each.value.install_mysql
  mysql_databases          = each.value.mysql_databases
  backup_s3                = each.value.backup_s3 ? { bucket = aws_s3_bucket.backups.bucket } : null
  ebs_snapshot_retain_days = each.value.ebs_snapshot_retain_days
  files_backup             = each.value.files_backup
  backup_volume            = each.value.backup_volume
}

output "instances" {
  description = "Case name => instance ID"
  value       = { for k, m in module.case : k => m.ec2_instance_id }
}

output "dlm_policies" {
  description = "Case name => DLM policy ID, for cases with EBS snapshots"
  value       = { for k, m in module.case : k => m.dlm_policy_id if m.dlm_policy_id != null }
}

output "backup_s3_uris" {
  description = "Case name => S3 backup URI, for cases with S3 backups"
  value       = { for k, m in module.case : k => m.backup_s3_uri if m.backup_s3_uri != null }
}
