-- One-off bootstrap. Run once as ACCOUNTADMIN in a Snowsight worksheet.
-- The only manual step in the solution: everything else is Terraform, schemachange or dbt.
-- Before running: replace <TF_PUBLIC_KEY> with the single-line public key from tf_key.pub
-- (no BEGIN/END lines). See README "Review or reproduce".

USE ROLE ACCOUNTADMIN;

-- Role Terraform runs as. Prototype shortcut: inherits SYSADMIN + SECURITYADMIN.
-- Production: two provider aliases, one per admin role, and Terraform run only from CI.
CREATE ROLE IF NOT EXISTS TF_DEPLOY;
GRANT ROLE SYSADMIN      TO ROLE TF_DEPLOY;
GRANT ROLE SECURITYADMIN TO ROLE TF_DEPLOY;
GRANT APPLY MASKING POLICY ON ACCOUNT TO ROLE TF_DEPLOY WITH GRANT OPTION;


CREATE USER IF NOT EXISTS SVC_TERRAFORM
  TYPE = SERVICE
  DEFAULT_ROLE = TF_DEPLOY
  RSA_PUBLIC_KEY = '<TF_PUBLIC_KEY>'
  COMMENT = 'Terraform service user. Key-pair auth only.';
GRANT ROLE TF_DEPLOY TO USER SVC_TERRAFORM;

-- Cost guardrail for the trial (needs ACCOUNTADMIN, so it lives here, not in Terraform)
CREATE RESOURCE MONITOR IF NOT EXISTS RM_ACCOUNT
  WITH CREDIT_QUOTA = 50 FREQUENCY = MONTHLY START_TIMESTAMP = IMMEDIATELY
  TRIGGERS ON 80 PERCENT DO NOTIFY ON 100 PERCENT DO SUSPEND;
ALTER ACCOUNT SET RESOURCE_MONITOR = RM_ACCOUNT;

-- Verify
DESC USER SVC_TERRAFORM;   -- RSA_PUBLIC_KEY_FP should show SHA256:...
SHOW GRANTS TO ROLE TF_DEPLOY;