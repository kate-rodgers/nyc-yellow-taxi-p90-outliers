-- =============================================================================
-- 01_schema_validation.sql  —  NYC Yellow Taxi p90 POC, Phase 0.2
-- =============================================================================
-- PURPOSE
--   Confirm the schema is UNIFORM across all 12 x 2025 Parquet files BEFORE we
--   define the Tinybird `.datasource`. Tinybird Forward is schema-first: a
--   mid-window column add/rename/recast/reorder would break a single-schema
--   ingestion. This is the gate that must pass before Phase 1.
--
--   Also resolves two PENDING data-dictionary items:
--     (a) exact casing of the airport-fee column  (airport_fee vs Airport_fee)
--     (b) presence of cbd_congestion_fee across all 2025 files (2025+ boundary)
--
-- SCOPE / FRAMING
--   Part of exploration/ — one-time LOCAL EDA/validation with DuckDB. This is
--   NOT the served solution (the Tinybird pipe is). DuckDB is used here only
--   because it reads Parquet natively with zero setup. A grader does NOT need
--   DuckDB to reproduce the answer (see top-level README / reproduce.sh).
--
-- WHY PER-FILE, NOT A GLOBBED read_parquet('...2025-*.parquet'):
--   R5 (DuckDB — Combining Schemas): "By default, DuckDB reads the schema of
--       the first file provided, and then unifies columns in subsequent files
--       by column position." => a single globbed DESCRIBE reports only the
--       first file's schema projected by position onto the rest, silently
--       masking a casing/name/type/order divergence — exactly the boundary we
--       are trying to detect. So we read each file independently.
--   R6 (DuckDB — Querying Parquet Metadata): parquet_schema() reads each file's
--       footer independently (tagged by file_name) and preserves exact
--       column-name casing. Ideal independent cross-check.
--   Refs: see REFERENCES.md (R5, R6).
--
-- HOW TO RUN
--   1) Set the data directory variable below to your local copy of the files.
--   2) duckdb -f exploration/01_schema_validation.sql
--   (DuckDB CLI v1.5.2 used locally.)
--
-- NOTE ON parquet_schema FILTER
--   parquet_schema() emits one root/group node per file with a NULL `type`;
--   `WHERE type IS NOT NULL` keeps only the leaf (real) columns.
--   `type` here is the PHYSICAL Parquet type (e.g. DOUBLE / INT64 / BYTE_ARRAY),
--   which is sufficient to catch type drift across files.
-- =============================================================================

-- Repoint this to your local directory of downloaded 2025 Parquet files.
-- (Local run path, 2026-06-01. Sanitize/relativize before committing to the public repo.)
SET VARIABLE data_dir =
  '/Users/amarodg/Documents/AWS_Support_Engineering/QuickSuite_Spaces/Redshift_Troubleshooting_Tooling/FLAS/VSCode_Scripts/ProjectOwnerCaseData/POC-Data';


-- -----------------------------------------------------------------------------
-- QUERY 1 — GATE: distinct schema signatures across the 12 x 2025 files
-- Independent per-file footers (R6); signature = name+type as an ORDER-INSENSITIVE
-- set (string_agg ORDER BY name). Catches added/removed/renamed/recased/retyped
-- columns. Column ORDER is covered separately by the per-file DESCRIBE (Query 4).
-- PASS CRITERION: distinct_schemas = 1 AND files = 12.
-- -----------------------------------------------------------------------------
SELECT count(DISTINCT sig) AS distinct_schemas,
       count(*)            AS files
