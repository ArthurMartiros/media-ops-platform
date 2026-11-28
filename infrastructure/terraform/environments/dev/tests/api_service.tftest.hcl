# Offline test (mock providers, plan only): media-api ALB, target group,
# HTTP listener and ECS service (api-service.tf). IDs are test placeholders.
#
# Not run by CI (CI runs `terraform test` for modules only). Run locally with
# a backend-less init, for example:
#   terraform init -backend=false && terraform test -filter=tests/api_service.tftest.hcl

mock_provider "random" {}

mock_provider "aws" {
  override_data {
    target = data.aws_caller_identity.current
    values = { account_id = "099989192901" }
  }
  override_data {
    target = data.aws_availability_zones.available
    values = { names = ["eu-central-1a", "eu-central-1b", "eu-central-1c"] }
  }
  override_resource {
    target          = module.rds.aws_db_instance.this
    override_during = plan
    values = {
      address            = "media-ops-platform-dev.abc123.eu-central-1.rds.amazonaws.com"
      master_user_secret = [{ secret_arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:rds!db-test-AbCdEf", kms_key_id = "k", secret_status = "active" }]
    }
  }
  override_resource {
    target          = module.networking.aws_vpc.this
    override_during = plan
    values          = { id = "vpc-0a1b2c3d4e5f60000" }
  }
  override_resource {
    target          = module.networking.aws_subnet.public[0]
    override_during = plan
    values          = { id = "subnet-0a1b2c3d4e5f60001" }
  }
  override_resource {
    target          = module.networking.aws_subnet.public[1]
    override_during = plan
    values          = { id = "subnet-0a1b2c3d4e5f60002" }
  }
  override_resource {
    target          = module.networking.aws_subnet.private[0]
    override_during = plan
    values          = { id = "subnet-0a1b2c3d4e5f60011" }
  }
  override_resource {
    target          = module.networking.aws_subnet.private[1]
    override_during = plan
    values          = { id = "subnet-0a1b2c3d4e5f60012" }
  }
  override_resource {
    target          = module.security_groups.aws_security_group.public_edge
    override_during = plan
    values          = { id = "sg-0a1b2c3d4e5f6000a" }
  }
  override_resource {
    target          = module.security_groups.aws_security_group.private_app
    override_during = plan
    values          = { id = "sg-0a1b2c3d4e5f6000b" }
  }
  override_resource {
    target          = module.security_groups.aws_security_group.internal_services
    override_during = plan
    values          = { id = "sg-0a1b2c3d4e5f6000c" }
  }
  override_resource {
    target          = aws_ecs_cluster.this
    override_during = plan
    values = {
      id  = "arn:aws:ecs:eu-central-1:099989192901:cluster/media-ops-platform-dev"
      arn = "arn:aws:ecs:eu-central-1:099989192901:cluster/media-ops-platform-dev"
    }
  }
  override_resource {
    target          = aws_ecs_task_definition.api
    override_during = plan
    values          = { arn = "arn:aws:ecs:eu-central-1:099989192901:task-definition/media-api:1" }
  }
  override_resource {
    target          = aws_lb.api
    override_during = plan
    values = {
      arn      = "arn:aws:elasticloadbalancing:eu-central-1:099989192901:loadbalancer/app/media-ops-platform-dev-api/0123456789abcdef"
      dns_name = "media-ops-platform-dev-api-123456789.eu-central-1.elb.amazonaws.com"
    }
  }
  override_resource {
    target          = aws_lb_target_group.api
    override_during = plan
    values          = { arn = "arn:aws:elasticloadbalancing:eu-central-1:099989192901:targetgroup/media-ops-platform-dev-api/0123456789abcdef" }
  }
}

# Image variables have no defaults (release.auto.tfvars sets them in real
# plans). Distinct test digests show which task uses which variable.
variables {
  db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:1111111111111111111111111111111111111111111111111111111111111111"
  api_image     = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:2222222222222222222222222222222222222222222222222222222222222222"
}

run "alb" {
  command = plan

  assert {
    condition = (
      aws_lb.api.name == "media-ops-platform-dev-api" &&
      aws_lb.api.internal == false &&
      aws_lb.api.load_balancer_type == "application" &&
      aws_lb.api.drop_invalid_header_fields == true
    )
    error_message = "internet-facing application load balancer that drops invalid headers"
  }

  assert {
    condition = (
      aws_lb.api.subnets == toset(["subnet-0a1b2c3d4e5f60001", "subnet-0a1b2c3d4e5f60002"]) &&
      aws_lb.api.security_groups == toset(["sg-0a1b2c3d4e5f6000a"])
    )
    error_message = "ALB in the two existing public subnets with only the existing public_edge SG"
  }
}

run "target_group_and_listener" {
  command = plan

  assert {
    condition = (
      aws_lb_target_group.api.target_type == "ip" &&
      aws_lb_target_group.api.protocol == "HTTP" &&
      aws_lb_target_group.api.port == 8080 &&
      aws_lb_target_group.api.vpc_id == "vpc-0a1b2c3d4e5f60000" &&
      aws_lb_target_group.api.deregistration_delay == "30"
    )
    error_message = "IP target group, HTTP 8080, existing VPC, 30 s deregistration delay"
  }

  assert {
    condition = (
      aws_lb_target_group.api.health_check[0].enabled == true &&
      aws_lb_target_group.api.health_check[0].path == "/healthz" &&
      aws_lb_target_group.api.health_check[0].protocol == "HTTP" &&
      aws_lb_target_group.api.health_check[0].port == "traffic-port" &&
      aws_lb_target_group.api.health_check[0].matcher == "200"
    )
    error_message = "ALB health check: HTTP GET /healthz on the traffic port, expecting 200"
  }

  assert {
    condition = (
      aws_lb_listener.api_http.port == 80 &&
      aws_lb_listener.api_http.protocol == "HTTP" &&
      length(aws_lb_listener.api_http.default_action) == 1 &&
      aws_lb_listener.api_http.default_action[0].type == "forward" &&
      aws_lb_listener.api_http.default_action[0].target_group_arn == aws_lb_target_group.api.arn
    )
    error_message = "HTTP :80 listener forwarding everything to the media-api target group"
  }
}

run "ecs_service" {
  command = plan

  assert {
    condition = (
      aws_ecs_service.api.name == "media-api" &&
      aws_ecs_service.api.cluster == "arn:aws:ecs:eu-central-1:099989192901:cluster/media-ops-platform-dev" &&
      aws_ecs_service.api.task_definition == "arn:aws:ecs:eu-central-1:099989192901:task-definition/media-api:1" &&
      aws_ecs_service.api.desired_count == 1 &&
      aws_ecs_service.api.launch_type == "FARGATE" &&
      aws_ecs_service.api.platform_version == "1.4.0"
    )
    error_message = "service media-api: existing cluster, the media-api task definition, 1 Fargate task on 1.4.0"
  }

  assert {
    condition = (
      aws_ecs_service.api.network_configuration[0].subnets == toset(["subnet-0a1b2c3d4e5f60001", "subnet-0a1b2c3d4e5f60002"]) &&
      aws_ecs_service.api.network_configuration[0].security_groups == toset(["sg-0a1b2c3d4e5f6000b"]) &&
      aws_ecs_service.api.network_configuration[0].assign_public_ip == true
    )
    error_message = "tasks in the public subnets with a public IP and only the private_app SG"
  }

  assert {
    condition = (
      length(aws_ecs_service.api.load_balancer) == 1 &&
      one(aws_ecs_service.api.load_balancer).target_group_arn == aws_lb_target_group.api.arn &&
      one(aws_ecs_service.api.load_balancer).container_name == "media-api" &&
      one(aws_ecs_service.api.load_balancer).container_port == 8080
    )
    error_message = "registered in the target group as container media-api:8080"
  }

  assert {
    condition = (
      aws_ecs_service.api.deployment_circuit_breaker[0].enable == true &&
      aws_ecs_service.api.deployment_circuit_breaker[0].rollback == true &&
      aws_ecs_service.api.deployment_minimum_healthy_percent == 100 &&
      aws_ecs_service.api.deployment_maximum_percent == 200 &&
      aws_ecs_service.api.health_check_grace_period_seconds == 60 &&
      aws_ecs_service.api.enable_execute_command == false
    )
    error_message = "rolling deployment with circuit-breaker rollback; ECS Exec disabled"
  }
}

run "reuses_existing_security_groups" {
  command = plan

  assert {
    condition = (
      module.security_groups.public_edge_sg_id == "sg-0a1b2c3d4e5f6000a" &&
      module.security_groups.private_app_sg_id == "sg-0a1b2c3d4e5f6000b"
    )
    error_message = "the ALB and tasks use the existing security groups (no new groups)"
  }
}

run "outputs" {
  command = plan

  assert {
    condition = (
      output.api_alb_dns_name == "media-ops-platform-dev-api-123456789.eu-central-1.elb.amazonaws.com" &&
      output.api_url == "http://media-ops-platform-dev-api-123456789.eu-central-1.elb.amazonaws.com" &&
      output.api_ecs_service_name == "media-api"
    )
    error_message = "ALB DNS name, HTTP base URL and service name outputs"
  }
}
