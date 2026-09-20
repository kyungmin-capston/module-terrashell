resource "aws_route53_record" "this" {
  count = var.create_dns_record ? 1 : 0

  zone_id = var.route53_zone_id
  name    = var.dns_record_name
  type    = "A"
  ttl     = 60
  records = [var.host_public_ip]
}
