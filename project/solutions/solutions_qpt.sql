-- ============================================================================
-- Эталонные решения практикума QPT (часть 1: qpt-01 .. qpt-04, уровень Medium-)
-- База: demo (bookings, SIZE=big)
-- ============================================================================

-- TASK qpt-01
-- Диагноз: выражение (book_date AT TIME ZONE 'Europe/Moscow')::date в WHERE
-- делает предикат не-sargable (даже индекс по book_date игнорируется), вызывая
-- Parallel Seq Scan всей bookings (~13 575 буферов shared hit+read).
-- Решение: переписать фильтр на полуинтервал TIMESTAMPTZ с поясом +03 и создать
-- составной индекс (book_date, total_amount).
-- Замер EXPLAIN (ANALYZE, BUFFERS):
--   было:  Gather Merge -> Sort -> Parallel Seq Scan on bookings, ~13 575 буферов
--   стало: Sort -> Bitmap Heap Scan -> Bitmap Index Scan, ~36 буферов (9 heap blocks)
CREATE INDEX idx_bookings_date_amount
    ON bookings.bookings (book_date, total_amount);

SELECT
    book_ref,
    book_date AT TIME ZONE 'Europe/Moscow' AS book_ts_msk,
    total_amount
FROM bookings.bookings
WHERE book_date >= TIMESTAMPTZ '2017-07-20 00:00:00+03'
  AND book_date <  TIMESTAMPTZ '2017-07-21 00:00:00+03'
  AND total_amount >= 600000
ORDER BY book_date, book_ref;

-- TASK qpt-02
-- Диагноз: внешний ключ tickets(book_ref) -> bookings(book_ref) в PostgreSQL
-- не индексируется автоматически. Ради 2 крупных бронирований планировщик строит
-- Parallel Hash Join с Parallel Seq Scan всех 2.95 млн строк tickets (~49 415 буферов
-- только на tickets, всего ~63 086 буферов).
-- Решение: создать B-tree индекс на bookings.tickets (book_ref).
-- Замер EXPLAIN (ANALYZE, BUFFERS):
--   было:  Parallel Hash Join + Parallel Seq Scan on tickets, ~63 086 буферов (tickets: 49 415)
--   стало: Nested Loop + Index Scan on tickets (loops=2), ~13 484 буфера (tickets: 9 буферов)
CREATE INDEX idx_tickets_book_ref
    ON bookings.tickets (book_ref);

SELECT
    b.book_ref,
    b.total_amount,
    t.ticket_no,
    t.passenger_name
FROM bookings.bookings AS b
JOIN bookings.tickets AS t
    ON t.book_ref = b.book_ref
WHERE b.total_amount >= 1210000
ORDER BY b.total_amount DESC, b.book_ref, t.ticket_no;

-- TASK qpt-03
-- Диагноз: flights уже читается по индексу flights_flight_no_scheduled_departure_key,
-- boarding_passes проверяется через Index Only Scan по boarding_passes_pkey, но
-- единственный индекс ticket_flights_pkey (ticket_no, flight_id) начинается с ticket_no.
-- Поиск по flight_id не использует префикс PK -> Parallel Seq Scan всех 8.39 млн строк
-- ticket_flights (~69 933 буфера на ticket_flights, всего ~70 250 буферов).
-- Решение: создать составной индекс (flight_id, fare_conditions) с ведущим flight_id.
-- Замер EXPLAIN (ANALYZE, BUFFERS):
--   было:  Hash Join + Parallel Seq Scan on ticket_flights, ~70 250 буферов
--   стало: Nested Loop + Index Scan on idx_ticket_flights_flight_fare, ~281 буфер (tf: 67)
CREATE INDEX idx_ticket_flights_flight_fare
    ON bookings.ticket_flights (flight_id, fare_conditions);

SELECT
    f.flight_id,
    (f.scheduled_departure AT TIME ZONE 'UTC')::date AS dep_date,
    tf.ticket_no,
    tf.fare_conditions,
    tf.amount
FROM bookings.flights AS f
JOIN bookings.ticket_flights AS tf
    ON tf.flight_id = f.flight_id
