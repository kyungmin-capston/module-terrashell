output "ecr_repository_url" {
  value = aws_ecr_repository.this.repository_url
}

output "ecr_repository_name" {
  value = aws_ecr_repository.this.name
}

output "dns_record" {
  value = var.create_dns_record ? aws_route53_record.this[0].fqdn : null
}
