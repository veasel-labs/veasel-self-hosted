# Veasel Self-Hosted AWS OpenTofu / Terraform Module

Lean, production-ready AWS infrastructure module for [Veasel Self-Hosted](../../../README.md).

## Architectural Invariant: Single-Writer SQLite WAL

Veasel uses an embedded SQLite WAL database (`/var/lib/veasel/veasel.sqlite3`). SQLite WAL requires single-writer ownership on one local filesystem, so this module intentionally provisions:

- **One** EC2 server instance (`aws_instance.server`) backed by a dedicated, encrypted `gp3` EBS volume (`aws_ebs_volume.veasel_data`) mounted at `/var/lib/veasel`.
- **Zero** multi-writer server Auto Scaling Groups or shared EFS/NFS database mounts.
- **Optional horizontal compute** via separate stateless Remote Runner Nodes (`enable_runner_node = true`), which poll the server over HTTPS and never touch the SQLite database directly.

## Features

- **TLS modes:**
  - `tls_mode = "caddy"` (default): Caddy runs alongside `veasel-server` on the instance, terminating Let's Encrypt TLS with unbuffered SSE (`flush_interval -1`).
  - `tls_mode = "alb"`: AWS Application Load Balancer with ACM TLS 1.3 termination (`idle_timeout = 3600`) and `/v1/readyz` health checks.
- **Automated S3 WAL backups:** Encrypted, versioned S3 bucket with lifecycle expiration + systemd timer running `sqlite3 .backup` and `PRAGMA integrity_check;`.
- **Least-privilege IAM + SSM:** Server role can write backups to `s3://<bucket>/backups/*` and optionally read secrets from SSM Parameter Store (`secrets_ssm_prefix`), with `AmazonSSMManagedInstanceCore` enabled by default so SSH port 22 can stay closed.

## Quick Usage

```hcl
module "veasel" {
  source = "./deploy/opentofu/aws"

  name_prefix         = "veasel-prod"
  domain_name         = "veasel.example.com"
  tls_mode            = "caddy"
  architecture        = "arm64"
  instance_type       = "t4g.small"
  data_volume_size_gb = 30
  enable_runner_node  = true
}
```

```bash
cd deploy/opentofu/aws
tofu init   # or: terraform init
tofu plan -var="domain_name=veasel.example.com"
tofu apply -var="domain_name=veasel.example.com"
```
