variable "location" {
  type        = string
  description = "Azure region; must match the AVD lab's region unless you accept cross-region peering"
  default     = "eastus"
}

variable "dns_hostname" {
  type        = string
  description = "VM hostname and public DNS label: <dns_hostname>.<location>.cloudapp.azure.com. Must be unique in the region across all of Azure; empty generates appserver-<suffix>."
  default     = ""

  validation {
    condition     = var.dns_hostname == "" || can(regex("^[a-z][a-z0-9-]{0,61}[a-z0-9]$", var.dns_hostname))
    error_message = "dns_hostname must be 2-63 characters: lowercase letters, digits and hyphens, starting with a letter and not ending with a hyphen."
  }
}

variable "vm_admin_username" {
  type        = string
  description = "Azure VM admin account (SSH)"
  default     = "azureadministrator"
}

variable "vm_admin_password" {
  type        = string
  description = "Password for vm_admin_username"
  sensitive   = true
}

variable "apps" {
  type        = string
  description = "Optional apps to deploy, comma-separated (valid: openemr, le-mcp). Empty = none. The MCP gateway is always deployed."
  default     = ""
}

variable "openemr_admin_password" {
  type        = string
  description = "Password for the OpenEMR 'admin' application user (lab use only, no PHI). Required when apps includes openemr."
  sensitive   = true
  default     = ""
}

variable "openemr_version" {
  type        = string
  description = "Tag of the openemr/openemr Docker image"
  default     = "7.0.3"
}

variable "admin_source_cidr" {
  type        = string
  description = "CIDR allowed to reach HTTPS (443) and SSH (22) from outside, e.g. your workstation's public IP/32"
}

variable "vm_size" {
  type        = string
  description = "VM size (needs Gen 2 support)"
  default     = "Standard_D4as_v4"
}

variable "peer_to_avd" {
  type        = bool
  description = "Peer this VNet with the AVD lab's VNet so session hosts can reach the apps privately. Deploy fails if true and no AVD VNet exists."
  default     = true
}

variable "avd_vnet_id" {
  type        = string
  description = "Resource ID of the AVD VNet to peer with. Empty discovers it (VNet named vnet-avdlab-* tagged managed_by=semaphore)."
  default     = ""
}

variable "labmgr_tags" {
  type        = map(string)
  description = "Tags applied to every taggable resource (must include managed_by=semaphore so park/unpark finds the lab)"
  default     = {}
}

variable "mcp_gateway_version" {
  type        = string
  description = "Tag of the ghcr.io/ibm/mcp-context-forge image (the MCP gateway is always deployed)"
  default     = "v1.1.3"
}

variable "gateway_admin_email" {
  type        = string
  description = "Email of the gateway's platform admin (login for /admin)"
  default     = "admin@example.com"
}

variable "gateway_admin_password" {
  type        = string
  description = "Password of the gateway's platform admin (also the default user password); at least 8 characters"
  sensitive   = true
}

variable "le_base_url" {
  type        = string
  description = "Login Enterprise appliance URL that le-mcp talks to"
  default     = "https://leappliance.eastus.cloudapp.azure.com"
}

variable "le_allow_writes" {
  type        = string
  description = "1 lets le-mcp change things in Login Enterprise, 0 keeps it read-only"
  default     = "1"
}

variable "le_verify_tls" {
  type        = string
  description = "1 verifies the appliance's TLS certificate, 0 accepts a self-signed one"
  default     = "0"
}

variable "le_api_version" {
  type    = string
  default = "v8-preview"
}

variable "le_mcp_source_ref" {
  type        = string
  description = "Git ref of the public avd-lab repo that le-mcp is built from on the VM"
  default     = "main"
}
