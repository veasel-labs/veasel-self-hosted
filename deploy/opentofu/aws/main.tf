data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

data "aws_vpc" "selected" {
  id      = var.vpc_id
  default = var.vpc_id == null ? true : null
}

data "aws_subnets" "default" {
  count = var.subnet_id == null ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.selected.id]
  }
}

data "aws_ssm_parameter" "debian_ami" {
  name = "/aws/service/debian/release/bookworm/latest/${var.architecture}"
}

locals {
  effective_subnet_id = var.subnet_id != null ? var.subnet_id : sort(data.aws_subnets.default[0].ids)[0]
  common_tags = merge(
    {
      "app.kubernetes.io/part-of" = "veasel-self-hosted"
      "ManagedBy"                 = "opentofu"
    },
    var.tags,
  )
  ssm_arn_prefix = var.secrets_ssm_prefix != "" ? "arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:parameter/${trimsuffix(trimprefix(var.secrets_ssm_prefix, "/"), "/")}/*" : ""
}

# -----------------------------------------------------------------------------
# S3 Bucket for Verified SQLite WAL Snapshots
# -----------------------------------------------------------------------------

resource "aws_s3_bucket" "backups" {
  bucket_prefix = "${var.name_prefix}-wal-backups-"
  force_destroy = var.force_destroy_backup_bucket
  tags          = merge(local.common_tags, { Name = "${var.name_prefix}-wal-backups" })
}

resource "aws_s3_bucket_public_access_block" "backups" {
  bucket                  = aws_s3_bucket.backups.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "backups" {
  bucket = aws_s3_bucket.backups.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id

  rule {
    id     = "expire-old-wal-backups"
    status = "Enabled"

    filter {
      prefix = "backups/"
    }

    expiration {
      days = var.backup_retention_days
    }

    noncurrent_version_expiration {
      noncurrent_days = var.backup_retention_days
    }
  }
}

# -----------------------------------------------------------------------------
# Least-Privilege IAM Role & Instance Profile (Server)
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "server" {
  name_prefix        = "${var.name_prefix}-server-"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json
  tags               = local.common_tags
}

data "aws_iam_policy_document" "server_policy" {
  statement {
    sid    = "AllowS3WalBackupBucketList"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation",
    ]
    resources = [aws_s3_bucket.backups.arn]
  }

  statement {
    sid    = "AllowS3WalBackupObjects"
    effect = "Allow"
    actions = [
      "s3:PutObject",
      "s3:GetObject",
    ]
    resources = ["${aws_s3_bucket.backups.arn}/backups/*"]
  }

  dynamic "statement" {
    for_each = local.ssm_arn_prefix != "" ? [1] : []
    content {
      sid       = "AllowReadVeaselSecretsFromSSM"
      effect    = "Allow"
      actions   = ["ssm:GetParameter", "ssm:GetParameters"]
      resources = [local.ssm_arn_prefix]
    }
  }
}

resource "aws_iam_role_policy" "server" {
  name   = "${var.name_prefix}-server-policy"
  role   = aws_iam_role.server.id
  policy = data.aws_iam_policy_document.server_policy.json
}

