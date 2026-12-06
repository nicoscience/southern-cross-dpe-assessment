# Flight and passenger data platform on Snowflake

Southern Cross Health Society · Data Platform Engineer take-home exercise · Nicolas Lopez

A small, production-shaped Snowflake platform that lands an external provider's flight and passenger data, protects passenger PII by default, makes every load traceable and repeatable, and ships schema changes together with the dbt models that depend on them.

![schemaChange](./evidence/CASE_schemachange_dbt.png)


| Start here | What it is |
|---|---|
| [`notebooks/southern_cross_dpe.ipynb`](notebooks/southern_cross_dpe.ipynb) | Step-by-step reproduction **and** evidence: every step ends with read-only queries against the live account |
| [`docs/production-design.md`](docs/production-design.md) | How the CSV prototype becomes a REST API integration |
| [`notebooks/southern_cross_dpe.html`](notebooks/southern_cross_dpe.html) | The same notebook after a full run, with every output. Download it and open it in a browser |
| [`evidence/`](evidence/) | Screenshots: grants, the failed and overflow loads, data-quality checks, masking under each role, PR #1 checks, the PROD approval gate |

```mermaid
flowchart LR
  F[Provider files<br/>CSV today, API later] -->|snow stage copy| S[(RAW.LANDING stage)]
  S -->|RAW.LOAD_ENTITY<br/>positional COPY| R[(RAW<br/>as received + lineage)]
  R --> A[(AUDIT<br/>load log + DQ results)]
  R -->|dbt views| ST[(STAGING<br/>typed, deduplicated, flagged)]
  ST --> U[Analytics Engineers<br/>PII masked by tag]
  subgraph Code
    T[Terraform<br/>account objects + grants]
    M[schemachange<br/>objects in schemas]
    D[dbt<br/>models]
  end
  subgraph CI/CD
    PR[PR: clone DEV, migrate, dbt build] --> DEV[Release DEV] --> GATE{Approval} --> PROD[Release PROD]
  end
```

---

## 1. How to review or reproduce

**Review without running anything:** read this README, then open `notebooks/southern_cross_dpe.html` (the executed notebook) and `evidence/`. The `.ipynb` is committed with outputs cleared so it is ready to rerun.

**Reproduce in your own Snowflake trial** (Enterprise edition: masking needs it). Follow the notebook top to bottom. In short:

| Step | Where | What |
|---|---|---|
| 0 | Terminal + notebook | Generate five key pairs; run `bootstrap/00_bootstrap.sql` as ACCOUNTADMIN (the only manual step) |
| 1 | Terminal | Clone, `python -m pip install -r requirements.txt`, `pipx install snowflake-cli`, set up `~/.snowflake/connections.toml` |
| 2 | Terminal | `terraform apply` creates DEV and PROD: databases, schemas, warehouses, roles, service users, grants |
| 3 | Terminal | `schemachange deploy` creates the stage, file formats, RAW and AUDIT tables; upload the two CSVs to the stage |
| 4 | Notebook | `CALL RAW.LOAD_ENTITY(...)` as the loader; run the data-quality checks |
| 5 | Terminal + notebook | `schemachange deploy` applies tag-based masking; test it under three roles |
| 6 | Terminal + GitHub | `dbt build`; GitHub environments and secrets; the change-control PR |

Prerequisites: Git, Terraform ≥ 1.5, Python 3.11, OpenSSL, the Snowflake CLI, and the two provider files in `data/` (not committed).

---

## 2. Main decisions and assumptions

![ThreeLayers](./evidence/CASE_three_layers.png)

### One tool per object type

| Layer | Tool | Runs as | Why |
|---|---|---|---|
| Account: databases, schemas, warehouses, roles, users, all grants incl. future grants | Terraform | `TF_DEPLOY` | Declarative, plan/apply, drift detection |
| Inside schemas: stage, file formats, tables, tags, masking policy, load procedure | schemachange | `<ENV>_DEPLOYER` | Ordered, versioned SQL with a change history. Table DDL in Terraform can plan as drop-and-recreate |
| Models: STAGING views | dbt | `<ENV>_DEPLOYER` (inherits TRANSFORMER) | Builds models only; never alters RAW |
| Data | `RAW.LOAD_ENTITY` | `<ENV>_LOADER` | Runs as caller: can do nothing the loader role cannot |

### Decisions and their trade-offs

