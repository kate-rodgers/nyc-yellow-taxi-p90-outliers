# NYC Yellow Taxi — Trips Above the 90th Percentile in Distance

---

## 1. The Problem

A client asked:

> "Using NYC 'Yellow Taxi' Trips Data, give me all the trips over the 0.9 percentile in distance travelled for any of the parquet files you can find there."

This repo computes the 90th-percentile (p90) trip distance and returns the trips above it, using **Tinybird** as the analytical engine. It is built to be reproducible by anyone with a free Tinybird account.

---

## 2. Questions I Asked (and the answers)

Before building, I asked the client three clarifying questions. The answers shaped the design:

1. **What's driving this analysis?** → Identify outliers (GPS errors, fraud, billing irregularities). Design a one-time analysis, but document how I'd make it production-ready (reproducibility, logging, scheduling).
2. **p90 computed globally or per-month?** → My call, with reasoning; seasonality is a key consideration.
3. **Full trip records or a summary?** → Full records for investigation, then a summary table if time permits.

Closing alignment: scope to **a recent year of data**, handle known data-quality issues (zero-distance trips, nulls), and document assumptions + next steps.

*(Why this section exists: the exercise explicitly evaluates "the questions you ask and how you approach the problem.")*

---

## 3. Approach & Key Decisions

### 3.1 Percentile scope: **per-month**, not global
NYC taxi trip distances are seasonal (summer tourism, holiday travel, winter airport surges). A single global p90 would be dominated by high-volume months and mask month-specific anomalies. Computing p90 **per calendar month** means an outlier is judged against the *expected distribution at that time*. The endpoint also supports global if desired (see §3.4).

### 3.2 Data scope: **calendar year 2025** (Jan–Dec)
Chosen on four criteria, not just recency:
1. **Schema stability** — TLC added a `cbd_congestion_fee` column for **2025 data onward** (congestion pricing went live Jan 5, 2025). Calendar 2025 is a single, uniform schema regime; a window straddling Jan 2025 would mix schemas.
2. **Data maturity** — TLC publishes ~2 months in arrears and revises recent months; all of 2025 is settled.
3. **Full seasonal coverage** — 12 months supports the per-month design.
4. **Reproducibility** — "calendar year 2025" is unambiguous for a reviewer.

*Caveat:* Jan–Feb 2025 coincided with the congestion-pricing rollout + grace period (ended Mar 5, 2025), which may have shifted early-2025 trip patterns. Noted, not disqualifying.

### 3.3 Flag, don't clean
The client wants to *find* anomalies, so deleting dirty rows would discard the very records of interest. Instead, every record is **preserved** and tagged with **flag columns** computed in a Tinybird pipe. The p90 threshold is computed over the **valid base** (excludes zero/negative/null distance), but flagged rows remain queryable. See §5 for the flag table.

### 3.4 Parameterized output: "percentile X over base Y"
The endpoint exposes parameters so the analysis dial is easy to turn without editing SQL:
- `percentile` (default `0.9`) — the cutoff
- `base` (default `valid`) — population the percentile is computed over, selected via flags: `valid` | `all` | `anomalies`
- `month` (optional) — scope to one month
- `limit` / `offset` (default `1000` / `0`) — pagination (see note below)

This satisfies the literal ask (`percentile=0.9, base=valid`) **and** supports the investigation lens (`base=anomalies`) — see §7 for why that distinction matters.

> **"All the trips" — how full records are served.** The literal ask is "all the trips over p90," which is ~10% of ~47.3M valid rows ≈ **4.7M full records**. Returning millions of wide rows in a single JSON API response is neither possible nor sensible (endpoint response-size/row limits apply). So the endpoint returns **full trip records, paginated** — every column of each qualifying row, `LIMIT`/`OFFSET`-controlled (default 1,000), ordered for stable paging; a consumer pages through the complete set, or scopes to one `month`. For a single complete extract, the README documents the **S3 Sink** / `tb datasource export` path (§8). This honors "all the trips" without pretending a 4.7M-row response is a good API shape.

