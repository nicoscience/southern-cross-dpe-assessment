locals {
  service_users = {
    for pair in setproduct(var.environments, ["DEPLOYER", "LOADER"]) :
    "${pair[0]}_${pair[1]}" => { role = "${pair[0]}_${pair[1]}", wh = pair[1] == "LOADER" ? "WH_LOAD" : "WH_TRANSFORM" }
  }
}

resource "snowflake_service_user" "svc" {
  for_each          = local.service_users
  name              = "SVC_${each.key}"
  default_role      = each.value.role
  default_warehouse = each.value.wh
  rsa_public_key    = var.public_keys[each.key] # public keys only; private keys never touch the repo
}

resource "snowflake_grant_account_role" "svc" {
  for_each   = local.service_users
  role_name  = each.value.role
  user_name  = snowflake_service_user.svc[each.key].name
  depends_on = [module.env]
}

# Your own login, so you can switch roles in the demo
resource "snowflake_grant_account_role" "demo_user" {
  for_each   = toset(["DEV_ENGINEER", "DEV_ANALYST", "PROD_ENGINEER", "PII_READER"])
  role_name  = each.key
  user_name  = var.demo_user
  depends_on = [module.env, snowflake_account_role.pii_reader]
}