LEFT JOIN bookings.boarding_passes AS bp
    ON bp.flight_id = tf.flight_id
   AND bp.ticket_no = tf.ticket_no
WHERE f.flight_no = 'PG0118'
  AND f.status IN ('Arrived', 'Departed', 'On Time', 'Delayed')
  AND f.scheduled_departure >= TIMESTAMPTZ '2017-08-10 00:00:00+00'
  AND f.scheduled_departure <  TIMESTAMPTZ '2017-08-16 00:00:00+00'
  AND tf.fare_conditions = 'Business'
  AND bp.ticket_no IS NULL
ORDER BY f.scheduled_departure, tf.ticket_no;

-- TASK qpt-04
-- Диагноз: на bookings нет подходящего индекса под фильтр total_amount >= 500000
-- и порядок (book_date DESC, book_ref ASC), поэтому запрос делает Parallel Seq Scan
-- (~13 575 буферов) и полную сортировку Sort всех 8 165 подходящих строк под WindowAgg.
-- Решение: переписать запрос с ROW_NUMBER() на ORDER BY ... LIMIT 10 и создать
-- частичный индекс (book_date DESC, book_ref ASC) WHERE total_amount >= 500000.
-- Замер EXPLAIN (ANALYZE, BUFFERS):
--   было:  WindowAgg -> Gather Merge -> Sort -> Parallel Seq Scan, ~13 575 буферов
--   стало: Limit -> Index Scan (без узла Sort, ранняя остановка), 12 буферов
CREATE INDEX idx_bookings_high_value_latest
    ON bookings.bookings (book_date DESC, book_ref ASC)
    WHERE total_amount >= 500000;

SELECT
    book_ref,
    book_date AT TIME ZONE 'UTC' AS book_ts_utc,
    total_amount
FROM bookings.bookings
WHERE total_amount >= 500000
ORDER BY book_date DESC, book_ref ASC
LIMIT 10;


-- ============================================================================
-- Эталонные решения практикума QPT (часть 2: qpt-05 .. qpt-08, уровень Medium)
-- База: demo (bookings, SIZE=big), проверка при SET LOCAL work_mem = '4MB'
-- ============================================================================

-- TASK qpt-05
-- Диагноз: к CTE seg обращаются дважды (в outbound и inbound), поэтому
-- PostgreSQL 17 принудительно материализует все 7.92 млн строк соединения
-- flights + ticket_flights без проталкивания фильтров fare_conditions и списка
-- аэропортов, блокирует параллельный план над CTE Scan, сбрасывает буфер CTE
-- и хэш-таблицу на диск (temp written=52 143 блоков, ~407 МБ) и затем дважды
-- отбрасывает >98% строк фильтром на CTE Scan.
-- Решение: убрать материализуемый общий CTE без фильтров; за один параллельный
-- проход отфильтровать статус, бизнес-класс и 4 аэропорта, развернуть вылет/прилет
-- через CROSS JOIN LATERAL (VALUES ...) и посчитать агрегаты с FILTER.
-- Замер EXPLAIN (ANALYZE, BUFFERS) при work_mem = '4MB':
--   было:  CTE seg (Hash Join, Batches=2) + 2x CTE Scan, ~72 563 shared,
--          temp read=52 143 written=52 143 (~17.4 с)
--   стало: Finalize GroupAggregate -> Gather Merge -> Parallel Hash Join,
--          ~72 593 shared, temp written=0 (~1.0 с)
WITH hub_legs AS (
    SELECT
        v.airport_code,
        v.dir,
        tf.amount
    FROM bookings.flights AS f
    JOIN bookings.ticket_flights AS tf
        ON tf.flight_id = f.flight_id
    CROSS JOIN LATERAL (
        VALUES
            (f.departure_airport, 'dep'),
            (f.arrival_airport, 'arr')
    ) AS v(airport_code, dir)
    WHERE f.status = 'Arrived'
      AND tf.fare_conditions = 'Business'
      AND (
          f.departure_airport IN ('KZN', 'SVX', 'OVB', 'ROV')
          OR f.arrival_airport IN ('KZN', 'SVX', 'OVB', 'ROV')
      )
      AND v.airport_code IN ('KZN', 'SVX', 'OVB', 'ROV')
)
SELECT
    airport_code,
    COUNT(*) FILTER (WHERE dir = 'dep') AS dep_segments,
    COUNT(*) FILTER (WHERE dir = 'arr') AS arr_segments,
    SUM(amount) FILTER (WHERE dir = 'dep') AS dep_revenue,
    SUM(amount) FILTER (WHERE dir = 'arr') AS arr_revenue,
    SUM(amount) FILTER (WHERE dir = 'dep')
        - SUM(amount) FILTER (WHERE dir = 'arr') AS net_revenue_diff