### 3.5 Percentile function
The per-month p90 is computed with an **exact** quantile by default. Local profiling (DuckDB, `exploration/02_per_month_profile.sql`) showed the approximate t-digest p90 lands within ~0.3% of exact on every 2025 month (e.g. Jan: 7.90 exact vs 7.8723 t-digest), so the approximation would be acceptable for outlier *detection* — but exact is inexpensive at this scale (~48M rows/year) and is **deterministic**, which matters for a reproducible API. In Tinybird (ClickHouse) the exact-interpolated function is **`quantileExactInclusive`** (R-7 / Type-7), which matches the DuckDB `quantile_cont` value reported in §7; plain `quantileExact` is discrete (nearest-rank) and would instead match DuckDB `quantile_disc`. On full-month 2025 data the two exact variants are identical (the cutoff lands on a real value), so the reported number is the same; we standardize on the interpolated definition for correctness. `quantileTDigest` (t-digest) and `quantileGK` (tunable accuracy) are documented as faster approximate options if data volume grows. *(See REFERENCES R11/R16/R17/R20/R21.)*

> **Note on the quantile parameter:** ClickHouse requires the quantile *level* to be a compile-time literal, so the parameterized `percentile` value is injected via Tinybird's SQL templating (substituted before the query reaches ClickHouse) rather than passed as a runtime variable. See §3.4 and the reproduction notes.

---

## 4. Data Source

- **Source:** NYC TLC Trip Record Data — https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page
- **Files:** `yellow_tripdata_2025-01.parquet` … `yellow_tripdata_2025-12.parquet`
- **URL pattern:** `https://d37ci6vzurychx.cloudfront.net/trip-data/yellow_tripdata_YYYY-MM.parquet`
- **Distance field:** `trip_distance` — "the elapsed trip distance in miles reported by the taximeter" (only distance field in the schema; it is meter-reported, not GPS-computed).
- **Disclaimer (TLC):** the data "was not created by the TLC" and TLC "makes no representations as to the accuracy of these data" — which is exactly why a data-quality/flagging step matters.

**Schema validation (local DuckDB pre-check, before ingestion):** All 12 × 2025 Parquet files were confirmed to share **one identical schema** (column names, types, and order) — a prerequisite on a schema-first platform like Tinybird. The check used **per-file** reads (`parquet_schema` footers + per-file `DESCRIBE`), deliberately *not* a single globbed `read_parquet('...2025-*.parquet')`: DuckDB by default unifies multiple files by column *position* off the first file [R5], which can silently mask a divergence in casing or names — exactly what this gate must catch [R6]. The SQL lives in `exploration/01_schema_validation.sql`.

**One correction surfaced:** the airport-fee column is **`Airport_fee`** (capital A) in the actual 2025 files, whereas the TLC data dictionary prints it lowercase (`airport_fee`). Because ClickHouse/Tinybird column names are case-sensitive, the data source declares **`Airport_fee`**. The `cbd_congestion_fee` column is present in every 2025 file and absent from every 2024 file, confirming the Jan-2025 schema boundary that anchors the calendar-2025 scope.

---

## 5. Data-Quality Flags

Every record is tagged with provable, observable flags. **The flags state facts; interpretations (fraud/GPS/billing) are hypotheses discussed in §7, not encoded in the data.** Thresholds were set from a local profile of the 12 × 2025 files (`exploration/03_data_quality.sql`), not guessed — see §5a for the evidence.

| Flag | Condition | What it provably means |
|------|-----------|------------------------|
| `is_zero_distance` | `trip_distance = 0` | Meter reported no distance |
| `is_negative_distance` | `trip_distance < 0` | Impossible value |
| `is_zero_distance_with_charge` | `trip_distance = 0 AND total_amount > 0` | Charged with no metered distance |
| `is_negative_amount` | `total_amount < 0 OR fare_amount < 0` | Negative money |
| `has_null_key_field` | null in distance / pickup / dropoff datetime | Missing critical field |
| `is_out_of_scope` | `toYear(pickup) <> 2025` | Pickup not in the analysis year (2025) |
| `is_nonpositive_duration` | `dropoff ≤ pickup` (duration ≤ 0) | Dropoff not after pickup; **gates all speed logic** |
| `is_extreme_distance` *(global)* | `trip_distance > 300` mi | Distance beyond any plausible metered NYC trip |
| `is_implausible_speed` *(global)* | `duration > 0 AND mph > 100` | Distance/time physically impossible |
| `exceeds_monthly_p90` *(per-month)* | `trip_distance >` that month's p90 over valid base | **The requested outlier set** |

