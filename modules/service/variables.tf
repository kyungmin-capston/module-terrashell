variable "service_name" {
  description = "서비스 이름 (예: \"backend\", \"frontend\"). deploy.sh의 컨테이너 이름/상태파일 네임스페이스로도 쓰인다."
  type        = string
}

variable "ecr_repository_name" {
  description = "ECR 리포지토리 이름. 생략하면 service_name을 사용."
  type        = string
  default     = null
}

variable "image_tag_mutability" {
  type    = string
  default = "MUTABLE"
}

variable "untagged_expiry_days" {
  description = "태그 없는 이미지를 며칠 뒤 만료시킬지"
  type        = number
  default     = 7
}

variable "tagged_image_count" {
  description = "태그된(v*) 이미지를 최근 몇 개까지 보관할지"
  type        = number
  default     = 10
}

variable "create_dns_record" {
  description = "true면 Route53 A레코드를 생성한다 (도메인이 준비된 이후에만 켤 것)"
  type        = bool
  default     = false
}

variable "route53_zone_id" {
  type    = string
  default = null
}

variable "dns_record_name" {
  description = "전체 레코드 이름, 예: api.example.com"
  type        = string
  default     = null
}

variable "host_public_ip" {
  description = "이 서비스가 배포될 공유 호스트의 Elastic IP (host 모듈의 public_ip 출력값)"
  type        = string
  default     = null
}

variable "tags" {
  type    = map(string)
  default = {}
}