FROM hub_legs
GROUP BY airport_code
HAVING COUNT(*) FILTER (WHERE dir = 'dep') > 0
   AND COUNT(*) FILTER (WHERE dir = 'arr') > 0
ORDER BY net_revenue_diff DESC, airport_code;

-- TASK qpt-06
-- Диагноз: внешний предикат WHERE q.ticket_no IN (...) не содержит ключ
-- партиционирования окна PARTITION BY bp.flight_id, поэтому планировщик не имеет
-- права протолкнуть фильтр внутрь WindowAgg. В итоге вычитываются все 58 279
-- страниц boarding_passes, сортируются 1.01 млн строк со сбросом на диск
-- (external merge Disk, temp written=5 217) и на Subquery Scan отбрасываются
-- 1 009 137 строк ради 8 итоговых.
-- Решение: сначала отобрать 8 строк целевых билетов по штатному индексу
-- boarding_passes_pkey (ticket_no, flight_id) и flights_pkey, а число посаженных
-- на найденных flight_id посчитать через LATERAL-агрегат, который использует
-- штатный уникальный индекс boarding_passes_flight_id_seat_no_key (или
-- boarding_passes_flight_id_boarding_no_key) в режиме Index Only Scan.
-- Замер EXPLAIN (ANALYZE, BUFFERS) при work_mem = '4MB':
--   было:  Subquery Scan -> WindowAgg -> Gather Merge -> Sort (Disk) ->
--          Parallel Seq Scan on boarding_passes, ~61 038 shared,
--          temp read=5 200 written=5 217 (~6.7 с)
--   стало: Nested Loop -> Index Scan (boarding_passes_pkey, flights_pkey) +
--          Index Only Scan (Heap Fetches: 0), 69 shared, temp written=0 (~1..15 мс)
WITH target_passes AS (
    SELECT
        bp.ticket_no,
        bp.flight_id,
        f.flight_no,
        bp.boarding_no
    FROM bookings.boarding_passes AS bp
    JOIN bookings.flights AS f
        ON f.flight_id = bp.flight_id
    WHERE bp.ticket_no IN ('0005432327186', '0005432327190')
      AND f.scheduled_departure >= TIMESTAMPTZ '2017-07-01 00:00:00+00'
      AND f.scheduled_departure <  TIMESTAMPTZ '2017-09-01 00:00:00+00'
)
SELECT
    tp.ticket_no,
    tp.flight_id,
    tp.flight_no,
    tp.boarding_no,
    cnt.boarded_on_flight,
    ROUND(tp.boarding_no * 100.0 / cnt.boarded_on_flight, 1) AS boarding_pct
FROM target_passes AS tp
CROSS JOIN LATERAL (
    SELECT COUNT(*) AS boarded_on_flight
    FROM bookings.boarding_passes AS bp2
    WHERE bp2.flight_id = tp.flight_id
) AS cnt
ORDER BY tp.ticket_no, tp.flight_id;

