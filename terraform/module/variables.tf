variable "domain_name" {
  type        = string
  description = "Domain name to init instance for"
}

variable "instance_type" {
  type        = string
  default     = "t3.medium"
  description = "The instance type"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID to create instance and security group in"
}

variable "subnet_id" {
  type        = string
  description = "VPC subnet id to create the instance in"
}

variable "allow_ingress_ip" {
  type        = string
  description = "IP address to allow ssh access to"
}

variable "create_iam_instance_profile" {
  type        = bool
  description = "Determines whether an IAM instance profile is created or to use an existing IAM instance profile"
  default     = false
}

variable "php_version" {
  type        = string
  description = "PHP version to install (8.3, 8.4 or 8.5). Ubuntu 26.04 uses its own PHP packages, which only provide 8.5."
  default     = "8.4"

  validation {
    condition     = contains(["8.3", "8.4", "8.5"], var.php_version)
    error_message = "php_version must be one of: \"8.3\", \"8.4\", \"8.5\"."
  }

  validation {
    condition     = var.web_framework != "php" || var.ubuntu_lts_version != "26.04" || var.php_version == "8.5"
    error_message = "Ubuntu 26.04 only provides PHP 8.5 (the ondrej/php PPA is not used there); set php_version = \"8.5\"."
  }
}

variable "root_block_device" {
  type        = any
  description = "Root block device parameters"
}

variable "architecture" {
  type        = string
  description = "CPU architecture for the EC2 instance; valid values are x86_64 and arm64"
  default     = "x86_64"
  validation {
    condition     = contains(["x86_64", "arm64"], var.architecture)
    error_message = "architecture must be one of: \"x86_64\", \"arm64\"."
  }
}

variable "web_framework" {
  type        = string
  description = "Web framework to configure nginx for; valid values are php, nodejs, and static"
  default     = "php"
  validation {
    condition     = contains(["php", "nodejs", "static"], var.web_framework)
    error_message = "web_framework must be one of: \"php\", \"nodejs\", \"static\"."
  }
}

variable "upstream_port" {
  type        = number
  description = "Local TCP port that the Node.js process listens on (used when web_framework = \"nodejs\")"
  default     = 3000
  validation {
    condition     = var.upstream_port >= 1 && var.upstream_port <= 65535
    error_message = "upstream_port must be between 1 and 65535 (inclusive)."
  }
}

variable "nodejs_version" {
  type        = string
  description = "Node.js version to install via nvm when web_framework = \"nodejs\" (e.g. \"20\" for Node.js 20 LTS)"
  default     = "20"
}

variable "install_mysql" {
  type        = bool
  description = "Whether to install MySQL and create databases/users"
  default     = true
}

variable "mysql_databases" {
  type = list(object({
    name = string
    user = string
  }))
  description = <<-EOT
    List of MySQL databases and users to create. Each entry creates one database
    and one user with full privileges on that database. A random 20-character
    password is generated for each user and written to
    /var/www/credentials/<name>.env on the instance.
    Example:
      mysql_databases = [
        { name = "appdb",   user = "appuser" },
        { name = "testdb",  user = "testuser" }
      ]
  EOT
  default     = []

  validation {
    condition     = length(distinct([for db in var.mysql_databases : db.name])) == length(var.mysql_databases)
    error_message = "Each mysql_databases entry must use a unique database name."
  }

  validation {
    condition     = length(distinct([for db in var.mysql_databases : db.user])) == length(var.mysql_databases)
    error_message = "Each mysql_databases entry must use a unique user (a user's privileges are replaced by the last entry that names it)."
  }
}

variable "ansible_repo_ref" {
  type        = string
  description = "Git branch or tag of this repository that the instance clones on first boot to run the Ansible playbook. Pin to a tag for reproducible builds."
  default     = "main"
}

variable "ubuntu_lts_version" {
  type        = string
  description = "Ubuntu version"
  default     = "24.04"

  validation {
    condition     = contains(["22.04", "24.04", "26.04"], var.ubuntu_lts_version)
    error_message = "Supported versions: 22.04, 24.04, 26.04."
  }
}

locals {
  ubuntu_codenames = {
    "22.04" = "jammy"
    "24.04" = "noble"
    "26.04" = "resolute"
  }

  ubuntu_codename = local.ubuntu_codenames[var.ubuntu_lts_version]
}
variable "create_eip" {
  type        = bool
  description = "Whether to allocate an Elastic IP for the instance. Without one, the public IP changes when the instance is stopped and started."
  default     = true
}