resource "aws_iam_role_policy_attachment" "server_ssm" {
  count = var.enable_ssm ? 1 : 0

  role       = aws_iam_role.server.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "server" {
  name_prefix = "${var.name_prefix}-server-"
  role        = aws_iam_role.server.name
  tags        = local.common_tags
}

# -----------------------------------------------------------------------------
# Security Groups
# -----------------------------------------------------------------------------

resource "aws_security_group" "alb" {
  count = var.tls_mode == "alb" ? 1 : 0

  name_prefix = "${var.name_prefix}-alb-"
  description = "ALB TLS ingress for Veasel self-hosted"
  vpc_id      = data.aws_vpc.selected.id
  tags        = merge(local.common_tags, { Name = "${var.name_prefix}-alb" })

  ingress {
    description = "HTTPS ingress"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = var.allowed_ingress_cidrs
  }

  ingress {
    description = "HTTP redirect to HTTPS"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = var.allowed_ingress_cidrs
  }

  egress {
    description = "Outbound to Veasel target instance"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "server" {
  name_prefix = "${var.name_prefix}-server-"
  description = "Single-writer Veasel server security group"
  vpc_id      = data.aws_vpc.selected.id
  tags        = merge(local.common_tags, { Name = "${var.name_prefix}-server" })

  dynamic "ingress" {
    for_each = var.tls_mode == "caddy" ? [1] : []
    content {
      description = "HTTPS via Caddy"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = var.allowed_ingress_cidrs
    }
  }

  dynamic "ingress" {
    for_each = var.tls_mode == "caddy" ? [1] : []
    content {
      description = "HTTP ACME challenge / redirect via Caddy"
      from_port   = 80
      to_port     = 80
      protocol    = "tcp"
      cidr_blocks = var.allowed_ingress_cidrs
    }
  }

  dynamic "ingress" {
    for_each = var.tls_mode == "alb" ? [1] : []
    content {
      description     = "HTTP from ALB only"
      from_port       = 4097
      to_port         = 4097
      protocol        = "tcp"
      security_groups = [aws_security_group.alb[0].id]
    }
  }

  dynamic "ingress" {
    for_each = length(var.ssh_ingress_cidrs) > 0 ? [1] : []
    content {
      description = "Optional SSH administration"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = var.ssh_ingress_cidrs
    }
  }

  egress {
    description = "Outbound HTTPS for LLM APIs, git, OIDC, S3 backups, and package updates"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# -----------------------------------------------------------------------------
# Single-Writer EC2 Server + Persistent EBS Data Volume (/var/lib/veasel)
# -----------------------------------------------------------------------------
# NOTE: SQLite WAL enforces single-writer ownership per database file.
# Never place veasel-server behind an Auto Scaling Group with >1 instance.
# Scale execution horizontally via separate Runner Nodes instead.

resource "aws_instance" "server" {
  ami                         = data.aws_ssm_parameter.debian_ami.value
  instance_type               = var.instance_type
  subnet_id                   = local.effective_subnet_id
  vpc_security_group_ids      = [aws_security_group.server.id]
  iam_instance_profile        = aws_iam_instance_profile.server.name
  key_name                    = var.ssh_key_name
  associate_public_ip_address = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    encrypted             = true
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/templates/server-userdata.sh.tftpl", {
    domain_name             = var.domain_name
    tls_mode                = var.tls_mode
    veasel_server_image     = var.veasel_server_image
    veasel_image_tag        = var.veasel_image_tag
    veasel_self_hosted_repo = var.veasel_self_hosted_repo
    veasel_self_hosted_ref  = var.veasel_self_hosted_ref
    secrets_ssm_prefix      = var.secrets_ssm_prefix
    backup_bucket           = aws_s3_bucket.backups.bucket
    backup_calendar         = var.backup_calendar
    aws_region              = data.aws_region.current.name
  })

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-server"
    Role = "single-writer-server"
  })
}

resource "aws_ebs_volume" "veasel_data" {
  availability_zone = aws_instance.server.availability_zone
  size              = var.data_volume_size_gb
  type              = "gp3"
  encrypted         = true

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-sqlite-data"
  })
}

resource "aws_volume_attachment" "veasel_data" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.veasel_data.id
  instance_id = aws_instance.server.id
}

# -----------------------------------------------------------------------------
# Optional ALB + ACM Termination Mode (tls_mode = "alb")
# -----------------------------------------------------------------------------

resource "aws_lb" "veasel" {
  count = var.tls_mode == "alb" ? 1 : 0

  name_prefix        = "vs-"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb[0].id]
  subnets            = var.alb_subnet_ids
  idle_timeout       = 3600
  tags               = merge(local.common_tags, { Name = "${var.name_prefix}-alb" })

  lifecycle {
    precondition {
      condition     = length(var.alb_subnet_ids) >= 2
      error_message = "alb_subnet_ids must provide at least 2 subnets in distinct AZs when tls_mode is \"alb\"."
    }
    precondition {
      condition     = var.acm_certificate_arn != ""
      error_message = "acm_certificate_arn must be provided when tls_mode is \"alb\"."
    }
  }
}

