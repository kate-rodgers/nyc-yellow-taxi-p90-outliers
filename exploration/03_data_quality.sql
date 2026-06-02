-- =============================================================================
-- 03_data_quality.sql  —  NYC Yellow Taxi p90 POC, Phase 0.4
-- =============================================================================
-- PURPOSE
--   Measure data-quality magnitudes across the 12 x 2025 files and PROFILE the
--   upper distance tail so we can propose an evidence-based, plausibility-
--   anchored `is_extreme_distance` cutoff — NOT a bare percentile. Also profile
--   implied speed (distance vs trip duration) as a cleaner "impossible trip"
--   signal. Output feeds the §3.5 flag-table thresholds and README §6.
--
-- SCOPE / FRAMING
--   Part of exploration/ — one-time LOCAL EDA/profiling with DuckDB. NOT the
--   served solution. A grader does NOT need DuckDB to reproduce the p90 answer.
--
-- -----------------------------------------------------------------------------
-- DESIGN NOTES (so the two distance flags are never conflated):
--   * `exceeds_monthly_p90`  = PER-MONTH threshold. This is the customer's
--       literal ask (outliers relative to that month's distribution, §3.1).
--       Seasonal by design.
--   * `is_extreme_distance`  = GLOBAL, single FIXED threshold. A meter/GPS error
--       is not seasonal, so a per-month cutoff would be wrong here. This profile
--       proposes ONE number that applies to all months/years.
--
-- WHY NOT define is_extreme_distance as p99/p999:
--   A percentile-defined error flag is CIRCULAR — it always flags a fixed
--   fraction of rows regardless of whether they are valid. p99/p999/p9999/max
--   are used here only as a TAIL DIAGNOSTIC: to see where values stop being
--   physically plausible. The proposed cutoff is a plausibility heuristic
--   anchored to NYC trip geography via the dictionary's RatecodeID 2/3/4
--   (JFK / Newark / Nassau-Westchester = the legitimate long-haul categories),
--   whose real reach is profiled in QUERY 4.
--
-- FLAG-NOT-CLEAN (why the exact number is low-stakes):
--   We FLAG, never delete. The customer's p90 is computed over the valid base
--   (trip_distance > 0), INDEPENDENT of is_extreme_distance. So this cutoff is
--   an investigative convenience for the `base=anomalies` lens — getting it
--   slightly high or low does not change the p90 answer the customer receives.
--
-- HOW TO RUN
--   duckdb -f exploration/03_data_quality.sql      (DuckDB CLI v1.5.2)
--   Safe to glob all 12 files: Phase 0.2 proved identical schema (R5/R6).
--   Duration uses date_diff('second', pickup, dropoff) (DuckDB Timestamp fns);
--   filename := true enables a TRUE out-of-month check (pickup month vs the
--   YYYY-MM parsed from the file name), not just a year<>2025 proxy.
--   Percentiles use quantile_cont (exact interpolated) — diagnostic only.
-- =============================================================================

SET VARIABLE data_dir =
  '/Users/amarodg/Documents/AWS_Support_Engineering/QuickSuite_Spaces/Redshift_Troubleshooting_Tooling/FLAS/VSCode_Scripts/ProjectOwnerCaseData/POC-Data';


-- -----------------------------------------------------------------------------
-- QUERY 1 — OVERALL upper-tail distance profile (valid base, trip_distance > 0)
--   Diagnostic percentiles + max. The point is to SEE the tail shape, then read
--   QUERY 3/4 to find where it stops being physical. Do NOT lift p999 as "the"
--   threshold.
-- -----------------------------------------------------------------------------
SELECT
    count(*)                                          AS valid_rows,
    round(quantile_cont(trip_distance, 0.50), 3)      AS p50,
    round(quantile_cont(trip_distance, 0.90), 3)      AS p90,
    round(quantile_cont(trip_distance, 0.99), 3)      AS p99,
    round(quantile_cont(trip_distance, 0.999), 3)     AS p999,
    round(quantile_cont(trip_distance, 0.9999), 3)    AS p9999,
    round(max(trip_distance), 2)                      AS max_dist
FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet')
WHERE trip_distance > 0;


-- -----------------------------------------------------------------------------
-- QUERY 2 — PER-MONTH tail (p999 + max) — evidence that the EXTREME tail is not
--   seasonal (supports a GLOBAL is_extreme_distance threshold, unlike the
--   per-month p90). If p999 is stable across months but max is wildly volatile,
--   the volatility is error noise, not seasonality.
-- -----------------------------------------------------------------------------
SELECT
    date_trunc('month', tpep_pickup_datetime)         AS trip_month,
    round(quantile_cont(trip_distance, 0.999), 3)     AS p999,
    round(max(trip_distance), 2)                      AS max_dist
FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet')
WHERE trip_distance > 0
GROUP BY trip_month
ORDER BY trip_month;


-- -----------------------------------------------------------------------------
-- QUERY 3 — TAIL HISTOGRAM (where does the implausible mass sit?)
--   Counts in coarse distance bands. A clean dataset should have ~0 rows in the
--   high bands; a fat upper band = meter/GPS errors. This shows the GAP between
--   "long but real" and "impossible".
-- -----------------------------------------------------------------------------
SELECT
    CASE
      WHEN trip_distance <= 100   THEN '0    <= d <= 100'
      WHEN trip_distance <= 200   THEN '100  <  d <= 200'
      WHEN trip_distance <= 300   THEN '200  <  d <= 300'
      WHEN trip_distance <= 500   THEN '300  <  d <= 500'
      WHEN trip_distance <= 1000  THEN '500  <  d <= 1000'
      WHEN trip_distance <= 5000  THEN '1000 <  d <= 5000'
      WHEN trip_distance <= 50000 THEN '5000 <  d <= 50000'
      ELSE                              '50000 < d'
    END                                               AS distance_band,
    count(*)                                          AS n_rows,
    round(min(trip_distance), 2)                      AS band_min,
    round(max(trip_distance), 2)                      AS band_max
FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet')
WHERE trip_distance > 0
GROUP BY distance_band
ORDER BY band_min;


-- -----------------------------------------------------------------------------
-- QUERY 4 — RatecodeID PLAUSIBILITY ANCHOR (NYC trip geography)
--   Per verified dictionary (§4): 1=Standard, 2=JFK, 3=Newark,
--   4=Nassau/Westchester, 5=Negotiated, 6=Group, 99=Null/unknown.
--   2/3/4 are the legitimate LONG-HAUL categories. Their p999/max show how far
--   real long trips reach — the anchor for a plausibility cutoff. Distances far
--   beyond even code 4/5 reach are physically impossible for a metered trip.
-- -----------------------------------------------------------------------------
SELECT
    RatecodeID,
    count(*)                                          AS n_rows,
    round(quantile_cont(trip_distance, 0.50), 2)      AS p50,
    round(quantile_cont(trip_distance, 0.99), 2)      AS p99,
    round(quantile_cont(trip_distance, 0.999), 2)     AS p999,
    round(max(trip_distance), 2)                      AS max_dist
FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet')
WHERE trip_distance > 0
GROUP BY RatecodeID
ORDER BY RatecodeID;


-- -----------------------------------------------------------------------------
-- QUERY 5 — DATA-QUALITY COUNTS per month (the flag magnitudes)
--   filename := true lets us parse the file's nominal YYYY-MM and flag rows
--   whose pickup month differs (true is_out_of_month, catches in-2025 strays
--   too, not just non-2025). null_dist included (was elided in the 0.3 run).
-- -----------------------------------------------------------------------------
WITH src AS (
  SELECT
    *,
    regexp_extract(filename, 'yellow_tripdata_(\d{4}-\d{2})', 1) AS file_month,
    strftime(tpep_pickup_datetime, '%Y-%m')                      AS pickup_month
  FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet',
                    filename := true)
)
SELECT
    file_month,
    count(*)                                                          AS total_rows,
    count(*) FILTER (WHERE trip_distance = 0)                         AS zero_dist,
    count(*) FILTER (WHERE trip_distance < 0)                         AS neg_dist,
    count(*) FILTER (WHERE trip_distance IS NULL)                     AS null_dist,
    count(*) FILTER (WHERE trip_distance = 0 AND total_amount > 0)    AS zero_dist_with_charge,
    count(*) FILTER (WHERE fare_amount < 0 OR total_amount < 0)       AS neg_amount,
    count(*) FILTER (WHERE tpep_pickup_datetime IS NULL
                        OR tpep_dropoff_datetime IS NULL)             AS null_key_datetime,
    count(*) FILTER (WHERE pickup_month <> file_month)                AS out_of_month