| Decision | Why | Trade-off |
|---|---|---|
| RAW is all VARCHAR, plus five lineage columns | A bad value never rejects a row; every value traces to file and line | Typing happens later, in STAGING |
| **Load by position**, capture extra fields in `_OVERFLOW_1/2` | A load that maps columns by name drops extra fields without error; one malformed row would load shifted values silently | Couples the table to the file's column order; production adds a header check before COPY |
| `ON_ERROR = SKIP_FILE` | A provider file is a unit of delivery; partial loads make reconciliation ambiguous | One bad file waits for a fix instead of loading partially |
| COPY load metadata for idempotency | Re-runs load nothing twice | Metadata expires after 64 days; production also keys on the provider's batch ID |
| **Never guess a date** | 4 formats and mixed day/month order would put ~330 rows on the wrong date under automatic parsing | 108 ambiguous departure dates are NULL and flagged until the provider fixes the source |
| One tag-based masking policy, default deny | A new PII column is protected by one `SET TAG` statement | `IS_ROLE_IN_SESSION` also counts secondary roles; business users need `DEFAULT_SECONDARY_ROLES = ()` |
| STAGING as views, not tables | Masking is evaluated for whoever queries, so masked strings are never written as data | Query-time cost; fine at this volume |
| PR checks on a zero-copy clone of DEV | Tests the migration and the models on real data; the clone carries the change history, so only unreleased migrations run | DEV must only change through the pipeline |
| PROD behind a GitHub environment with a required reviewer | A human gate; the PROD key is only readable by that environment | One reviewer in this prototype |

### Assumptions

- The provider appends new fields at the end of the file (consistent with loading by position).
- `SPECIAL_ASSISTANCE_NOTES` may hold health information and is treated as the most sensitive category.
- The `customer_data_anonymised.csv` name is not trusted: the file holds names, passport numbers, dates of birth and contact details, so it is treated as PII.
- Date-of-birth slash dates are day-first: 31 values can only be day-first, none can only be month-first.
- Passengers on flights missing from the extract are late-arriving, not invalid.

### Access model

| Role (per env) | Who | Can |
|---|---|---|
| DEPLOYER | CI service user | Create objects in RAW, AUDIT, GOVERNANCE, SCHEMACHANGE; run dbt |
| LOADER | Ingestion service user | Write RAW and AUDIT, use the stage and load procedure |
| TRANSFORMER | dbt | Read RAW, build STAGING and ANALYTICS |
| ENGINEER | Analytics Engineers | Read RAW, STAGING, AUDIT; PII masked |
| ANALYST | Business users | ANALYTICS only |
| PII_READER (shared) | Named individuals, granted only through a reviewed Terraform change | Unmasks PII; no object access of its own |

| PII column | Category | Shown to roles without PII_READER |
|---|---|---|
| FULL_NAME, EMERGENCY_CONTACT_NAME | NAME | `***MASKED***` |
| EMAIL, PHONE_NUMBER, EMERGENCY_CONTACT_PHONE | CONTACT | Masked; email keeps its domain |
| PASSPORT_NUMBER, BOOKING_REFERENCE, FREQUENT_FLYER_NUMBER | IDENTIFIER | SHA-256 hash (joinable, value hidden) |
| DATE_OF_BIRTH | DOB | Masked (NULL once typed in STAGING) |
| SPECIAL_ASSISTANCE_NOTES | HEALTH | `***MASKED***` |

### What the data-quality checks found

| # | Finding | Volume | Treatment |
|---|---|---|---|
| 1 | Malformed row: unquoted comma in `GATE` (`FL88888`, file line 672) | 1 row | Kept in RAW with the shifted field in `_OVERFLOW_1`; excluded from STAGING |
| 2 | Exact duplicate rows | ~8 flight IDs | One kept in STAGING |
| 3 | Updated versions of the same flight | ~11 flight IDs | Latest `LAST_UPDATED` wins |
| 4 | Two different rows with the same `LAST_UPDATED` (`FL00322`) | 1 flight ID | Later file row wins; ERROR for the provider |
| 5 | Four date formats; `DD/MM` and `MM/DD` mixed in the same field and within every airline | ~330 rows misdated by automatic parsing; 108 ambiguous | Explicit per-format parsing; ambiguous → NULL + flag |
| 6 | Placeholder text in numeric fields (`TBC`, `unknown`, `N/A`, `late`) | 21 values | NULL; `late` kept as `is_delayed` |
| 7 | Passengers on flights not in the extract | 7 passengers, 5 flights | Kept, `flight_found = FALSE` |
| 8 | Non-canonical airline code (`sq`) | 7 rows | `UPPER(TRIM())` |

**Data contract to agree with the provider:** ISO 8601 dates, quoted CSV fields, one version per flight per timestamp, numeric fields numeric, and notice before new fields.

### Change control: a schema change shipped with the dbt change that needs it

