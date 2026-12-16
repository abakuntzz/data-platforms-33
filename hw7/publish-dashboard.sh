#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
source ./hw7-env.sh

title=${1:-}
if [[ ! $title =~ ^user[a-zA-Z0-9_-]+$ ]]; then
    echo 'Передайте точное имя дашборда, например: bash publish-dashboard.sh user33' >&2
    exit 1
fi
[[ -x $HW7_VENV/bin/python && -s $HW7_HOME/admin-password ]] || {
    echo 'Сначала запустите prepare-superset.sh' >&2; exit 1;
}
if ! curl -fsS --connect-timeout 2 --max-time 5 "$SUPERSET_URL/health" >/dev/null; then
    echo 'Superset не отвечает; сначала запустите start-superset.sh' >&2
    exit 1
fi
export SUPERSET_ADMIN_PASSWORD
SUPERSET_ADMIN_PASSWORD=$(cat "$HW7_HOME/admin-password")
export DASHBOARD_TITLE="$title"
"$HW7_VENV/bin/python" ./create-dashboard.py