FROM (
  SELECT file_name,
         string_agg(name || ' ' || type, ', ' ORDER BY name) AS sig
  FROM parquet_schema(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet')
  WHERE type IS NOT NULL          -- drop the root/group node; keep leaf columns
  GROUP BY file_name
);


-- -----------------------------------------------------------------------------
-- QUERY 2 — PENDING items: airport-fee casing + cbd_congestion_fee presence
-- Per-file truth table. Resolves (a) airport_fee vs Airport_fee casing and
-- (b) cbd_congestion_fee present across all 12 x 2025 files.
-- EXPECTED (to VERIFY, not assume): exactly one of the airport_fee_* columns
-- TRUE for every file, and has_cbd_congestion_fee TRUE for every file.
-- -----------------------------------------------------------------------------
SELECT file_name,
       bool_or(name = 'airport_fee')        AS has_airport_fee_lc,
       bool_or(name = 'Airport_fee')        AS has_Airport_fee_uc,
       bool_or(name = 'cbd_congestion_fee') AS has_cbd_congestion_fee
FROM parquet_schema(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet')
WHERE type IS NOT NULL
GROUP BY file_name
ORDER BY file_name;


-- -----------------------------------------------------------------------------
-- QUERY 3 — 2024 boundary cross-check (substantiates the single-year scope, §3.2)
-- Confirms cbd_congestion_fee is ABSENT across 2024 -> the Jan-2025 schema
-- boundary (R1/R4) that drives the calendar-2025 scope decision.
-- EXPECTED (to VERIFY): has_cbd_congestion_fee = false for all 2024 files.
-- -----------------------------------------------------------------------------
SELECT file_name,
       bool_or(name = 'cbd_congestion_fee') AS has_cbd_congestion_fee,
       bool_or(lower(name) = 'airport_fee') AS has_airport_fee_anycase
FROM parquet_schema(getvariable('data_dir') || '/yellow_tripdata_2024-*.parquet')
WHERE type IS NOT NULL
GROUP BY file_name
ORDER BY file_name;


-- -----------------------------------------------------------------------------
-- QUERY 4 — ORDER-SENSITIVE per-file column list (human-readable backstop)
-- DESCRIBE returns columns in physical SELECT * order, so diffing the 12 files
-- against the January baseline also catches a pure column REORDER (which the
-- order-insensitive signature in Query 1 would miss).
--
-- A globbed DESCRIBE is deliberately AVOIDED here (R5 — it would unify by
-- position off the first file and hide divergence). Run one DESCRIBE per file
-- and compare. Single-file form:
--
--   DESCRIBE SELECT * FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-01.parquet');
--
-- Shell harness used for the 11-file comparison vs the 2025-01 baseline
-- (orchestration only — not committed SQL):
--
--   base=$("$DUCKDB" -noheader -list -c "DESCRIBE SELECT * FROM read_parquet('${DATA_DIR}/yellow_tripdata_2025-01.parquet');" | awk -F'|' '{print $1"|"$2}')
--   for m in 02 03 04 05 06 07 08 09 10 11 12; do
--     cur=$("$DUCKDB" -noheader -list -c "DESCRIBE SELECT * FROM read_parquet('${DATA_DIR}/yellow_tripdata_2025-${m}.parquet');" | awk -F'|' '{print $1"|"$2}')
--     [ "$cur" = "$base" ] && echo "MATCH 2025-${m}" || { echo "DIFFER 2025-${m}"; diff <(echo "$base") <(echo "$cur"); }
--   done
--
-- PASS CRITERION: eleven MATCH lines, no DIFFER.
-- Baseline column list (name + DuckDB logical type) for 2025-01:
DESCRIBE SELECT * FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-01.parquet');

-- =============================================================================
-- RESULTS (verified 2026-06-01 — recorded from actual run output, not assumed):
--   Query 1 gate .............. distinct_schemas = 1 , files = 12        => PASS
--   Query 2 casing ............ airport-fee column = `Airport_fee` (capital A)
--                               has_airport_fee_lc = false (all 12)
--                               has_Airport_fee_uc = true  (all 12)
--                               has_cbd_congestion_fee = true (all 12)   => PASS
--   Query 3 2024 boundary ..... has_cbd_congestion_fee = false (all 12 x 2024)
--                               => confirms Jan-2025 cbd_congestion_fee boundary
--   Query 4 order ............. 11x MATCH, 0 DIFFER vs 2025-01 baseline   => PASS
--                               (identical column NAMES, TYPES, and ORDER)
--
-- KEY CORRECTION: the actual column is `Airport_fee` (capital A), NOT the
--   lowercase `airport_fee` shown in the TLC data dictionary. ClickHouse/
--   Tinybird identifiers are case-sensitive, so the .datasource MUST declare
--   `Airport_fee`. (See POC doc §4 correction + Issues #11.)
--
-- VERIFIED 2025 SCHEMA (20 columns; DuckDB logical types from Query 4):
--   VendorID INTEGER, tpep_pickup_datetime TIMESTAMP,
--   tpep_dropoff_datetime TIMESTAMP, passenger_count BIGINT,
--   trip_distance DOUBLE, RatecodeID BIGINT, store_and_fwd_flag VARCHAR,
--   PULocationID INTEGER, DOLocationID INTEGER, payment_type BIGINT,
--   fare_amount DOUBLE, extra DOUBLE, mta_tax DOUBLE, tip_amount DOUBLE,
--   tolls_amount DOUBLE, improvement_surcharge DOUBLE, total_amount DOUBLE,
--   congestion_surcharge DOUBLE, Airport_fee DOUBLE, cbd_congestion_fee DOUBLE
--   (NOTE: these are DuckDB's logical types. The Tinybird .datasource ClickHouse
--    types come from `tb datasource analyze` in Phase 1.3 — do not hand-map here.)
--
-- GATE OUTCOME: PASS. The 12 x 2025 files are locked as the load set (Phase 0.5).
-- Findings recorded in POC_NYC-Taxi-Outlier-Analysis.md (Phase 0.2/0.5 tracker,
-- §4 casing correction, Issues #11) and the submission README §4. Method cites
-- R5 (union-by-position default) + R6 (parquet_schema per-file footer).
-- =============================================================================
