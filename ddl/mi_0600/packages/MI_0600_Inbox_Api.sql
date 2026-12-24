CREATE OR REPLACE PACKAGE mi_0600_inbox_api

   CREATE FUNCTION __init__() RETURNS void AS $$
   DECLARE

      c_Pkg_Name  CONSTANT VARCHAR(20) := 'mi_0600_inbox_api';
      c_Version   CONSTANT VARCHAR(20) := '1.1.1';
      c_Logger    CONSTANT VARCHAR(20) := 'mi.0600';

      RET_OK      CONSTANT INTEGER := 0;
      RET_FAIL    CONSTANT INTEGER := -1;
      RET_EXISTS  CONSTANT INTEGER := 4;

   BEGIN
      RAISE DEBUG 'Package "%" - % - initialized', c_Pkg_Name, c_Version;
   END;
   $$

   /*
      Регистрирует исходный ZIP и метаданные в транзакции вызывающей стороны.

      Счётчик хранит число файловых записей ZIP, список хранит уникальные базовые имена. 
      При повторе возвращает сохранённые ID и счётчик.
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
   ) 
   AS 
   $procedure$
      #package
      #import mi_0600_api
   DECLARE
      l_req_id       numeric;
      l_itm_id       numeric;
      l_ret_code     integer;
      l_ret_info     varchar;
   BEGIN

      CALL mi_logger.enter_f (
         p_logger_name   => c_logger,
         p_function_name => 'receive_archive',
         p_message_text  => format('inf_id=%s, zip=%s, size=%s, files=%s',
                                    coalesce(p_inf_id::text, '<NULL>'), coalesce(p_czip_name, '<NULL>'),
                                    coalesce(p_izip_size::text, '<NULL>'), coalesce(p_izip_files_count::text, '<NULL>')),
         p_inf_id        => p_inf_id
      );

      IF p_inf_id IS NULL THEN
         CALL mi_resultctx.raise_fail('MI_0600_INVALID_INCOMING_INF_ID', 'p_inf_id must not be NULL');
      END IF;

      IF coalesce(p_original_req_uuid, p_message_uuid) IS NULL THEN
         CALL mi_resultctx.raise_fail('MI_0600_DELIVERY_UUID_REQUIRED', 'Delivery UUID is required');
      END IF;

      IF p_bzip_data IS NULL OR octet_length(p_bzip_data) = 0 OR p_izip_size IS NULL THEN
         CALL mi_resultctx.raise_fail('MI_0600_INVALID_ZIP_SIZE', 'ZIP bytes and size are required');
      END IF;

      IF p_izip_files_count IS NULL THEN
         CALL mi_resultctx.raise_fail('MI_0600_INVALID_FILE_LIST', 'ZIP entry count must not be NULL');
      END IF;

      IF p_file_names IS NULL THEN
         CALL mi_resultctx.raise_fail('MI_0600_INVALID_FILE_LIST', 'File name list must not be NULL');
      END IF;

      IF EXISTS (SELECT 1 FROM unnest(p_file_names) AS f(file_name)
                  WHERE nullif(btrim(f.file_name), '') IS NULL) THEN
         CALL mi_resultctx.raise_fail('MI_0600_INVALID_FILE_LIST', 'File name must not be blank');
      END IF;

      CALL mi_0600_api.create_request(
         p_inf_id                => p_inf_id,
         p_czip_name             => p_czip_name,
         p_bzip_data             => p_bzip_data,
         p_izip_size             => p_izip_size,
         p_izip_files_count      => p_izip_files_count,
         p_file_names            => p_file_names,
         p_req_id                => l_req_id,
         p_itm_id                => l_itm_id,
         p_ret_code              => l_ret_code,
         p_ret_info              => l_ret_info,
         p_original_request_uuid => p_original_req_uuid,
         p_message_uuid          => p_message_uuid,
         p_ctaxreq_id            => null::varchar,
         p_icreate_type          => 0
      );

      IF l_ret_code IS NULL OR l_ret_code NOT IN ( ret_ok, ret_exists) THEN
         CALL mi_resultctx.raise_fail(
            p_result_code => 'MI_0600_INCOMING_REGISTRATION_FAILED',
            p_result_info => 'Could not register incoming ZIP',
            p_cause_info  => l_ret_info
         );
      END IF;

      IF l_req_id IS NULL OR l_itm_id IS NULL THEN
         CALL mi_resultctx.raise_fail('MI_0600_INCOMING_ITEM_MISSING', 'Registration did not return REQ_ID and ITM_ID');
      END IF;

      SELECT a.izip_files_count
        INTO p_saved_files_count
        FROM xxi.mi_0600 a
       WHERE a.itm_id = l_itm_id AND a.req_id = l_req_id;

      IF NOT FOUND THEN
         CALL mi_resultctx.raise_fail('MI_0600_INCOMING_ITEM_MISSING', 'Registration did not return a ZIP item');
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
      when others then
         declare
            ex TS.T_StackedDiagnostics;
         begin
            GET STACKED DIAGNOSTICS
               ex.RETURNED_SQLSTATE    = RETURNED_SQLSTATE,  
               ex.MESSAGE_TEXT         = MESSAGE_TEXT,
               ex.PG_EXCEPTION_DETAIL  = PG_EXCEPTION_DETAIL,
               ex.PG_EXCEPTION_HINT    = PG_EXCEPTION_HINT,
               ex.PG_EXCEPTION_CONTEXT = PG_EXCEPTION_CONTEXT;   

               p_ret_info := TS.WhenOthersError( 'MI_0600_Inbox.receive_archive', ex );

               p_req_id            := NULL;
               p_itm_id            := NULL;
               p_saved_files_count := NULL;
               p_ret_code          := ret_fail;

               CALL mi_logger.error(
                  p_logger_name   => c_logger,
                  p_message_text  => p_ret_info,
                  p_inf_id        => p_inf_id,
                  p_req_id        => l_req_id,
                  p_itm_id        => l_itm_id,
                  p_details_text  => concat_ws(': ', ex.returned_sqlstate, nullif(ex.pg_exception_detail, '')),
                  p_action_cd     => 'receive_archive'
               );
         end;
END;
$procedure$

; -- end_Of_Package

COMMENT ON SCHEMA mi_0600_inbox_api IS 'MI-edo. Приём входящих ZIP для ВС 602, 604 и 612. v1.1.1, {$Id$}'
;
