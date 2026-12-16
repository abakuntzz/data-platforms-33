-- Источник: таблица Hive из ДЗ5.
SELECT colour, row_count, max_number, sum_number, avg_number
FROM hw5.colours_stats
ORDER BY colour;

SELECT colour, SUM(row_count) AS total_rows
FROM hw5.colours_stats
GROUP BY colour
ORDER BY colour;

SELECT colour, SUM(sum_number) AS total_number
FROM hw5.colours_stats
GROUP BY colour
ORDER BY colour;
