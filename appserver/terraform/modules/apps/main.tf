locals {
  openemr_enabled = contains(var.apps, "openemr")
  le_mcp_enabled  = contains(var.apps, "le-mcp")

  # Compose interpolates $ in env files, so every value has $ doubled. The file is otherwise
  # written as KEY=value lines; the rest of the value is taken literally.
  esc = { for k, v in {
    MYSQL_HOST            = "openemr-db"
    MYSQL_ROOT_PASS       = var.openemr_db_root_password
    MYSQL_USER            = "openemr"
    MYSQL_PASS            = var.openemr_db_password
    OE_USER               = "admin"
    OE_PASS               = var.openemr_admin_password
    MARIADB_ROOT_PASSWORD = var.openemr_db_root_password
  } : k => replace(v, "$", "$$") }

  gw_esc = { for k, v in {
    PLATFORM_ADMIN_EMAIL    = var.gateway_admin_email
    PLATFORM_ADMIN_PASSWORD = var.gateway_admin_password
    DEFAULT_USER_PASSWORD   = var.gateway_admin_password
    JWT_SECRET_KEY          = var.gateway_jwt_secret
    AUTH_ENCRYPTION_SECRET  = var.gateway_auth_secret
    DATABASE_URL            = "postgresql+psycopg://postgres:${var.gateway_db_password}@postgres:5432/mcp"
    REDIS_URL               = "redis://redis:6379/0"
    CACHE_TYPE              = "redis"
    APP_DOMAIN              = var.public_url
    HOST                    = "0.0.0.0"
    # le-mcp lives on appnet; allow the gateway to call exactly that subnet (private networks stay blocked otherwise)
    SSRF_ALLOWED_NETWORKS = "[\"172.30.0.0/24\"]"
    # nginx (same compose network) terminates TLS; without this the gateway ignores X-Forwarded-Proto and redirects to http://
    FORWARDED_ALLOW_IPS          = "172.29.0.0/24"
    PORT                         = "4444"
    MCPGATEWAY_UI_ENABLED        = "true"
    MCPGATEWAY_ADMIN_API_ENABLED = "true"
    AUTH_REQUIRED                = "true"
    API_ALLOW_BASIC_AUTH         = "false"
    SECURE_COOKIES               = "true"
    LOG_LEVEL                    = "INFO"
    GUNICORN_WORKERS             = "2"
    # Lab convenience: no forced password change at first login.
    PASSWORD_CHANGE_ENFORCEMENT_ENABLED = "false"
  } : k => replace(v, "$", "$$") }

  le_esc = { for k, v in {
    LE_BASE_URL     = var.le_base_url
    LE_ALLOW_WRITES = var.le_allow_writes
    LE_VERIFY_TLS   = var.le_verify_tls
    LE_API_VERSION  = var.le_api_version
    LE_TRANSPORT    = "streamable-http"
    LE_PORT         = "8000"
  } : k => replace(v, "$", "$$") }

  le_env = join("\n", [for k in sort(keys(local.le_esc)) : "${k}=${local.le_esc[k]}"])

  gw_env    = join("\n", [for k in sort(keys(local.gw_esc)) : "${k}=${local.gw_esc[k]}"])
  gw_db_env = "POSTGRES_PASSWORD=${var.gateway_db_password}\nPOSTGRES_DB=mcp\n"
  gw_host   = regex("^https://([^:/]+)", var.public_url)[0]

  gateway_files = [
    {
      path = "/opt/appserver/apps/mcp-gateway/compose.yml"
      perm = "0644"
      b64  = base64encode(templatefile("${path.module}/templates/mcp-gateway.compose.yml", { mcp_gateway_version = var.mcp_gateway_version }))
    },
    { path = "/opt/appserver/apps/mcp-gateway/app.env", perm = "0600", b64 = base64encode("${local.gw_env}\n") },
    { path = "/opt/appserver/apps/mcp-gateway/db.env", perm = "0600", b64 = base64encode(local.gw_db_env) },
    { path = "/opt/appserver/apps/mcp-gateway/nginx.conf", perm = "0644", b64 = base64encode(file("${path.module}/templates/mcp-gateway.nginx.conf")) },
    {
      path = "/opt/appserver/apps/mcp-gateway/pre-start.sh"
      perm = "0700"
      b64  = base64encode(templatefile("${path.module}/templates/mcp-gateway.pre-start.sh", { host = local.gw_host }))
    },
  ]

  openemr_env = join("\n", [for k in sort(keys(local.esc)) : "${k}=${local.esc[k]}"])

  app_files = concat(
    local.gateway_files,
    local.openemr_enabled ? [
      {
        path = "/opt/appserver/apps/openemr/compose.yml"
        perm = "0644"
        b64  = base64encode(templatefile("${path.module}/templates/openemr.compose.yml", { openemr_version = var.openemr_version }))
      },
      {
        path = "/opt/appserver/apps/openemr/app.env"
        perm = "0600"
        b64  = base64encode("${local.openemr_env}\n")
      },
    ] : [],
    local.le_mcp_enabled ? [
      {
        path = "/opt/appserver/apps/le-mcp/compose.yml"
        perm = "0644"
        b64  = base64encode(templatefile("${path.module}/templates/le-mcp.compose.yml", { le_mcp_source_ref = var.le_mcp_source_ref }))
      },
      {
        path = "/opt/appserver/apps/le-mcp/app.env"
        perm = "0600"
        b64  = base64encode("${local.le_env}\n")
      },
    ] : [],
  )

  # le-mcp before openemr: registration waits for it, and openemr's first start is slow.
  app_names = concat(["mcp-gateway"], local.le_mcp_enabled ? ["le-mcp"] : [], local.openemr_enabled ? ["openemr"] : [])
}

# Plan-time checks that need more than one variable (variable validation cannot cross-reference on Terraform 1.5).
resource "terraform_data" "checks" {
  lifecycle {
    precondition {
      condition     = !local.openemr_enabled || (length(var.openemr_admin_password) >= 8 && !can(regex("[\\r\\n]", var.openemr_admin_password)) && !can(regex("^[\"'\\s]", var.openemr_admin_password)) && !can(regex("(\\s#|\\s$)", var.openemr_admin_password)))
      error_message = "openemr_admin_password must be at least 8 characters, a single line, must not start with a quote or whitespace, contain ' #' or end in whitespace when openemr is enabled."
    }
    precondition {
      condition     = length(var.gateway_admin_password) >= 12 && !can(regex("[\\r\\n]", var.gateway_admin_password)) && !can(regex("^[\"'\\s]", var.gateway_admin_password)) && !can(regex("(\\s#|\\s$)", var.gateway_admin_password))
      error_message = "gateway_admin_password must be at least 12 characters (Context Forge refuses shorter admin passwords), a single line, must not start with a quote or whitespace, contain ' #' or end in whitespace."
    }
    precondition {
      condition     = can(regex("^[A-Za-z0-9]+$", var.gateway_db_password))
      error_message = "gateway_db_password must be alphanumeric (it is embedded in DATABASE_URL)."
    }
  }
}
