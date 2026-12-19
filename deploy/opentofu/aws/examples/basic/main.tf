module "veasel" {
  source = "../.."

  name_prefix           = "veasel-prod"
  domain_name           = "veasel.example.com"
  tls_mode              = "caddy"
  architecture          = "arm64"
  instance_type         = "t4g.small"
  data_volume_size_gb   = 50
  backup_retention_days = 30
  enable_runner_node    = true
  runner_instance_type  = "t4g.medium"
  runner_labels         = "linux,aws,arm64"
  veasel_image_tag      = "v0.150.0-next.0"

  tags = {
    Environment = "production"
  }
}

output "public_url" {
  value = module.veasel.public_url
}

output "backup_bucket" {
  value = module.veasel.backup_bucket_name
}
