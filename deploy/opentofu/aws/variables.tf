variable "name_prefix" {
  description = "Prefix applied to all AWS resources created by this module."
  type        = string
  default     = "veasel"

  validation {
    condition     = can(regex("^[a-z0-9-]{2,32}$", var.name_prefix))
    error_message = "name_prefix must be 2 to 32 lowercase alphanumeric characters or hyphens."
  }
}

variable "domain_name" {
  description = "Public DNS hostname for the Veasel server (e.g. veasel.example.com)."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID for deployment. When null, the account default VPC is used."
  type        = string
  default     = null
}

variable "subnet_id" {
  description = "Subnet ID for the single-writer Veasel EC2 server (and optional runner node)."
  type        = string
  default     = null
}

variable "alb_subnet_ids" {
  description = "At least two subnet IDs in distinct AZs when tls_mode is \"alb\"."
  type        = list(string)
  default     = []
}

variable "tls_mode" {
  description = "TLS termination mode: \"caddy\" (on-instance Let's Encrypt) or \"alb\" (AWS ALB + ACM)."
  type        = string
  default     = "caddy"

  validation {
    condition     = contains(["caddy", "alb"], var.tls_mode)
    error_message = "tls_mode must be either \"caddy\" or \"alb\"."
  }
}

variable "acm_certificate_arn" {
  description = "ACM certificate ARN required when tls_mode is \"alb\"."
  type        = string
  default     = ""
}

variable "architecture" {
  description = "CPU architecture for EC2 instances (\"arm64\" or \"amd64\")."
  type        = string
  default     = "arm64"

  validation {
    condition     = contains(["arm64", "amd64"], var.architecture)
    error_message = "architecture must be either \"arm64\" or \"amd64\"."
  }
}

variable "instance_type" {
  description = "EC2 instance type for the single-writer Veasel server."
  type        = string
  default     = "t4g.small"
}

variable "root_volume_size_gb" {
  description = "Encrypted gp3 root EBS volume size in GiB."
  type        = number
  default     = 20
}

variable "data_volume_size_gb" {
  description = "Dedicated encrypted gp3 EBS volume size in GiB for /var/lib/veasel (SQLite WAL state)."
  type        = number
  default     = 30

  validation {
    condition     = var.data_volume_size_gb >= 10
    error_message = "data_volume_size_gb must be at least 10 GiB."
  }
}

variable "allowed_ingress_cidrs" {
  description = "CIDR blocks allowed to reach HTTPS (and HTTP for ACME when tls_mode is \"caddy\")."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "ssh_ingress_cidrs" {
  description = "Optional CIDR blocks allowed for SSH port 22. Leave empty to use AWS SSM Session Manager."
  type        = list(string)
  default     = []
}

variable "ssh_key_name" {
  description = "Optional EC2 key pair name for SSH fallback."
  type        = string
  default     = null
}

variable "enable_ssm" {
  description = "Attach AmazonSSMManagedInstanceCore to the instance role for keyless Session Manager access."
  type        = bool
  default     = true
}

variable "veasel_server_image" {
  description = "Container image for veasel-server."
  type        = string
  default     = "ghcr.io/veasel-labs/veasel-server"
}

variable "veasel_runner_image" {
  description = "Container image for veasel-runner."
  type        = string
  default     = "ghcr.io/veasel-labs/veasel-runner"
}

variable "veasel_image_tag" {
  description = "Immutable container tag or digest reference for veasel-server and veasel-runner."
  type        = string
  default     = "latest"
}

variable "veasel_self_hosted_repo" {
  description = "Git repository URL containing compose/Caddy templates fetched during instance bootstrap."
  type        = string
  default     = "https://github.com/veasel-labs/veasel-self-hosted.git"
}

variable "veasel_self_hosted_ref" {
  description = "Git ref (tag or commit SHA) of veasel-self-hosted to check out on bootstrap."
  type        = string
  default     = "main"
}

variable "secrets_ssm_prefix" {
  description = "Optional SSM Parameter Store prefix (e.g. /veasel/prod) containing VEASEL_API_TOKEN and VEASEL_MASTER_KEY SecureStrings."
  type        = string
  default     = ""
}

variable "backup_retention_days" {
  description = "Number of days to retain WAL backups in S3 before expiration."
  type        = number
  default     = 30
}

variable "backup_calendar" {
  description = "Systemd OnCalendar expression for scheduled sqlite3 .backup runs to S3."
  type        = string
  default     = "*-*-* 03:00:00"
}

variable "force_destroy_backup_bucket" {
  description = "Allow Terraform/OpenTofu destroy to delete non-empty S3 backup buckets."
  type        = bool
  default     = false
}

variable "enable_runner_node" {
  description = "Provision an optional, isolated EC2 remote Runner Node polling the single-writer server."
  type        = bool
  default     = false
}

variable "runner_instance_type" {
  description = "EC2 instance type for the optional remote Runner Node."
  type        = string
  default     = "t4g.medium"
}

variable "runner_volume_size_gb" {
  description = "Encrypted gp3 root/workspace EBS volume size in GiB for the optional Runner Node."
  type        = number
  default     = 30
}

variable "runner_labels" {
  description = "Comma-separated scheduling labels advertised by the optional Runner Node."
  type        = string
  default     = "linux,aws,docker"
}

variable "runner_node_token_ssm_parameter" {
  description = "Optional SSM SecureString parameter name holding the one-time vs_node_... token for the Runner Node."
  type        = string
  default     = ""
}

variable "tags" {
  description = "Additional AWS resource tags."
  type        = map(string)
  default     = {}
}