-- TASK qpt-07
-- Диагноз: в ticket_flights нет индекса с ведущим flight_id (первичный ключ
-- начинается с ticket_no), поэтому ради 368 летних рейсов запускается
-- Parallel Seq Scan всех 69 933 страниц ticket_flights (~70 104 shared буфера).
-- Обычный индекс (flight_id) без неключевых колонок дает ~80 236 случайных
-- обращений к разбросанным страницам кучи (~83 988 shared буферов).
-- Решение: создать покрывающий индекс (flight_id) INCLUDE (fare_conditions, amount),
-- обеспечивающий чистый Index Only Scan с Heap Fetches = 0.
-- Замер EXPLAIN (ANALYZE, BUFFERS) при work_mem = '4MB':
--   было (без индекса):      Parallel Seq Scan on ticket_flights, ~70 104 shared (~2.4 с)
--   промежуточно (без INC.): Index Scan on ticket_flights, ~83 988 shared (~0.7 с)
--   стало (INCLUDE):         Nested Loop -> Index Only Scan (Heap Fetches: 0),
--                            1 910 shared (~93 мс)
CREATE INDEX idx_ticket_flights_flight_covering
    ON bookings.ticket_flights (flight_id)
    INCLUDE (fare_conditions, amount);

SELECT
    f.flight_no,
    tf.fare_conditions,
    COUNT(*) AS segments_sold,
    SUM(tf.amount) AS cabin_revenue
FROM bookings.flights AS f
JOIN bookings.ticket_flights AS tf
    ON tf.flight_id = f.flight_id
WHERE f.flight_no IN ('PG0222', 'PG0223', 'PG0404', 'PG0405')
  AND f.scheduled_departure >= TIMESTAMPTZ '2017-06-01 00:00:00+00'
  AND f.scheduled_departure <  TIMESTAMPTZ '2017-09-01 00:00:00+00'
GROUP BY f.flight_no, tf.fare_conditions
ORDER BY f.flight_no, tf.fare_conditions;

-- TASK qpt-08
-- Диагноз: широкая таблица tickets (2.95 млн строк, 49 415 страниц, поля
-- passenger_name и contact_data jsonb) присоединяется и тащится в GROUP BY до
-- агрегации и отсечения LIMIT 10. При work_mem = '4MB' планировщик делает полный
-- Parallel Seq Scan всей tickets и сбрасывает многопроходный Parallel Hash Join
-- и внешнюю сортировку широких строк (width=91..157) на диск (~122 090 shared,
-- temp read=49 548 written=49 629 блоков, ~388 МБ).
-- Решение: соединить только flights и узкую ticket_flights, сгруппировать строго
-- по ключу tf.ticket_no, отобрать топ-10 через top-N heapsort в памяти и лишь
-- для 10 победителей выполнить точечный Index Scan по tickets_pkey.
-- Замер EXPLAIN (ANALYZE, BUFFERS) при work_mem = '4MB':
--   было:  Parallel Seq Scan on tickets (49 415 стр.) + Parallel Hash Join / Sort
--          с широким JSONB, ~122 090 shared, temp written=49 629 (~388 МБ)
--   стало: предагрегация narrow-ключей (Parallel Hash Join Batches=1 без spill) +
--          10x Index Scan on tickets_pkey (40 буферов tickets вместо 49 415),
--          ~72 691 shared, temp written=2 537 (пролив tickets исчез, -95% temp)
WITH top_tickets AS (
    SELECT
        tf.ticket_no,
        COUNT(*) AS flights_cnt,
        SUM(tf.amount) AS total_spend
    FROM bookings.flights AS f
    JOIN bookings.ticket_flights AS tf
        ON tf.flight_id = f.flight_id
    WHERE f.status = 'Arrived'
      AND f.scheduled_departure >= TIMESTAMPTZ '2017-07-01 00:00:00+00'
      AND f.scheduled_departure <  TIMESTAMPTZ '2017-08-01 00:00:00+00'
    GROUP BY tf.ticket_no
    ORDER BY flights_cnt DESC, total_spend DESC, tf.ticket_no
    LIMIT 10
)
SELECT
    t.ticket_no,
    t.passenger_name,
    t.contact_data ->> 'phone' AS phone,
    tt.flights_cnt,
    tt.total_spend
FROM top_tickets AS tt
JOIN bookings.tickets AS t
    USING (ticket_no)
ORDER BY tt.flights_cnt DESC, tt.total_spend DESC, t.ticket_no;


