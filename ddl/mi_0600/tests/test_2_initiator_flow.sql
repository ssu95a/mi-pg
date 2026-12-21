\set ON_ERROR_STOP on
BEGIN;
DO $$
DECLARE
   l_zip_name  varchar := 'SMOKE_601_' || gen_random_uuid()::text || '.zip';
   l_file_name varchar := l_zip_name || '.xml';
   l_zip       bytea := decode('504b0304140000000800', 'hex');
   l_req_id    numeric;
   l_itm_id    numeric;
   l_ret_code  integer;
   l_ret_info  varchar;
   l_dup_req_id numeric;
   l_dup_itm_id numeric;
   l_constraint text;
   l_count     bigint;
   l_stamp     timestamptz;
BEGIN
   CALL mi_0600_api.create_request(
      p_inf_id           => 601,
      p_czip_name        => l_zip_name,
      p_bzip_data        => l_zip,
      p_izip_size        => NULL,
      p_izip_files_count => NULL,
      p_file_names       => ARRAY[' ' || l_file_name || ' ', 'file2.xml', l_file_name],
      p_req_id           => l_req_id,
      p_itm_id           => l_itm_id,
      p_ret_code         => l_ret_code,
      p_ret_info         => l_ret_info
   );
   IF l_ret_code IS DISTINCT FROM 0 OR l_req_id IS NULL OR l_itm_id IS NULL THEN
      RAISE EXCEPTION 'Не удалось создать исходящий ZIP: %', l_ret_info;
   END IF;

   SELECT count(*) INTO l_count FROM xxi.mi_0600_f WHERE itm_id = l_itm_id;
   IF l_count <> 2
      OR NOT EXISTS (SELECT 1 FROM xxi.mi_0600_f WHERE itm_id = l_itm_id AND czip_file_name = l_file_name)
   THEN
      RAISE EXCEPTION 'Ожидались два уникальных имени файлов без крайних пробелов';
   END IF;

   BEGIN
      CALL mi_0600_api.create_request(
         601, ' ' || l_zip_name || ' ', decode('00', 'hex'), 1, 1, ARRAY['new_file.xml'],
         l_dup_req_id, l_dup_itm_id, l_ret_code, l_ret_info
      );
      RAISE EXCEPTION 'Повтор имени архива должен завершиться конфликтом';
   EXCEPTION
      WHEN unique_violation THEN
         IF SQLERRM NOT LIKE 'MI_0600_DUPLICATE_ARCHIVE:%' THEN
            RAISE;
         END IF;
   END;

   IF NOT EXISTS (
      SELECT 1 FROM xxi.mi_0600
       WHERE req_id = l_req_id AND itm_id = l_itm_id AND czip_name = l_zip_name
         AND bzip_data = l_zip AND izip_size = octet_length(l_zip) AND izip_files_count = 3
   ) OR EXISTS (
      SELECT 1 FROM xxi.mi_0600_f WHERE itm_id = l_itm_id AND czip_file_name = 'new_file.xml'
   ) THEN
      RAISE EXCEPTION 'Конфликт имени изменил архив или метаданные';
   END IF;

   -- Проверяем ограничение непосредственно, независимо от предварительного поиска в API.
   BEGIN
      l_dup_req_id := mi_request_api.create_request(601);
      INSERT INTO xxi.mi_0600 (itm_id, external_uuid, req_id, czip_name, bzip_data, izip_size, izip_files_count)
      VALUES (mi_request_api.next_itm_id(), gen_random_uuid(), l_dup_req_id, l_zip_name, l_zip, octet_length(l_zip), 1);
      RAISE EXCEPTION 'Ожидается уникальный индекс по имени архива';
   EXCEPTION
      WHEN unique_violation THEN
         GET STACKED DIAGNOSTICS l_constraint = CONSTRAINT_NAME;
         IF l_constraint IS DISTINCT FROM 'ux_mi_0600__czip_name' THEN
            RAISE;
         END IF;
   END;

   UPDATE xxi.mi_req SET status_cd = 3 WHERE req_id = l_req_id;
   SELECT dsend_stamp INTO l_stamp FROM xxi.mi_0600 WHERE itm_id = l_itm_id;
   IF l_stamp IS NULL THEN
      RAISE EXCEPTION 'Не установлена метка DSEND_STAMP при переходе NEW -> SENT';
   END IF;

   UPDATE xxi.mi_req SET status_cd = 3 WHERE req_id = l_req_id;
   IF (SELECT dsend_stamp FROM xxi.mi_0600 WHERE itm_id = l_itm_id) IS DISTINCT FROM l_stamp
      OR mi_0600_api.get_fns_file_inqueue_date('  ' || upper(l_file_name) || '  ') IS DISTINCT FROM l_stamp::date
   THEN
      RAISE EXCEPTION 'Метка SENT изменилась или поиск по имени файла не вернул дату отправки';
   END IF;
END;
$$;
ROLLBACK;
\echo MI_0600_INITIATOR_FLOW=PASS
