locals {
  roles = {
    DEPLOYER    = "CI identity: runs schemachange and dbt"
    LOADER      = "Ingestion service: writes RAW and AUDIT"
    TRANSFORMER = "dbt: reads RAW, builds STAGING and ANALYTICS"
    ENGINEER    = "Analytics Engineers: read all layers, PII masked"
    ANALYST     = "Business users: ANALYTICS only, PII masked"
  }
  role_parents = { ANALYST = "ENGINEER", TRANSFORMER = "DEPLOYER" }
}

resource "snowflake_account_role" "this" {
  for_each = local.roles
  name     = "${var.env}_${each.key}"
  comment  = each.value
}

resource "snowflake_grant_account_role" "hierarchy" {
  for_each         = local.role_parents
  role_name        = snowflake_account_role.this[each.key].name
  parent_role_name = snowflake_account_role.this[each.value].name
}

# Top of each branch rolls up to SYSADMIN so admins can manage everything
resource "snowflake_grant_account_role" "to_sysadmin" {
  for_each         = toset(["DEPLOYER", "LOADER", "ENGINEER"])
  role_name        = snowflake_account_role.this[each.key].name
  parent_role_name = "SYSADMIN"
}