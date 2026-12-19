output "server_instance_id" {
  description = "EC2 instance ID of the single-writer Veasel server."
  value       = aws_instance.server.id
}

output "server_public_ip" {
  description = "Public IPv4 address of the single-writer Veasel server."
  value       = aws_instance.server.public_ip
}

output "data_volume_id" {
  description = "Persistent EBS volume ID backing /var/lib/veasel (SQLite WAL)."
  value       = aws_ebs_volume.veasel_data.id
}

output "backup_bucket_name" {
  description = "S3 bucket storing verified SQLite WAL snapshots."
  value       = aws_s3_bucket.backups.bucket
}

output "public_url" {
  description = "Canonical public HTTPS URL for Veasel Self-Hosted."
  value       = "https://${var.domain_name}"
}

output "alb_dns_name" {
  description = "ALB DNS name when tls_mode is \"alb\" (null when using Caddy)."
  value       = var.tls_mode == "alb" ? aws_lb.veasel[0].dns_name : null
}

output "runner_instance_id" {
  description = "EC2 instance ID of the optional remote Runner Node."
  value       = var.enable_runner_node ? aws_instance.runner[0].id : null
}
