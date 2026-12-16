# Finds the AVD lab's VNet (name vnet-avdlab-*, tagged managed_by=semaphore) unless avd_vnet_id is set.
data "azurerm_resources" "vnets" {
  count         = var.peer_to_avd && var.avd_vnet_id == "" ? 1 : 0
  type          = "Microsoft.Network/virtualNetworks"
  required_tags = { managed_by = "semaphore" }
}

locals {
  discovered_avd_vnets = var.peer_to_avd && var.avd_vnet_id == "" ? [
    for r in data.azurerm_resources.vnets[0].resources : r.id if startswith(r.name, "vnet-avdlab-")
  ] : []
  avd_vnet_id = !var.peer_to_avd ? "" : (var.avd_vnet_id != "" ? var.avd_vnet_id : try(local.discovered_avd_vnets[0], ""))
  peer        = local.avd_vnet_id != ""

  # /subscriptions/<sub>/resourceGroups/<rg>/providers/Microsoft.Network/virtualNetworks/<name>
  avd_rg   = try(split("/", local.avd_vnet_id)[4], "")
  avd_name = try(split("/", local.avd_vnet_id)[8], "")
}

# Clear failure instead of a silent no-peering lab. Not evaluated on destroy, so tearing the app server
# down still works after the AVD lab is gone.
resource "terraform_data" "require_avd" {
  count = var.peer_to_avd ? 1 : 0

  lifecycle {
    precondition {
      condition     = local.peer
      error_message = "No AVD VNet found (a vnet-avdlab-* tagged managed_by=semaphore). Deploy the AVD lab first, pass avd_vnet_id, or set peer_to_avd=false."
    }
    precondition {
      condition     = length(local.discovered_avd_vnets) <= 1
      error_message = "More than one AVD VNet found; pass avd_vnet_id to choose which to peer with."
    }
  }
}

resource "azurerm_virtual_network_peering" "appserver_to_avd" {
  count                     = local.peer ? 1 : 0
  name                      = "appserver-to-avd"
  resource_group_name       = azurerm_resource_group.lab.name
  virtual_network_name      = azurerm_virtual_network.lab.name
  remote_virtual_network_id = local.avd_vnet_id
  allow_forwarded_traffic   = true
}

# The reverse direction lives in the AVD lab's resource group; destroy removes it.
resource "azurerm_virtual_network_peering" "avd_to_appserver" {
  count                     = local.peer ? 1 : 0
  name                      = "avd-to-${azurerm_virtual_network.lab.name}"
  resource_group_name       = local.avd_rg
  virtual_network_name      = local.avd_name
  remote_virtual_network_id = azurerm_virtual_network.lab.id
  allow_forwarded_traffic   = true
}
