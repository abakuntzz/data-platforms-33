#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
source ./hw7-env.sh

[[ -x $HW7_PYTHON ]] || { echo "Не найден Python из ДЗ4: $HW7_PYTHON" >&2; exit 1; }
mkdir -p "$HW7_HOME"
if [[ ! -x $HW7_VENV/bin/python ]]; then
    "$HW7_PYTHON" -m venv "$HW7_VENV"
fi

curl -fsSL https://raw.githubusercontent.com/apache/superset/6.1.0/requirements/base.txt \
    | sed '/^-e[[:space:]]/d' > "$HW7_HOME/superset-constraints.txt"
"$HW7_VENV/bin/python" -m pip install --quiet \
    -c "$HW7_HOME/superset-constraints.txt" \
    'apache_superset==6.1.0' 'pyhive[hive_pure_sasl]' rich cachetools
"$HW7_VENV/bin/python" -m pip check

if [[ ! -f $HW7_HOME/secret-key ]]; then
    "$HW7_VENV/bin/python" -c 'import secrets; print(secrets.token_urlsafe(48))' > "$HW7_HOME/secret-key"
fi
if [[ ! -f $HW7_HOME/admin-password ]]; then
    "$HW7_VENV/bin/python" -c 'import secrets; print(secrets.token_urlsafe(24))' > "$HW7_HOME/admin-password"
fi
chmod 600 "$HW7_HOME/secret-key" "$HW7_HOME/admin-password"
export SUPERSET_SECRET_KEY
SUPERSET_SECRET_KEY=$(cat "$HW7_HOME/secret-key")

"$HW7_VENV/bin/superset" db upgrade
if [[ ! -f $HW7_HOME/admin-created ]]; then
    "$HW7_VENV/bin/superset" fab create-admin \
        --username admin --firstname Team --lastname 33 \
        --email team33@example.invalid --password "$(cat "$HW7_HOME/admin-password")"
    touch "$HW7_HOME/admin-created"
fi
"$HW7_VENV/bin/superset" init
echo "Superset подготовлен в $HW7_HOME"
