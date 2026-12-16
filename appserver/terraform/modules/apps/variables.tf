variable "apps" {
  type        = list(string)
  description = "Optional apps to deploy next to the always-on ones. Valid: openemr, le-mcp."
  default     = []

  validation {
    condition     = alltrue([for a in var.apps : contains(["openemr", "le-mcp"], a)])
    error_message = "Unknown app in apps. Valid optional apps: openemr, le-mcp."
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

variable "le_base_url" {
  type        = string
  description = "Login Enterprise appliance URL that le-mcp talks to"
  default     = "https://leappliance.eastus.cloudapp.azure.com"
}

variable "le_allow_writes" {
  type        = string
  description = "1 lets le-mcp make POST/PUT/PATCH/DELETE calls to Login Enterprise, 0 keeps it read-only"
  default     = "1"

  validation {
    condition     = contains(["0", "1"], var.le_allow_writes)
    error_message = "le_allow_writes must be \"0\" or \"1\"."
  }
}

variable "le_verify_tls" {
  type        = string
  description = "1 verifies the appliance's TLS certificate, 0 accepts a self-signed one"
  default     = "0"

  validation {
    condition     = contains(["0", "1"], var.le_verify_tls)
    error_message = "le_verify_tls must be \"0\" or \"1\"."
  }
}

variable "le_api_version" {
  type    = string
  default = "v8-preview"
}

variable "le_mcp_source_ref" {
  type        = string
  description = "Git ref of the avd-lab repo that le-mcp is built from"
  default     = "main"
}
