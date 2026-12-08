SELECT current_user, current_database();
SELECT current_user = :'db_user' AND current_database() = :'db_name' AS connection_ok
\gset
\if :connection_ok
\else
DO $$ BEGIN RAISE EXCEPTION 'Проверьте пользователя и базу данных'; END $$;
\endif

BEGIN;
SET LOCAL search_path TO pg_catalog;
SET LOCAL DateStyle TO 'ISO, YMD';
SET LOCAL client_min_messages TO warning;
SELECT pg_advisory_xact_lock(hashtext(:'team'), hashtext(:'prefix')) AS load_lock
\gset

DROP EXTERNAL TABLE IF EXISTS :"team".:"ext";
CREATE EXTERNAL TABLE :"team".:"ext" (:external_columns)
LOCATION (:'source_uri')
FORMAT 'CSV' (HEADER)
ENCODING 'UTF8';

SELECT count(*) AS external_rows, count(*) = :csv_rows AS external_ok
FROM :"team".:"ext"
\gset
\echo 'Строк в CSV' :csv_rows 'Строк во внешней таблице' :external_rows 'Байт в CSV' :csv_bytes
\if :external_ok
\else
DO $$ BEGIN RAISE EXCEPTION 'Число строк во внешней таблице отличается от CSV'; END $$;
\endif

DROP TABLE IF EXISTS :"team".:"daily";
DROP TABLE IF EXISTS :"team".:"taxi";
CREATE TABLE :"team".:"taxi" (:table_columns) DISTRIBUTED BY (pickup_at, pickup_location_id);
INSERT INTO :"team".:"taxi" SELECT :select_columns FROM :"team".:"ext";

WITH segment_rows AS (
    SELECT gp_segment_id, count(*) AS trips, count(*) FILTER (WHERE pickup_at IS NULL) AS undated_trips
    FROM :"team".:"taxi"
    GROUP BY gp_segment_id
)
SELECT coalesce(sum(trips), 0)::bigint AS loaded_rows,
       coalesce(sum(undated_trips), 0)::bigint AS undated_trips,
       coalesce(jsonb_object_agg(gp_segment_id, trips ORDER BY gp_segment_id), '{}'::jsonb) AS distribution,
       coalesce(round(max(trips)::numeric / min(trips), 3), 0) AS skew,
       coalesce(sum(trips) = :csv_rows AND max(trips) <= 2 * min(trips), false)
       AND count(*) = (
           SELECT count(*) FROM gp_segment_configuration WHERE role = 'p' AND content >= 0
       ) AS load_ok
FROM segment_rows
\gset
\echo 'Строк во внутренней таблице' :loaded_rows
\echo 'Строк по сегментам' :distribution 'Отношение максимума к минимуму' :skew
\if :load_ok
\else
DO $$ BEGIN RAISE EXCEPTION 'Проверьте число строк и распределение по сегментам'; END $$;
\endif

\echo 'Пять самых загруженных часов суток'
SELECT extract(hour FROM pickup_at)::integer AS pickup_hour,
       count(*) AS trips,
       round(avg(trip_distance), 2) AS avg_distance
FROM :"team".:"taxi"
WHERE pickup_at IS NOT NULL
GROUP BY 1
ORDER BY trips DESC, pickup_hour
LIMIT 5;

SELECT max(attname::text) FILTER (WHERE replace(lower(attname), '_', '') = 'locationid') AS zone_key,
       max(attname::text) FILTER (WHERE lower(attname) = 'zone') AS zone_name
FROM pg_attribute
WHERE attrelid = 'public.taxi_zones'::regclass AND attnum > 0 AND NOT attisdropped
\gset
\echo 'Десять самых популярных зон посадки'
SELECT t.pickup_location_id, z.:"zone_name" AS zone,
       count(*) AS trips, round(sum(t.total_amount), 2) AS revenue
FROM :"team".:"taxi" AS t
LEFT JOIN public.taxi_zones AS z ON z.:"zone_key"::integer = t.pickup_location_id
GROUP BY 1, 2
ORDER BY trips DESC, t.pickup_location_id
LIMIT 10;

CREATE TABLE :"team".:"daily" AS
SELECT pickup_at::date AS trip_day,
       count(*) AS trips,
       sum(total_amount) AS revenue,
       avg(trip_distance) AS avg_distance
FROM :"team".:"taxi"
WHERE pickup_at IS NOT NULL
GROUP BY 1
DISTRIBUTED BY (trip_day);

\echo 'Первые пять дней витрины'
SELECT trip_day, trips, round(revenue, 2) AS revenue, round(avg_distance, 2) AS avg_distance
FROM :"team".:"daily"
ORDER BY trip_day
LIMIT 5;

SELECT count(*) AS daily_rows, coalesce(sum(trips), 0)::bigint AS daily_trips
FROM :"team".:"daily"
\gset
SELECT pg_total_relation_size(format('%I.%I', :'team', :'taxi')) AS taxi_bytes,
       pg_total_relation_size(format('%I.%I', :'team', :'daily')) AS daily_bytes
\gset
\echo 'Дней в витрине' :daily_rows 'Поездок в витрине' :daily_trips 'Поездок без даты посадки' :undated_trips
\echo 'Размер таблицы поездок в байтах' :taxi_bytes 'Размер витрины в байтах' :daily_bytes

SELECT :daily_trips::bigint + :undated_trips::bigint = :csv_rows
       AND :taxi_bytes + :daily_bytes <= 1000000000 AS daily_ok
\gset
\if :daily_ok
\else
DO $$ BEGIN RAISE EXCEPTION 'Проверьте число поездок в витрине и лимит размера данных'; END $$;
\endif

ANALYZE :"team".:"taxi";
ANALYZE :"team".:"daily";
DROP EXTERNAL TABLE :"team".:"ext";
COMMIT;
