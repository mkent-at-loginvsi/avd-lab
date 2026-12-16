resource "random_id" "suffix" {
  byte_length = 3
}

resource "random_password" "db_root" {
  length  = 24
  special = false
}

resource "random_password" "db_user" {
  length  = 24
  special = false
}

locals {
  vnet_address_space    = "10.80.0.0/16"
  subnet_address_prefix = "10.80.1.0/24"
  private_ip            = cidrhost(local.subnet_address_prefix, 4)
  avd_vnet_cidr         = "10.60.0.0/16"
  dns_label             = var.dns_hostname != "" ? var.dns_hostname : "appserver-${random_id.suffix.hex}"
  dns_zone              = "${lower(replace(var.location, " ", ""))}.cloudapp.azure.com"

  # "apps" arrives as a comma-separated string (Semaphore surveys only hold strings).
  enabled_apps = distinct([for a in split(",", var.apps) : lower(trimspace(a)) if trimspace(a) != ""])
}

resource "random_password" "gateway_jwt" {
  length  = 48
  special = false
}

resource "random_password" "gateway_auth" {
  length  = 48
  special = false
}

resource "random_password" "gateway_db" {
  length  = 24
  special = false
}

module "apps" {
  source                   = "./modules/apps"
  apps                     = local.enabled_apps
  openemr_version          = var.openemr_version
  openemr_admin_password   = var.openemr_admin_password
  openemr_db_root_password = random_password.db_root.result
  openemr_db_password      = random_password.db_user.result
  mcp_gateway_version      = var.mcp_gateway_version
  public_url               = "https://${local.dns_label}.${local.dns_zone}:8443"
  gateway_admin_email      = var.gateway_admin_email
  gateway_admin_password   = var.gateway_admin_password
  gateway_jwt_secret       = random_password.gateway_jwt.result
  gateway_auth_secret      = random_password.gateway_auth.result
  gateway_db_password      = random_password.gateway_db.result
  le_base_url              = var.le_base_url
  le_allow_writes          = var.le_allow_writes
  le_verify_tls            = var.le_verify_tls
  le_api_version           = var.le_api_version
  le_mcp_source_ref        = var.le_mcp_source_ref
}

resource "azurerm_resource_group" "lab" {
  name     = "rg-appserver-${random_id.suffix.hex}"
  location = var.location
  tags     = var.labmgr_tags
}

resource "azurerm_virtual_network" "lab" {
  name                = "vnet-appserver-${random_id.suffix.hex}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  address_space       = [local.vnet_address_space]
  tags                = var.labmgr_tags
}

resource "azurerm_subnet" "lab" {
  name                 = "snet-appserver"
  resource_group_name  = azurerm_resource_group.lab.name
  virtual_network_name = azurerm_virtual_network.lab.name
  address_prefixes     = [local.subnet_address_prefix]
}

resource "azurerm_network_security_group" "lab" {
  name                = "nsg-appserver-${random_id.suffix.hex}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = var.labmgr_tags

  security_rule {
    name                       = "AllowSSHFromAdmin"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "22"
    source_address_prefix      = var.admin_source_cidr
    destination_address_prefix = "*"
  }

  # One rule per enabled app from the admin CIDR, plus one from the peered AVD VNet where the app asks for it.
  dynamic "security_rule" {
    for_each = { for i, r in module.apps.app_rules : "${r.name}-admin" => { rule = r, priority = 200 + 10 * i, source = var.admin_source_cidr } }
    content {
      name                       = "Allow-${security_rule.key}"
      priority                   = security_rule.value.priority
      direction                  = "Inbound"
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_range     = security_rule.value.rule.port
      source_address_prefix      = security_rule.value.source
      destination_address_prefix = "*"
    }
  }

  # Azure's default AllowVnetInBound (priority 65000) also covers peered VNets, so the AVD VNet would reach the
  # gateway and SSH without an explicit rule. Deny them here; apps that allow the AVD VNet (rules above, 300+)
  # win because they have a lower priority number.
  security_rule {
    name                       = "Deny-avd-vnet-restricted"
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["22", "8443"]
    source_address_prefix      = local.avd_vnet_cidr
    destination_address_prefix = "*"
  }

  dynamic "security_rule" {
    for_each = { for i, r in module.apps.app_rules : "${r.name}-avd" => { rule = r, priority = 300 + 10 * i, source = local.avd_vnet_cidr } if r.from_avd }
    content {
      name                       = "Allow-${security_rule.key}"
      priority                   = security_rule.value.priority
      direction                  = "Inbound"
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_range     = security_rule.value.rule.port
      source_address_prefix      = security_rule.value.source
      destination_address_prefix = "*"
    }
  }
}

resource "azurerm_subnet_network_security_group_association" "lab" {
  subnet_id                 = azurerm_subnet.lab.id
  network_security_group_id = azurerm_network_security_group.lab.id
}

resource "azurerm_public_ip" "appserver" {
  name                = "pip-appserver-${random_id.suffix.hex}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  allocation_method   = "Static"
  sku                 = "Standard"
  domain_name_label   = local.dns_label
  tags                = var.labmgr_tags
}

resource "azurerm_network_interface" "appserver" {
  name                = "nic-appserver-${random_id.suffix.hex}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = var.labmgr_tags

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.lab.id
    private_ip_address_allocation = "Static"
    private_ip_address            = local.private_ip
    public_ip_address_id          = azurerm_public_ip.appserver.id
  }
}

resource "azurerm_linux_virtual_machine" "appserver" {
  name                            = "vm-appserver"
  computer_name                   = local.dns_label
  location                        = azurerm_resource_group.lab.location
  resource_group_name             = azurerm_resource_group.lab.name
  size                            = var.vm_size
  admin_username                  = var.vm_admin_username
  admin_password                  = var.vm_admin_password
  disable_password_authentication = false
  network_interface_ids           = [azurerm_network_interface.appserver.id]
  custom_data                     = base64encode(module.apps.userdata)
  tags                            = var.labmgr_tags

  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts-gen2"
    version   = "latest"
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = 64
  }
}
