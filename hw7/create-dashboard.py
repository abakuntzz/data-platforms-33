#!/usr/bin/env python3

import argparse
import getpass
import json
from html.parser import HTMLParser
from http.cookiejar import CookieJar
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPCookieProcessor, ProxyHandler, Request, build_opener


TITLE = "team33_user33"
DATASET_ID = 1  # Общий датасет public.taxi_small на учебном стенде


class CSRFInput(HTMLParser):
    token = ""

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "input" and attrs.get("name") == "csrf_token":
            self.token = attrs.get("value", "")


def csrf_token(response):
    parser = CSRFInput()
    parser.feed(response.read().decode())
    if not parser.token:
        raise RuntimeError("На странице Superset не найден CSRF-токен")
    return parser.token


def connect(base, user):
    opener = build_opener(ProxyHandler({}), HTTPCookieProcessor(CookieJar()))
    login_url = base + "/login/"
    with opener.open(login_url, timeout=20) as response:
        token = csrf_token(response)
    form = urlencode({
        "username": user, "password": getpass.getpass("Пароль Superset: "), "csrf_token": token,
    }).encode()
    request = Request(login_url, data=form, headers={"Referer": login_url})
    with opener.open(request, timeout=20) as response:
        if urlsplit(response.url).path.rstrip("/") == "/login":
            raise RuntimeError("Не удалось войти в Superset")
        token = csrf_token(response)

    def api(path, body=None, method=None):
        data = None if body is None else json.dumps(body).encode()
        headers = {"Accept": "application/json", "Referer": base + "/", "X-CSRFToken": token}
        if data is not None:
            headers["Content-Type"] = "application/json"
        request = Request(f"{base}/api/v1/{path}", data=data, headers=headers, method=method)
        with opener.open(request, timeout=30) as response:
            return json.load(response)

    return api


