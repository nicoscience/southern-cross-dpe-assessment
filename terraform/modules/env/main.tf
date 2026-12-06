locals {
  schemas = {
    RAW          = "Data exactly as received from the provider"
    AUDIT        = "Load log and data-quality results"
    GOVERNANCE   = "Tags and masking policies"
    STAGING      = "dbt views: typed, lightly cleaned"
    ANALYTICS    = "dbt models for business users"
    SCHEMACHANGE = "schemachange change history"
  }
}

resource "snowflake_database" "this" {
  name                        = "AIRLINE_${var.env}"
  comment                     = "Flight and passenger data (${var.env})"
  data_retention_time_in_days = var.env == "PROD" ? 7 : 1
}

resource "snowflake_schema" "this" {
  for_each = local.schemas
  database = snowflake_database.this.name
  name     = each.key
  comment  = each.value
}