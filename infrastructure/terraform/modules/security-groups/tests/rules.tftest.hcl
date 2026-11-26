# Offline tests: mocked AWS provider, plan only, no credentials required.
#   cd infrastructure/terraform/modules/security-groups && terraform init -backend=false && terraform test

mock_provider "aws" {
  # Group IDs are computed; make them known at plan time so rule targets and
  # peers can be asserted.
  override_resource {
    target          = aws_security_group.public_edge
    override_during = plan
    values          = { id = "sg-alb" }
  }
  override_resource {
    target          = aws_security_group.private_app
    override_during = plan
    values          = { id = "sg-app" }
  }
  override_resource {
    target          = aws_security_group.internal_services
    override_during = plan
    values          = { id = "sg-rds" }
  }
}

variables {
  vpc_id       = "vpc-test"
  project_name = "media-ops-platform"
  environment  = "test"
}

run "groups_unchanged" {
  command = plan

  assert {
    condition = (
      aws_security_group.public_edge.name == "media-ops-platform-test-public-edge-sg" &&
      aws_security_group.private_app.name == "media-ops-platform-test-private-app-sg" &&
      aws_security_group.internal_services.name == "media-ops-platform-test-internal-services-sg"
    )
    error_message = "Security group names must not change (renaming forces replacement)."
  }

  assert {
    condition = (
      output.public_edge_sg_id == "sg-alb" &&
      output.private_app_sg_id == "sg-app" &&
      output.internal_services_sg_id == "sg-rds"
    )
    error_message = "Group outputs must expose the group IDs."
  }
}

run "alb_rules" {
  command = plan

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.alb_http_from_internet.security_group_id == "sg-alb" &&
      aws_vpc_security_group_ingress_rule.alb_http_from_internet.ip_protocol == "tcp" &&
      aws_vpc_security_group_ingress_rule.alb_http_from_internet.from_port == 80 &&
      aws_vpc_security_group_ingress_rule.alb_http_from_internet.to_port == 80 &&
      aws_vpc_security_group_ingress_rule.alb_http_from_internet.cidr_ipv4 == "0.0.0.0/0" &&
      aws_vpc_security_group_ingress_rule.alb_http_from_internet.referenced_security_group_id == null
    )
    error_message = "ALB must accept only TCP 80 from 0.0.0.0/0."
  }

  assert {
    condition = (
      aws_vpc_security_group_egress_rule.alb_to_app.security_group_id == "sg-alb" &&
      aws_vpc_security_group_egress_rule.alb_to_app.ip_protocol == "tcp" &&
      aws_vpc_security_group_egress_rule.alb_to_app.from_port == 8080 &&
      aws_vpc_security_group_egress_rule.alb_to_app.to_port == 8080 &&
      aws_vpc_security_group_egress_rule.alb_to_app.referenced_security_group_id == "sg-app" &&
      aws_vpc_security_group_egress_rule.alb_to_app.cidr_ipv4 == null
    )
    error_message = "ALB egress must be TCP 8080 to the task group only."
  }
}

run "app_rules" {
  command = plan

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.app_from_alb.security_group_id == "sg-app" &&
      aws_vpc_security_group_ingress_rule.app_from_alb.ip_protocol == "tcp" &&
      aws_vpc_security_group_ingress_rule.app_from_alb.from_port == 8080 &&
      aws_vpc_security_group_ingress_rule.app_from_alb.to_port == 8080 &&
      aws_vpc_security_group_ingress_rule.app_from_alb.referenced_security_group_id == "sg-alb" &&
      aws_vpc_security_group_ingress_rule.app_from_alb.cidr_ipv4 == null
    )
    error_message = "Task ingress must be TCP 8080 from the ALB group only."
  }

  assert {
    condition = (
      aws_vpc_security_group_egress_rule.app_https_to_internet.security_group_id == "sg-app" &&
      aws_vpc_security_group_egress_rule.app_https_to_internet.ip_protocol == "tcp" &&
      aws_vpc_security_group_egress_rule.app_https_to_internet.from_port == 443 &&
      aws_vpc_security_group_egress_rule.app_https_to_internet.to_port == 443 &&
      aws_vpc_security_group_egress_rule.app_https_to_internet.cidr_ipv4 == "0.0.0.0/0"
    )
    error_message = "Task internet egress must be TCP 443 only."
  }

  assert {
    condition = (
      aws_vpc_security_group_egress_rule.app_to_postgres.security_group_id == "sg-app" &&
      aws_vpc_security_group_egress_rule.app_to_postgres.ip_protocol == "tcp" &&
      aws_vpc_security_group_egress_rule.app_to_postgres.from_port == 5432 &&
      aws_vpc_security_group_egress_rule.app_to_postgres.to_port == 5432 &&
      aws_vpc_security_group_egress_rule.app_to_postgres.referenced_security_group_id == "sg-rds" &&
      aws_vpc_security_group_egress_rule.app_to_postgres.cidr_ipv4 == null
    )
    error_message = "Task database egress must be TCP 5432 to the RDS group only."
  }
}

run "rds_rules" {
  command = plan

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.postgres_from_app.security_group_id == "sg-rds" &&
      aws_vpc_security_group_ingress_rule.postgres_from_app.ip_protocol == "tcp" &&
      aws_vpc_security_group_ingress_rule.postgres_from_app.from_port == 5432 &&
      aws_vpc_security_group_ingress_rule.postgres_from_app.to_port == 5432 &&
      aws_vpc_security_group_ingress_rule.postgres_from_app.referenced_security_group_id == "sg-app" &&
      aws_vpc_security_group_ingress_rule.postgres_from_app.cidr_ipv4 == null
    )
    error_message = "RDS ingress must be TCP 5432 from the task group only."
  }
}

run "descriptions_unique" {
  command = plan

  assert {
    condition = length(distinct([
      aws_vpc_security_group_ingress_rule.alb_http_from_internet.description,
      aws_vpc_security_group_egress_rule.alb_to_app.description,
      aws_vpc_security_group_ingress_rule.app_from_alb.description,
      aws_vpc_security_group_egress_rule.app_https_to_internet.description,
      aws_vpc_security_group_egress_rule.app_to_postgres.description,
      aws_vpc_security_group_ingress_rule.postgres_from_app.description,
    ])) == 6
    error_message = "Every rule needs a unique description."
  }
}
