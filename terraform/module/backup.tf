# Off-instance backups. Both features are opt-in:
#   - backup_s3_bucket: the nightly MySQL dumps are synced to S3 after each run
#   - ebs_snapshot_retain_days: Data Lifecycle Manager snapshots the instance's volumes daily

locals {
  backup_s3_enabled = var.backup_s3_bucket != null
  backup_s3_prefix  = coalesce(var.backup_s3_prefix, "mysql/${var.domain_name}")
  ebs_snapshots_on  = var.ebs_snapshot_retain_days > 0
  ebs_snapshot_tag  = "auto-ec2-setup:snapshots"
  name_safe         = replace(var.domain_name, ".", "-")
}

data "aws_s3_bucket" "backup" {
  count  = local.backup_s3_enabled ? 1 : 0
  bucket = var.backup_s3_bucket
}

data "aws_iam_policy_document" "backup_s3" {
  count = local.backup_s3_enabled ? 1 : 0

  statement {
    sid       = "ListBackupPrefix"
    actions   = ["s3:ListBucket"]
    resources = [data.aws_s3_bucket.backup[0].arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${local.backup_s3_prefix}/*"]
    }
  }

  statement {
    sid       = "WriteBackups"
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["${data.aws_s3_bucket.backup[0].arn}/${local.backup_s3_prefix}/*"]
  }
}

resource "aws_iam_policy" "backup_s3" {
  count       = local.backup_s3_enabled ? 1 : 0
  name_prefix = substr("${local.name_safe}-backup-", 0, 38)
  description = "Lets ${var.domain_name} upload MySQL backups to s3://${var.backup_s3_bucket}/${local.backup_s3_prefix}/"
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
