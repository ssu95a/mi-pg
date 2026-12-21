\set ON_ERROR_STOP on
BEGIN;

DO $$
DECLARE
   l_delivery_uuid uuid := gen_random_uuid();
   l_message_uuid  uuid := gen_random_uuid();
   l_failed_uuid   uuid := gen_random_uuid();
   l_zip           bytea := decode(
      '504B03041400000000000000210012006154060000000600000009000000612F646F632E786D6C3C646F632F3E504B030414'
       || '00000000000000210012006154060000000600000009000000622F646F632E786D6C3C646F632F3E504B0102140314000000'
       || '000000002100120061540600000006000000090000000000000000000000800100000000612F646F632E786D6C504B010214'
       || '031400000000000000210012006154060000000600000009000000000000000000000080012D000000622F646F632E786D6C'
       || '504B050600000000020002006E0000005A0000000000', 'hex');
   l_other_zip     bytea := decode(
      '504B03041400000000000000210012006154060000000600000007000000646F632E786D6C3C646F632F3E'
       || '504B0102140314000000000000002100120061540600000006000000070000000000000000000000800100000000646F632E786D6C'
       || '504B05060000000001000100350000002B0000000000', 'hex');
   l_inf_id      integer;
   l_zip_name    varchar;
   l_req_id      numeric;
   l_itm_id      numeric;
   l_dup_req_id  numeric;
   l_dup_itm_id  numeric;
   l_saved_count numeric;
   l_ret_code    integer;
   l_ret_info    varchar;
   l_taken_at    timestamptz;
   l_processed_at timestamptz;
