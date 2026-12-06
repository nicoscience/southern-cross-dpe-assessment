USE DATABASE {{ database }};
ALTER TABLE RAW.FLIGHTS ADD COLUMN IF NOT EXISTS TERMINAL VARCHAR
  COMMENT 'Added for provider field terminal. Requested in PR #<n> for stg_flights.';