FROM src
GROUP BY file_month
ORDER BY file_month;


-- -----------------------------------------------------------------------------
-- QUERY 6 — IMPLIED SPEED profile (distance/duration = cleaner impossible signal)
--   duration_s = date_diff('second', pickup, dropoff). speed_mph = distance /
--   (duration_s/3600) when duration_s > 0. A 50,000-mile "trip" in 12 minutes is
--   obviously a meter error; a 250-mile trip over 4 hours at ~62 mph is a
--   plausible long haul. Speed separates these better than distance alone.
--   Profiles: zero/negative-duration counts, speed tail, and speed bands.
-- -----------------------------------------------------------------------------
WITH s AS (
  SELECT
    trip_distance,
    date_diff('second', tpep_pickup_datetime, tpep_dropoff_datetime) AS duration_s
  FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet')
  WHERE trip_distance > 0
),
spd AS (
  SELECT
    trip_distance,
    duration_s,
    CASE WHEN duration_s > 0
         THEN trip_distance / (duration_s / 3600.0)
    END AS speed_mph
  FROM s
)
SELECT
    count(*)                                                  AS valid_pos_dist_rows,
    count(*) FILTER (WHERE duration_s <= 0)                   AS dur_le_zero,        -- dropoff <= pickup
    count(*) FILTER (WHERE duration_s > 0 AND speed_mph > 65) AS spd_gt_65,          -- above typical highway
    count(*) FILTER (WHERE duration_s > 0 AND speed_mph > 100)AS spd_gt_100,         -- implausible on roads
    count(*) FILTER (WHERE duration_s > 0 AND speed_mph > 200)AS spd_gt_200,         -- physically impossible
    round(quantile_cont(speed_mph, 0.50)  FILTER (WHERE duration_s > 0), 2) AS spd_p50,
    round(quantile_cont(speed_mph, 0.99)  FILTER (WHERE duration_s > 0), 2) AS spd_p99,
    round(quantile_cont(speed_mph, 0.999) FILTER (WHERE duration_s > 0), 2) AS spd_p999,
    round(max(speed_mph)                  FILTER (WHERE duration_s > 0), 2) AS spd_max
