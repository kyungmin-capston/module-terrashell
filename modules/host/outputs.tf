output "instance_id" {
  description = "다른 서비스 리포지토리가 SSM send-command 대상으로 사용할 인스턴스 ID"
  value       = aws_instance.this.id
}

output "public_ip" {
  description = "고정 퍼블릭 IP (Elastic IP). Route53 A레코드가 이 값을 가리킨다."
  value       = aws_eip.this.public_ip
}

output "security_group_id" {
  value = aws_security_group.host.id
}

output "iam_role_arn" {
  value = aws_iam_role.host.arn
}

output "vpc_id" {
  value = local.vpc_id
}

output "subnet_id" {
  value = local.subnet_id
}
