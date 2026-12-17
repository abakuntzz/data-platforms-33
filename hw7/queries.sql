SELECT current_user, current_database();

SELECT pg_get_table_distributedby('public.taxi_small'::regclass) AS distribution,
       pg_total_relation_size('public.taxi_small') AS bytes;

SELECT gp_segment_id, count(*) AS trips
FROM public.taxi_small
GROUP BY gp_segment_id
ORDER BY gp_segment_id;

SELECT pickup_day, count(*) AS trips, round(sum(amount_cents)::numeric / 100, 2) AS revenue,
       round(avg(trip_distance)::numeric, 2) AS avg_distance
FROM public.taxi_small
GROUP BY pickup_day
ORDER BY pickup_day;

SELECT count(DISTINCT pickup_day) AS days, count(*) AS trips,
       round(sum(amount_cents)::numeric / 100, 2) AS revenue
FROM public.taxi_small;

SELECT to_char(pickup_at, 'HH24:00') AS pickup_hour, count(*) AS trips
FROM public.taxi_small
GROUP BY 1
ORDER BY 1;

SELECT pickup_zone_id, count(*) AS trips
FROM public.taxi_small
GROUP BY pickup_zone_id
ORDER BY trips DESC, pickup_zone_id
LIMIT 10;

SELECT passenger_count, count(*) AS trips
FROM public.taxi_small
GROUP BY passenger_count
ORDER BY passenger_count;
