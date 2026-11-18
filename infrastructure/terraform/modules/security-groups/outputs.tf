output "public_edge_sg_id" {
  description = "Public edge security group ID"
  value       = aws_security_group.public_edge.id
}

output "private_app_sg_id" {
  description = "Private application security group ID"
  value       = aws_security_group.private_app.id
}

output "internal_services_sg_id" {
  description = "Internal services security group ID"
  value       = aws_security_group.internal_services.id
}