resource "aws_lb_target_group" "veasel" {
  count = var.tls_mode == "alb" ? 1 : 0

  name_prefix = "vs-"
  port        = 4097
  protocol    = "HTTP"
  vpc_id      = data.aws_vpc.selected.id

  health_check {
    path                = "/v1/readyz"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = local.common_tags
}

resource "aws_lb_target_group_attachment" "veasel" {
  count = var.tls_mode == "alb" ? 1 : 0

  target_group_arn = aws_lb_target_group.veasel[0].arn
  target_id        = aws_instance.server.id
  port             = 4097
}

resource "aws_lb_listener" "http_redirect" {
  count = var.tls_mode == "alb" ? 1 : 0

  load_balancer_arn = aws_lb.veasel[0].arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

resource "aws_lb_listener" "https" {
  count = var.tls_mode == "alb" ? 1 : 0

  load_balancer_arn = aws_lb.veasel[0].arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.veasel[0].arn
  }
}

# -----------------------------------------------------------------------------
# Optional Separate Remote Runner Node (stateless workspace execution)
# -----------------------------------------------------------------------------

resource "aws_iam_role" "runner" {
  count = var.enable_runner_node ? 1 : 0

  name_prefix        = "${var.name_prefix}-runner-"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json
  tags               = local.common_tags
}

data "aws_iam_policy_document" "runner_policy" {
  count = var.enable_runner_node ? 1 : 0

  dynamic "statement" {
    for_each = var.runner_node_token_ssm_parameter != "" ? [1] : []
    content {
      sid       = "AllowReadRunnerNodeToken"
      effect    = "Allow"
      actions   = ["ssm:GetParameter"]
      resources = ["arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:parameter/${trimprefix(var.runner_node_token_ssm_parameter, "/")}"]
    }
  }
}

resource "aws_iam_role_policy" "runner" {
  count = var.enable_runner_node && var.runner_node_token_ssm_parameter != "" ? 1 : 0

  name   = "${var.name_prefix}-runner-policy"
  role   = aws_iam_role.runner[0].id
  policy = data.aws_iam_policy_document.runner_policy[0].json
}

resource "aws_iam_role_policy_attachment" "runner_ssm" {
  count = var.enable_runner_node && var.enable_ssm ? 1 : 0

  role       = aws_iam_role.runner[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "runner" {
  count = var.enable_runner_node ? 1 : 0

  name_prefix = "${var.name_prefix}-runner-"
  role        = aws_iam_role.runner[0].name
  tags        = local.common_tags
}

resource "aws_security_group" "runner" {
  count = var.enable_runner_node ? 1 : 0

  name_prefix = "${var.name_prefix}-runner-"
  description = "Remote Veasel Runner Node (outbound polling only, no SQLite access)"
  vpc_id      = data.aws_vpc.selected.id
  tags        = merge(local.common_tags, { Name = "${var.name_prefix}-runner" })

  dynamic "ingress" {
    for_each = length(var.ssh_ingress_cidrs) > 0 ? [1] : []
    content {
      description = "Optional SSH administration"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = var.ssh_ingress_cidrs
    }
  }

  egress {
    description = "Outbound HTTPS to Veasel server, LLM providers, and git remotes"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_instance" "runner" {
  count = var.enable_runner_node ? 1 : 0

  ami                         = data.aws_ssm_parameter.debian_ami.value
  instance_type               = var.runner_instance_type
  subnet_id                   = local.effective_subnet_id
  vpc_security_group_ids      = [aws_security_group.runner[0].id]
  iam_instance_profile        = aws_iam_instance_profile.runner[0].name
  key_name                    = var.ssh_key_name
  associate_public_ip_address = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.runner_volume_size_gb
    encrypted             = true
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/templates/runner-userdata.sh.tftpl", {
    server_url                      = "https://${var.domain_name}"
    veasel_runner_image             = var.veasel_runner_image
    veasel_image_tag                = var.veasel_image_tag
    runner_labels                   = var.runner_labels
    runner_node_token_ssm_parameter = var.runner_node_token_ssm_parameter
    aws_region                      = data.aws_region.current.name
  })

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-runner"
    Role = "remote-runner-node"
  })
}