BEGIN
   -- Один исходный UUID может встречаться в разных видах сведений.
   FOREACH l_inf_id IN ARRAY ARRAY[602, 604, 612] LOOP
      l_zip_name := format('SMOKE_%s_%s.zip', l_inf_id, l_delivery_uuid);
      CALL mi_0600_inbox_api.receive_archive(
         l_inf_id, l_zip_name, l_zip, octet_length(l_zip), 2, ARRAY['doc.xml']::varchar[],
         l_delivery_uuid, gen_random_uuid(), l_req_id, l_itm_id, l_saved_count, l_ret_code, l_ret_info
      );
      IF l_ret_code IS DISTINCT FROM 0 OR l_req_id IS NULL OR l_itm_id IS NULL
         OR l_saved_count IS DISTINCT FROM 2
      THEN
         RAISE EXCEPTION 'Registration failed for INF_ID=%: %', l_inf_id, l_ret_info;
      END IF;

      UPDATE xxi.mi_0600
         SET taken_at = clock_timestamp(), processed_at = clock_timestamp()
       WHERE itm_id = l_itm_id
      RETURNING taken_at, processed_at INTO l_taken_at, l_processed_at;

      -- Повтор приносит другой ZIP и счётчик, но исходные данные должны сохраниться.
      CALL mi_0600_inbox_api.receive_archive(
         l_inf_id, l_zip_name, l_other_zip, octet_length(l_other_zip), 1, ARRAY['other.xml']::varchar[],
         l_delivery_uuid, gen_random_uuid(), l_dup_req_id, l_dup_itm_id, l_saved_count, l_ret_code, l_ret_info
      );
      IF l_ret_code IS DISTINCT FROM 4 OR l_dup_req_id IS DISTINCT FROM l_req_id
         OR l_dup_itm_id IS DISTINCT FROM l_itm_id OR l_saved_count IS DISTINCT FROM 2
      THEN
         RAISE EXCEPTION 'Duplicate changed registration for INF_ID=%: %', l_inf_id, l_ret_info;
      END IF;

      IF NOT EXISTS (
            SELECT 1
              FROM xxi.mi_0600
             WHERE itm_id = l_itm_id
               AND bzip_data = l_zip
               AND taken_at = l_taken_at
               AND processed_at = l_processed_at
         )
         OR (SELECT array_agg(czip_file_name) FROM xxi.mi_0600_f WHERE itm_id = l_itm_id)
            IS DISTINCT FROM ARRAY['doc.xml']::varchar[]
      THEN
         RAISE EXCEPTION 'Duplicate changed saved ZIP, file names or timestamps for ITM_ID=%', l_itm_id;
      END IF;
   END LOOP;

   -- При отсутствии original_request_uuid ключом служит message_uuid.
   l_zip_name := format('SMOKE_602_%s.zip', l_message_uuid);
   CALL mi_0600_inbox_api.receive_archive(
      602, l_zip_name, l_zip, octet_length(l_zip), 2, ARRAY['doc.xml']::varchar[],
      NULL, l_message_uuid, l_req_id, l_itm_id, l_saved_count, l_ret_code, l_ret_info
   );
   IF l_ret_code IS DISTINCT FROM 0 OR l_req_id IS NULL OR l_itm_id IS NULL THEN
      RAISE EXCEPTION 'Registration with MESSAGE_UUID failed: %', l_ret_info;
   END IF;
   CALL mi_0600_inbox_api.receive_archive(
      602, l_zip_name, l_other_zip, octet_length(l_other_zip), 1, ARRAY['other.xml']::varchar[],
      NULL, l_message_uuid, l_dup_req_id, l_dup_itm_id, l_saved_count, l_ret_code, l_ret_info
   );
   IF l_ret_code IS DISTINCT FROM 4 OR l_dup_req_id IS DISTINCT FROM l_req_id
      OR l_dup_itm_id IS DISTINCT FROM l_itm_id OR l_saved_count IS DISTINCT FROM 2
   THEN
      RAISE EXCEPTION 'MESSAGE_UUID duplicate changed registration: %', l_ret_info;
   END IF;

   -- Ошибка вставки имени файла должна откатить заголовок и архив.
   l_zip_name := format('SMOKE_602_%s.zip', l_failed_uuid);
   CALL mi_0600_inbox_api.receive_archive(
      602, l_zip_name, l_zip, octet_length(l_zip), 2, ARRAY['doc.xml', repeat('x', 301)]::varchar[],
      l_failed_uuid, gen_random_uuid(), l_req_id, l_itm_id, l_saved_count, l_ret_code, l_ret_info
   );
   IF l_ret_code IS DISTINCT FROM -1 OR l_req_id IS NOT NULL OR l_itm_id IS NOT NULL
      OR l_saved_count IS NOT NULL
      OR EXISTS (SELECT 1 FROM xxi.mi_req WHERE inf_id = 602 AND original_request_uuid = l_failed_uuid)
      OR EXISTS (SELECT 1 FROM xxi.mi_0600 WHERE czip_name = l_zip_name)
   THEN
      RAISE EXCEPTION 'File metadata failure did not roll back registration: %', l_ret_info;
   END IF;

   -- Oracle принимает переданные метаданные и пустой, но заданный список имён.
   l_zip_name := format('SMOKE_602_%s.zip', gen_random_uuid());
   CALL mi_0600_inbox_api.receive_archive(
      602, l_zip_name, l_zip, octet_length(l_zip) + 1, 0, ARRAY[]::varchar[],
      gen_random_uuid(), NULL, l_req_id, l_itm_id, l_saved_count, l_ret_code, l_ret_info
   );
   IF l_ret_code IS DISTINCT FROM 0 OR l_saved_count IS DISTINCT FROM 0
      OR NOT EXISTS (
         SELECT 1 FROM xxi.mi_0600
          WHERE itm_id = l_itm_id AND bzip_data = l_zip AND izip_size = octet_length(l_zip) + 1
      )
   THEN
      RAISE EXCEPTION 'Метаданные приёма ZIP расходятся с Oracle: %', l_ret_info;
   END IF;

   RAISE NOTICE 'MI_0600_RECEIVE_ARCHIVE_SMOKE=PASS';
END;
$$;

ROLLBACK;
