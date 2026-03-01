provider "aws" {
  region = var.aws_region
}

# ─── VPN Gateway (attached to existing VPC) ───────────────────────────────────
resource "aws_vpn_gateway" "civo" {
  vpc_id = var.aws_vpc_id

  tags = {
    Name        = "vgw-civo-strongswan"
    Environment = var.environment
    Managed     = "terraform"
  }
}

# ─── Customer Gateway (Civo strongSwan VM) ────────────────────────────────────
resource "aws_customer_gateway" "civo" {
  ip_address = var.civo_vm_public_ip   # Civo strongSwan VM public IP
  bgp_asn    = 65000
  type       = "ipsec.1"

  tags = {
    Name        = "cgw-civo-strongswan"
    Environment = var.environment
    Managed     = "terraform"
  }
}

# ─── Site-to-Site VPN Connection ──────────────────────────────────────────────
module "vpn_gateway" {
  source  = "terraform-aws-modules/vpn-gateway/aws"
  version = "4.0.0"

  vpn_gateway_id               = aws_vpn_gateway.civo.id
  customer_gateway_id          = aws_customer_gateway.civo.id
  vpc_id                       = var.aws_vpc_id
  create_vpn_gateway_attachment = false  # VGW is already attached via vpc_id above

  vpn_connection_static_routes_only         = true
  vpn_connection_static_routes_destinations = [var.civo_subnet_cidr]

  # Route Civo subnet via VGW in the target subnet's route table
  vpc_subnet_route_table_ids   = var.aws_route_table_ids
  vpc_subnet_route_table_count = length(var.aws_route_table_ids)

  local_ipv4_network_cidr  = var.civo_subnet_cidr   # Civo network
  remote_ipv4_network_cidr = var.aws_vpc_cidr        # AWS VPC

  tags = {
    Name        = "vpn-civo-aws-${var.environment}"
    Environment = var.environment
    Managed     = "terraform"
  }
}

# ─── Allow ICMP from Civo subnet into the NAT/test instance ───────────────────
resource "aws_security_group_rule" "allow_icmp_from_civo" {
  type              = "ingress"
  security_group_id = var.aws_security_group_id
  protocol          = "icmp"
  from_port         = -1
  to_port           = -1
  cidr_blocks       = [var.civo_subnet_cidr]
  description       = "Allow ICMP ping from Civo default network"
}
