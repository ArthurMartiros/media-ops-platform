# Public ALB and ECS Fargate service for media-api (dev).
#
#   internet --80--> ALB (public subnets, public_edge SG)
#            --8080--> media-api task (public subnets + public IP, private_app SG)
#
# Security groups are reused unchanged (modules/security-groups/rules.tf):
# public_edge already allows 80 from the internet and 8080 egress to
# private_app only; private_app allows 8080 from public_edge only.
#
# Lean dev setup: HTTP only (no domain or certificate), one task, no
# autoscaling, no NAT (tasks reach AWS APIs through their public IP).
# Runbook: docs/deployment/dev-api.md

locals {
  # ALB and target group names are limited to 32 characters.
  api_lb_name = "${var.project_name}-${var.environment}-api"
}

resource "aws_lb" "api" {
  name               = local.api_lb_name
  internal           = false
  load_balancer_type = "application"
  security_groups    = [module.security_groups.public_edge_sg_id]
  subnets            = module.networking.public_subnet_ids

  # Reject requests with malformed headers instead of forwarding them.
  drop_invalid_header_fields = true

  # Dev: allow `terraform destroy` without a manual step.
  enable_deletion_protection = false
}

resource "aws_lb_target_group" "api" {
  name        = local.api_lb_name
  target_type = "ip"
  protocol    = "HTTP"
  port        = 8080
  vpc_id      = module.networking.vpc_id

  # Above media-api's 20 s shutdown drain, well below the 300 s default.
  deregistration_delay = "30"

  health_check {
    enabled             = true
    protocol            = "HTTP"
    port                = "traffic-port"
    path                = "/healthz"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "api_http" {
  load_balancer_arn = aws_lb.api.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.api.arn
  }
}

resource "aws_ecs_service" "api" {
  name             = "media-api"
  cluster          = aws_ecs_cluster.this.id
  task_definition  = aws_ecs_task_definition.api.arn
  desired_count    = 1
  launch_type      = "FARGATE"
  platform_version = "1.4.0"

  network_configuration {
    subnets          = module.networking.public_subnet_ids
    security_groups  = [module.security_groups.private_app_sg_id]
    assign_public_ip = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.api.arn
    container_name   = "media-api"
    container_port   = 8080
  }

  # Time for media-api to load its key, connect to RDS and pass /healthz
  # before ALB health checks count.
  health_check_grace_period_seconds = 60

  # One task: start the replacement before stopping the old one.
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  # A release that never becomes healthy is rolled back instead of
  # replacing tasks forever.
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  enable_execute_command = false

  # The target group must be attached to the ALB before the service uses it.
  depends_on = [aws_lb_listener.api_http]
}
