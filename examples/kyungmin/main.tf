# service-kyungmin-backend/infra 가 이 예제를 그대로 참고해서 host + 자신의 service를 함께 생성한다.
# frontend는 host를 다시 만들지 않고, backend의 remote state를 참조해 service만 추가한다 (하단 주석 참고).

terraform {
  backend "s3" {}
}

provider "aws" {
  region = var.region
}

variable "region" {
  type    = string
  default = "ap-northeast-2"
}

module "host" {
  source = "git::https://github.com/kyungmin-capston/module-terrashell.git//modules/host?ref=v1.0.0"

  name = "kyungmin"

  tags = {
    Project = "kyungmin"
  }
}

module "backend_service" {
  source = "git::https://github.com/kyungmin-capston/module-terrashell.git//modules/service?ref=v1.0.0"

  service_name = "backend"

  tags = {
    Project = "kyungmin"
  }
}

output "host_instance_id" {
  value = module.host.instance_id
}

output "host_public_ip" {
  value = module.host.public_ip
}

output "host_security_group_id" {
  value = module.host.security_group_id
}

output "backend_ecr_repository_url" {
  value = module.backend_service.ecr_repository_url
}

# --- frontend/infra/main.tf 에서는 이렇게 참조한다 ---
#
# data "terraform_remote_state" "backend_host" {
#   backend = "s3"
#   config = {
#     bucket = "kyungmin-tfstate-ap-northeast-2"
#     key    = "kyungmin-backend/terraform.tfstate"
#     region = "ap-northeast-2"
#   }
# }
#
# module "frontend_service" {
#   source       = "git::https://github.com/kyungmin-capston/module-terrashell.git//modules/service?ref=v1.0.0"
#   service_name = "frontend"
# }
