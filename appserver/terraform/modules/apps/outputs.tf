output "userdata" {
  description = "cloud-init document for the VM"
  sensitive   = true
  value = templatefile("${path.module}/templates/cloud-init.yml", {
    files = local.app_files
    apps  = local.app_names
  })
  depends_on = [terraform_data.checks]
}

output "app_rules" {
  description = "Inbound ports to open per app; from_avd also allows the peered AVD VNet"
  value = concat(
    [{ name = "mcp-gateway", port = 8443, from_avd = false }],
    local.openemr_enabled ? [{ name = "openemr", port = 443, from_avd = true }] : [],
  )
}

output "openemr_enabled" {
  value = local.openemr_enabled
}

output "le_mcp_enabled" {
  value = local.le_mcp_enabled
}
