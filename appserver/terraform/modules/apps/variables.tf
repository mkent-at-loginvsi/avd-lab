variable "apps" {
  type        = list(string)
  description = "Optional apps to deploy next to the always-on ones. Valid: openemr."
  default     = []

  validation {
    condition     = alltrue([for a in var.apps : contains(["openemr"], a)])
    error_message = "Unknown app in apps. Valid optional apps: openemr."
  }
}

variable "openemr_version" {
  type        = string
  description = "Tag of the openemr/openemr Docker image"
}

variable "openemr_admin_password" {
  type        = string
  description = "Password for the OpenEMR 'admin' application user (only used when openemr is enabled)"
  sensitive   = true
  default     = ""
}

variable "openemr_db_root_password" {
  type      = string
  sensitive = true
}

variable "openemr_db_password" {
  type      = string
  sensitive = true
}

variable "mcp_gateway_version" {
  type        = string
  description = "Tag of the ghcr.io/ibm/mcp-context-forge image"
}

variable "public_url" {
  type        = string
  description = "Public HTTPS URL of the gateway, e.g. https://<fqdn>:8443; becomes APP_DOMAIN and the certificate name"
}

variable "gateway_admin_email" {
  type = string
}

variable "gateway_admin_password" {
  type      = string
  sensitive = true
}

variable "gateway_jwt_secret" {
  type      = string
  sensitive = true
}

variable "gateway_auth_secret" {
  type      = string
  sensitive = true
}

variable "gateway_db_password" {
  type        = string
  sensitive   = true
  description = "Postgres password; must be URL-safe (it is embedded in DATABASE_URL)"
}