`is_extreme_distance` and `is_implausible_speed` use **global** fixed thresholds (a meter/GPS error is not seasonal); only `exceeds_monthly_p90` is **per-month**. See below for thresholds, counts, and the overlap between the two error flags.

### 5a. Data-quality findings (from the local profile of the 12 × 2025 files)

Measured over **47,319,644** valid rows (`trip_distance > 0`); full SQL in `exploration/03_data_quality.sql`.

| Finding | Magnitude | Note |
|---|---|---|
| **Non-positive duration** (`dropoff ≤ pickup`) | **530,753 (~1.1%)** | **Headline structural issue.** Any duration/speed logic must handle this first (no division by zero/negative time). |
| Zero-distance trips | ~90k–153k per month (~2.6–3.4%) | Nearly all are also charged (`total_amount > 0`). |
| Negative distance | **0** | None in all of 2025. |
| Null distance / null pickup-dropoff datetime | **0 / 0** | Key fields are complete. |
| Negative amounts | ~49k–396k per month | Refunds / adjustments / voids encoded as negatives (see §7). |
| Out-of-scope rows | **29** (pickup not in 2025) | Flagged by `is_out_of_scope` (`toYear(pickup) <> 2025`): stray 2007/2008/2009/2024 timestamps inside the 2025 files. (A broader "pickup month ≠ file month" EDA measure found 214 incl. in-2025 cross-month strays; the shipped flag uses the simpler year test since the source filename is unavailable post-ingest.) |
| CBD congestion fee | effectively **{−0.75, 0, 0.75}** | Flat per-trip charge, no "high" tier (p50=p99=p9999=0.75); ~1% are −0.75 reversals; ~200 off-schedule rows. The proposed `is_cbd_fee_high_low_distance` flag was **dropped** (undefinable). Matches the published flat $0.75 NYC charge [R22]. |
| `is_extreme_distance` (`> 300` mi) | **2,120 (0.0045%)** | Implausibly long. |
| `is_implausible_speed` (`> 100` mph) | **12,242 (0.026%)** | Stronger error signal. |

**Threshold rationale (heuristics, not physical laws).** The two error thresholds are anchored to the data's own structure, not arbitrary:
- **`is_extreme_distance > 300 mi`** sits above the farthest *legitimate* rate-code category — by RatecodeID (per the TLC dictionary): code 4 (Nassau/Westchester) reaches p999 ≈ 237 mi, codes 2/3 (JFK/Newark) ≈ 31/48 mi — and past the point where trip durations stop being physical (the 300–500 mi band has a median duration of ~25 minutes). Even the 99.99th-percentile distance is only ~65 mi, so 300 is far into the implausible tail.
- **`is_implausible_speed > 100 mph`** reflects that 99.9% of trips average under ~47 mph (median ~9.5 mph — NYC congestion); a >100 mph *average* over an entire trip is not physically achievable on local roads.

These are **defensible heuristics, not physical laws** — in production a domain SME / business owner would set the operational limit. The distance threshold is deliberately low-stakes because it is **backstopped by the speed flag** (see overlap).

**Overlap — report the union, never the sum.** The two error flags overlap heavily: of the 2,120 extreme-distance rows, **2,054 (96.9%) are also implausible-speed**. So both-flagged = 2,054 and the **union = 12,308 distinct rows (~0.026%)** — *not* 2,120 + 12,242. **Speed is the stronger signal** (nearly a superset of extreme-distance, and it independently catches ~10,099 *short*-distance rows whose implied speed is impossible — which a distance-only rule misses); **distance is the intuitive, explainable lens** ("too far to be real") and is kept for that reason. `is_nonpositive_duration` is **disjoint** from `is_implausible_speed` by construction (speed requires `duration > 0`), so nothing double-counts.