-- ============================================================================
-- Эталонные решения практикума QPT (часть 3: qpt-09 .. qpt-12, уровень Medium+)
-- База: demo (bookings, SIZE=big)
-- ============================================================================

-- TASK qpt-09
-- Диагноз: в таблице flights нет индекса под предикат status = 'Delayed' AND
-- actual_departure IS NULL, поэтому ради 41 задержанного рейса из 214 867 строк
-- каждые 15 секунд запускается Parallel Seq Scan всей flights (2 624 буфера на
-- flights, 2 728 буферов всего). Полный индекс на все строки flights весил бы
-- ~4.7 МБ и нарушил бюджет 128 КБ.
-- Решение: создать частичный (при желании еще и покрывающий через INCLUDE) B-tree
-- индекс только по активным задержкам WHERE status = 'Delayed' AND
-- actual_departure IS NULL. В индекс попадает всего 41 строка, его размер
-- pg_relation_size составляет 16 КБ (16 384 байта, в 8 раз меньше лимита 128 КБ).
-- Замер EXPLAIN (ANALYZE, BUFFERS):
--   было:  Limit -> Sort -> Nested Loop -> Gather -> Parallel Seq Scan on flights,
--          2 728 буферов shared hit (~83 мс)
--   стало: Limit -> Sort -> Hash Join -> Index Only Scan on idx_flights_active_delayed
--          (Heap Fetches: 0), 5 буферов shared hit+read (~0.8 мс; без INCLUDE - 45 буферов,
--          размер индекса также 16 КБ)
CREATE INDEX idx_flights_active_delayed
    ON bookings.flights (scheduled_departure, flight_id)
    INCLUDE (flight_no, departure_airport, arrival_airport)
    WHERE status = 'Delayed' AND actual_departure IS NULL;

SELECT
    f.flight_id,
    f.flight_no,
    f.departure_airport,
    ap.city ->> 'ru' AS departure_city,
    f.arrival_airport,
    f.scheduled_departure AT TIME ZONE 'UTC' AS scheduled_utc
FROM bookings.flights f
JOIN bookings.airports_data ap
    ON ap.airport_code = f.departure_airport
WHERE f.status = 'Delayed'
  AND f.actual_departure IS NULL
ORDER BY f.scheduled_departure, f.flight_id
LIMIT 10;

-- TASK qpt-10
-- Диагноз: обертка COALESCE(t.contact_data ->> 'email', '') вокруг JSONB-выражения
-- делает условие непригодным для стандартного функционального/GIN-индекса и сбивает
-- оценку селективности (rows=36 879 на воркер вместо 5 строк), а самого индекса по
-- contact_data в tickets нет. В итоге планировщик запускает Parallel Hash Join с
-- двумя полными сканированиями: Parallel Seq Scan по 2.95 млн строк tickets (49 415
-- буферов) и Parallel Seq Scan по 2.11 млн строк bookings (13 447 буферов).
-- Решение: убрать холостой COALESCE (так как среди искомых литералов нет пустой
-- строки '', а NULL IN (...) в WHERE так же отбрасывается), построить функциональный
-- B-tree индекс по ((contact_data ->> 'email')) и обновить статистику ANALYZE
-- bookings.tickets, чтобы планировщик увидел уникальность выражения и заменил
-- сканирование bookings на точечный Nested Loop по bookings_pkey.
-- (Альтернатива: частичный B-tree WHERE contact_data ? 'email' или GIN jsonb_path_ops
-- с @> сокращают чтение tickets с 49 415 до ~16-30 буферов.)
-- Замер EXPLAIN (ANALYZE, BUFFERS):
--   было:  Gather Merge -> Parallel Hash Join (Parallel Seq Scan on tickets +
--          Parallel Seq Scan on bookings), 63 052 буфера shared hit+read (~1.70 с)
--   стало: Incremental Sort -> Nested Loop (Index Scan on idx_tickets_contact_email +
--          Index Scan on bookings_pkey), 36 буферов shared hit+read (~4.0 мс)
CREATE INDEX idx_tickets_contact_email
    ON bookings.tickets ((contact_data ->> 'email'));

ANALYZE bookings.tickets;

