locals {
  # deploy.sh를 base64로 인코딩해 user_data에 그대로 실어보낸다.
  # (heredoc 안에서 bash 변수($host 등)와 Terraform 템플릿 문법이 충돌하는 것을 피하기 위함)
  deploy_script = file("${path.module}/templates/deploy.sh")
}

resource "aws_instance" "this" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = var.instance_type
  subnet_id              = local.subnet_id
  vpc_security_group_ids = [aws_security_group.host.id]
  iam_instance_profile   = aws_iam_instance_profile.host.name
  key_name               = var.key_name

  root_block_device {
    volume_size = var.root_volume_size
    volume_type = "gp3"
  }

  user_data = templatefile("${path.module}/templates/user-data.sh.tftpl", {
    deploy_script_b64 = base64encode(local.deploy_script)
  })

  tags = merge(var.tags, { Name = "${var.name}-host" })

  lifecycle {
    # al2023 AMI는 주기적으로 새 버전이 나오는데, 그때마다 인스턴스가 교체(재생성)되면
    # blue/green으로 떠 있던 컨테이너와 nginx 상태가 전부 날아간다. AMI 교체는 명시적으로만 한다.
    ignore_changes = [ami]
  }
}

resource "aws_eip" "this" {
  domain   = "vpc"
  instance = aws_instance.this.id
  tags     = merge(var.tags, { Name = "${var.name}-host" })
}
