variable "name" {
  description = "Name prefix for all host resources (e.g. \"kyungmin\")"
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type. Keep this within the AWS free tier (t2.micro / t3.micro)."
  type        = string
  default     = "t3.micro"
}

variable "vpc_id" {
  description = "VPC to launch the host in. Defaults to the account's default VPC."
  type        = string
  default     = null
}

variable "subnet_id" {
  description = "Subnet to launch the host in. Defaults to a default subnet of the default VPC."
  type        = string
  default     = null
}

variable "allowed_http_cidr_blocks" {
  description = "CIDR blocks allowed to reach the host on port 80"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "allowed_https_cidr_blocks" {
  description = "CIDR blocks allowed to reach the host on port 443"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "root_volume_size" {
  description = "Root EBS volume size in GiB (free tier covers up to 30GiB total)"
  type        = number
  default     = 20
}

variable "key_name" {
  description = "Optional EC2 key pair name for emergency SSH access. Leave null to manage the host purely via SSM Session Manager."
  type        = string
  default     = null
}

variable "tags" {
  description = "Tags applied to all resources created by this module"
  type        = map(string)
  default     = {}
}
