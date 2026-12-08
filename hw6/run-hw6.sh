#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
team=${TEAM:-team33}
prefix=${TABLE_PREFIX:-$team}
if ! command -v psql >/dev/null 2>&1; then
    source /usr/cloudberry-db/cloudberry-env.sh
fi
export PGHOST=${PGHOST:-team-05-nn}
export PGUSER=${PGUSER:-$team}
export PGDATABASE=${PGDATABASE:-idp}

if [[ ! $team =~ ^team[0-9]{2}$ || ! $prefix =~ ^${team}(_[a-z0-9_.-]+)?$ || ${#prefix} -gt 57 ]]; then
    printf 'Укажите TEAM в формате teamNN и TABLE_PREFIX в формате teamNN или teamNN_логин.\n' >&2
    exit 1
fi

gpfdist_root=${GPFDIST_ROOT:-/srv/gpfdist}
gpfdist_url=${GPFDIST_URL:-gpfdist://$(hostname):8081}
csv_source=${CSV_SOURCE:-$gpfdist_root/taxi_small.csv}
staged_csv=$(mktemp "$gpfdist_root/$team/${prefix}_load_XXXXXXXX")
psql_pid=
cancel_status=0

cancel_load() {
    cancel_status=$1
    if [[ -n $psql_pid ]]; then
        kill -TERM "$psql_pid" 2>/dev/null || true
    fi
}

trap 'rm -f -- "$staged_csv"' EXIT
trap 'cancel_load 130' INT
trap 'cancel_load 143' TERM
cp -- "$csv_source" "$staged_csv"

metadata=$(python3 - "$staged_csv" <<'PY'
import csv
import re
import sys
from pathlib import Path

aliases = {
    'vendorid': 'vendor_id',
    'ratecodeid': 'rate_code_id',
    'tpeppickupdatetime': 'pickup_at',
    'lpeppickupdatetime': 'pickup_at',
    'pickupdatetime': 'pickup_at',
    'tpepdropoffdatetime': 'dropoff_at',
    'lpepdropoffdatetime': 'dropoff_at',
    'dropoffdatetime': 'dropoff_at',
    'pulocationid': 'pickup_location_id',
    'pickupzoneid': 'pickup_location_id',
    'dolocationid': 'dropoff_location_id',
}
types = {
    'pickup_day': 'date',
    'amount_cents': 'numeric',
    'pickup_at': 'timestamp',
    'dropoff_at': 'timestamp',
    'pickup_location_id': 'integer',
    'dropoff_location_id': 'integer',
    'vendor_id': 'numeric',
    'rate_code_id': 'numeric',
    'payment_type': 'numeric',
    'passenger_count': 'numeric',
    'trip_distance': 'numeric',
    'fare_amount': 'numeric',
    'extra': 'numeric',
    'mta_tax': 'numeric',
    'tip_amount': 'numeric',
    'tolls_amount': 'numeric',
    'improvement_surcharge': 'numeric',
    'total_amount': 'numeric',
    'congestion_surcharge': 'numeric',
    'airport_fee': 'numeric',
}
required = {'pickup_at', 'pickup_location_id', 'trip_distance', 'total_amount'}
path = Path(sys.argv[1])

with path.open(encoding='utf-8-sig', newline='') as source:
    reader = csv.reader(source, strict=True)
    header = next(reader, [])
    columns = []
    for field in header:
        name = re.sub(r'[^a-z0-9]+', '_', field.lower()).strip('_')
        columns.append(aliases.get(name.replace('_', ''), name))

    if len(set(columns)) != len(columns) or any(not name or len(name) > 63 for name in columns):
        sys.exit('Некорректные или повторяющиеся имена столбцов CSV.')
    missing = required.difference(columns)
    if 'amount_cents' in columns:
        missing.discard('total_amount')
    if missing:
        sys.exit(f'В CSV отсутствуют столбцы: {", ".join(sorted(missing))}')

    rows = 0
    for row in reader:
        if len(row) != len(columns):
            sys.exit(f'Строка CSV {reader.line_num}: ожидалось {len(columns)} полей, получено {len(row)}.')
        rows += 1

if rows == 0:
    sys.exit('В CSV нет поездок.')

external_columns = []
table_columns = []
select_columns = []
for name in columns:
    identifier = f'"{name}"'
    data_type = types.get(name, 'text')
    external_columns.append(f'{identifier} text')
    table_columns.append(f'{identifier} {data_type}')
    if data_type == 'text':
        select_columns.append(identifier)
    else:
        select_columns.append(f"NULLIF({identifier}, '')::{data_type}")

# В учебном CSV сумма хранится в центах. Исходное поле также сохраняем.
if 'total_amount' not in columns:
    table_columns.append('"total_amount" numeric')
    select_columns.append("NULLIF(\"amount_cents\", '')::numeric / 100")

print(rows, path.stat().st_size)
print(', '.join(external_columns))
print(', '.join(table_columns))
print(', '.join(select_columns))
PY
)
{
    read -r csv_rows csv_bytes
    read -r external_columns
    read -r table_columns
    read -r select_columns
} <<< "$metadata"
chmod a+r "$staged_csv"

if (( cancel_status )); then
    exit "$cancel_status"
fi

psql -X --set=ON_ERROR_STOP=1 --pset=pager=off \
    --set="team=$team" --set="prefix=$prefix" \
    --set="db_user=$PGUSER" --set="db_name=$PGDATABASE" \
    --set="ext=${prefix}_ext" --set="taxi=${prefix}_taxi" --set="daily=${prefix}_daily" \
    --set="source_uri=${gpfdist_url%/}/$team/${staged_csv##*/}" \
    --set="csv_rows=$csv_rows" --set="csv_bytes=$csv_bytes" \
    --set="external_columns=$external_columns" --set="table_columns=$table_columns" \
    --set="select_columns=$select_columns" --file="$script_dir/load.sql" &
psql_pid=$!

if (( cancel_status )); then
    cancel_load "$cancel_status"
fi
psql_status=0
wait "$psql_pid" || psql_status=$?
trap '' INT TERM
if (( cancel_status && psql_status )); then
    wait "$psql_pid" 2>/dev/null || exit "$cancel_status"
    psql_status=0
fi
if (( psql_status )); then
    exit "$psql_status"
fi

rm -- "$staged_csv"
trap - EXIT
printf 'Временный CSV удалён.\n'
