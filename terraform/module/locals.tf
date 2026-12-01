locals {
  # Select AMI based on architecture: arm64 uses the Graviton AMI, x86_64 uses the amd64 AMI.
  # Canonical publishes 22.04 under hvm-ssd and newer releases under hvm-ssd-gp3; data.tf matches both.
  ami_id = var.architecture == "arm64" ? data.aws_ami.ubuntu_arm64.image_id : data.aws_ami.ubuntu_amd64.image_id

  tags = {
    Name       = var.domain_name
    Managed_By = "Terraform"
  }

  # Resolve effective instance type: honour explicit caller override; otherwise
  # default to t4g.medium for arm64 (Graviton) and t3.medium for x86_64.
  effective_instance_type = var.instance_type != "t3.medium" ? var.instance_type : (
    var.architecture == "arm64" ? "t4g.medium" : "t3.medium"
  )

  init_script = templatefile("${path.module}/cloud_init.sh.tpl", {
    ansible_repo_ref = var.ansible_repo_ref

    mysql_databases = jsonencode({
      mysql_databases = [
        for db in var.mysql_databases : {
          name = db.name
          user = db.user
        }
      ]
    })

    extra_vars_json = jsonencode({
      domain_name   = var.domain_name
      php_version   = var.php_version
      web_framework = var.web_framework
      install_mysql = var.install_mysql

      # Only include Node.js vars when relevant
      upstream_port  = var.web_framework == "nodejs" ? var.upstream_port : null
      nodejs_version = var.web_framework == "nodejs" ? var.nodejs_version : null

      # S3 backup target; all null when backup_s3 is not set
      backup_s3_bucket = local.backup_s3_bucket
      backup_s3_prefix = local.backup_s3_prefix
      backup_s3_region = local.backup_s3_region

      # Local backup volume (null when not used), found on the instance by its ID
      backup_volume_id = local.backup_volume_id

      # File backups
      files_backup_enabled     = local.files_backup_on
      files_backup_paths       = local.files_backup_on ? var.files_backup.paths : []
      files_backup_exclude     = local.files_backup_on ? var.files_backup.exclude : []
      files_backup_retain_days = local.files_backup_on ? var.files_backup.retain_days : null
      files_backup_hour        = local.files_backup_on ? tonumber(split(":", var.files_backup.time)[0]) : null
      files_backup_minute      = local.files_backup_on ? tonumber(split(":", var.files_backup.time)[1]) : null
    })
  })
}
