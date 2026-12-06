# Production design: from CSV prototype to the provider's REST API
 
## Summary
 
- **Pull, land, then load.** An orchestrated extractor calls the provider's API and writes each response page, unchanged, as immutable JSON to cloud storage. Snowflake loads from there. The raw files are the system of record, so any batch can be replayed without calling the API again.
- **The same load contract as the prototype.** Every file still gets a row in `AUDIT.LOAD_LOG`, lineage columns, data-quality checks in `AUDIT.DQ_RESULTS` and a dbt build. The source moves from the internal stage `RAW.LANDING` to an external stage, and RAW gets a VARIANT column per entity.
- **Nothing reaches users until it passes.** A batch is published only after its data-quality ERRORs are zero. STAGING reads published batches only, so a bad delivery waits in RAW and never reaches users.
- **Controls:**
  - **Security:** separate Snowflake accounts per environment, credentials that are never stored in CI, network policies, tag-based masking (already built) and a retention policy for passenger data.
  - **Deployment:** everything deployed by CI from Git.
  - **Monitoring:** alerts for failure, freshness, volume, data quality, PII access and cost.
 
---
 
## 1. Target architecture
 
```mermaid
flowchart LR
  API[Provider REST API] -->|OAuth, paged, incremental| EX[Extractor<br/>orchestrated job]
  SM[(Secrets manager)] -.-> EX
  EX -->|page JSON + manifest| OBJ[(Object storage<br/>immutable, versioned)]
  OBJ -->|storage integration| STG[Snowflake external stage]
  STG -->|event or schedule| T[Task: CALL RAW.LOAD_ENTITY]
  T --> RAW[(RAW.*_JSON<br/>VARIANT + lineage)]
  T --> LOG[(AUDIT.LOAD_LOG)]
  RAW --> DQ[DQ checks → AUDIT.DQ_RESULTS]
  DQ -->|0 ERRORs| PUB[(AUDIT.BATCH_STATUS<br/>published)]
  PUB --> DBT[dbt build: STAGING → ANALYTICS]
  DBT --> USERS[Analytics Engineers<br/>business users, masked]
  DQ -->|ERRORs| AL[Alert + runbook]
  T -->|failure| AL
```
 
| Layer | Prototype | Production |
|---|---|---|
| Source | CSV files, `snow stage copy` | Provider REST API via the extractor |
| Landing | Internal stage `RAW.LANDING` | External stage on object storage, through a storage integration |
| RAW | VARCHAR columns, load by position | `PAYLOAD VARIANT` plus the same lineage columns; no column order to break |
| Load | `CALL RAW.LOAD_ENTITY(...)` by hand | The same procedure, called by a task when new files arrive |
| Quality gate | Checks recorded | Checks recorded **and** gate publication |
| Transform | dbt views in STAGING | dbt in STAGING and ANALYTICS, run after publication |
| Deploy | GitHub Actions, one account | GitHub Actions, one account per environment |
 
### Why not call the API from inside Snowflake?
 
Snowflake can call an API directly: a Python procedure with an external access integration. That is simpler for a small, low-volume feed, and I would consider it if the provider's volume stays small. I still prefer an external extractor that writes files, for three reasons:
 
1. **Replay:** the raw response is kept. Reloading or backfilling does not depend on the API still returning the same data.
2. **Separation:** API credentials, rate limits and retries live outside the warehouse. A provider outage does not hold warehouse compute.
3. **Evidence:** when the provider disputes a value, the exact payload they sent is in storage, with its fetch time and request parameters.
 
---
 
## 2. Extraction
 
### Contract with the API
 
