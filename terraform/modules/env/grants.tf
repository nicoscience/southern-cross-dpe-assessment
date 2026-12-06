locals {
  schema_grants = {
    "DEPLOYER|RAW"          = ["USAGE", "CREATE TABLE", "CREATE STAGE", "CREATE FILE FORMAT", "CREATE PROCEDURE"]
    "DEPLOYER|AUDIT"        = ["USAGE", "CREATE TABLE", "CREATE VIEW"]
    "DEPLOYER|GOVERNANCE"   = ["USAGE", "CREATE TAG", "CREATE MASKING POLICY"]
    "DEPLOYER|SCHEMACHANGE" = ["USAGE", "CREATE TABLE"]
    "LOADER|RAW"            = ["USAGE"]
    "LOADER|AUDIT"          = ["USAGE"]
    "TRANSFORMER|RAW"       = ["USAGE"]
    "TRANSFORMER|STAGING"   = ["USAGE", "CREATE VIEW", "CREATE TABLE"]
    "TRANSFORMER|ANALYTICS" = ["USAGE", "CREATE VIEW", "CREATE TABLE"]
    "ENGINEER|RAW"          = ["USAGE"]
    "ENGINEER|STAGING"      = ["USAGE"]
    "ENGINEER|AUDIT"        = ["USAGE"]
    "ANALYST|ANALYTICS"     = ["USAGE"]
  }
  object_grants = {
    "LOADER|RAW|TABLES"        = ["SELECT", "INSERT"]
    "LOADER|AUDIT|TABLES"      = ["SELECT", "INSERT"]
    "LOADER|RAW|STAGES"        = ["READ", "WRITE"]
    "LOADER|RAW|FILE FORMATS"  = ["USAGE"]
    "LOADER|RAW|PROCEDURES"    = ["USAGE"]
    "TRANSFORMER|RAW|TABLES"   = ["SELECT"]
    "ENGINEER|RAW|TABLES"      = ["SELECT"]
    "ENGINEER|STAGING|VIEWS"   = ["SELECT"]
    "ENGINEER|AUDIT|TABLES"    = ["SELECT"]
    "ANALYST|ANALYTICS|VIEWS"  = ["SELECT"]
    "ANALYST|ANALYTICS|TABLES" = ["SELECT"]
  }
  warehouse_grants = {
    DEPLOYER = var.wh_transform, LOADER = var.wh_load, TRANSFORMER = var.wh_transform,
    ENGINEER = var.wh_transform, ANALYST = var.wh_analytics
  }
}

resource "snowflake_grant_privileges_to_account_role" "db_usage" {
  for_each          = snowflake_account_role.this
  account_role_name = each.value.name
  privileges        = ["USAGE"]
  on_account_object {
    object_type = "DATABASE"
    object_name = snowflake_database.this.name
  }
}

resource "snowflake_grant_privileges_to_account_role" "wh_usage" {
  for_each          = local.warehouse_grants
  account_role_name = snowflake_account_role.this[each.key].name
  privileges        = ["USAGE"]
  on_account_object {
    object_type = "WAREHOUSE"
    object_name = each.value
  }
}

resource "snowflake_grant_privileges_to_account_role" "schema" {
  for_each          = local.schema_grants
  account_role_name = snowflake_account_role.this[split("|", each.key)[0]].name
  privileges        = each.value
  on_schema {
    schema_name = snowflake_schema.this[split("|", each.key)[1]].fully_qualified_name
  }
}

resource "snowflake_grant_privileges_to_account_role" "objects_all" {
  for_each          = local.object_grants
  account_role_name = snowflake_account_role.this[split("|", each.key)[0]].name
  privileges        = each.value
  on_schema_object {
    all {
      object_type_plural = split("|", each.key)[2]
      in_schema          = snowflake_schema.this[split("|", each.key)[1]].fully_qualified_name
    }
  }
}

resource "snowflake_grant_privileges_to_account_role" "objects_future" {
  for_each          = local.object_grants
  account_role_name = snowflake_account_role.this[split("|", each.key)[0]].name
  privileges        = each.value
  on_schema_object {
    future {
      object_type_plural = split("|", each.key)[2]
      in_schema          = snowflake_schema.this[split("|", each.key)[1]].fully_qualified_name
    }
  }
}

# Tag-based masking needs APPLY MASKING POLICY; DEV deployer also clones DEV for PR checks
resource "snowflake_grant_privileges_to_account_role" "deployer_account" {
  account_role_name = snowflake_account_role.this["DEPLOYER"].name
  privileges        = var.env == "DEV" ? ["APPLY MASKING POLICY", "CREATE DATABASE"] : ["APPLY MASKING POLICY"]
  on_account        = true
}