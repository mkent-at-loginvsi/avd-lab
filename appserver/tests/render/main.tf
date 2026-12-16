# Offline render harness: calls the apps module with fake secrets and exposes its outputs.
# No providers are needed, so `terraform apply` works without Azure credentials.
variable "apps" {
  type    = list(string)
  default = []
}

variable "openemr_admin_password" {
  type      = string
  default   = "Lab-Admin-1"
  sensitive = true
}

variable "gateway_admin_password" {
  type      = string
  default   = "Gateway-Admin-1"
  sensitive = true
}

variable "le_allow_writes" {
  type    = string
  default = "1"
}

variable "le_verify_tls" {
  type    = string
  default = "0"
}

module "apps" {
  source                   = "../../terraform/modules/apps"
  apps                     = var.apps
  openemr_version          = "7.0.3"
  openemr_admin_password   = var.openemr_admin_password
  openemr_db_root_password = "rootpw0123456789"
  openemr_db_password      = "userpw0123456789"
  mcp_gateway_version      = "v1.1.3"
  public_url               = "https://gw.example.com:8443"
  gateway_admin_email      = "admin@example.com"
  gateway_admin_password   = var.gateway_admin_password
  gateway_jwt_secret       = "jwtsecret0123456789abcdef0123456789"
  gateway_auth_secret      = "authsecret0123456789abcdef01234567"
  gateway_db_password      = "gwdbpw0123456789"
  le_base_url              = "https://leappliance.example.com"
  le_allow_writes          = var.le_allow_writes
  le_verify_tls            = var.le_verify_tls
  le_api_version           = "v8-preview"
  le_mcp_source_ref        = "main"
}

output "userdata" {
  value     = module.apps.userdata
  sensitive = true
}

output "app_rules" {
  value = module.apps.app_rules
}

output "openemr_enabled" {
  value = module.apps.openemr_enabled
}

output "le_mcp_enabled" {
  value = module.apps.le_mcp_enabled
}