The extractor needs answers to the questions in [section 8](#8-questions-for-the-provider). It assumes:
 
- OAuth2 client credentials.
- Cursor or page pagination.
- An `updated_since` filter.
- `last_updated` on every record.
 
### Behaviour
 
| Concern | Control |
|---|---|
| Incremental pulls | A watermark per entity, saved only after the batch's manifest is written. Each pull asks for `updated_since = watermark - overlap` (for example 15 minutes) so late commits on the provider side are not missed. The overlap duplicates are removed in STAGING by `flight_id` + `last_updated`, as the prototype already does. |
| Idempotency | A deterministic `batch_id = entity + window_start + window_end`. Re-running a window writes to the same path and the load metadata skips files already loaded. |
| Completeness | Pages are written first and `manifest.json` last, with the page count, record counts and checksums. Snowflake loads a batch only when its manifest exists and the counts match. |
| Rate limits and failures | Retries with exponential backoff and jitter on 429 and 5xx, honouring `Retry-After`. 4xx errors fail fast. A circuit breaker stops after N consecutive failures and alerts. |
| Large backfills | Partitioned by date window, run in parallel within the provider's rate limit, using the same code path as incremental pulls. |
| Deletes | Depends on the API (section 8). Either tombstone records or a periodic full snapshot, reconciled in dbt. |
 
### Pseudocode
 
```python
def extract(entity: str, window_end: datetime) -> None:
    wm = watermark.get(entity)                      # last committed window_end
    window_start = wm - OVERLAP
    batch_id = f"{entity}-{window_start:%Y%m%dT%H%M}-{window_end:%Y%m%dT%H%M}"
    prefix = f"provider=acme/entity={entity}/date={window_end:%Y-%m-%d}/batch_id={batch_id}/"
 
    token = oauth.client_credentials(secrets.get("provider/api"))
    pages, records, cursor, n = [], 0, None, 0
    while True:
        resp = http.get(f"/{entity}", params={"updated_since": window_start.isoformat(),
                                               "updated_before": window_end.isoformat(),
                                               "cursor": cursor},
                        auth=token, retry=Backoff(on=[429, 500, 502, 503, 504]))
        n += 1
        body = resp.content
        storage.put(prefix + f"page-{n:05d}.json", body, if_none_match="*")  # immutable
        pages.append({"page": n, "sha256": sha256(body), "records": len(resp.json()["data"])})
        records += pages[-1]["records"]
        cursor = resp.json().get("next_cursor")
        if not cursor:
            break
 
    storage.put(prefix + "manifest.json", json.dumps({
        "batch_id": batch_id, "entity": entity, "window_start": window_start.isoformat(),
        "window_end": window_end.isoformat(), "pages": pages, "records": records,
        "request": {"api_version": resp.headers.get("api-version")},
        "fetched_at": utcnow().isoformat()}))
    watermark.set(entity, window_end)               # only after the manifest is written
```
 
### Where it runs
 
The extractor runs on whatever orchestrator Southern Cross already operates, for example Airflow, Dagster or a cloud-native scheduler. A container image is built and versioned by CI. The orchestrator owns the schedule, retries and alerting, and keeps the run history for each batch.
 
---
 
## 3. Snowflake side
 
### Landing objects (schemachange migrations)
 
```sql
-- Created once by the platform team (Terraform: snowflake_storage_integration)
-- STORAGE_INTEGRATION SI_PROVIDER: role-based trust, no keys stored in Snowflake
 
CREATE FILE FORMAT IF NOT EXISTS RAW.FF_JSON
  TYPE = JSON;                        -- one row per page file, unchanged
 
CREATE STAGE IF NOT EXISTS RAW.PROVIDER
  URL = 's3://<bucket>/provider=acme/'
  STORAGE_INTEGRATION = SI_PROVIDER
  FILE_FORMAT = RAW.FF_JSON
  DIRECTORY = (ENABLE = TRUE AUTO_REFRESH = TRUE);
 
CREATE TABLE IF NOT EXISTS RAW.FLIGHTS_JSON (
  PAYLOAD             VARIANT,      -- the whole API response page
  _BATCH_ID           VARCHAR,
  _SOURCE_FILE        VARCHAR,      -- page file; record position comes from FLATTEN
  _FILE_CONTENT_KEY   VARCHAR,
  _FILE_LAST_MODIFIED TIMESTAMP_LTZ,
  _LOADED_AT          TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);
 
CREATE TABLE IF NOT EXISTS AUDIT.BATCH_STATUS (
  BATCH_ID      VARCHAR PRIMARY KEY,
  ENTITY        VARCHAR,
  RECORDS_EXPECTED NUMBER,     -- from the manifest
  RECORDS_LOADED   NUMBER,     -- from LOAD_LOG
  DQ_ERRORS     NUMBER,
  STATUS        VARCHAR,       -- LOADED | PUBLISHED | QUARANTINED | REPLAYED
  UPDATED_AT    TIMESTAMP_LTZ
);
```
 
**Why VARIANT:** a new provider field arrives without a migration and without a load failure. It is promoted to a typed column in STAGING only when someone needs it, through the change-control process shown in PR #1.
 
### Load orchestration
 
```sql
CREATE STREAM IF NOT EXISTS RAW.PROVIDER_FILES ON STAGE RAW.PROVIDER;
 
CREATE TASK IF NOT EXISTS RAW.T_LOAD_PROVIDER
  WAREHOUSE = WH_LOAD
  WHEN SYSTEM$STREAM_HAS_DATA('RAW.PROVIDER_FILES')
AS
  CALL RAW.LOAD_PROVIDER_BATCHES();   -- for each manifest in the stream:
                                      --   1. CALL RAW.LOAD_ENTITY(entity, batch path)
                                      --   2. reconcile loaded rows with the manifest
                                      --   3. run the DQ checks for the batch
                                      --   4. PUBLISHED if 0 ERRORs, else QUARANTINED + alert
```
 
`LOAD_ENTITY` keeps everything the prototype proved:
 
- per-file `LOAD_LOG`;
- `ON_ERROR = SKIP_FILE`;
- idempotent COPY;
- lineage columns.
 
The only change is a JSON branch that loads each page file as one row, with `$1` in `PAYLOAD`. Records are flattened in STAGING, where `index` replaces `_SOURCE_ROW_NUMBER`, so every value still traces to its file and position. The manifest check compares `SUM(ARRAY_SIZE(PAYLOAD:data))` with the manifest's record count.
 
Load metadata in Snowflake expires after 64 days, so the batch ID and `BATCH_STATUS` are the long-term guard against double loading.
 
### Publication gate
 
STAGING models read only published batches:
 
```sql
-- dbt: models/staging/stg_flights.sql (production version)
with src as (
  select f._batch_id, f._source_file, r.index as _record_index, r.value as rec
  from {{ source('raw', 'flights_json') }} f
  join {{ source('audit', 'batch_status') }} b
    on b.batch_id = f._batch_id and b.status = 'PUBLISHED',
  lateral flatten(input => f.payload:data) r
)
select
  rec:flight_id::varchar                                   as flight_id,
  {{ parse_provider_date("rec:departure_date::varchar") }} as departure_date,
  ...
from src
qualify row_number() over (partition by flight_id
                           order by rec:last_updated::timestamp_ntz desc,
                                    _source_file desc, _record_index desc) = 1
```
 
A quarantined batch stays in RAW for investigation. Users keep seeing the last good data, and the freshness alert fires if the gap breaches the SLA.
 
At higher volume, STAGING becomes incremental tables keyed on `_BATCH_ID`. Masking still applies at query time, because the masking policy is attached to the column tag, not the view.
 
---
 
## 4. Security
 
| Area | Control |
|---|---|
| Environments | Separate Snowflake accounts for DEV, TEST and PROD in an organisation. A mistake in DEV cannot touch PROD, and PROD grants can be audited on their own. Data residency: an Australian or NZ region, to be confirmed with Privacy. |
| Human access | SSO with SCIM provisioning from the identity provider and MFA enforced. No local passwords. Access granted through identity-provider groups mapped to the existing functional roles (ANALYST, ENGINEER, PII_READER). |
| Service access | GitHub Actions authenticates with workload identity federation (OIDC), so no long-lived private key is stored in CI. If key pairs are kept, they are encrypted and rotated on a schedule, with two keys per user for zero-downtime rotation. |
| Network | Network policies on every service user, allowing only CI runners and the orchestrator. PrivateLink for the orchestrator if the organisation requires it. |
| API credentials | Kept in a secrets manager, read by the extractor at run time and rotated. Never in Git, never in Snowflake. |
| Object storage | Encrypted, versioned and object-locked for the retention period. The extractor can write only to its own prefix; Snowflake can only read, through the storage integration. |
| PII in Snowflake | The tag-based masking already built, default deny. Add: `SYSTEM$CLASSIFY` on new RAW fields to flag PII arriving through VARIANT; a projection or row access policy if business users must not see some passengers at all; deterministic tokenisation (salted hash) of passport numbers so they can be joined without being exposed. |
| Least data | Ask the provider whether passport numbers and special-assistance notes are needed at all. Data we never receive cannot leak. |
| Retention and deletion | A retention period per PII category agreed with Privacy, under the NZ Privacy Act 2020, and for special-assistance notes the Health Information Privacy Code. A scheduled job deletes or anonymises expired rows in RAW and in staged files, logged to AUDIT. Time Travel and Fail-safe windows count toward the retention period. |
| Audit | `ACCESS_HISTORY` reviewed for reads of PII-tagged columns, and `LOGIN_HISTORY` and grant changes alerted on (section 6). |
| Secondary roles | `DEFAULT_SECONDARY_ROLES = ()` for business users, so `IS_ROLE_IN_SESSION` cannot unmask through an inherited role (found during the prototype). |
 
---
 
## 5. Deployment and change control
 
| Layer | Tool | Production change |
|---|---|---|
| Account objects: warehouses, roles, grants, users, integrations, resource monitors | Terraform | Remote state with locking (for example S3 + DynamoDB, or Terraform Cloud). `plan` on every PR, posted as a comment; `apply` only from CI after approval. Separate provider aliases for SYSADMIN and SECURITYADMIN instead of one broad deploy role. A nightly `plan` alerts on drift. |
| Schema objects: stages, tables, procedures, tasks | schemachange | As in the prototype: versioned scripts are immutable, repeatable scripts hold procedures, and the PR runs against a zero-copy clone. Add a check that every new version is unique and higher than `main`'s. |
| Models | dbt | As in the prototype, plus slim CI (`state:modified+`) once the project grows, and `dbt docs` published for Analytics Engineers. |
| Extractor | Container image | Built, scanned and tagged by CI; deployed by the orchestrator per environment. |
 
Release order is unchanged from the prototype and enforced by one workflow:
 
**Terraform → schemachange → dbt build → post-release checks**
 
PROD waits for a required reviewer. A zero-copy clone of PROD is taken before each release as a restore point, then dropped after a retention window.
 
**Breaking changes:** a rename, drop or type narrowing ships in three releases:
 
1. **expand:** add the new structure;
2. **migrate:** dbt and consumers move to it;
3. **contract:** remove the old structure.
 
Each step is a normal PR. Rollback is a forward fix; the pre-release clone and Time Travel are for data recovery, not routine rollback.
 
**Who owns what:** the Platform team owns Terraform and RAW/AUDIT migrations. Analytics Engineers own dbt and raise migration PRs for STAGING needs. CODEOWNERS on `migrations/` and `terraform/` requires a Platform reviewer, which is the control PR #1 demonstrated.
 
---
 
## 6. Monitoring and alerting
 
Implemented as Snowflake `ALERT`s, or orchestrator checks, posting through a notification integration to the team channel and the on-call tool.
 
| Signal | Source | Example threshold |
|---|---|---|
| Extract failed, or circuit breaker open | Orchestrator | Any |
| Load failed, or file skipped | `AUDIT.LOAD_LOG` status, `COPY_HISTORY` | Any |
| Manifest mismatch | `AUDIT.BATCH_STATUS` expected vs loaded | Any difference |
| Data-quality ERROR, batch quarantined | `AUDIT.DQ_RESULTS`, `BATCH_STATUS` | Any |
| Data-quality WARN trend | `AUDIT.DQ_RESULTS` | Above 2x the 7-day median |
| Freshness | Max published `last_updated` per entity | Older than the agreed SLA, for example 2 hours |
| Volume anomaly | Records per batch | Outside ±50% of the same hour last week, or zero |
| Task failure | `TASK_HISTORY` | Any |
| New source field | `SYSTEM$CLASSIFY`, or new keys in `PAYLOAD` | Any; Privacy review if classified as PII |
| PII access | `ACCESS_HISTORY` on PII-tagged columns | Reads by roles outside `PII_READER`, or volume spikes |
| Security | `LOGIN_HISTORY`, grant changes | Failed service logins, grants made outside Terraform |
| Cost | Resource monitors, budgets | 80% notify, 100% suspend on non-PROD warehouses |
 
A small dashboard covers the load and data-quality history:
 
- batches by status;
- freshness per entity;
- data-quality results over time;
- credits per warehouse.
 
### Operations
 
- **Runbooks:**
  - extract failing;
  - batch quarantined;
  - replay or backfill a window;
  - provider schema change;
  - suspected PII exposure, which escalates to Privacy.
- **Replay:** set the batch status to `REPLAYED`, force-reload its files (`FORCE = TRUE` on that batch's path only) and re-run the checks. The raw files never change.
- **Ownership:** a named owner and an on-call rota. SLOs for freshness and success rate are agreed with the consumers.
 
---
 
## 7. Rollout plan
 
| Phase | Outcome |
|---|---|
| 1. Contract | Questions in section 8 answered; data contract signed off (ISO 8601 dates, typed numerics, one version per timestamp, notice before changes); retention agreed with Privacy. |
| 2. Build | Separate accounts, storage, storage integration, extractor, JSON landing and publication gate, all through CI. Backfill history from the API into TEST. |
| 3. Parallel run | API and CSV feeds both land for an agreed period. A reconciliation model compares counts and key fields per day; differences go back to the provider. |
| 4. Cutover | Consumers switch to the API-fed STAGING; the CSV path is retired; alerts go live with on-call. |
| 5. Harden | Tune thresholds from real volumes, move STAGING to incremental if needed, add the first ANALYTICS models with Analytics Engineers. |
 
---
 
## 8. Questions for the provider
 
1. **Authentication:** auth method, token lifetime and rotation; IP allow-listing on their side.
2. **Rate limits:** rate limits and the expected volume per day, plus seasonal peaks.
3. **Incremental pulls and pagination:** is there an `updated_since` filter, and is pagination stable while data changes?
4. **Deletes and corrections:** how are deletes, cancellations and corrections represented (tombstones, status fields or snapshots)?
5. **Identity of an update:** is `last_updated` guaranteed unique per change? The CSV showed two different rows with the same timestamp (`FL00322`).
6. **API versioning:** versioning policy and notice period for breaking changes.
7. **Availability:** SLA, maintenance windows, and how missed data is redelivered.
8. **Fields we receive:** can passport numbers, dates of birth and special-assistance notes be omitted or tokenised at source?
9. **Data quality:** the data-quality findings from the prototype (mixed day/month order, placeholder numerics, malformed row), and how they will be fixed at source.
 