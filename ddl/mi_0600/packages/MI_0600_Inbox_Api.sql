CREATE OR REPLACE PACKAGE mi_0600_inbox_api

   CREATE FUNCTION __init__() RETURNS void AS $$
   DECLARE
      c_logger CONSTANT varchar(32) := 'mi.0600.inbox';
   BEGIN
      NULL;
   END;
   $$

   /*
      Регистрирует исходный ZIP и метаданные в транзакции вызывающей стороны.
      Счётчик хранит число файловых записей ZIP, список хранит уникальные
      базовые имена. При повторе возвращает сохранённые ID и счётчик.
   */
   CREATE PROCEDURE receive_archive(
      IN  p_inf_id            numeric,
      IN  p_czip_name         varchar,
      IN  p_bzip_data         bytea,
      IN  p_izip_size         integer,
      IN  p_izip_files_count  integer,
      IN  p_file_names        varchar[],
      IN  p_original_req_uuid uuid,
      IN  p_message_uuid      uuid,
      OUT p_req_id            numeric,
      OUT p_itm_id            numeric,
      OUT p_saved_files_count numeric,
      OUT p_ret_code          integer,
      OUT p_ret_info          varchar
   ) AS $$
      #package
      #import mi_0600_api
   DECLARE
      l_req_id       numeric;
      l_itm_id       numeric;
      l_ret_code     integer;
      l_ret_info     varchar;
      l_file_names   varchar[];
      l_error_detail text;
      l_error_hint   text;
   BEGIN
      CALL mi_logger.enter_f(
         p_logger_name   => c_logger,
         p_function_name => 'receive_archive',
         p_message_text  => format('inf_id=%s, zip=%s, size=%s, files=%s',
                                    coalesce(p_inf_id::text, '<NULL>'), coalesce(p_czip_name, '<NULL>'),
                                    coalesce(p_izip_size::text, '<NULL>'), coalesce(p_izip_files_count::text, '<NULL>')),
         p_inf_id        => p_inf_id
      );

      IF p_inf_id IS NULL OR p_inf_id NOT IN (602, 604, 612) THEN
         CALL mi_resultctx.raise_fail('MI_0600_INVALID_INCOMING_INF_ID', 'Expected INF_ID 602, 604 or 612');
      END IF;

      IF coalesce(p_original_req_uuid, p_message_uuid) IS NULL THEN
         CALL mi_resultctx.raise_fail('MI_0600_DELIVERY_UUID_REQUIRED', 'Delivery UUID is required');
      END IF;

      IF p_izip_size IS NULL OR p_izip_size <= 0
         OR octet_length(p_bzip_data) IS DISTINCT FROM p_izip_size
      THEN
         CALL mi_resultctx.raise_fail('MI_0600_INVALID_ZIP_SIZE', 'ZIP size must match the bytea length');
      END IF;

      IF coalesce(cardinality(p_file_names), 0) = 0 OR p_izip_files_count IS NULL
         OR p_izip_files_count < cardinality(p_file_names)
      THEN
         CALL mi_resultctx.raise_fail('MI_0600_INVALID_FILE_LIST', 'ZIP entry count and file names are inconsistent');
      END IF;

      SELECT array_agg(DISTINCT nullif(btrim(f.file_name), ''))
        INTO l_file_names
        FROM unnest(p_file_names) AS f(file_name);

      IF array_position(l_file_names, NULL) IS NOT NULL THEN
         CALL mi_resultctx.raise_fail('MI_0600_INVALID_FILE_LIST', 'File name must not be blank');
      END IF;

      CALL mi_0600_api.create_request(
         p_inf_id                => p_inf_id,
         p_czip_name             => btrim(p_czip_name),
         p_bzip_data             => p_bzip_data,
         p_izip_size             => p_izip_size,
         p_izip_files_count      => p_izip_files_count,
         p_file_names            => l_file_names,
         p_req_id                => l_req_id,
         p_itm_id                => l_itm_id,
         p_ret_code              => l_ret_code,
         p_ret_info              => l_ret_info,
         p_original_request_uuid => p_original_req_uuid,
         p_message_uuid          => p_message_uuid,
         p_icreate_type          => 0
      );

      IF l_ret_code IS NULL OR l_ret_code NOT IN (mi_0600_api.ret_ok, mi_0600_api.ret_exists) THEN
         CALL mi_resultctx.raise_fail(
            p_result_code => 'MI_0600_INCOMING_REGISTRATION_FAILED',
            p_result_info => 'Could not register incoming ZIP',
            p_cause_info  => l_ret_info
         );
      END IF;

      SELECT a.izip_files_count
        INTO p_saved_files_count
        FROM xxi.mi_0600 a
       WHERE a.itm_id = l_itm_id AND a.req_id = l_req_id;

      IF NOT FOUND OR p_saved_files_count IS NULL THEN
         CALL mi_resultctx.raise_fail('MI_0600_INCOMING_ITEM_MISSING', 'Registration did not return a complete ZIP item');
      END IF;

      p_req_id   := l_req_id;
      p_itm_id   := l_itm_id;
      p_ret_code := l_ret_code;
      p_ret_info := coalesce(l_ret_info, 'MI_0600_REQUEST_CREATED: MI_0600 request created');

      CALL mi_logger.exit_f(
         p_logger_name   => c_logger,
         p_function_name => 'receive_archive',
         p_message_text  => format('ret_code=%s, saved_files_count=%s', p_ret_code, p_saved_files_count),
         p_inf_id        => p_inf_id,
         p_req_id        => p_req_id,
         p_itm_id        => p_itm_id
      );
   EXCEPTION
      WHEN OTHERS THEN
         GET STACKED DIAGNOSTICS l_error_detail = PG_EXCEPTION_DETAIL,
                                 l_error_hint = PG_EXCEPTION_HINT;

         p_req_id            := NULL;
         p_itm_id            := NULL;
         p_saved_files_count := NULL;
         p_ret_code          := mi_0600_api.ret_fail;
         p_ret_info          := concat_ws(': ', SQLERRM, nullif(l_error_hint, ''),
                                          CASE WHEN l_ret_code = mi_0600_api.ret_fail THEN l_ret_info END);

         CALL mi_logger.error(
            p_logger_name   => c_logger,
            p_message_text  => p_ret_info,
            p_inf_id        => p_inf_id,
            p_req_id        => l_req_id,
            p_itm_id        => l_itm_id,
            p_details_text  => concat_ws(': ', SQLSTATE, nullif(l_error_detail, '')),
            p_action_cd     => 'receive_archive'
         );
   END;
   $$
;

COMMENT ON SCHEMA mi_0600_inbox_api IS 'MI-edo. Приём входящих ZIP для ВС 602, 604 и 612. 1.0.0 {$Id$}';
