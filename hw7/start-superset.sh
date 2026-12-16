#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
source ./hw7-env.sh

[[ -x $HW7_VENV/bin/superset ]] || { echo 'Сначала запустите prepare-superset.sh' >&2; exit 1; }
[[ -s $HW7_HOME/secret-key ]] || { echo 'Не найден секретный ключ Superset' >&2; exit 1; }
export SUPERSET_SECRET_KEY
SUPERSET_SECRET_KEY=$(cat "$HW7_HOME/secret-key")

if curl -fsS --connect-timeout 2 --max-time 5 "$SUPERSET_URL/health" >/dev/null 2>&1; then
    echo "Superset уже работает: $SUPERSET_URL"
    exit 0
fi
if [[ -f $HW7_HOME/superset.pid ]]; then
    old_pid=$(cat "$HW7_HOME/superset.pid")
    if [[ $old_pid =~ ^[0-9]+$ ]] && kill -0 "$old_pid" 2>/dev/null; then
        echo "Процесс $old_pid существует, но /health не отвечает; проверьте $HW7_HOME/superset.log" >&2
        exit 1
    fi
fi

nohup "$HW7_VENV/bin/superset" run -h 127.0.0.1 -p "$HW7_PORT" --with-threads \
    > "$HW7_HOME/superset.log" 2>&1 &
echo $! > "$HW7_HOME/superset.pid"

for ((i=0; i<90; i++)); do
    if curl -fsS --connect-timeout 2 --max-time 5 "$SUPERSET_URL/health" >/dev/null 2>&1; then
        echo "Superset запущен: $SUPERSET_URL"
        exit 0
    fi
    sleep 2
done
echo "Superset не ответил за 3 минуты; последние строки журнала:" >&2
tail -40 "$HW7_HOME/superset.log" >&2
exit 1
