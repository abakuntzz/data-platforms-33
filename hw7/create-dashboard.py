#!/usr/bin/env python3

import json
import os
import sqlite3
import sys
from http.cookiejar import CookieJar
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import HTTPCookieProcessor, Request, build_opener

from pyhive import hive


BASE = os.environ["SUPERSET_URL"].rstrip("/")
TITLE = os.environ["DASHBOARD_TITLE"]
HOST = os.environ["HIVE_HOST"]
PORT = int(os.environ["HIVE_PORT"])
SNAPSHOT = os.path.join(os.environ["HW7_HOME"], "colours-stats.sqlite")
TOKEN = ""
CSRF = ""
OPENER = build_opener(HTTPCookieProcessor(CookieJar()))


def api(method, path, payload=None):
    data = None if payload is None else json.dumps(payload).encode("utf-8")
    headers = {"Accept": "application/json", "Referer": BASE + "/"}
    if data is not None:
        headers["Content-Type"] = "application/json"
    if TOKEN:
        headers["Authorization"] = "Bearer " + TOKEN
    if CSRF and method != "GET":
        headers["X-CSRFToken"] = CSRF
    request = Request(BASE + "/api/v1/" + path, data=data, headers=headers, method=method)
    try:
        with OPENER.open(request, timeout=60) as response:
            return json.load(response)
    except HTTPError as exc:
        body = exc.read().decode("utf-8", "replace")
        raise RuntimeError(f"API {method} {path}: HTTP {exc.code}: {body}") from exc
    except URLError as exc:
        raise RuntimeError(f"Superset недоступен: {exc}") from exc


def items(path):
    page = 0
    while True:
        query = quote(f"(page:{page},page_size:100)")
        response = api("GET", f"{path}/?q={query}")
        values = response.get("result", [])
        yield from values
        if len(values) < 100:
            break
        page += 1


def find_or_create(path, predicate, body):
    for item in items(path):
        if predicate(item):
            return int(item["id"])
    return int(api("POST", path + "/", body)["id"])


def metric(label, expression):
    return {
        "expressionType": "SQL",
        "sqlExpression": expression,
        "label": label,
        "hasCustomLabel": True,
        "optionName": "metric_" + label.lower().replace(" ", "_"),
    }


def chart(name, dataset_id, dashboard_id, viz_type, params):
    body = {
        "slice_name": name,
        "datasource_id": dataset_id,
        "datasource_type": "table",
        "viz_type": viz_type,
        "dashboards": [dashboard_id],
        "params": json.dumps({"datasource": f"{dataset_id}__table", "viz_type": viz_type, **params}),
    }
    for item in items("chart"):
        if item.get("slice_name") == name:
            chart_id = int(item["id"])
            api("PUT", f"chart/{chart_id}", body)
            return chart_id
    return int(api("POST", "chart/", body)["id"])


def layout(title, chart_ids):
    positions = {
        "DASHBOARD_VERSION_KEY": "v2",
        "ROOT_ID": {"id": "ROOT_ID", "type": "ROOT", "children": ["GRID_ID"]},
        "GRID_ID": {"id": "GRID_ID", "type": "GRID", "children": ["ROW-1"], "parents": ["ROOT_ID"]},
        "HEADER_ID": {"id": "HEADER_ID", "type": "HEADER", "meta": {"text": title}},
        "ROW-1": {
            "id": "ROW-1", "type": "ROW", "children": [],
            "parents": ["ROOT_ID", "GRID_ID"],
            "meta": {"background": "BACKGROUND_TRANSPARENT"},
        },
    }
    for index, (chart_id, name) in enumerate(chart_ids, 1):
        key = f"CHART-{index}"
        positions["ROW-1"]["children"].append(key)
        positions[key] = {
            "id": key, "type": "CHART", "children": [],
            "parents": ["ROOT_ID", "GRID_ID", "ROW-1"],
            "meta": {"chartId": chart_id, "sliceName": name, "width": 4, "height": 50},
        }
    return json.dumps(positions)


