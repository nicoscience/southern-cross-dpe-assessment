locals {
  warehouses = {
    WH_LOAD      = "Ingestion (loader service)"
    WH_TRANSFORM = "dbt runs and deployments"
    WH_ANALYTICS = "Business users and BI"
  }
}

resource "snowflake_warehouse" "this" {
  for_each            = local.warehouses
  name                = each.key
  comment             = each.value
  warehouse_size      = "XSMALL"
  auto_suspend        = 60
  auto_resume         = true
  initially_suspended = true
}

resource "snowflake_account_role" "pii_reader" {
  name    = "PII_READER"
  comment = "Flag role checked by masking policies. Grant to named people only."
}

module "env" {
  for_each     = toset(var.environments) # ["DEV", "PROD"]
  source       = "./modules/env"
  env          = each.key
  wh_load      = snowflake_warehouse.this["WH_LOAD"].name
  wh_transform = snowflake_warehouse.this["WH_TRANSFORM"].name
  wh_analytics = snowflake_warehouse.this["WH_ANALYTICS"].name
}