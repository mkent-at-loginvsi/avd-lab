output "resource_group_name" {
  value = azurerm_resource_group.lab.name
}

output "appserver_public_ip" {
  value = azurerm_public_ip.appserver.ip_address
}

output "appserver_fqdn" {
  value = azurerm_public_ip.appserver.fqdn
}

output "openemr_url" {
  description = "OpenEMR admin access from admin_source_cidr (self-signed certificate); null unless apps includes openemr"
  value       = module.apps.openemr_enabled ? "https://${azurerm_public_ip.appserver.fqdn}" : null
}

output "appserver_private_ip" {
  value = local.private_ip
}

output "openemr_private_url" {
  description = "Use this inside AVD sessions (e.g. as remoteapp_arguments); reachable only when peered; null unless apps includes openemr"
  value       = module.apps.openemr_enabled ? "https://${local.private_ip}" : null
}

output "peered_avd_vnet" {
  value = local.avd_vnet_id
}

output "mcp_gateway_url" {
  description = "MCP gateway from admin_source_cidr (self-signed certificate); admin UI at /admin, health at /health"
  value       = "https://${azurerm_public_ip.appserver.fqdn}:8443"
}

output "mcp_gateway_private_url" {
  value = "https://${local.private_ip}:8443"
}

output "le_mcp_enabled" {
  value = module.apps.le_mcp_enabled
}