Scenario (PR #1): an Analytics Engineer needs the new provider field `TERMINAL` in `stg_flights`.

1. dbt change alone → **red**: `invalid identifier 'TERMINAL'` on the migrated clone.
2. A first fix deleted an already-applied migration → **blocked** by the "applied migrations are immutable" check.
3. `V1.3.0__flights_add_terminal.sql` added (nullable, additive) → **green**.
4. Merge → DEV released automatically → PROD **waited for approval** → released: migration first, then dbt, then checks.

`V1.2.0__flights_add_aircraft_type.sql` is an earlier rehearsal of the same flow. It stays in the repo because applied migrations are immutable; the column is unused.

Breaking changes (renames, drops) follow expand → migrate → contract across three releases.

---

## 3. What was completed within the timebox

The core platform, from an empty repo to a traceable load verified in DEV and PROD, took about **3h45**, within the 3–4 hour timebox. Everything after that went past the timebox so the follow-up interview could show a working end-to-end demo. The whole build took about 10.5 hours of elapsed time, breaks included, on 6 December 2026 (NZDT). The times below are commit times from `git log`.

| Item | Committed (NZDT) | Time taken | Timebox |
|---|---|---|---|
| Repo skeleton, ownership boundary, toolchain and key pairs | 12:11, 13:20 | ~1h10 | within |
| Bootstrap, Terraform platform (DEV + PROD), roles and grants | 14:31 | ~1h10 | within |
| Landing objects and RAW tables with overflow capture | 14:59, 15:25 | ~55m | within |
| Positional load procedure with audit log, idempotent rerun verified | 15:54 | ~30m | within |
| Data-quality checks and investigation of findings | 18:41 | ~2h45 | after |
| Tag-based PII masking (governance migration) and dbt staging views applying the data-quality rules | 20:00 | ~1h20 | after |
| GitHub Actions: PR clone checks, DEV then gated PROD release | 20:17 | ~15m, plus ~1h45 testing deploys and the PROD reviewer gate | after |
| PR #1 change control: TERMINAL column shipped with its dbt change | 22:00–22:40 | ~40m | after |
| Walkthrough notebook | 7 December | | after |
| Production design write-up | 7 December | | after |

**Not done (would be next):**

- File-header check before COPY (closes the column-order risk above)
- Data-quality ERRORs blocking the pipeline automatically (today they are recorded in `AUDIT.DQ_RESULTS`)
- A CI check that each new migration version is unique and higher than the latest on `main`
- ANALYTICS models (out of scope: the brief asks for landing, not modelling)

---

## 4. What I would add or change for production
 
Full write-up: [`docs/production-design.md`](docs/production-design.md).
 
- **REST API ingestion:** an orchestrated extractor (OAuth, pagination, retries with backoff, deterministic batch IDs, watermark) writes immutable JSON to cloud storage. An external stage and a task call the same `LOAD_ENTITY` (plus a JSON branch), data-quality checks and dbt build. A batch is published to STAGING only when it has zero data-quality ERRORs.
- **Land JSON as VARIANT** so new provider fields arrive without a migration.
- **Platform:** separate Snowflake accounts per environment; remote, locked Terraform state; Terraform run only from CI; SYSADMIN and SECURITYADMIN split into two provider aliases.
- **Identity:** workload identity federation (OIDC) or encrypted keys for CI instead of unencrypted key pairs; network policies on service users.
- **Monitoring and alerting:** load failures, freshness against an agreed SLA, volume anomalies, data-quality ERRORs, task failures, reads of PII columns (`ACCESS_HISTORY`), cost against resource monitors.
- **Privacy:** a retention period and a deletion process for passenger data; `DEFAULT_SECONDARY_ROLES = ()` for business users.
 
---

## Repository layout

```text
bootstrap/        one-off ACCOUNTADMIN script (root of trust)
terraform/        account-level objects; modules/env instantiated for DEV and PROD
migrations/       schemachange: V* versioned (immutable once applied), R__ repeatable
dbt/              staging models, macros (date parsing), tests
dq/               data-quality checks (runnable script; same checks as the notebook)
notebooks/        walkthrough notebook (.ipynb, outputs cleared) and its executed export (.html), incl. access and masking tests
.github/workflows pr.yml (clone checks), deploy.yml + _release.yml (DEV → gated PROD)
docs/             production design (REST API path)
evidence/         screenshots
```

## Running cost and safety

Warehouses are XSMALL with 60-second auto-suspend; an account resource monitor suspends at 100% of a 50-credit quota. No credentials are stored in the repo: private keys live outside it, CI keys are GitHub environment secrets, and `connections.toml`, `*.tfvars` and Terraform state are git-ignored.

The provider files are synthetic sample data. Five unmasked passenger rows appear on purpose in the notebook export and in `evidence/33_MASKED_OFF_DEV_ENGINEER_PII_READER.png`, as proof that PII_READER unmasks. With real data those outputs would be cleared before sharing.