SELECT
    t.contact_data ->> 'email' AS email,
    t.ticket_no,
    t.passenger_name,
    t.book_ref,
    b.book_date AT TIME ZONE 'UTC' AS book_utc,
    b.total_amount
FROM bookings.tickets t
JOIN bookings.bookings b
    ON b.book_ref = t.book_ref
WHERE t.contact_data ->> 'email' IN (
    'e.belova.07121974@postgrespro.ru',
    'ilya_krasnov_081985@postgrespro.ru',
    'zinaidaandreeva.111975@postgrespro.ru',
    'maksim-kulikov1961@postgrespro.ru',
    'v.gavrilov_081962@postgrespro.ru'
)
ORDER BY email, t.ticket_no;

-- TASK qpt-11
-- Диагноз: на ticket_flights нет индекса с ведущим flight_id (первичный ключ начинается
-- с ticket_no), поэтому оба коррелированных подзапроса (SubPlan 2 в Filter на 5
-- сегментах-кандидатах и SubPlan 1 в SELECT на 4 прошедших строках) выполняют
-- последовательный Seq Scan всех 8.39 млн строк ticket_flights 5 + 4 = 9 раз подряд,
-- попутно материализуя Seq Scan по flights с проливом в temp.
-- Решение: сначала точечно отобрать flight_id кандидатов по ведущему столбцу
-- ticket_flights_pkey (ticket_no IN (...)), за один параллельный проход по
-- ticket_flights посчитать AVG(amount) эконом-класса только для этих рейсов и
-- соединить результат с исходными сегментами и flights_pkey.
-- Замер EXPLAIN (ANALYZE, BUFFERS):
--   было:  Nested Loop + Materialize(Seq Scan flights) + SubPlan 2 (loops=5) +
--          SubPlan 1 (loops=4), 630 929 shared буферов, temp written=515 (~6.6 с)
--   стало: Nested Loop -> Finalize GroupAggregate -> Parallel Seq Scan on ticket_flights
--          (1 проход) + Index Scan on flights_pkey, 70 057 shared буферов,
--          temp written=0, 0 узлов SubPlan (~1.3 с)
WITH flight_economy_stats AS (
    SELECT
        tf.flight_id,
        AVG(tf.amount) AS avg_economy_amount
    FROM bookings.ticket_flights tf
    WHERE tf.fare_conditions = 'Economy'
      AND tf.flight_id IN (
          SELECT tf0.flight_id
          FROM bookings.ticket_flights tf0
          WHERE tf0.ticket_no IN (
              '0005432226078',
              '0005434190391',
              '0005434516087'
          )
            AND tf0.fare_conditions = 'Economy'
      )
    GROUP BY tf.flight_id
)
SELECT
    tf.ticket_no,
    f.flight_id,
    f.flight_no,
    f.scheduled_departure AT TIME ZONE 'UTC' AS departure_utc,
    tf.amount,
    ROUND(fes.avg_economy_amount, 2) AS flight_econ_avg
FROM bookings.ticket_flights tf
JOIN flight_economy_stats fes
    ON fes.flight_id = tf.flight_id
JOIN bookings.flights f
    ON f.flight_id = tf.flight_id
WHERE tf.ticket_no IN (
    '0005432226078',
    '0005434190391',
    '0005434516087'
)
  AND tf.fare_conditions = 'Economy'
  AND tf.amount > 1.05 * fes.avg_economy_amount
ORDER BY tf.ticket_no, f.flight_id;