def layout(charts):
    positions = {
        "DASHBOARD_VERSION_KEY": "v2",
        "ROOT_ID": {"id": "ROOT_ID", "type": "ROOT", "children": ["GRID_ID"]},
        "GRID_ID": {"id": "GRID_ID", "type": "GRID", "children": [], "parents": ["ROOT_ID"]},
        "HEADER_ID": {"id": "HEADER_ID", "type": "HEADER", "meta": {"text": TITLE}},
    }
    for offset in range(0, len(charts), 2):
        row = charts[offset:offset + 2]
        row_id = f"ROW-{offset // 2 + 1}"
        positions["GRID_ID"]["children"].append(row_id)
        positions[row_id] = {
            "id": row_id, "type": "ROW", "children": [], "parents": ["ROOT_ID", "GRID_ID"],
            "meta": {"background": "BACKGROUND_TRANSPARENT"},
        }
        for chart_id, name in row:
            key = f"CHART-{chart_id}"
            positions[row_id]["children"].append(key)
            positions[key] = {
                "id": key, "type": "CHART", "children": [], "parents": ["ROOT_ID", "GRID_ID", row_id],
                "meta": {"chartId": chart_id, "sliceName": name, "width": 12 // len(row), "height": 40},
            }
    return json.dumps(positions)


def dimension(sql, label):
    return {"expressionType": "SQL", "sqlExpression": sql, "label": label}


def axis(column, **options):
    return {"x_axis": column, "groupby": [], "show_legend": False, **options}


def metric(name, sql, label):
    return {
        "expressionType": "SQL", "sqlExpression": sql, "label": label,
        "hasCustomLabel": True, "optionName": name,
    }


def main():
    parser = argparse.ArgumentParser(description="Публикация team33_user33 в учебном Superset")
    parser.add_argument("--url", default="http://127.0.0.1:28488")
    parser.add_argument("--user", default="student")
    args = parser.parse_args()
    base = args.url.rstrip("/")
    api = connect(base, args.user)

    dataset = api(f"dataset/{DATASET_ID}")["result"]
    if (dataset["schema"], dataset["table_name"]) != ("public", "taxi_small"):
        raise RuntimeError(f"Датасет {DATASET_ID} должен указывать на public.taxi_small")

    query = urlencode({"q": f"(filters:!((col:dashboard_title,opr:eq,value:{TITLE})))"})
    dashboards = api("dashboard/?" + query)["result"]
    if len(dashboards) > 1:
        raise RuntimeError(f"Найдено несколько дашбордов с названием {TITLE}")
    dashboard = dashboards[0] if dashboards else api(
        "dashboard/", {"dashboard_title": TITLE, "slug": TITLE, "published": False},
    )
    dashboard_id = dashboard["id"]
    existing = {
        chart["slice_name"]: chart["id"] for chart in api(f"dashboard/{dashboard_id}/charts")["result"]
    }

    day = dimension("CAST(pickup_day AS VARCHAR)", "Дата")
    hour = dimension("TO_CHAR(pickup_at, 'HH24:00')", "Час посадки")
    zone = dimension("CAST(pickup_zone_id AS VARCHAR)", "ID зоны посадки")
    passengers = dimension("CAST(passenger_count AS VARCHAR)", "Пассажиры в записи")
    trips = metric("trips", "COUNT(*)", "Поездки")
    revenue = metric("revenue", "ROUND(SUM(amount_cents)::numeric / 100, 2)", "Выручка, $")
    distance = metric("distance", "ROUND(AVG(trip_distance)::numeric, 2)", "Средняя дистанция, мили")
    specs = [
        ("team33 — поездки по дням", "echarts_timeseries_bar", day, [trips], [day, True],
         axis(day, x_axis_label_rotation=30)),
        ("team33 — поездки по часам посадки", "echarts_timeseries_line", hour, [trips], [hour, True],
         axis(hour)),
        ("team33 — топ-10 зон посадки", "echarts_timeseries_bar", zone, [trips], [trips, False],
         axis(zone, orientation="horizontal", row_limit=10, show_value=True,
              x_axis_sort=trips["label"], x_axis_sort_asc=True)),
        ("team33 — поездки по числу пассажиров", "pie", passengers, [trips], [trips, False],
         {"groupby": [passengers], "metric": trips, "donut": True, "label_type": "percent",
          "sort_by_metric": True, "show_legend": True}),
        ("team33 — дневные итоги", "table", day, [trips, revenue, distance], [day, True],
         {"query_mode": "aggregate", "groupby": [day], "column_config": {
             "Поездки": {"d3NumberFormat": ",d"},
             "Выручка, $": {"d3NumberFormat": ",.2f"},
             "Средняя дистанция, мили": {"d3NumberFormat": ".2f"},
         }}),
    ]

    charts = []
    for name, viz_type, column, metrics, sort, settings in specs:
        params = {
            "datasource": f"{DATASET_ID}__table", "viz_type": viz_type,
            "metrics": metrics, "row_limit": 100, "time_range": "No filter", **settings,
        }
        context = {
            "datasource": {"id": DATASET_ID, "type": "table"},
            "queries": [{
                "columns": [column], "metrics": metrics, "orderby": [sort], "row_limit": params["row_limit"],
            }],
            "form_data": params, "result_type": "full", "result_format": "json",
        }
        result = api("chart/data", {**context, "force": True})["result"]
        rows = result[0]["data"]
        if not rows:
            raise RuntimeError(f"График «{name}» не вернул данные")
        body = {
            "slice_name": name, "datasource_id": DATASET_ID, "datasource_type": "table", "viz_type": viz_type,
            "params": json.dumps(params), "query_context": json.dumps(context),
        }
        chart_id = existing.get(name)
        if chart_id is None:
            chart_id = api("chart/", {**body, "dashboards": [dashboard_id]})["id"]
        else:
            api(f"chart/{chart_id}", body, method="PUT")
        charts.append((chart_id, name))
        print(f"{name} — {len(rows)} строк")

    api(f"dashboard/{dashboard_id}", {
        "published": True, "slug": TITLE, "position_json": layout(charts),
    }, method="PUT")
    print(f"Откройте {base}/ и выберите Dashboards → {TITLE}")


if __name__ == "__main__":
    try:
        main()
    except HTTPError as exc:
        raise SystemExit(f"Superset вернул HTTP {exc.code}: {exc.url}") from None
    except (RuntimeError, URLError) as exc:
        raise SystemExit(str(exc)) from None
