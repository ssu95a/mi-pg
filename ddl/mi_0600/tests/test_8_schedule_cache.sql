-- Запускать в psql на тестовой БД: reset_schedule_cache сбрасывает расчёты всех дат.
-- Перед запуском установить MI_CACHE, MI_Cache_Api и MI_0600_Api.
\set ON_ERROR_STOP on
SET SESSION CHARACTERISTICS AS TRANSACTION ISOLATION LEVEL READ COMMITTED;

DO $$
DECLARE
   c_ns CONSTANT text := 'MI_0600.SCHEDULE';
   c_day CONSTANT date := DATE '2036-02-29';
   c_key CONSTANT text := '2036-02-29';
   l_now_day date := clock_timestamp()::date;
   l_use     integer;
   l_workday integer;
   l_begin   time;
   l_end     time;
   l_info    text;
   l_day     date;
   l_code    integer;
   l_error   varchar;
BEGIN
   -- При указании даты JDBC передаёт полночь. Обе границы включительны.
   CALL mi_cache_api.put_global_value(c_ns, c_key, p_cache_json =>
      '{"use":1,"workday":1,"beg":"00:00","end":"00:00"}');
   CALL mi_0600_api.get_schedule_config(l_use, l_workday, l_begin, l_end,
                                      l_info, l_day, l_code, l_error, c_day);
   IF l_code IS DISTINCT FROM 0 OR l_use IS DISTINCT FROM 1 OR l_workday IS DISTINCT FROM 1
      OR l_day IS DISTINCT FROM c_day OR l_begin IS DISTINCT FROM TIME '00:00'
      OR l_end IS DISTINCT FROM TIME '00:00'
      OR l_info::jsonb IS DISTINCT FROM
         '{"working":true,"resolvedDate":"2036-02-29","day_beg":"00:00","day_end":"00:00"}'::jsonb
   THEN
      RAISE EXCEPTION 'Границы рабочего окна или JSON отличаются от контракта: %', l_error;
   END IF;

   CALL mi_cache_api.put_global_value(c_ns, c_key, p_cache_json =>
      '{"use":1,"workday":1,"beg":"00:01","end":"18:00"}');
   CALL mi_0600_api.get_schedule_config(l_use, l_workday, l_begin, l_end,
                                      l_info, l_day, l_code, l_error, c_day);
   IF l_code IS DISTINCT FROM 0 OR l_begin IS NOT NULL OR l_end IS NOT NULL
      OR l_info::jsonb IS DISTINCT FROM
         '{"working":false,"reason":"noUsersOnDuty","resolvedDate":"2036-02-29"}'::jsonb
   THEN
      RAISE EXCEPTION 'Вне рабочего окна ожидается noUsersOnDuty: %', l_error;
   END IF;

   CALL mi_cache_api.put_global_value(c_ns, c_key, p_cache_json =>
      '{"use":1,"workday":0,"beg":null,"end":null}');
   CALL mi_0600_api.get_schedule_config(l_use, l_workday, l_begin, l_end,
                                      l_info, l_day, l_code, l_error, c_day);
   IF l_code IS DISTINCT FROM 0 OR l_workday IS DISTINCT FROM 0
      OR l_info::jsonb IS DISTINCT FROM
         '{"working":false,"reason":"nonWorkingDay","resolvedDate":"2036-02-29"}'::jsonb
   THEN
      RAISE EXCEPTION 'Для нерабочего дня ожидается nonWorkingDay: %', l_error;
   END IF;

   CALL mi_cache_api.put_global_value(c_ns, c_key, p_cache_json =>
      '{"use":0,"workday":null,"beg":null,"end":null}');
   CALL mi_0600_api.get_schedule_config(l_use, l_workday, l_begin, l_end,
                                      l_info, l_day, l_code, l_error, c_day);
   IF l_code IS DISTINCT FROM 0 OR l_use IS DISTINCT FROM 0
      OR l_workday IS NOT NULL OR l_begin IS NOT NULL OR l_end IS NOT NULL OR l_info IS NOT NULL
   THEN
      RAISE EXCEPTION 'Отключённое расписание вернуло лишние данные: %', l_error;
   END IF;

   -- Без даты должен использоваться текущий момент и ключ сегодняшнего дня.
   CALL mi_cache_api.put_global_value(c_ns, to_char(l_now_day::timestamp, 'YYYY-MM-DD'), p_cache_json =>
      '{"use":1,"workday":1,"beg":"00:00","end":"23:59"}');
   CALL mi_0600_api.get_schedule_config(l_use, l_workday, l_begin, l_end,
                                      l_info, l_day, l_code, l_error, NULL);
   IF l_code IS DISTINCT FROM 0 OR l_day IS DISTINCT FROM l_now_day
      OR (l_info::jsonb ->> 'working') IS DISTINCT FROM 'true'
   THEN
      RAISE EXCEPTION 'Вызов без даты не использовал расписание на сегодня: %', l_error;
   END IF;
END;
$$;

BEGIN;
CALL mi_0600_api.reset_schedule_cache();
ROLLBACK;

DO $$
DECLARE
   c_ns CONSTANT text := 'MI_0600.SCHEDULE';
   c_key CONSTANT text := '2036-02-29';
   l_use     integer;
   l_workday integer;
   l_begin   time;
   l_end     time;
   l_info    text;
   l_day     date;
   l_code    integer;
   l_error   varchar;
BEGIN
   IF mi_cache_api.get_global_json(c_ns, c_key) IS NOT NULL THEN
      RAISE EXCEPTION 'Откат вызова отменил автономный сброс кэша';
   END IF;

   CALL mi_0600_api.get_schedule_config(l_use, l_workday, l_begin, l_end,
                                      l_info, l_day, l_code, l_error, DATE '2036-02-29');
   IF l_code IS DISTINCT FROM 0 OR mi_cache_api.get_global_json(c_ns, c_key) IS NULL THEN
      RAISE EXCEPTION 'После промаха дневной расчёт не опубликован: %', l_error;
   END IF;

   CALL mi_cache_api.invalidate_global_key(c_ns, c_key);
END;
$$;

RESET default_transaction_isolation;
\echo MI_0600_SCHEDULE_CACHE=PASS
