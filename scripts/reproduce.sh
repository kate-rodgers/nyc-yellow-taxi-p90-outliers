#!/usr/bin/env bash
#
# reproduce.sh — NYC Yellow Taxi p90 outliers, end-to-end, Tinybird-only.
#
# A reviewer can run this with ONLY:
#   - a free Tinybird account + the Tinybird CLI (`curl https://tinybird.co | sh`)
#   - `tb login` already done (browser OAuth)
# No DuckDB, no AWS, no notebook required. The exploration/ folder is local EDA,
# not part of this path.
#
# Idempotent: truncates the data source before appending so re-runs do not
# duplicate rows (ClickHouse MergeTree append has no dedup).
#
# Usage:
#   chmod +x scripts/reproduce.sh
#   ./scripts/reproduce.sh
#
# Env (optional): set DATA_DIR to reuse already-downloaded files; otherwise a
# temp dir is used. TB_TOKEN/TB_HOST are only needed for the final curl check.

set -euo pipefail

DS="yellow_taxi_trips"
BASE_URL="https://d37ci6vzurychx.cloudfront.net/trip-data"
DATA_DIR="${DATA_DIR:-./taxi_data_2025}"
MONTHS=(01 02 03 04 05 06 07 08 09 10 11 12)

mkdir -p "$DATA_DIR"

echo "==> 1. Download the 12 x 2025 Parquet files (skips files already present)"
for m in "${MONTHS[@]}"; do
  f="${DATA_DIR}/yellow_tripdata_2025-${m}.parquet"
  if [ -f "$f" ]; then
    echo "    have 2025-${m}"
  else
    echo "    fetching 2025-${m}"
    curl -fsSL -o "$f" "${BASE_URL}/yellow_tripdata_2025-${m}.parquet"
  fi
done

echo "==> 2. Deploy the Tinybird project (datasource + endpoints)"
tb --cloud deploy

echo "==> 3. Truncate before load (idempotency — safe to re-run)"
tb --cloud datasource truncate "$DS" --yes

echo "==> 4. Append the 12 monthly files"
for m in "${MONTHS[@]}"; do
  echo "    appending 2025-${m}"
  tb --cloud datasource append "$DS" --file "${DATA_DIR}/yellow_tripdata_2025-${m}.parquet"
done

echo "==> 5. Verify row count (expect 48,722,602)"
tb --cloud datasource ls --match "$DS"

echo
echo "Done. Query the outlier endpoint (needs TB_TOKEN + TB_HOST exported):"
echo "  curl -s -H \"Authorization: Bearer \$TB_TOKEN\" \\"
echo "    \"\$TB_HOST/v0/pipes/trips_over_p90.json?percentile=0.9&base=valid\" | python3 -m json.tool"
echo
echo "TB_HOST for the us-east AWS region is: https://api.us-east.aws.tinybird.co"
echo "Get a read token from the Tinybird UI (Tokens) — never hard-code it."
