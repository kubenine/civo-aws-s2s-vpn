output "vpn_connection_id" {
  description = "VPN Connection ID"
  value       = module.vpn_gateway.vpn_connection_id
}

output "tunnel1_address" {
  description = "AWS public IP for tunnel 1"
  value       = module.vpn_gateway.vpn_connection_tunnel1_address
}

output "tunnel2_address" {
  description = "AWS public IP for tunnel 2"
  value       = module.vpn_gateway.vpn_connection_tunnel2_address
}

output "tunnel1_cgw_inside_address" {
  description = "Tunnel 1 CGW inside IP"
  value       = module.vpn_gateway.vpn_connection_tunnel1_cgw_inside_address
}

output "tunnel1_vgw_inside_address" {
  description = "Tunnel 1 VGW inside IP"
  value       = module.vpn_gateway.vpn_connection_tunnel1_vgw_inside_address
}

output "tunnel2_cgw_inside_address" {
  description = "Tunnel 2 CGW inside IP"
  value       = module.vpn_gateway.vpn_connection_tunnel2_cgw_inside_address
}

output "tunnel2_vgw_inside_address" {
  description = "Tunnel 2 VGW inside IP"
  value       = module.vpn_gateway.vpn_connection_tunnel2_vgw_inside_address
}

output "tunnel1_preshared_key" {
  description = "Tunnel 1 pre-shared key"
  value       = module.vpn_gateway.tunnel1_preshared_key
  sensitive   = true
}

output "tunnel2_preshared_key" {
  description = "Tunnel 2 pre-shared key"
  value       = module.vpn_gateway.tunnel2_preshared_key
  sensitive   = true
}