FROM spd;


-- -----------------------------------------------------------------------------
-- QUERY 7 — JOINT view: are the HIGH-DISTANCE rows also impossible-speed?
--   For trips above a few candidate distance marks, show how many have
--   plausible vs impossible implied speed. Helps decide whether is_extreme_
--   distance alone suffices or whether is_implausible_speed adds signal.
-- -----------------------------------------------------------------------------
WITH s AS (
  SELECT
    trip_distance,
    date_diff('second', tpep_pickup_datetime, tpep_dropoff_datetime) AS duration_s
  FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet')
  WHERE trip_distance > 0
)
SELECT
    CASE
      WHEN trip_distance > 1000 THEN 'd > 1000'
      WHEN trip_distance > 500  THEN '500 < d <= 1000'
      WHEN trip_distance > 300  THEN '300 < d <= 500'
      WHEN trip_distance > 200  THEN '200 < d <= 300'
      WHEN trip_distance > 100  THEN '100 < d <= 200'
      ELSE                           'd <= 100'
    END                                                          AS distance_band,
    count(*)                                                     AS n_rows,
    count(*) FILTER (WHERE duration_s <= 0)                      AS n_dur_le_zero,
    count(*) FILTER (WHERE duration_s > 0
                       AND trip_distance/(duration_s/3600.0) > 100) AS n_speed_gt_100,
    round(median(duration_s) / 60.0, 1)                          AS median_dur_min
