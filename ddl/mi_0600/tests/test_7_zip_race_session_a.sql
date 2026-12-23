-- Запускать в psql от того же пользователя, что и сессию B.
-- Использовать тестовую БД без других потребителей очереди 602/604/612.
-- В случае прерывания после первого COMMIT выполнить ROLLBACK в обеих
-- сессиях, затем выполнить заключительный DELETE в сессии A.
\set ON_ERROR_STOP on

SELECT gen_random_uuid() AS smoke_run
\gset
SELECT set_config('mi_0600_test.run_uuid', :'smoke_run', false);

BEGIN ISOLATION LEVEL READ COMMITTED;

DO $$
DECLARE
   l_run         uuid := current_setting('mi_0600_test.run_uuid')::uuid;
   l_delivery    uuid;
   l_name        varchar;
   l_zip         bytea := decode(
      '504B03041400000000000000210012006154060000000600000007000000646F632E786D6C3C646F632F3E'
      || '504B0102140314000000000000002100120061540600000006000000070000000000000000000000800100000000646F632E786D6C'
      || '504B05060000000001000100350000002B0000000000', 'hex');
   l_queue_start timestamptz;
   l_req_id      numeric;
   l_itm_id      numeric;
   l_saved_count numeric;
   l_ret_code    integer;
   l_ret_info    varchar;
BEGIN
   SELECT coalesce(min(created_at), clock_timestamp()) - interval '1 minute'
     INTO l_queue_start
     FROM xxi.mi_0600;

   FOR l_number IN 1..2 LOOP
      l_name := format('SMOKE_RACE_%s_%s.zip', l_run, l_number);
      l_delivery := CASE WHEN l_number = 1 THEN l_run ELSE gen_random_uuid() END;
      CALL mi_0600_inbox_api.receive_archive(
         602, l_name, l_zip, octet_length(l_zip), 1, ARRAY['doc.xml']::varchar[],
         l_delivery, gen_random_uuid(), l_req_id, l_itm_id, l_saved_count, l_ret_code, l_ret_info
      );
      IF l_ret_code IS DISTINCT FROM 0 OR l_req_id IS NULL OR l_itm_id IS NULL
         OR l_saved_count IS DISTINCT FROM 1
      THEN
         RAISE EXCEPTION 'Не удалось создать архив %: %', l_name, l_ret_info;
      END IF;

      UPDATE xxi.mi_0600
         SET created_at = l_queue_start + l_number * interval '1 second'
       WHERE itm_id = l_itm_id;
   END LOOP;
END;
$$;

\echo Передайте этот UUID сессии B: :smoke_run
\prompt 'Запустите test_7_zip_race_session_b.sql. Когда B ждёт регистрации, нажмите Enter в A: ' smoke_continue

DO $$
DECLARE
   l_application_name text := 'mi0600-race-b:' || current_setting('mi_0600_test.run_uuid');
BEGIN
   PERFORM pg_stat_clear_snapshot();
   IF NOT EXISTS (
      SELECT 1 FROM pg_stat_activity s
       WHERE s.application_name = l_application_name
         AND pg_backend_pid() = ANY(pg_blocking_pids(s.pid))
   ) THEN
      RAISE EXCEPTION 'Сессия B не ждёт сессию A. Гонка регистрации не воспроизведена';
   END IF;
END;
$$;

COMMIT;

BEGIN ISOLATION LEVEL READ COMMITTED;

DO $$
DECLARE
   l_expected_name varchar := format('SMOKE_RACE_%s_1.zip', current_setting('mi_0600_test.run_uuid'));
   l_itm_id        numeric;
   l_inf_id        numeric;
   l_name          varchar;
   l_zip           bytea;
BEGIN
   CALL mi_0600_api.take_Zip(l_itm_id, l_inf_id, l_name, l_zip);
   IF l_itm_id IS NULL OR l_inf_id IS DISTINCT FROM 602 OR l_name IS DISTINCT FROM l_expected_name THEN
      RAISE EXCEPTION 'Сессия A ожидала первый архив %, получен %', l_expected_name, l_name;
   END IF;
END;
$$;

\echo Сессия A держит первый архив. Можно продолжать выдачу в B.
\prompt 'Когда B напечатает MI_0600_PARALLEL_TAKE_B=PASS, нажмите Enter в A: ' smoke_continue

ROLLBACK;

DO $$
DECLARE
   l_prefix text := 'SMOKE_RACE_' || current_setting('mi_0600_test.run_uuid');
BEGIN
   IF NOT EXISTS (
      SELECT 1 FROM xxi.mi_0600
       WHERE czip_name = l_prefix || '_1.zip' AND taken_at IS NULL AND processed_at IS NULL
   ) THEN
      RAISE EXCEPTION 'Откат сессии A не освободил первый архив';
   END IF;

   IF NOT EXISTS (
      SELECT 1 FROM xxi.mi_0600
       WHERE czip_name = l_prefix || '_2.zip' AND taken_at IS NOT NULL AND processed_at IS NOT NULL
   ) THEN
      RAISE EXCEPTION 'COMMIT сессии B не сохранил обработку второго архива';
   END IF;
END;
$$;

-- Удаляем только архивы этого прогона через штатный каскад MI_REQ.
DELETE FROM xxi.mi_req r
USING xxi.mi_0600 a
WHERE r.req_id = a.req_id
  AND r.inf_id = 602
  AND a.czip_name IN (format('SMOKE_RACE_%s_1.zip', :'smoke_run'), format('SMOKE_RACE_%s_2.zip', :'smoke_run'));

\echo MI_0600_ZIP_RACE_A=PASS
\unset smoke_run
\unset smoke_continue