**Effect on the answer: none.** The customer's p90 is computed over `trip_distance > 0` and **intentionally does not exclude these error flags** — their union is ~0.026% of valid rows, immaterial to the threshold, and excluding them would contradict the flag-don't-clean principle (the anomalies are exactly what the client wants to *find*). For consumers who want a cleaned population, the §3.4 `base` parameter could expose a stricter "exclude-errors" option (e.g. `valid_strict`) — documented as an option, not the default.

---

## 6. How to Reproduce

**Prerequisites:** a free Tinybird account and the Tinybird CLI (`curl https://tinybird.co | sh`). You'll run `tb login` *after* cloning (step 1 below), then export `TB_TOKEN` (a workspace token from the Tinybird UI → Tokens) and `TB_HOST` (`https://api.us-east.aws.tinybird.co` for the us-east AWS region) for the `curl` queries.

> **Use an empty/dedicated Tinybird workspace.** `tb deploy` reconciles the project against the target workspace; deploying into a workspace that already contains *other* data sources will surface them as deletions (Tinybird blocks dropping data sources without an explicit destructive-ops flag). A fresh workspace deploys cleanly — it simply creates `yellow_taxi_trips` and the two endpoints.

```bash
# 1. Clone, enter the project, and authenticate FROM INSIDE the clone
git clone https://github.com/kate-rodgers/nyc-yellow-taxi-p90-outliers.git
cd nyc-yellow-taxi-p90-outliers
tb login        # run this from inside the clone so it becomes your tracked
                # project folder — otherwise tb prompts an interactive
                # "untracked folder" confirmation that would stall reproduce.sh

# 2. Download + deploy + ingest the 12 monthly files (one script, Tinybird-only)
./scripts/reproduce.sh
```