FROM s
GROUP BY distance_band
ORDER BY n_rows DESC;

-- =============================================================================
-- QUERY 8 — NULLABILITY PROFILE (Phase 1 pre-flight, added 2026-06-01)
-- WHY: Tinybird/ClickHouse plain Int64/Float64 columns are NOT nullable. If the
-- .datasource declares a non-nullable type for a column that contains NULLs,
-- those rows go to QUARANTINE and silently drop from the p90 base. Q4 already
-- proved RatecodeID has ~10.7M NULLs; we never profiled the other columns.
-- Lock the exact Nullable() set here BEFORE writing the schema (do NOT trust
-- `tb datasource analyze` blind on a dataset with a known 10.7M-null column).
-- Each value = count of NULLs in that column across all 12 x 2025 files.
-- =============================================================================
SELECT
    count(*)                                              AS total_rows,
    count(*) - count(VendorID)                            AS null_VendorID,
    count(*) - count(tpep_pickup_datetime)                AS null_pickup_dt,
    count(*) - count(tpep_dropoff_datetime)               AS null_dropoff_dt,
    count(*) - count(passenger_count)                     AS null_passenger_count,
    count(*) - count(trip_distance)                       AS null_trip_distance,
    count(*) - count(RatecodeID)                          AS null_RatecodeID,
    count(*) - count(store_and_fwd_flag)                  AS null_store_and_fwd,
    count(*) - count(PULocationID)                        AS null_PULocationID,
    count(*) - count(DOLocationID)                        AS null_DOLocationID,
    count(*) - count(payment_type)                        AS null_payment_type,
    count(*) - count(fare_amount)                         AS null_fare_amount,
    count(*) - count(extra)                               AS null_extra,
    count(*) - count(mta_tax)                             AS null_mta_tax,
    count(*) - count(tip_amount)                          AS null_tip_amount,
    count(*) - count(tolls_amount)                        AS null_tolls_amount,
    count(*) - count(improvement_surcharge)               AS null_improvement_surcharge,
    count(*) - count(total_amount)                        AS null_total_amount,
    count(*) - count(congestion_surcharge)                AS null_congestion_surcharge,
    count(*) - count("Airport_fee")                       AS null_Airport_fee,
    count(*) - count(cbd_congestion_fee)                  AS null_cbd_congestion_fee
FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet');
-- (count(col) ignores NULLs, so total_rows - count(col) = NULL count per column.
--  Any column with a non-zero null count MUST be declared Nullable(...) in the
--  Tinybird .datasource, or those rows quarantine. Record results, then build
--  the schema to match.)


-- =============================================================================
-- QUERY 9 — cbd_congestion_fee value distribution (added 2026-06-01)
-- WHY: tests whether a "high cbd_congestion_fee" tier exists (the proposed
-- is_cbd_fee_high_low_distance flag). If the fee is a flat per-trip charge with
-- no high tier, the flag is undefinable and is dropped (Decision 2026-06-01).
-- =============================================================================
SELECT
    cbd_congestion_fee                                    AS fee_value,
    count(*)                                              AS n_rows,
    round(100.0 * count(*) / sum(count(*)) OVER (), 3)    AS pct
FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet')
GROUP BY cbd_congestion_fee
ORDER BY n_rows DESC;
-- Summary stat companion:
SELECT
    round(quantile_cont(cbd_congestion_fee, 0.50), 4)     AS p50,
    round(quantile_cont(cbd_congestion_fee, 0.99), 4)     AS p99,
    round(quantile_cont(cbd_congestion_fee, 0.9999), 4)   AS p9999,
    min(cbd_congestion_fee)                               AS min_fee,
    max(cbd_congestion_fee)                               AS max_fee,
    count(*) - count(cbd_congestion_fee)                  AS null_fee
