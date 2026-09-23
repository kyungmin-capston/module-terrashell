# vpc_id/subnet_id를 안 넘기면 계정의 기본 VPC/서브넷을 사용한다 (개인/캡스톤 프로젝트 규모를 가정한 기본값).
data "aws_vpc" "default" {
  count   = var.vpc_id == null ? 1 : 0
  default = true
}

data "aws_subnets" "default" {
  count = var.subnet_id == null ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [local.vpc_id]
  }
  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

# SSM 에이전트가 기본 설치되어 있는 Amazon Linux 2023
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name = "name"
    # "al2023-ami-*" 만 쓰면 al2023-ami-ecs-neuron-hvm-* 같은 ECS 최적화 AMI(루트 30GB)까지 매칭된다.
    # 표준 AL2023(루트 8GB)만 고르도록 버전 prefix(2023.)와 kernel 부분까지 고정한다.
    values = ["al2023-ami-2023.*-kernel-*-x86_64"]
  }
  filter {
    name   = "root-device-type"
    values = ["ebs"]
  }
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

locals {
  vpc_id    = var.vpc_id != null ? var.vpc_id : data.aws_vpc.default[0].id
  subnet_id = var.subnet_id != null ? var.subnet_id : data.aws_subnets.default[0].ids[0]
}
