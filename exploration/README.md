# exploration/ — local pre-analysis (DuckDB)

**This is not the solution. The Tinybird pipe is.**

These SQL scripts are the one-time local exploratory analysis I ran with
[DuckDB](https://duckdb.org/) **before** loading anything into Tinybird, to
validate the data on a schema-first platform and to set evidence-based
thresholds rather than guessing. They are included for transparency — the
exercise asks for "a repo with all the code you used" — not because the answer
depends on them.

**You do not need DuckDB to reproduce the result.** The top-level `README.md`
and `scripts/reproduce.sh` use Tinybird only. A reviewer can reproduce the p90
answer end-to-end without ever running anything in this folder.

## Why DuckDB for the EDA
- Reads Parquet natively with zero setup (no server, no container) — ideal for
  a quick local profiling pass over 12 monthly files.
- Lets me validate schema consistency and profile distributions locally before
  spending an ingestion cycle on a schema-first platform.

## What each script does

| Script | Purpose | Key findings (carried into the main README / datasource) |
|--------|---------|-----------------------------------------------------------|
| `01_schema_validation.sql` | Confirm the 12 × 2025 files share one identical schema (a gate before defining the Tinybird datasource). Uses **per-file** reads, deliberately *not* a globbed multi-file read — DuckDB unifies multi-file reads by column *position* off the first file, which can silently mask a casing/name divergence. | Schema uniform across all 12. Airport-fee column is `Airport_fee` (capital A), not the dictionary's lowercase. `cbd_congestion_fee` present in 2025, absent in 2024. |
| `02_per_month_profile.sql` | Per-month row counts + p90 `trip_distance`, computed three ways (exact-interpolated, exact-discrete, approximate t-digest) to quantify the exact-vs-approx gap. | p90 swings 7.45 mi (Feb) → 9.65 mi (Aug) — ~30% seasonal range, justifying per-month thresholds. Exact == approx within ~0.3%. |
| `03_data_quality.sql` | Measure data-quality magnitudes and profile the upper distance/speed tail to set the `is_extreme_distance` and `is_implausible_speed` thresholds (plausibility-anchored, not percentile-based). | ~1.1% non-positive-duration rows (headline); zero negative/null distances; extreme-distance > 300 mi and implausible-speed > 100 mph thresholds, overlapping ~96.9%. |

## How to run (optional, local only)

```bash
# DuckDB CLI (https://duckdb.org/docs/installation/)
# Edit the data_dir variable at the top of each script to point at your local
# copy of the downloaded Parquet files, then:
duckdb -f exploration/01_schema_validation.sql
duckdb -f exploration/02_per_month_profile.sql
duckdb -f exploration/03_data_quality.sql
```

Each script ends with a commented `RESULTS` block recording the actual output
from the run that informed the design decisions.
