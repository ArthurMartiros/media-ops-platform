resource "aws_security_group" "public_edge" {
  name        = "${var.project_name}-${var.environment}-public-edge-sg"
  description = "Security group reserved for the public application edge"
  vpc_id      = var.vpc_id

  ingress = []
  egress  = []

  tags = {
    Name = "${var.project_name}-${var.environment}-public-edge-sg"
  }
}

resource "aws_security_group" "private_app" {
  name        = "${var.project_name}-${var.environment}-private-app-sg"
  description = "Security group for private application services"
  vpc_id      = var.vpc_id

  ingress = []
  egress  = []

  tags = {
    Name = "${var.project_name}-${var.environment}-private-app-sg"
  }
}

resource "aws_security_group" "internal_services" {
  name        = "${var.project_name}-${var.environment}-internal-services-sg"
  description = "Security group for internal platform services"
  vpc_id      = var.vpc_id

  ingress = []
  egress  = []

  tags = {
    Name = "${var.project_name}-${var.environment}-internal-services-sg"
  }
}