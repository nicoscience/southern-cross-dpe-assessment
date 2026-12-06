variable "organization_name" { type = string }
variable "account_name"      { type = string }
variable "private_key_path"  { type = string }
variable "demo_user"         { type = string }   # your Snowflake login name

variable "environments" {
  type    = list(string)
  default = ["DEV", "PROD"]
}

variable "public_keys" {
  type        = map(string)   # DEV_DEPLOYER, DEV_LOADER, PROD_DEPLOYER, PROD_LOADER
  description = "Single-line RSA public keys for service users"
}