-- Запускать в psql после того, как сессия A напечатает UUID прогона.
\set ON_ERROR_STOP on
\prompt 'UUID прогона из сессии A: ' smoke_run
SELECT set_config('mi_0600_test.run_uuid', (:'smoke_run'::uuid)::text, false),
       set_config('application_name', 'mi0600-race-b:' || (:'smoke_run'::uuid)::text, false);

BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL statement_timeout = '2min';

DO $$
DECLARE
   l_run           uuid := current_setting('mi_0600_test.run_uuid')::uuid;
   l_zip_name      varchar := format('SMOKE_RACE_%s_1.zip', l_run);
   l_zip           bytea := decode(
      '504B03041400000000000000210012006154060000000600000007000000646F632E786D6C3C646F632F3E'
      || '504B0102140314000000000000002100120061540600000006000000070000000000000000000000800100000000646F632E786D6C'
      || '504B05060000000001000100350000002B0000000000', 'hex');
   l_req_id        numeric;
   l_itm_id        numeric;
   l_saved_count   numeric;
   l_ret_code      integer;
   l_ret_info      varchar;
BEGIN
   CALL mi_0600_inbox_api.receive_archive(
      602, l_zip_name, l_zip, octet_length(l_zip), 1, ARRAY['doc.xml']::varchar[],
      l_run, gen_random_uuid(), l_req_id, l_itm_id, l_saved_count, l_ret_code, l_ret_info
   );
   IF l_ret_code IS DISTINCT FROM 4 OR l_req_id IS NULL OR l_itm_id IS NULL
      OR l_saved_count IS DISTINCT FROM 1
   THEN
      RAISE EXCEPTION 'Конкурентный повтор должен вернуть RET_EXISTS и исходные ID: %', l_ret_info;
   END IF;

   IF (SELECT count(*) FROM xxi.mi_req
        WHERE inf_id = 602 AND coalesce(original_request_uuid, message_uuid) = l_run) <> 1
      OR NOT EXISTS (
         SELECT 1 FROM xxi.mi_req r
         JOIN xxi.mi_0600 a ON a.req_id = r.req_id
         WHERE r.inf_id = 602 AND r.original_request_uuid = l_run
           AND r.req_id = l_req_id AND a.itm_id = l_itm_id
           AND a.czip_name = l_zip_name AND a.bzip_data = l_zip
      )
   THEN
      RAISE EXCEPTION 'Конкурентный повтор изменил архив или создал второй запрос';
   END IF;
END;
$$;

ROLLBACK;
\echo MI_0600_RECEIVE_RACE_B=PASS
\prompt 'Когда A напечатает, что держит первый архив, нажмите Enter в B: ' smoke_continue

BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL lock_timeout = '3s';

DO $$
DECLARE
   l_expected_name varchar := format('SMOKE_RACE_%s_2.zip', current_setting('mi_0600_test.run_uuid'));
   l_itm_id        numeric;
   l_inf_id        numeric;
   l_name          varchar;
   l_zip           bytea;
   l_processed_at  timestamptz;
BEGIN
   CALL mi_0600_api.take_Zip(l_itm_id, l_inf_id, l_name, l_zip);
   IF l_itm_id IS NULL OR l_inf_id IS DISTINCT FROM 602 OR l_name IS DISTINCT FROM l_expected_name THEN
      RAISE EXCEPTION 'Сессия B должна пропустить первый архив и взять %, получен %', l_expected_name, l_name;
   END IF;

   CALL mi_0600_api.complete_Zip(l_itm_id, l_processed_at);
   IF l_processed_at IS NULL THEN
      RAISE EXCEPTION 'Сессия B не подтвердила обработку второго архива';
   END IF;
END;
$$;

COMMIT;
\echo MI_0600_PARALLEL_TAKE_B=PASS
RESET application_name;
\unset smoke_run
\unset smoke_continue
