variable "aws_region" {
  description = "AWS region to deploy resources in"
  type        = string
  default     = "us-east-1"
}

variable "aws_vpc_id" {
  description = "ID of the existing AWS VPC to attach the VPN Gateway to (e.g. vpc-xxxxxxxxxxxxxxxxx)"
  type        = string
}

variable "aws_vpc_cidr" {
  description = "CIDR block of the AWS VPC (used as the remote/right subnet in strongSwan)"
  type        = string
  default     = "10.10.0.0/16"
}

variable "aws_route_table_ids" {
  description = "List of route table IDs that should receive a route to the Civo subnet via the VPN Gateway"
  type        = list(string)
}

variable "aws_security_group_id" {
  description = "ID of the security group attached to EC2 instances that need to receive ICMP from the Civo subnet"
  type        = string
}

variable "civo_vm_public_ip" {
  description = "Public IP of the Civo strongSwan VM — must match the Customer Gateway IP in AWS"
  type        = string
}

variable "civo_subnet_cidr" {
  description = "CIDR block of the Civo network (used as the local/left subnet in strongSwan)"
  type        = string
  default     = "192.168.1.0/24"
}

variable "environment" {
  description = "Environment label used in resource tags and names (e.g. dev, staging, prod)"
  type        = string
  default     = "dev"
}