FROM read_parquet(getvariable('data_dir') || '/yellow_tripdata_2025-*.parquet');

-- =============================================================================
-- RESULTS (verified 2026-06-01 — recorded from actual run output, not assumed):
--
-- Q1 OVERALL tail (valid base, trip_distance > 0; valid_rows = 47,319,644):
--   p50=1.9  p90=8.8  p99=19.62  p999=30.12  p9999=65.25  max=397,994.37
--   => even the 99.99th pct is only ~65 mi; max ~398k mi is physically absurd.
--
-- Q2 PER-MONTH tail (2025): p999 STABLE 28.06–32.44 mi across all 12 months;
--   max VOLATILE 228k–398k. => the extreme tail is NOT seasonal -> supports a
--   GLOBAL fixed is_extreme_distance threshold (unlike the per-month p90).
--   (Stray buckets 2007/2008/2009/2024 are the out-of-month rows from 0.3.)
--
-- Q3 BAND histogram (valid): 0–100 = 47,316,774 rows; 100–200 = 632;
--   200–300 = 118; 300–500 = 56; 500–1000 = 27; 1000–5000 = 54;
--   5000–50000 = 587; 50000+ = 1,396. => mass thins to ~hundreds in 100–1000,
--   then a garbage BUMP reappears at 5000+ (errors/sentinels). >300 mi total =
--   56+27+54+587+1396 = 2,120 rows (0.0045% of valid).
--
-- Q4 RATECODE anchor (empirical legit long-haul reach; p999 | max):
--   1 Standard            p999=25.89 | max=11,931 (max=garbage)
--   2 JFK                 p999=31.44 | max=6,471  (legit ~17–31 mi)
--   3 Newark              p999=48.20 | max=161.81
--   4 Nassau/Westchester  p999=237.05| max=50,486 (FARTHEST legit category)
--   5 Negotiated          p999=96.13 | max=186,967
--   6 Group               max=9.6
--   99 unknown            p999=37.4  | max=55,859
--   NULL (10.7M rows)     p999=25.59 | max=397,994 (overall max is a NULL-rate row)
--   => highest legitimate-category p999 is code 4 at ~237 mi. A cutoff must sit
--      ABOVE 237 to avoid flagging real Nassau/Westchester long hauls.
--
-- Q5 DQ COUNTS per file (2025): zero_dist 90,893–152,656/mo (~2.6–3.4%);
--   NEG_DIST = 0 every month; NULL_DIST = 0 every month; null_key_datetime = 0;
--   zero_dist_with_charge ~86k–149k/mo (nearly all zero-dist rows are charged);
--   neg_amount 48,887–395,587/mo (refunds/adjustments/voids as negatives, §4a);
--   true out_of_month per file: 22,31,33,7,24,20,7,17,7,13,24,9 = 214 total.
--     RECONCILES with 0.3: 0.3 found 29 rows OUTSIDE 2025; this TRUE check
--     (pickup month <> file's nominal month) also catches ~185 IN-2025
--     cross-month strays -> 214 total out-of-month. 214 is the complete figure.
--
-- Q6 SPEED profile (valid pos-dist = 47,319,644):
--   dur_le_zero (dropoff <= pickup) = 530,753 (~1.1%) -> speed uncomputable;
--   speed p50=9.49 mph (classic NYC congestion), p99=34.45, p999=46.94,
--   max=5,301,620 (absurd). spd>65: 15,650; spd>100: 12,242; spd>200: 9,021.
--   => 99.9% of trips avg < ~47 mph; >100 mph AVG is physically impossible.
--
-- Q7 JOINT distance×speed:
--   d<=100 (47.3M): 530,562 dur<=0, 10,099 speed>100, median dur 13.5 min.
--   100–200 (632):  median dur 136.6 min (~2.3 hr) -> PLAUSIBLE real long trips.
--   200–300 (118):  median dur 198.1 min (~3.3 hr) -> PLAUSIBLE.
--   300–500 (56):   median dur 24.7 min -> IMPOSSIBLE (300+ mi in 25 min).
--   500–1000 (27):  median dur 0.0 min -> IMPOSSIBLE.
--   d>1000 (2,037): 2,030/2,037 have speed>100 -> 99.7% provably impossible.
--   => durations stay physical through ~300 mi, collapse beyond it. Speed also
--      catches 10,099 short-distance (d<=100) impossible-speed rows that a
--      distance-only flag would MISS -> speed adds independent signal.
--
-- PROPOSED (pending owner approval BEFORE writing to §3.5 table / any pipe):
--   * is_extreme_distance (GLOBAL): trip_distance > 300 mi.
--       Anchored to: code-4 legit reach p999=237 (cutoff sits above it);
--       duration collapse at 300 mi (Q7); p9999=65 so 300 is far past any
--       percentile; ~2,120 rows (0.0045%). Alt (more aggressive): 250 mi,
--       but that clips the top of code-4's legit range.
--   * is_implausible_speed (GLOBAL): duration>0 AND speed > 100 mph (~12,242
--       rows). Catches short-trip/short-duration errors distance misses.
--   * Companion: dur_le_zero = 530,753 rows (broken timestamps; speed
--       uncomputable). Fold into the speed flag (dur<=0 OR speed>100) or a
--       separate is_nonpositive_duration flag — owner to choose.
--
-- Q8 NULLABILITY (verified 2026-06-01 — Phase 1 pre-flight):
--   total_rows (ALL 2025 rows) = 48,722,602  (= sum of Q5 per-file totals OK;
--     total - valid 47,319,644 = 1,402,958 = summed zero_dist OK — consistent).
--   NULL @ 11,611,894 each (~23.8% of all rows; null together = vendor block):
--     passenger_count, RatecodeID, store_and_fwd_flag, congestion_surcharge, Airport_fee
--   CONFIRMED 0 nulls (8): VendorID, tpep_pickup_datetime, tpep_dropoff_datetime,
--     trip_distance, payment_type, improvement_surcharge, total_amount, cbd_congestion_fee
--   UNCONFIRMED (7 — elided in Q8 wide output, not shown in UNPIVOT one-liner):
--     PULocationID, DOLocationID, fare_amount, extra, mta_tax, tip_amount, tolls_amount
--   NOTE: Q4 RatecodeID NULL=10,706,982 (valid base, trip_distance>0) vs Q8
--     11,611,894 (all rows) — NOT a contradiction; diff 904,912 = zero-dist rows
--     with null RatecodeID. Different denominators.
--   SCHEMA DECISION: declare Nullable() for the 5 confirmed-null + the 7
--     unconfirmed (Nullable is always quarantine-safe); the 8 confirmed-zero
--     stay non-nullable. A non-nullable declaration on a null column would
--     quarantine ~11.6M rows and silently shrink the p90 base.
--
-- Q9 cbd_congestion_fee DISTRIBUTION (owner-provided, 2026-06-01):
--   0.75  -> 34,904,938 (71.6%)  [flat charge]
--   0.00  -> 13,307,801 (27.3%)  [not charged]
--  -0.75  ->    509,663 (1.05%)  [reversal/refund]
--   off-schedule (1.25/1.5/0.25/1.75) -> ~200 rows total
--   p50 = p99 = p9999 = 0.75; max = 1.75 (2 rows). 0 nulls.
--   => effectively ternary {-0.75, 0, 0.75}; NO "high" tier. Matches the
--      published flat $0.75 NYC congestion charge (R22). The proposed
--      is_cbd_fee_high_low_distance flag is UNDEFINABLE -> DROPPED. The
--      cbd_congestion_fee COLUMN is retained in the schema (real, 0 nulls).
--   Flag-not-clean: these are investigative conveniences; they do NOT affect
--   the customer's p90 (computed over trip_distance > 0, independent of these).
-- =============================================================================
