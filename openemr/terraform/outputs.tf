output "resource_group_name" {
  value = azurerm_resource_group.lab.name
}

output "openemr_public_ip" {
  value = azurerm_public_ip.openemr.ip_address
}

output "openemr_fqdn" {
  value = azurerm_public_ip.openemr.fqdn
}

output "openemr_url" {
  description = "Admin access from admin_source_cidr (self-signed certificate)"
  value       = "https://${azurerm_public_ip.openemr.fqdn}"
}

output "openemr_private_ip" {
  value = local.private_ip
}

output "openemr_private_url" {
  description = "Use this inside AVD sessions (e.g. as remoteapp_arguments); reachable only when peered"
  value       = "https://${local.private_ip}"
}

output "peered_avd_vnet" {
  value = local.avd_vnet_id
}