variable "backup_s3" {
  type = object({
    bucket = string
    prefix = optional(string) # default: <domain_name>; no leading/trailing slash
    region = optional(string) # default: the provider's region
  })
  description = "Copy backups to an existing S3 bucket: MySQL dumps go to <prefix>/mysql/ and file backups to <prefix>/files/. Null disables S3 uploads. Requires create_iam_instance_profile = true and install_mysql or files_backup. MySQL copies are never deleted by the instance (set a lifecycle rule on the bucket); file backups in S3 mirror the local retention."
  default     = null

  validation {
    condition     = var.backup_s3 == null || (var.create_iam_instance_profile && (var.install_mysql || var.files_backup != null))
    error_message = "backup_s3 requires create_iam_instance_profile = true and either install_mysql = true or files_backup set."
  }

  validation {
    condition     = try(var.backup_s3.prefix == null, true) || can(regex("^[^/](.*[^/])?$", var.backup_s3.prefix))
    error_message = "backup_s3.prefix must not start or end with a slash."
  }
}

variable "files_backup" {
  type = object({
    paths       = optional(list(string), ["/var/www/vhosts"]) # absolute paths to archive
    exclude     = optional(list(string), [])                  # tar --exclude patterns
    retain_days = optional(number, 14)                        # how long archives are kept
    time        = optional(string, "01:00")                   # daily start time, UTC (HH:MM)
  })
  description = "Nightly tar.gz archive of the given paths (default: all web roots) into /Backups/files/. Archives older than retain_days are deleted, and the S3 copy (backup_s3) follows. Null disables file backups."
  default     = null

  validation {
    condition     = var.files_backup == null ? true : (length(var.files_backup.paths) > 0 && alltrue([for p in var.files_backup.paths : can(regex("^/[^\\s'\"]*$", p))]))
    error_message = "files_backup.paths must be a non-empty list of absolute paths without spaces or quotes."
  }

  validation {
    condition     = var.files_backup == null ? true : (var.files_backup.retain_days >= 1 && var.files_backup.retain_days == floor(var.files_backup.retain_days))
    error_message = "files_backup.retain_days must be a whole number, 1 or more."
  }

  validation {
    condition     = var.files_backup == null ? true : can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", var.files_backup.time))
    error_message = "files_backup.time must be HH:MM in 24-hour UTC."
  }
}

variable "backup_volume" {
  type = object({
    size      = optional(number) # GiB: create and attach a new volume
    volume_id = optional(string) # or attach this existing volume (same availability zone as the subnet)
    type      = optional(string, "gp3")
    encrypted = optional(bool, true)
  })
  description = "Keep backups on a separate EBS volume mounted at /Backups, instead of the root disk. Set either size (new volume) or volume_id (existing volume; formatted as ext4 only if it has no filesystem). Needs a Nitro instance type (t3, t4g, ...). The module does not protect the volume from terraform destroy."
  default     = null

  validation {
    condition     = var.backup_volume == null ? true : ((var.backup_volume.size != null) != (var.backup_volume.volume_id != null))
    error_message = "backup_volume needs exactly one of size or volume_id."
  }

  validation {
    condition     = try(var.backup_volume.size == null, true) ? true : (var.backup_volume.size >= 1 && var.backup_volume.size == floor(var.backup_volume.size))
    error_message = "backup_volume.size must be a whole number of GiB."
  }
}

variable "ebs_snapshot_retain_days" {
  type        = number
  description = "Take a daily snapshot of the instance's EBS volumes with Data Lifecycle Manager and keep each one for this many days. 0 disables snapshots."
  default     = 0

  validation {
    condition     = var.ebs_snapshot_retain_days >= 0 && var.ebs_snapshot_retain_days == floor(var.ebs_snapshot_retain_days)
    error_message = "ebs_snapshot_retain_days must be a whole number, 0 or more."
  }
}

variable "ebs_snapshot_time" {
  type        = string
  description = "Daily EBS snapshot start time, in UTC (HH:MM)."
  default     = "03:00"

  validation {
    condition     = can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", var.ebs_snapshot_time))
    error_message = "ebs_snapshot_time must be HH:MM in 24-hour UTC."
  }
}
