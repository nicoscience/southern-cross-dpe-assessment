USE DATABASE {{ database }};

CREATE OR REPLACE PROCEDURE RAW.LOAD_ENTITY(ENTITY VARCHAR, STAGE_PATH VARCHAR)
RETURNS TABLE ()
LANGUAGE SQL
COMMENT = 'Positional COPY of new files for one entity. Fields beyond the header go to _OVERFLOW_*; one AUDIT.LOAD_LOG row per file.'
EXECUTE AS CALLER
AS
$$
DECLARE
  batch_id   VARCHAR       DEFAULT UUID_STRING();
  started_at TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP();
  tbl        VARCHAR;
  cols       VARCHAR;
  n          INTEGER;
  sel        VARCHAR DEFAULT '';
  copy_sql   VARCHAR;
  res        RESULTSET;
BEGIN
  -- guard rails: no dynamic SQL on unexpected input
  IF (ENTITY NOT IN ('FLIGHTS', 'PASSENGERS')) THEN
    res := (SELECT 'Unknown entity: ' || :ENTITY AS error);
    RETURN TABLE(res);
  END IF;
  IF (NOT REGEXP_LIKE(STAGE_PATH, '^@RAW[.]LANDING/[a-z_]+/[A-Za-z0-9_=/-]*$')) THEN
    res := (SELECT 'Invalid stage path: ' || :STAGE_PATH AS error);
    RETURN TABLE(res);
  END IF;
  tbl := 'RAW.' || ENTITY;

  -- provider columns in file order (everything not starting with _)
  SELECT LISTAGG('"' || column_name || '"', ', ') WITHIN GROUP (ORDER BY ordinal_position), COUNT(*)
    INTO :cols, :n
    FROM INFORMATION_SCHEMA.COLUMNS
   WHERE table_schema = 'RAW' AND table_name = :ENTITY AND NOT STARTSWITH(column_name, '_');

  -- $1, $2, ... $n
  FOR i IN 1 TO n DO
    sel := sel || '$' || i || ', ';
  END FOR;

  -- positional load: fields n+1 and n+2 land in _OVERFLOW_* instead of being dropped
  copy_sql := 'COPY INTO ' || tbl || ' (' || cols ||
    ', _OVERFLOW_1, _OVERFLOW_2, _SOURCE_FILE, _SOURCE_ROW_NUMBER, _FILE_CONTENT_KEY, _FILE_LAST_MODIFIED, _LOADED_AT)
    FROM (SELECT ' || sel || '$' || (n + 1) || ', $' || (n + 2) ||
    ', METADATA$FILENAME, METADATA$FILE_ROW_NUMBER, METADATA$FILE_CONTENT_KEY, METADATA$FILE_LAST_MODIFIED, METADATA$START_SCAN_TIME
          FROM ' || STAGE_PATH || ')
    FILE_FORMAT = (FORMAT_NAME = ''RAW.FF_CSV_LOAD'')
    ON_ERROR = ''SKIP_FILE''';
  EXECUTE IMMEDIATE :copy_sql;

  -- COPY_HISTORY is the authoritative per-file outcome, including skipped files
  INSERT INTO AUDIT.LOAD_LOG (batch_id, entity, file_name, status, rows_parsed, rows_loaded, errors_seen, first_error, started_at)
  SELECT :batch_id, :ENTITY, file_name, UPPER(REPLACE(status, ' ', '_')),
         row_parsed, row_count, error_count, first_error_message, :started_at
  FROM TABLE(INFORMATION_SCHEMA.COPY_HISTORY(TABLE_NAME => :tbl, START_TIME => :started_at));

  IF (SQLROWCOUNT = 0) THEN
    INSERT INTO AUDIT.LOAD_LOG (batch_id, entity, status, rows_parsed, rows_loaded, errors_seen, started_at)
    VALUES (:batch_id, :ENTITY, 'NO_NEW_FILES', 0, 0, 0, :started_at);
  END IF;

  res := (SELECT * FROM AUDIT.LOAD_LOG WHERE batch_id = :batch_id);
  RETURN TABLE(res);
END;
$$;