USE DATABASE {{ database }};
ALTER TABLE RAW.FLIGHTS ADD COLUMN IF NOT EXISTS AIRCRAFT_TYPE VARCHAR
  COMMENT 'Added for provider field aircraft_type. Requested in PR #<n> for stg_flights.';