# Standalone security-group rules. The groups in main.tf declare no inline
# ingress/egress, so these resources are the only source of rules. Never add
# inline blocks or legacy aws_security_group_rule resources for these groups.
#
# Group roles:
#   public_edge       = ALB
#   private_app       = media-api ECS task (also one-off migration tasks)
#   internal_services = RDS PostgreSQL

locals {
  alb_listener_port = 80
  app_port          = 8080
  https_port        = 443
  postgres_port     = 5432
}

# --- ALB ---------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "alb_http_from_internet" {
  security_group_id = aws_security_group.public_edge.id
  description       = "HTTP listener from the internet"
  ip_protocol       = "tcp"
  from_port         = local.alb_listener_port
  to_port           = local.alb_listener_port
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.public_edge.id
  description                  = "Forward requests and health checks to media-api tasks"
  ip_protocol                  = "tcp"
  from_port                    = local.app_port
  to_port                      = local.app_port
  referenced_security_group_id = aws_security_group.private_app.id
}

# --- ECS task ----------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.private_app.id
  description                  = "media-api HTTP from the ALB only"
  ip_protocol                  = "tcp"
  from_port                    = local.app_port
  to_port                      = local.app_port
  referenced_security_group_id = aws_security_group.public_edge.id
}

resource "aws_vpc_security_group_egress_rule" "app_https_to_internet" {
  security_group_id = aws_security_group.private_app.id
  description       = "HTTPS to AWS APIs (ECR, Logs, Secrets Manager, STS, S3) and JWKS"
  ip_protocol       = "tcp"
  from_port         = local.https_port
  to_port           = local.https_port
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "app_to_postgres" {
  security_group_id            = aws_security_group.private_app.id
  description                  = "PostgreSQL to RDS"
  ip_protocol                  = "tcp"
  from_port                    = local.postgres_port
  to_port                      = local.postgres_port
  referenced_security_group_id = aws_security_group.internal_services.id
}

# --- RDS ---------------------------------------------------------------------
# No egress rule: security groups are stateful and RDS initiates no traffic.

resource "aws_vpc_security_group_ingress_rule" "postgres_from_app" {
  security_group_id            = aws_security_group.internal_services.id
  description                  = "PostgreSQL from media-api tasks only"
  ip_protocol                  = "tcp"
  from_port                    = local.postgres_port
  to_port                      = local.postgres_port
  referenced_security_group_id = aws_security_group.private_app.id
}
