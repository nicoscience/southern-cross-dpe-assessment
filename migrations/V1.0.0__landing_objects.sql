USE DATABASE {{ database }};

-- Header-aware format: used by INFER_SCHEMA and COPY ... MATCH_BY_COLUMN_NAME
CREATE FILE FORMAT IF NOT EXISTS RAW.FF_CSV_HEADER
  TYPE = CSV
  PARSE_HEADER = TRUE
  FIELD_OPTIONALLY_ENCLOSED_BY = '"'
  TRIM_SPACE = TRUE
  EMPTY_FIELD_AS_NULL = TRUE
  NULL_IF = ('', 'NULL', 'null')
  ENCODING = 'UTF8'
  ERROR_ON_COLUMN_COUNT_MISMATCH = FALSE;  -- needed because RAW tables carry extra metadata columns

-- Positional format for eyeballing files
CREATE FILE FORMAT IF NOT EXISTS RAW.FF_CSV_PEEK
  TYPE = CSV SKIP_HEADER = 0 FIELD_OPTIONALLY_ENCLOSED_BY = '"';

CREATE STAGE IF NOT EXISTS RAW.LANDING
  DIRECTORY  = (ENABLE = TRUE)
  ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')
  COMMENT    = 'Landing zone. Production: external stage on cloud storage written by the API extractor.';

CREATE TABLE IF NOT EXISTS AUDIT.LOAD_LOG (
  batch_id        VARCHAR       NOT NULL,
  entity          VARCHAR       NOT NULL,   -- FLIGHTS | PASSENGERS
  file_name       VARCHAR,
  status          VARCHAR,                  -- LOADED | PARTIALLY_LOADED | LOAD_FAILED | NO_NEW_FILES
  rows_parsed     NUMBER,
  rows_loaded     NUMBER,
  errors_seen     NUMBER,
  first_error     VARCHAR,
  started_at      TIMESTAMP_LTZ,
  finished_at     TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),
  run_by          VARCHAR       DEFAULT CURRENT_USER()
);

CREATE TABLE IF NOT EXISTS AUDIT.DQ_RESULTS (
  batch_id     VARCHAR NOT NULL,
  entity       VARCHAR NOT NULL,
  check_name   VARCHAR NOT NULL,
  severity     VARCHAR NOT NULL,   -- ERROR blocks promotion, WARN is reported
  failed_rows  NUMBER  NOT NULL,
  passed       BOOLEAN NOT NULL,
  checked_at   TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);