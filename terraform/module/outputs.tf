output "security_group_id" {
  value       = module.security_group.id
  description = "EC2 instance security group ID"
}
output "ec2_instance_ip" {
  value       = module.ec2_instance.public_ip
  description = "EC2 public IP"
}
output "ec2_instance_id" {
  value       = module.ec2_instance.id
  description = "EC2 instance ID"
}
output "ssh_key_name" {
  value       = "${var.domain_name}.pem"
  description = "SSH key name"
}

output "backup_s3_uri" {
  value       = local.backup_s3_enabled ? "s3://${local.backup_s3_bucket}/${local.backup_s3_prefix}/" : null
  description = "Where nightly backups are copied (mysql/ and files/ below it), or null when S3 backups are off"
}

output "backup_volume_id" {
  value       = local.backup_volume_id
  description = "EBS volume mounted at /Backups, or null when backups use the root disk"
}

output "dlm_policy_id" {
  value       = local.ebs_snapshots_on ? aws_dlm_lifecycle_policy.this[0].id : null
  description = "Data Lifecycle Manager policy that snapshots the instance daily, or null when off"
}
