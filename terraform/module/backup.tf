# Backup infrastructure. Every feature is opt-in:
#   - backup_s3: the nightly MySQL dumps and file archives are synced to S3 after each run
#   - backup_volume: a separate EBS volume mounted at /Backups for the local copies
#   - ebs_snapshot_retain_days: Data Lifecycle Manager snapshots the instance's volumes daily
# The nightly jobs themselves (files_backup, MySQL) are set up by Ansible.

data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  # backup_s3 is an object so that "is it set" is known at plan time even when
  # the bucket name comes from a resource created in the same apply.
  backup_s3_enabled = var.backup_s3 != null
  backup_s3_bucket  = local.backup_s3_enabled ? var.backup_s3.bucket : null
  backup_s3_prefix  = local.backup_s3_enabled ? coalesce(var.backup_s3.prefix, var.domain_name) : null
  backup_s3_region  = local.backup_s3_enabled ? coalesce(var.backup_s3.region, data.aws_region.current.region) : null
  backup_s3_arn     = local.backup_s3_enabled ? "arn:${data.aws_partition.current.partition}:s3:::${local.backup_s3_bucket}" : null

  files_backup_on = var.files_backup != null

  backup_volume_on     = var.backup_volume != null
  backup_volume_create = local.backup_volume_on && try(var.backup_volume.size != null, false)
  backup_volume_id     = local.backup_volume_on ? (local.backup_volume_create ? aws_ebs_volume.backup[0].id : var.backup_volume.volume_id) : null

  ebs_snapshots_on = var.ebs_snapshot_retain_days > 0
  ebs_snapshot_tag = "auto-ec2-setup:snapshots"
  name_safe        = replace(var.domain_name, ".", "-")
}

data "aws_iam_policy_document" "backup_s3" {
  count = local.backup_s3_enabled ? 1 : 0

  statement {
    sid       = "ListBackupPrefix"
    actions   = ["s3:ListBucket"]
    resources = [local.backup_s3_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${local.backup_s3_prefix}/*"]
    }
  }

  statement {
    sid       = "WriteBackups"
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["${local.backup_s3_arn}/${local.backup_s3_prefix}/*"]
  }

  # File backups in S3 mirror the local retention, so the instance may delete
  # expired archives, but only under its own files/ prefix.
  dynamic "statement" {
    for_each = local.files_backup_on ? [1] : []
    content {
      sid       = "ExpireFileBackups"
      actions   = ["s3:DeleteObject"]
      resources = ["${local.backup_s3_arn}/${local.backup_s3_prefix}/files/*"]
    }
  }
}

resource "aws_iam_policy" "backup_s3" {
  count       = local.backup_s3_enabled ? 1 : 0
  name_prefix = substr("${local.name_safe}-backup-", 0, 38)
  description = "Lets ${var.domain_name} upload backups to S3"
  policy      = data.aws_iam_policy_document.backup_s3[0].json
  tags        = local.tags
}

data "aws_iam_policy_document" "dlm_assume" {
  count = local.ebs_snapshots_on ? 1 : 0

  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  count              = local.ebs_snapshots_on ? 1 : 0
  name_prefix        = substr("${local.name_safe}-dlm-", 0, 38)
  assume_role_policy = data.aws_iam_policy_document.dlm_assume[0].json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "dlm" {
  count      = local.ebs_snapshots_on ? 1 : 0
  role       = aws_iam_role.dlm[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "this" {
  count              = local.ebs_snapshots_on ? 1 : 0
  description        = "Daily snapshots of ${local.name_safe}"
  execution_role_arn = aws_iam_role.dlm[0].arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["INSTANCE"]
    target_tags    = { (local.ebs_snapshot_tag) = var.domain_name }

    schedule {
      name      = "daily"
      copy_tags = true

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = [var.ebs_snapshot_time]
      }

      retain_rule {
        interval      = var.ebs_snapshot_retain_days
        interval_unit = "DAYS"
      }

      tags_to_add = { SnapshotCreator = "DLM" }
    }
  }

  tags = local.tags
}

# Backup volume: created here or supplied by the caller, attached to the
# instance, and mounted at /Backups by Ansible.
data "aws_subnet" "this" {
  count = local.backup_volume_on ? 1 : 0
  id    = var.subnet_id
}

resource "aws_ebs_volume" "backup" {
  count             = local.backup_volume_create ? 1 : 0
  availability_zone = data.aws_subnet.this[0].availability_zone
  size              = var.backup_volume.size
  type              = var.backup_volume.type
  encrypted         = var.backup_volume.encrypted
  tags              = merge(local.tags, { Name = "${var.domain_name}-backups" })
}

resource "aws_volume_attachment" "backup" {
  count       = local.backup_volume_on ? 1 : 0
  device_name = "/dev/sdf"
  volume_id   = local.backup_volume_id
  instance_id = module.ec2_instance.id
}
