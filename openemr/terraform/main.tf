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
  dns_label             = var.dns_hostname != "" ? var.dns_hostname : "openemr-${random_id.suffix.hex}"
  dns_zone              = "${lower(replace(var.location, " ", ""))}.cloudapp.azure.com"

  # Written to /opt/openemr/*.env by cloud-init as base64, so any character in the password
  # (the env-file format takes everything after the first '=') survives intact.
  openemr_env = join("\n", [
    "MYSQL_HOST=openemr-db",
    "MYSQL_ROOT_PASS=${random_password.db_root.result}",
    "MYSQL_USER=openemr",
    "MYSQL_PASS=${random_password.db_user.result}",
    "OE_USER=admin",
    "OE_PASS=${var.openemr_admin_password}",
    "",
  ])
  db_env = join("\n", [
    "MARIADB_ROOT_PASSWORD=${random_password.db_root.result}",
    "",
  ])

  userdata = templatefile("${path.module}/templates/cloud-init.yml", {
    openemr_env_b64 = base64encode(local.openemr_env)
    db_env_b64      = base64encode(local.db_env)
    openemr_version = var.openemr_version
  })
}

resource "azurerm_resource_group" "lab" {
  name     = "rg-openemr-${random_id.suffix.hex}"
  location = var.location
  tags     = var.labmgr_tags
}

resource "azurerm_virtual_network" "lab" {
  name                = "vnet-openemr-${random_id.suffix.hex}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  address_space       = [local.vnet_address_space]
  tags                = var.labmgr_tags
}

resource "azurerm_subnet" "lab" {
  name                 = "snet-openemr"
  resource_group_name  = azurerm_resource_group.lab.name
  virtual_network_name = azurerm_virtual_network.lab.name
  address_prefixes     = [local.subnet_address_prefix]
}

resource "azurerm_network_security_group" "lab" {
  name                = "nsg-openemr-${random_id.suffix.hex}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = var.labmgr_tags

  security_rule {
    name                       = "AllowHTTPSFromAdmin"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = var.admin_source_cidr
    destination_address_prefix = "*"
  }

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

  # Session hosts in the peered AVD VNet.
  security_rule {
    name                       = "AllowHTTPSFromAvdVnet"
    priority                   = 120
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = local.avd_vnet_cidr
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "lab" {
  subnet_id                 = azurerm_subnet.lab.id
  network_security_group_id = azurerm_network_security_group.lab.id
}

resource "azurerm_public_ip" "openemr" {
  name                = "pip-openemr-${random_id.suffix.hex}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  allocation_method   = "Static"
  sku                 = "Standard"
  domain_name_label   = local.dns_label
  tags                = var.labmgr_tags
}

resource "azurerm_network_interface" "openemr" {
  name                = "nic-openemr-${random_id.suffix.hex}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = var.labmgr_tags

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.lab.id
    private_ip_address_allocation = "Static"
    private_ip_address            = local.private_ip
    public_ip_address_id          = azurerm_public_ip.openemr.id
  }
}

resource "azurerm_linux_virtual_machine" "openemr" {
  name                            = "vm-openemr"
  computer_name                   = local.dns_label
  location                        = azurerm_resource_group.lab.location
  resource_group_name             = azurerm_resource_group.lab.name
  size                            = var.vm_size
  admin_username                  = var.vm_admin_username
  admin_password                  = var.vm_admin_password
  disable_password_authentication = false
  network_interface_ids           = [azurerm_network_interface.openemr.id]
  custom_data                     = base64encode(local.userdata)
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
