-- Запускать после обновления пакетов. Тестовые записи откатываются.
BEGIN;

DO $$
DECLARE
   l_delivery_uuid uuid := gen_random_uuid();
   l_zip_name      varchar := format('SMOKE_TAKE_%s.zip', l_delivery_uuid);
   l_zip           bytea := decode(
      '504B03041400000000000000210012006154060000000600000007000000646F632E786D6C3C646F632F3E'
      || '504B0102140314000000000000002100120061540600000006000000070000000000000000000000800100000000646F632E786D6C'
      || '504B05060000000001000100350000002B0000000000', 'hex');
   l_req_id        numeric;
   l_itm_id        numeric;
   l_saved_count   numeric;
   l_ret_code      integer;
   l_ret_info      varchar;
   l_taken_id      numeric;
   l_taken_inf     numeric;
   l_taken_name    varchar;
   l_received_zip  bytea;
   l_processed_at  timestamptz;
   l_processed_dup timestamptz;
   l_queue_empty   boolean;
BEGIN
   SELECT NOT EXISTS (
      SELECT 1 FROM xxi.mi_0600 a JOIN xxi.mi_req r ON r.req_id = a.req_id
       WHERE r.inf_id IN (602, 604, 612) AND a.taken_at IS NULL AND octet_length(a.bzip_data) > 0
   ) INTO l_queue_empty;

   CALL mi_0600_inbox_api.receive_archive(
      602, l_zip_name, l_zip, octet_length(l_zip), 1, ARRAY['doc.xml']::varchar[],
      l_delivery_uuid, gen_random_uuid(), l_req_id, l_itm_id, l_saved_count, l_ret_code, l_ret_info
   );
   IF l_ret_code IS DISTINCT FROM 0 OR l_req_id IS NULL OR l_itm_id IS NULL
      OR l_saved_count IS DISTINCT FROM 1
   THEN
      RAISE EXCEPTION 'Не удалось создать тестовый ZIP: %', l_ret_info;
   END IF;

   -- Тестовый архив должен идти первым даже при наличии других записей.
   UPDATE xxi.mi_0600
      SET created_at = (SELECT min(created_at) FROM xxi.mi_0600) - interval '1 second'
    WHERE itm_id = l_itm_id;

   CALL mi_0600_api.complete_Zip(l_itm_id, l_processed_at);
   IF l_processed_at IS NOT NULL THEN
      RAISE EXCEPTION 'complete_Zip подтвердил архив до взятия';
   END IF;

   BEGIN
      CALL mi_0600_api.take_Zip(l_taken_id, l_taken_inf, l_taken_name, l_received_zip);
      IF l_taken_id IS DISTINCT FROM l_itm_id OR l_taken_inf IS DISTINCT FROM 602
         OR l_taken_name IS DISTINCT FROM l_zip_name OR l_received_zip IS DISTINCT FROM l_zip
      THEN
         RAISE EXCEPTION 'take_Zip вернул неверный архив или изменил его байты';
      END IF;

      IF NOT EXISTS (
         SELECT 1 FROM xxi.mi_0600
          WHERE itm_id = l_itm_id AND taken_at IS NOT NULL AND processed_at IS NULL
      ) THEN
         RAISE EXCEPTION 'take_Zip выставил неверные метки обработки';
      END IF;

      CALL mi_0600_api.complete_Zip(l_itm_id, l_processed_at);
      CALL mi_0600_api.complete_Zip(l_itm_id, l_processed_dup);
      IF l_processed_at IS NULL OR l_processed_dup IS DISTINCT FROM l_processed_at
         OR NOT EXISTS (
            SELECT 1 FROM xxi.mi_0600 WHERE itm_id = l_itm_id AND processed_at = l_processed_at
         )
      THEN
         RAISE EXCEPTION 'complete_Zip не сохранил время обработки или изменил его при повторе';
      END IF;

      IF l_queue_empty THEN
         CALL mi_0600_api.take_Zip(l_taken_id, l_taken_inf, l_taken_name, l_received_zip);
         IF l_taken_id IS NOT NULL OR l_taken_inf IS NOT NULL OR l_taken_name IS NOT NULL
            OR l_received_zip IS NOT NULL
         THEN
            RAISE EXCEPTION 'Пустая очередь должна возвращать NULL во всех OUT-параметрах';
         END IF;
      END IF;

      -- Пойманное исключение откатывает изменения этого блока.
      RAISE SQLSTATE 'P0600' USING MESSAGE = 'Откат взятия и подтверждения';
   EXCEPTION
      WHEN SQLSTATE 'P0600' THEN
         NULL;
   END;

   IF NOT EXISTS (
      SELECT 1 FROM xxi.mi_0600
       WHERE itm_id = l_itm_id AND taken_at IS NULL AND processed_at IS NULL
   ) THEN
      RAISE EXCEPTION 'После отката остались метки взятия или обработки';
   END IF;

   CALL mi_0600_api.take_Zip(l_taken_id, l_taken_inf, l_taken_name, l_received_zip);
   IF l_taken_id IS DISTINCT FROM l_itm_id OR l_received_zip IS DISTINCT FROM l_zip THEN
      RAISE EXCEPTION 'take_Zip не вернул тот же архив после отката';
   END IF;

   RAISE NOTICE 'MI_0600_TAKE_ZIP_SMOKE=PASS';
END;
$$;

ROLLBACK;