`reproduce.sh` downloads the 12 × 2025 Parquet files from the public TLC URL, deploys the datasource + endpoints, truncates (so re-runs don't duplicate), and appends all 12 months. Expected final row count: **48,722,602**.

**Query the results:**

```bash
# Per-month p90 thresholds + counts (summary table), one month:
curl -s -H "Authorization: Bearer $TB_TOKEN" \
  "$TB_HOST/v0/pipes/p90_summary.json?month=202501" | python3 -m json.tool

# Full outlier trip records over Jan's p90 (the literal ask), paginated:
curl -s -H "Authorization: Bearer $TB_TOKEN" \
  "$TB_HOST/v0/pipes/trips_over_p90.json?month=202501&percentile=0.9&base=valid&limit=100" | python3 -m json.tool

# The investigation lens — data-quality anomalies for that month:
curl -s -H "Authorization: Bearer $TB_TOKEN" \
  "$TB_HOST/v0/pipes/trips_over_p90.json?month=202501&base=anomalies&limit=100" | python3 -m json.tool
```

> **Note on the `month` parameter (free-plan performance).** Both endpoints compute an **exact** per-month percentile (`quantileExactInclusive`) over ~47M rows. On Tinybird's **Free** plan (0.25 vCPU, 10-second query limit), scoping a call to one month with `?month=YYYYMM` prunes to a single monthly partition (~3.5–4.6M rows) and returns in ~1s. A single call spanning **all 12 months** exceeds the 10s limit on Free — so iterate by month, or see §8 for the production fix (a materialized view of the 12 thresholds, which makes the all-months call instant). The per-month results are identical either way; only the compute path differs.

---

## 7. Results & The Deeper Insight

> **Verified live (2026-06-02):** the deployed `p90_summary` endpoint returns `p90_distance = 7.9` for January with `trips_in_base = 3,384,341`, `trips_over_p90 = 337,453`, `pct_over_p90 = 9.971%` — matching the DuckDB pre-analysis exactly (`quantileExactInclusive` in Tinybird == `quantile_cont` in DuckDB). The per-month table below is from the local profile and is reproduced by the endpoint.

**Per-month p90 trip distance (calendar 2025, computed over the valid base `trip_distance > 0`).** These values are from the local pre-analysis (`exploration/02_per_month_profile.sql`), computed with DuckDB's `quantile_cont`. **January was verified live against the deployed Tinybird endpoint** (`quantileExactInclusive` returned the identical p90, valid-trip count, and over-p90 count — see the banner above); the remaining months use the same exact-interpolated function over the same valid base and reproduce identically when queried per month (`?month=YYYYMM`).

| Month (2025) | Valid trips | p90 distance (mi) | Trips over p90 | % over p90 |
|---|---:|---:|---:|---:|
| Jan | 3,384,341 | 7.90 | 337,453 | 9.97% |
| Feb | 3,477,771 | 7.45 | 347,645 | 10.00% |
| Mar | 4,041,507 | 8.30 | 403,995 | 10.00% |
| Apr | 3,879,129 | 8.47 | 387,652 | 9.99% |
| May | 4,450,723 | 8.90 | 445,070 | 10.00% |
| Jun | 4,188,053 | 8.99 | 418,496 | 9.99% |
| Jul | 3,775,196 | 9.08 | 377,399 | 10.00% |
| Aug | 3,468,897 | 9.65 | 346,798 | 10.00% |
| Sep | 4,126,536 | 9.10 | 412,433 | 10.00% |
| Oct | 4,303,109 | 9.10 | 427,930 | 9.95% |
| Nov | 4,072,012 | 8.98 | 406,620 | 9.99% |
| Dec | 4,152,341 | 8.89 | 414,945 | 9.99% |

**Why per-month matters (the data confirms it):** the p90 threshold swings from **7.45 mi (Feb)** to **9.65 mi (Aug)** — about a 30% seasonal range. A single global p90 would over-flag winter trips and under-flag summer ones; per-month thresholds judge each trip against its own season.

**Data-quality signals surfaced in the same pass** (full scan in §5a / `exploration/03_data_quality.sql`): zero-distance trips run ~90k–153k per month (~2.6–3.4%); negative distances are absent across all of 2025; maximum distances are implausibly large (276k–398k mi), which is why extreme distances are flagged rather than silently dropped. Grouping by actual pickup month also exposed a small number of **stray out-of-scope records** (timestamps in 2007, 2008, 2009, and Dec 2024 inside the 2025 files) — flagged via `is_out_of_scope`.

**The deeper insight (to present to the client):** "Trips over p90 distance" surfaces mostly **legitimately long trips** (airport runs, outer-borough trips) — not errors. The anomalies the client actually cares about (zero-distance-with-charge, negatives, distance/duration mismatches) often sit *elsewhere* in the distribution. So this deliverable does both: it returns the **literal p90 set** (`base=valid`), and — with one parameter change (`base=anomalies`) — surfaces the **data-quality anomalies** that more directly serve the stated goal of finding GPS errors / fraud / billing issues.

**A live example of why flagging beats cleaning.** Querying `trips_over_p90?month=202501&base=valid` ordered by distance, the very top rows are trips reporting **~276,000 miles in a 9-minute window** — physically impossible meter errors. They are correctly returned (we don't drop rows) **and** tagged `is_extreme_distance=1` and `is_implausible_speed=1`, so a consumer sees at a glance that the headline "longest trips" are errors, not record-setting journeys. A pipeline that silently cleaned these would have hidden exactly the anomalies the client asked to find; flagging keeps them visible and labelled. (Sample rows: `exploration/` profile and the endpoint output.)

---

## 8. Production Considerations / What I'd Do Next

*(The client asked for documentation of how I'd make this production-ready. This POC is a one-time analysis; the items below are how I'd operationalize it. They are described, not built — keeping the submission Tinybird-native and reproducible without extra infrastructure.)*

**Ingestion — replace manual upload with the Tinybird S3 connector.** Instead of `tb datasource append --file` for each month, define an S3 connection (`.connection` file + an IAM role Tinybird assumes) and point the data source at a bucket prefix; Tinybird auto-ingests matching files on deploy. New monthly TLC files dropped in the bucket are picked up without manual steps. *Why not in the POC:* the connector needs AWS IAM setup, which would add a third-party dependency and hurt reproducibility for a reviewer — so the POC uses direct upload and documents the connector here. (AWS account + S3 access were confirmed available; see internal notes.)

**Scheduling — refresh on the monthly cadence.** TLC publishes monthly, ~2 months in arrears. A scheduler (cron, AWS EventBridge/Step Functions, or Airflow) triggers the monthly ingest + a re-check of per-month thresholds. Because thresholds are computed per calendar month, only the new month's partition changes — existing months are immutable.

**Logging & monitoring — via Tinybird service data sources (verified names):**
- `tinybird.datasources_ops_log` — every ingest operation with `result` (`ok`/`error`), `rows`, and **`rows_quarantine`**. Alert if `result = 'error'` OR `rows_quarantine > 0` on an `append` (this is exactly the quarantine check that caught our nullability work — a non-zero value means rows are silently dropping).
- `tinybird.datasources_storage` — `rows`/`bytes` per data source by hour; alert as it approaches the plan's storage ceiling (10 GB on Free).
- `tinybird.pipe_stats_rt` (7-day, real-time; `duration`, `read_rows`, `status_code`) and `tinybird.endpoint_errors` (last 30 days) — endpoint latency/error monitoring. `tinybird.jobs_log` — track async ingest/copy/sink jobs.
- Wire any of these to an external alerter (SNS / PagerDuty / Datadog) via a scheduled query or sink.

**Schema evolution — forward-compatible by design.** TLC added `cbd_congestion_fee` in 2025; more columns will come. Tinybird's `.datasource` supports `FORWARD_QUERY` to transform the live schema to a new one without a breaking redeploy, so a future column addition doesn't require dropping and reloading. The nullability discipline used here (declare `Nullable()` for any column that can be null) also makes the source resilient to vendor gaps.

**Access control — scoped tokens.** The POC uses the workspace admin token for convenience. In production the published endpoints get a dedicated **READ-scoped token** (the `.pipe` `TOKEN <name> READ` directive auto-creates one) so consumers can read the endpoint without workspace-wide access. The admin token never leaves the operator.

**Bulk extract for "all the trips" — the S3 Sink.** The outlier set is ~4.7M full rows (≈10% of 47.3M valid). An API endpoint serves these **paginated** (see §6); for a complete one-shot extract, Tinybird's **S3 Sink** writes a data source or pipe result to S3 in CSV/NDJSON/**Parquet** on a schedule. *Constraint (verified):* the S3 Sink is a **Developer/Enterprise-plan** feature, not Free — so on the Free tier the complete extract is via pagination or `tb datasource export`; the Sink is the production path.

**Performance — precompute the monthly thresholds.** On the Free plan the per-month exact percentile over ~47M rows fits comfortably for a single month but exceeds the 10s query limit when one call spans all 12 months (the POC works around this with the `month` parameter). The production fix is a **materialized view** (or scheduled Copy pipe) that maintains the 12 per-month p90 thresholds in a tiny table; the outlier endpoint then joins each trip against ~12 precomputed rows instead of recomputing the quantile per request — making the all-months call instant and cheap, and removing the need to scope by month. This is the standard Tinybird pattern for turning a heavy aggregate into a fast endpoint.

**Robustness — leap years.** Any future per-day normalization must not assume fixed days-per-month (Feb 29 in 2024/2028). 2025 (this scope) is not a leap year, so no current impact; logged for when scope extends.

**Normalization (deferred).** Fee-per-mile or distance-vs-duration ratios would enable richer anomaly detection, but transforming raw values is deliberately out of scope here (flag, don't clean). The flag set already exposes the raw signals an analyst would normalize.

---

## 9. Repo Structure

```
nyc-yellow-taxi-p90-outliers/
├── README.md
├── tinybird/
│   ├── datasources/yellow_taxi_trips.datasource
│   ├── endpoints/trips_over_p90.pipe
│   └── endpoints/p90_summary.pipe
├── exploration/              # DuckDB local EDA (not the solution; see exploration/README.md)
│   ├── README.md
│   ├── 01_schema_validation.sql
│   ├── 02_per_month_profile.sql
│   └── 03_data_quality.sql
├── scripts/reproduce.sh
└── .gitignore   # excludes .tinyb and *.parquet
```

> **Note on `exploration/`:** I used DuckDB locally to validate schema consistency across the 12 monthly files and to profile distributions / data-quality issues *before* loading into Tinybird. This is included for transparency ("all the code you used") and is **not** part of the served solution — the Tinybird pipe is. The reproduction steps above use Tinybird only; you do not need DuckDB to reproduce the answer.

---

## 10. References

All links below were verified to resolve and are cited in the sections above.

**Data**
- **[R1]** NYC TLC Trip Record Data (dataset home, accuracy disclaimer, `cbd_congestion_fee` 2025+ note) — https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page
- **[R2]** NYC TLC Yellow Taxi data dictionary (field definitions) — https://www.nyc.gov/html/tlc/html/about/trip_record_data.shtml
- **[R3]** Parquet file URL pattern — `https://d37ci6vzurychx.cloudfront.net/trip-data/yellow_tripdata_YYYY-MM.parquet`
- **[R4]** NYC congestion pricing go-live (Jan 5, 2025) — https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page

**Tinybird / ClickHouse (the solution)**
- **[R7]** Tinybird CLI quickstart (Forward) — https://www.tinybird.co/docs/forward/get-started/quick-start
- **[R8]** Tinybird `tb datasource` commands — https://www.tinybird.co/docs/forward/commands/tb-datasource
- **[R10]** Tinybird service data sources (monitoring, for production section) — https://www.tinybird.co/docs/forward/monitoring/service-datasources
- **[R23]** Tinybird S3 connector (production auto-ingest) — https://guides.tinybird.co/docs/ingest/s3
- **[R24]** Tinybird S3 Sink (bulk export; Developer/Enterprise plan) — https://guides.tinybird.co/docs/forward/publish-data/sinks/s3-sink
- **[R11]** ClickHouse `quantileExact` (exact, discrete/nearest-rank) — https://clickhouse.com/docs/sql-reference/aggregate-functions/reference/quantileexact
- **[R13]** Tinybird `.tinyb` file — never commit (auth token) — https://www.tinybird.co/docs/forward/get-started/quick-start
- **[R16]** ClickHouse `quantile` (approximate, reservoir sampling) — https://clickhouse.com/docs/sql-reference/aggregate-functions/reference/quantile
- **[R17]** ClickHouse `quantileTDigest` (approximate, t-digest) — https://clickhouse.com/docs/sql-reference/aggregate-functions/reference/quantiletdigest
- **[R20]** ClickHouse `quantileExactInclusive` / `Exclusive` (exact, interpolated — Type-7, the function used) — https://clickhouse.com/docs/sql-reference/aggregate-functions/reference/quantileExactInclusive
- **[R21]** ClickHouse `quantileGK` (approximate, tunable accuracy) — https://clickhouse.com/docs/sql-reference/aggregate-functions/reference/quantileGK
- **[R22]** NYC TLC Taxi Fare — flat CBD congestion charge ($0.75) — https://www.nyc.gov/site/tlc/passengers/taxi-fare.page

**DuckDB (local EDA — see `exploration/`)**
- **[R5]** Combining Schemas (multi-file union-by-position default) — https://duckdb.org/docs/current/data/multiple_files/combining_schemas
- **[R6]** Querying Parquet Metadata (`parquet_schema`, per-file footer) — https://duckdb.org/docs/current/data/parquet/metadata
- **[R14]** `SET VARIABLE` / `getvariable` (parameterizes the data dir in `01_schema_validation.sql`) — https://duckdb.org/docs/current/sql/statements/set_variable.html

*(Full provenance with "what each source establishes" is maintained in the project `REFERENCES.md` registry.)*

---

## 11. AI Assistance & Tooling

This submission was developed with AI assistance, which the exercise
explicitly permits. In the interest of transparency:

- **Tools:** Claude (Anthropic), used via the Kiro agentic IDE, plus the
  Tinybird CLI and DuckDB (see `exploration/`).
- **What the AI helped with:** researching the NYC TLC data dictionary and
  Tinybird/DuckDB documentation, drafting and organizing this README and the
  Tinybird datafiles, and generating commands.
- **What I owned:** the clarifying questions asked of the client, the design
  decisions and their rationale (per-month percentile, single-year scope,
  flag-don't-clean, the parameterized endpoint), data-quality interpretation,
  and verification — every command was run and every result checked by me.
- All external sources consulted are listed in **References** (§10).