-- TASK qpt-12
-- Диагноз: в исходном запросе сошлись три классические проблемы:
--   1) не-sargable фильтр (f.scheduled_departure AT TIME ZONE 'UTC')::date отрезает
--      второй столбец уникального индекса flights_flight_no_scheduled_departure_key,
--      заставляя вычитывать 2 772 записи индекса за весь год вместо 7 рейсов за сутки;
--   2) плоский джойн разной гранулярности seats (кресла борта) x ticket_flights (билеты)
--      размножает 7 рейсов до 338 244 промежуточных строк, а спасение через три
--      COUNT(DISTINCT ...) вызывает тяжелую внешнюю сортировку на диске (external merge
--      Disk: 8 888 КБ, temp read=3 415 written=3 425);
--   3) из-за размножения строк выручка вынесена в коррелированный SubPlan 1, который
--      7 раз подряд (loops=7) делает полный Seq Scan всех 8.39 млн строк ticket_flights
--      вдобавок к внешнему Parallel Seq Scan по ticket_flights.
-- Решение: переписать фильтр даты на полуинтервал TIMESTAMPTZ в UTC, развязать M:N
-- независимой предагрегацией seats по aircraft_code (9 строк в памяти), ticket_flights
-- и boarding_passes по flight_id без единого DISTINCT и SubPlan, и добавить ровно один
-- покрывающий индекс на bookings.ticket_flights (flight_id) INCLUDE (amount) (у таблицы
-- boarding_passes уже есть штатные индексы с ведущим flight_id).
-- Замер EXPLAIN (ANALYZE, BUFFERS):
--   было:  GroupAggregate (Incremental Sort external merge 8.9 МБ) + Parallel Seq Scan
--          ticket_flights + SubPlan 1 (Seq Scan ticket_flights, loops=7),
--          563 970 shared буферов, temp read=3 415 written=3 425 (~8.5 с)
--   стало: Bitmap Index Scan flights (7 строк) + Seq Scan seats (9 групп) +
--          Index Only Scan idx_tf_flight_amount (Heap Fetches: 0) +
--          Index Only Scan boarding_passes_flight_id_seat_no_key (Heap Fetches: 0),
--          93 shared буфера, temp written=0, 0 узлов SubPlan (~10 мс)
CREATE INDEX idx_tf_flight_amount
    ON bookings.ticket_flights (flight_id)
    INCLUDE (amount);

WITH target_flights AS (
    SELECT
        f.flight_id,
        f.flight_no,
        f.aircraft_code,
        f.scheduled_departure
    FROM bookings.flights f
    WHERE f.flight_no IN (
        'PG0107', 'PG0118', 'PG0168', 'PG0208', 'PG0222', 'PG0225', 'PG0417'
    )
      AND f.status <> 'Cancelled'
      AND f.scheduled_departure >= '2017-08-15 00:00:00+00'
      AND f.scheduled_departure <  '2017-08-16 00:00:00+00'
),
aircraft_capacity AS (
    SELECT
        s.aircraft_code,
        COUNT(*) AS seat_capacity
    FROM bookings.seats s
    GROUP BY s.aircraft_code
),
sales_by_flight AS (
    SELECT
        tf.flight_id,
        COUNT(*) AS sold_tickets,
        SUM(tf.amount) AS flight_revenue
    FROM bookings.ticket_flights tf
    WHERE tf.flight_id IN (SELECT flight_id FROM target_flights)
    GROUP BY tf.flight_id
),
boarded_by_flight AS (
    SELECT
        bp.flight_id,
        COUNT(*) AS boarded_cnt
    FROM bookings.boarding_passes bp
    WHERE bp.flight_id IN (SELECT flight_id FROM target_flights)
    GROUP BY bp.flight_id
)
SELECT
    tf.flight_id,
    tf.flight_no,
    tf.aircraft_code,
    tf.scheduled_departure AT TIME ZONE 'UTC' AS departure_utc,
    ac.seat_capacity,
    COALESCE(sf.sold_tickets, 0) AS sold_tickets,
    COALESCE(sf.flight_revenue, 0.00) AS flight_revenue,
    COALESCE(bf.boarded_cnt, 0) AS boarded_cnt,
    ROUND(
        100.0 * COALESCE(bf.boarded_cnt, 0)
        / NULLIF(ac.seat_capacity, 0),
        2
    ) AS load_factor_pct
FROM target_flights tf
JOIN aircraft_capacity ac
    ON ac.aircraft_code = tf.aircraft_code
LEFT JOIN sales_by_flight sf
    ON sf.flight_id = tf.flight_id
LEFT JOIN boarded_by_flight bf
    ON bf.flight_id = tf.flight_id
ORDER BY tf.scheduled_departure, tf.flight_id;