def write_snapshot(rows):
    os.makedirs(os.path.dirname(SNAPSHOT), mode=0o700, exist_ok=True)
    with sqlite3.connect(SNAPSHOT) as conn:
        conn.execute("""CREATE TABLE IF NOT EXISTS colours_stats_snapshot (
            colour TEXT PRIMARY KEY,
            row_count INTEGER NOT NULL,
            max_number INTEGER NOT NULL,
            sum_number INTEGER NOT NULL,
            avg_number REAL NOT NULL
        )""")
        conn.execute("DELETE FROM colours_stats_snapshot")
        conn.executemany(
            "INSERT INTO colours_stats_snapshot VALUES (?, ?, ?, ?, ?)",
            [(str(colour), int(count), int(maximum), int(total), float(average))
             for colour, count, maximum, total, average in rows],
        )
    os.chmod(SNAPSHOT, 0o600)


def main():
    conn = hive.Connection(host=HOST, port=PORT, username="hadoop", database="hw5")
    try:
        cursor = conn.cursor()
        cursor.execute("SELECT colour, row_count, max_number, sum_number, avg_number FROM colours_stats")
        rows = cursor.fetchall()
    finally:
        conn.close()
    if not rows:
        raise RuntimeError("Таблица Hive hw5.colours_stats пуста")
    print("Проверка Hive, строк:", len(rows), "данные:", rows)
    write_snapshot(rows)
    print("Локальный снимок:", SNAPSHOT)

    global TOKEN, CSRF
    login = api("POST", "security/login", {
        "username": "admin", "password": os.environ["SUPERSET_ADMIN_PASSWORD"],
        "provider": "db", "refresh": True,
    })
    TOKEN = login["access_token"]
    CSRF = api("GET", "security/csrf_token/")["result"]

    database_id = find_or_create(
        "database", lambda item: item.get("database_name") == "hw7-snapshot",
        {"database_name": "hw7-snapshot", "sqlalchemy_uri": "sqlite:////" + SNAPSHOT.lstrip("/"),
         "expose_in_sqllab": True, "allow_dml": False, "allow_ctas": False,
         "cache_timeout": -1},
    )
    dataset_id = find_or_create(
        "dataset", lambda item: item.get("table_name") == "colours_stats_snapshot",
        {"database": database_id, "table_name": "colours_stats_snapshot"},
    )
    dashboard_id = find_or_create(
        "dashboard", lambda item: item.get("dashboard_title") == TITLE,
        {"dashboard_title": TITLE, "published": True},
    )

    specs = [
        (f"{TITLE}: количество по цветам", "pie", {
            "groupby": ["colour"], "metric": metric("Количество", "SUM(row_count)"),
            "row_limit": 100, "show_legend": True,
        }),
        (f"{TITLE}: сумма чисел", "pie", {
            "groupby": ["colour"], "metric": metric("Сумма", "SUM(sum_number)"),
            "row_limit": 100, "show_legend": True,
        }),
        (f"{TITLE}: таблица статистики", "table", {
            "query_mode": "aggregate", "groupby": ["colour"],
            "metrics": [metric("Количество", "SUM(row_count)"),
                        metric("Максимум", "MAX(max_number)"),
                        metric("Среднее", "AVG(avg_number)")],
            "row_limit": 100,
        }),
    ]
    chart_ids = [(chart(name, dataset_id, dashboard_id, viz_type, params), name)
                 for name, viz_type, params in specs]
    api("PUT", f"dashboard/{dashboard_id}", {
        "dashboard_title": TITLE, "published": True,
        "position_json": layout(TITLE, chart_ids),
    })
    detail = api("GET", f"dashboard/{dashboard_id}")["result"]
    saved_layout = json.loads(detail["position_json"])
    actual_ids = {v.get("meta", {}).get("chartId") for v in saved_layout.values()
                  if isinstance(v, dict) and v.get("type") == "CHART"}
    expected_ids = {chart_id for chart_id, _ in chart_ids}
    if not expected_ids.issubset(actual_ids):
        raise RuntimeError(f"В дашборде не все графики: {actual_ids} вместо {expected_ids}")
    dashboard_url = f"{BASE}/superset/dashboard/{dashboard_id}/"
    print(f"Dashboard {TITLE}: {dashboard_url}")
    print("Графики:", chart_ids)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"ДЗ7 не завершено: {exc}", file=sys.stderr)
        sys.exit(1)
