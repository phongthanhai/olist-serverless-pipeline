#!/usr/bin/env bash
# Day 5 "done when": Athena can query an empty Iceberg test table.
#
# Usage (from the repo root, after `terraform apply` in infra/terraform/foundation):
#   AWS_PROFILE=<your profile> ./infra/scripts/athena_smoke_test.sh
#
# Steps: drop leftovers -> create <audit db>.smoke_test (Iceberg, month() partition)
#        -> count = 0 -> insert one row -> count = 1 -> show column types -> drop + delete files.
# Idempotent: it starts by removing whatever a previous (possibly failed) run left behind,
# and it always ends with the table and its files gone.
set -euo pipefail

TF_DIR="$(cd "$(dirname "$0")/../terraform/foundation" && pwd)"
WG="$(terraform -chdir="$TF_DIR" output -raw athena_workgroup)"
LAKE="$(terraform -chdir="$TF_DIR" output -raw lake_bucket)"
DB="$(terraform -chdir="$TF_DIR" output -raw audit_database)"   # e.g. <username>_olist_audit
LOCATION="s3://${LAKE}/audit/smoke_test/"

run_query() {
  local sql="$1" id state
  id="$(aws athena start-query-execution --work-group "$WG" --query-string "$sql" \
        --query QueryExecutionId --output text)"
  while true; do
    state="$(aws athena get-query-execution --query-execution-id "$id" \
             --query QueryExecution.Status.State --output text)"
    case "$state" in
      SUCCEEDED) break ;;
      FAILED|CANCELLED)
        echo "Query $state: $sql" >&2
        aws athena get-query-execution --query-execution-id "$id" \
          --query QueryExecution.Status.StateChangeReason --output text >&2
        exit 1 ;;
      *) sleep 1 ;;
    esac
  done
  echo "$id"
}

first_value() {  # first column of the first data row (row 0 is the header)
  aws athena get-query-results --query-execution-id "$1" \
    --query 'ResultSet.Rows[1].Data[0].VarCharValue' --output text
}

cleanup() {
  run_query "DROP TABLE IF EXISTS ${DB}.smoke_test" > /dev/null
  aws s3 rm --recursive --quiet "$LOCATION"
}

expect_count() {
  local got
  got="$(first_value "$(run_query "SELECT count(*) FROM ${DB}.smoke_test")")"
  if [ "$got" != "$1" ]; then
    echo "FAIL: expected $1 rows, got $got" >&2
    exit 1
  fi
  echo "ok: count = $got"
}

echo "workgroup=$WG location=$LOCATION"
cleanup

run_query "CREATE TABLE ${DB}.smoke_test (
  id int,
  event_ts timestamp,
  amount decimal(10,2),
  note string)
PARTITIONED BY (month(event_ts))
LOCATION '${LOCATION}'
TBLPROPERTIES ('table_type' = 'ICEBERG')" > /dev/null
echo "ok: created ${DB}.smoke_test"

expect_count 0   # the Day 5 check: an empty table answers a query

run_query "INSERT INTO ${DB}.smoke_test VALUES
  (1, TIMESTAMP '2017-09-01 10:00:00', DECIMAL '19.90', 'hello')" > /dev/null
expect_count 1

echo "column types as Athena sees them:"
aws athena get-query-results \
  --query-execution-id "$(run_query "SELECT typeof(event_ts), typeof(amount) FROM ${DB}.smoke_test")" \
  --query 'ResultSet.Rows[1].Data[*].VarCharValue' --output text

cleanup
echo "ok: dropped ${DB}.smoke_test and deleted its files"
