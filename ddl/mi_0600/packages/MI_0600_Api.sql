CREATE OR REPLACE PACKAGE mi_0600_api

   CREATE TYPE t_schedule_entry AS (
      dow    smallint,   -- день недели (ISO: 1=Пн ... 7=Вс)
      t_from time,       -- время начала
      t_to   time        -- время окончания
   )

   -- Инициализация пакета
   CREATE FUNCTION __init__() RETURNS void AS $$
   DECLARE

      /*
         Пакет для ведения логики MI-edo
         Модуль: ЭДО с ФНС
      */
      c_Version CONSTANT VARCHAR(100) := '1.3.0';

      RET_OK      CONSTANT INTEGER := 0;
      RET_FAIL    CONSTANT INTEGER := -1;
      RET_NO_DATA CONSTANT INTEGER := 1;
      RET_EXISTS  CONSTANT INTEGER := 4;

      c_Pkg_Name  CONSTANT VARCHAR(20) := 'mi_0600_api';
      c_Logger    CONSTANT VARCHAR(20) := 'mi.0600';

      -- Свойства MI_prp
      c_Sched_Key     CONSTANT VARCHAR(50) := 'MI_0600.SCHEDULE';
      c_Sched_Upd_Key CONSTANT VARCHAR(50) := 'MI_0600.SCHEDULE_UPDATED_AT';
      c_Use_Schedule_Default CONSTANT VARCHAR(1) := '1';

      c_Schedule_Cache_Ns CONSTANT text := 'MI_0600.SCHEDULE';
      c_Schedule_Lock_Ns  CONSTANT text := 'MI_0600.SCHEDULE.LOCK';
      c_Schedule_Lock_Key CONSTANT text := 'REFRESH';

      -- Кэш недельного шаблона для send_pending
      g_sched_cache    jsonb       := NULL;
      g_sched_cache_at timestamptz := NULL;

   BEGIN
      RAISE DEBUG 'Package "%" - % - initialized', c_Pkg_Name, c_Version;
   END;
   $$

   /* */
   CREATE FUNCTION get_version() RETURNS 
      VARCHAR 
   AS $function$
      #package
   BEGIN
      RETURN c_Version;
   END;
   $function$


   /* Ищет только завершённую регистрацию входящего архива по ключу доставки. */
   CREATE PROCEDURE find_incoming_request(
      IN  p_inf_id        numeric,
      IN  p_delivery_uuid uuid,
      OUT p_req_id        numeric,
      OUT p_itm_id        numeric
   ) 
   AS 
   $function$
      #package
      #private
   BEGIN

      SELECT r.req_id, a.itm_id
        INTO p_req_id, p_itm_id
        FROM xxi.mi_req r
        JOIN xxi.mi_0600 a ON a.req_id = r.req_id
       WHERE r.inf_id = p_inf_id
         AND r.inf_id IN (602, 604, 612)
         AND coalesce(r.original_request_uuid, r.message_uuid) = p_delivery_uuid;

   END;
   $function$


   /* Создание запроса в mi_req (вызывается из Java) */
   CREATE PROCEDURE create_request(
      IN  p_inf_id                numeric,
      IN  p_czip_name             varchar,
      IN  p_bzip_data             bytea,
      IN  p_izip_size             integer,
      IN  p_izip_files_count      integer,
      IN  p_file_names            varchar[],
      OUT p_req_id                numeric,
      OUT p_itm_id                numeric,
      OUT p_ret_code              integer,
      OUT p_ret_info              varchar,
      IN  p_original_request_uuid uuid    DEFAULT NULL,  -- ответчик
      IN  p_message_uuid          uuid    DEFAULT NULL,  -- ответчик
      IN  p_ctaxreq_id            varchar DEFAULT NULL,  -- ответчик
      IN  p_icreate_type          integer DEFAULT 0
   )
   AS
   $procedure$
      #package
   DECLARE
      c_action_name CONSTANT varchar(100) := c_Pkg_Name || '.create_Request';

      l_czip_name          varchar := nullif(btrim(p_czip_name), '');
      l_req_id             numeric;
      l_itm_id             numeric;
      l_delivery_uuid      uuid := coalesce(p_original_request_uuid, p_message_uuid);
      l_item_external_uuid uuid;
      l_constraint_name    text;
   BEGIN
      CALL mi_logger.enter_f(
         p_logger_name   => c_Logger,
         p_function_name => c_action_name,
         p_message_text  => format('inf_id=%s, zip=%s, size=%s, files=%s',
                                   p_inf_id, l_czip_name, p_izip_size, p_izip_files_count),
         p_inf_id        => p_inf_id
      );

      p_req_id   := NULL;
      p_itm_id   := NULL;
      p_ret_code := RET_FAIL;
      p_ret_info := NULL;

      IF p_inf_id IS NULL THEN
         p_ret_info := 'MI_0600_INVALID_INF_ID: p_inf_id must not be NULL';
         RETURN;
      END IF;

      IF l_czip_name IS NULL THEN
         p_ret_info := 'MI_0600_INVALID_ZIP_NAME: p_czip_name must not be NULL or blank';
         RETURN;
      END IF;

      IF p_bzip_data IS NULL THEN
         p_ret_info := 'MI_0600_ZIP_REQUIRED: p_bzip_data must not be NULL';
         RETURN;
      END IF;

      IF p_icreate_type IS NULL THEN
         p_ret_info := 'MI_0600_INVALID_CREATE_TYPE: p_icreate_type must not be NULL';
         RETURN;
      END IF;

      BEGIN
         IF l_delivery_uuid IS NOT NULL AND p_inf_id IN (602, 604, 612) THEN
            CALL mi_0600_api.find_incoming_request(p_inf_id, l_delivery_uuid, p_req_id, p_itm_id);
            IF p_itm_id IS NOT NULL THEN
               p_ret_code := RET_EXISTS;
               p_ret_info := 'MI_0600_REQUEST_EXISTS: Incoming request already exists';
               RETURN;
            END IF;
         END IF;

         IF EXISTS (SELECT 1 FROM xxi.mi_0600 WHERE czip_name = l_czip_name) THEN
            RAISE unique_violation USING
               MESSAGE = 'MI_0600_DUPLICATE_ARCHIVE: archive already registered: ' || l_czip_name,
               CONSTRAINT = 'ux_mi_0600__czip_name';
         END IF;

         l_req_id := MI_request_Api.create_Request(
            p_inf_id                => p_inf_id,
            p_original_request_uuid => p_original_request_uuid,
            p_ctaxreq_id            => p_ctaxreq_id,
            p_message_uuid          => p_message_uuid,
            p_status_cd             => 0
         );

         -- Формат идентификаторов действующего маршрута 601/603/611.
         IF p_inf_id IN (601, 603, 611) THEN
            SELECT r.external_uuid
              INTO STRICT l_item_external_uuid
              FROM xxi.mi_req r
             WHERE r.req_id = l_req_id;
         ELSE
            l_item_external_uuid := gen_random_uuid();
         END IF;

         l_itm_id := MI_request_Api.next_Itm_Id();

         INSERT INTO xxi.mi_0600 (
            itm_id, external_uuid, req_id, czip_name, bzip_data,
            izip_size, izip_files_count, icreate_type, created_at
         ) VALUES (
            l_itm_id, l_item_external_uuid, l_req_id, l_czip_name, p_bzip_data,
            coalesce(p_izip_size, octet_length(p_bzip_data)),
            coalesce(p_izip_files_count, cardinality(p_file_names)),
            p_icreate_type, clock_timestamp()
         );

         INSERT INTO xxi.mi_0600_f (itm_id, czip_file_name)
         SELECT l_itm_id, btrim(f.file_name)
           FROM unnest(p_file_names) AS f(file_name)
          WHERE nullif(btrim(f.file_name), '') IS NOT NULL
         ON CONFLICT (itm_id, czip_file_name) DO NOTHING;

         p_req_id   := l_req_id;
         p_itm_id   := l_itm_id;
         p_ret_code := RET_OK;
         p_ret_info := 'MI_0600_REQUEST_CREATED: MI_0600 request created';
      EXCEPTION
         WHEN OTHERS THEN
            IF SQLSTATE = '23505' THEN
               -- Блок EXCEPTION откатил изменения до повторного поиска доставки.
               IF l_delivery_uuid IS NOT NULL AND p_inf_id IN (602, 604, 612) THEN
                  CALL mi_0600_api.find_incoming_request(p_inf_id, l_delivery_uuid, p_req_id, p_itm_id);
                  IF p_itm_id IS NOT NULL THEN
                     p_ret_code := RET_EXISTS;
                     p_ret_info := 'MI_0600_REQUEST_EXISTS: Incoming request already exists';
                     RETURN;
                  END IF;
               END IF;

               GET STACKED DIAGNOSTICS l_constraint_name = CONSTRAINT_NAME;
               IF l_constraint_name = 'ux_mi_0600__czip_name' THEN
                  RAISE unique_violation USING
                     MESSAGE = 'MI_0600_DUPLICATE_ARCHIVE: archive already registered: ' || l_czip_name;
               END IF;
            END IF;

            p_ret_info := 'MI_0600_CREATE_FAILED: ' || SQLERRM;

            CALL mi_logger.error(
               p_logger_name  => c_Logger,
               p_message_text => 'Ошибка в create_request',
               p_details_text => SQLERRM,
               p_inf_id       => p_inf_id
            );
      END;
      
      CALL mi_logger.exit_f(
         p_logger_name  => c_Logger,
         p_function_name=> c_action_Name,
         p_message_text => format('ret_code=%s, req_id=%s, itm_id=%s, info=%s', p_ret_code, p_req_id, p_itm_id, p_ret_info),
         p_inf_id       => p_inf_id
      );
      
   END;
   $procedure$


   /* Получение даты постановки файла в очередь на обработку в ФНС по его имени */
   CREATE FUNCTION get_fns_file_inqueue_date(
         p_file_name varchar
   )
      RETURNS date 
   AS 
   $function$
      #package
   DECLARE
      v_dsend_stamp date := NULL;
   BEGIN
      CALL mi_logger.enter_f(
         p_logger_name   => c_Logger,
         p_function_name => 'get_fns_file_inqueue_date',
         p_message_text  => 'p_fileName = ' || p_file_name,
         p_inf_id        => NULL
      );

      IF p_file_name IS NULL OR btrim(p_file_name) = '' THEN
         /*
         CALL mi_logger.exit_f(
            p_logger_name  => c_Logger,
            p_message_text => 'p_file_name is null or empty',
            p_inf_id       => NULL
         );
         */
         RETURN NULL;
      END IF;

      -- ЗАГЛУШКА: текущая системная дата
      -- v_dsend_stamp := date_trunc('day', clock_timestamp());

      SELECT MAX(date_trunc('day', h.dsend_stamp))
         INTO v_dsend_stamp
         FROM xxi.mi_0600 h
         JOIN xxi.mi_0600_f f ON f.itm_id = h.itm_id
        WHERE upper(btrim(f.czip_file_name)) = upper(btrim(p_file_name));

      CALL mi_logger.exit_f(
         p_logger_name   => c_Logger,
         p_function_name => 'get_fns_file_inqueue_date',
         p_message_text  => 'v_dsend_stamp = ' || coalesce(v_dsend_stamp::text, '<NULL>'),
         p_inf_id        => NULL
      );

      RETURN v_dsend_stamp;
   END;
   $function$


   /* Приём результата по элементу */
   CREATE PROCEDURE apply_item_result(
      IN  p_request_uuid    uuid,
      IN  p_message_uuid    uuid,
      IN  p_item_uuid       uuid,
      IN  p_response_kind   integer,
      IN  p_response_code   varchar,
      IN  p_response_info   varchar,
      IN  p_response_details text,
      IN  p_response_time   timestamptz,
      IN  p_payload_text    text,
      OUT p_ret_code        integer,
      OUT p_ret_info        varchar
   ) 
   AS 
   $procedure$
      #package
   BEGIN

      CALL mi_logger.enter_f(
         p_logger_name   => c_Logger,
         p_function_name => 'apply_item_result',
         p_message_text  => 'item_uuid=' || p_item_uuid,
         p_inf_id        => NULL
      );

      CALL MI_Item_Result_Api.apply_Item_Result(
         'xxi.mi_0600'::regclass,
         'MI_0600_Api.map_Item_Result(numeric,jsonb)'::regprocedure,
         p_request_uuid,
         p_message_uuid,
         p_item_uuid,
         p_response_kind,
         p_response_code,
         p_response_info,
         p_response_details,
         p_response_time,
         p_payload_text,
         p_ret_code,
         p_ret_info
      );

      CALL mi_logger.exit_f(
         p_logger_name   => c_Logger,
         p_function_name => 'apply_item_result',
         p_message_text  => format('ret_code=%s, ret_info=%s', p_ret_code, p_ret_info),
         p_inf_id        => NULL
      );

   END;
   $procedure$


   /* Разбор payload ответа по элементу */
   CREATE FUNCTION map_Item_Result ( 
      p_itm_id  numeric, 
      p_payload jsonb
   )
      RETURNS MI_Item_Result_Api.Item_Result 
   AS 
   $function$
      #package
   DECLARE
      l_state   numeric;
      l_message text;
      l_error   text;
      l_res     MI_Item_Result_Api.Item_Result;
   BEGIN

      CALL mi_logger.enter_f(
         p_logger_name   => c_Logger,
         p_function_name => 'map_item_result',
         p_message_text  => 'itm_id=' || p_itm_id,
         p_inf_id        => NULL
      );

      BEGIN
         l_state := (p_payload ->> 'status_cd')::numeric;
      EXCEPTION
         WHEN invalid_text_representation OR numeric_value_out_of_range THEN
              l_state := NULL;
      END;

      IF jsonb_typeof(p_payload -> 'message') IN ('string', 'number', 'boolean')
         AND length(p_payload ->> 'message') <= 2000
      THEN
         l_message := nullif(p_payload ->> 'message', '');
      END IF;

      IF jsonb_typeof(p_payload -> 'errorCode') IN ('string', 'number', 'boolean')
         AND length(p_payload ->> 'errorCode') <= 100
      THEN
         l_error := nullif(p_payload ->> 'errorCode', '');
      END IF;

      IF l_state >= 0 AND l_state < 'Infinity'::numeric THEN
         l_res.ires_code := l_state;
         l_res.cres_info := l_message;
      ELSE
         l_res.ires_code := RET_FAIL;
         l_res.cres_info := coalesce(l_message, 'Ошибка обработки запроса') || coalesce(' [' || l_error || ']', '');
      END IF;

      -- Сохраняет результат общий MI_Item_Result_Api.
      RETURN l_res;

   END;
   $function$


   /* */
   CREATE PROCEDURE send_request(
      IN  p_req_id   numeric,
      OUT p_ret_code integer,
      OUT p_ret_info varchar
   ) 
   AS 
   $procedure$
      #package
   DECLARE
      l_result  mi_resultctx.exec_result;
      l_status  numeric;
   BEGIN

      CALL mi_logger.enter_f(
         p_logger_name   => c_Logger,
         p_function_name => 'send_request',
         p_message_text  => 'req_id=' || p_req_id,
         p_inf_id        => NULL
      );

      p_ret_code := RET_FAIL;
      p_ret_info := NULL;

      BEGIN
         IF p_req_id IS NULL THEN
            p_ret_info := 'p_req_id is null';
            RETURN;
         END IF;

         SELECT status_cd INTO l_status
           FROM xxi.mi_req
          WHERE req_id = p_req_id;

         IF NOT FOUND THEN
            p_ret_info := 'Запрос с req_id=' || p_req_id || ' не найден';
            RETURN;
         END IF;

         IF l_status = 2 THEN
            p_ret_code := RET_OK;
            p_ret_info := 'Запрос в обработке, отправка ещё не подтверждена (status_cd=2)';
            RETURN;
         END IF;

         IF l_status = 3 THEN
            p_ret_code := RET_OK;
            p_ret_info := 'Запрос уже отправлен (status_cd=' || l_status || ')';
            RETURN;
         END IF;

         IF l_status = 1 THEN
            p_ret_code := RET_OK;
            p_ret_info := 'Запрос уже завершён';
            RETURN;
         END IF;

         -- Вызов отправки
         CALL mi_mbus.send_request(p_req_id, l_result);

         IF l_result.is_success THEN
            p_ret_code := RET_OK;
            p_ret_info := coalesce(l_result.result_info, 'Отправлено');
         ELSE
            p_ret_info := coalesce(l_result.result_info, 'Ошибка отправки');
         END IF;

         --p_ret_code := RET_OK;
         --p_ret_info := 'Отправка запроса имитирована (вызов mi_mbus.send_request закомментирован для теста)';

      EXCEPTION
         WHEN OTHERS THEN
            p_ret_info := SQLERRM;
            CALL mi_logger.error(
               p_logger_name   => c_Logger,
               p_message_text  => 'Ошибка в send_request',
               p_details_text  => SQLERRM,
               p_inf_id        => NULL
            );
      END;
      
      CALL mi_logger.exit_f (
         p_logger_name   => c_Logger,
         p_function_name => 'send_request',
         p_message_text  => format('ret_code=%s, info=%s', p_ret_code, p_ret_info),
         p_inf_id        => NULL
      );
      
   END;
   $procedure$


   CREATE PROCEDURE send_response(
      IN  p_rsp_id   numeric,
      OUT p_ret_code integer,
      OUT p_ret_info varchar
   ) AS $$
      #package
   DECLARE
      l_result mi_resultctx.exec_result;
      l_status numeric;
   BEGIN
      CALL mi_logger.enter_f(
         p_logger_name   => c_Logger,
         p_function_name => 'send_response',
         p_message_text  => 'rsp_id=' || p_rsp_id,
         p_inf_id        => NULL
      );

      p_ret_code := RET_FAIL;
      p_ret_info := NULL;

      BEGIN
         IF p_rsp_id IS NULL THEN
            p_ret_info := 'p_rsp_id is null';
            RETURN;
         END IF;

         SELECT status_cd INTO l_status
           FROM xxi.mi_rsp
          WHERE rsp_id = p_rsp_id;

         IF NOT FOUND THEN
            p_ret_info := 'Ответ с rsp_id=' || p_rsp_id || ' не найден';
            RETURN;
         END IF;

         IF l_status = 2 THEN
            p_ret_code := RET_OK;
            p_ret_info := 'Ответ уже отправлен';
            RETURN;
         ELSIF l_status = 0 THEN
            p_ret_info := 'Ответ ещё не готов к отправке (status_cd=0)';
            RETURN;
         END IF;

         -- Вызов отправки
         CALL mi_mbus.send_response(p_rsp_id, l_result);

         IF l_result.is_success THEN
            p_ret_code := RET_OK;
            p_ret_info := coalesce(l_result.result_info, 'Отправлено');
         ELSE
            p_ret_info := coalesce(l_result.result_info, 'Ошибка отправки');
         END IF;

         -- p_ret_code := RET_OK;
         -- p_ret_info := 'Отправка ответа имитирована (вызов mi_mbus.send_response закомментирован для теста)';

      EXCEPTION
         WHEN OTHERS THEN
            p_ret_info := SQLERRM;
            CALL mi_logger.error(
               p_logger_name   => c_Logger,
               p_message_text  => 'Ошибка в send_response',
               p_details_text  => SQLERRM,
               p_inf_id        => NULL
            );
      END;
      /*
      CALL mi_logger.exit_f(
         p_logger_name   => c_Logger,
         p_message_text  => format('ret_code=%s, info=%s', p_ret_code, p_ret_info),
         p_inf_id        => NULL
      );
      */
   END;
   $$

   -- Чтение расписания отправки из MI_prp (с кэшированием)
   CREATE FUNCTION get_schedule() RETURNS jsonb AS $$
      #package
   DECLARE
      l_value      varchar;
      l_updated_at timestamptz;
   BEGIN
      CALL mi_logger.enter_f(
         p_logger_name   => c_Logger,
         p_function_name => 'get_schedule',
         p_message_text  => 'Чтение расписания из MI_prp по ключу ' || c_Sched_Key,
         p_inf_id        => NULL
      );

      -- Читаем timestamp последнего изменения
      l_value := MI_prp.get_sys_property(c_Sched_Upd_Key, NULL);
      IF l_value IS NOT NULL AND btrim(l_value) <> '' THEN
         l_updated_at := l_value::timestamptz;
      END IF;

      -- Кэш актуален
      IF l_updated_at IS NOT NULL AND g_sched_cache_at IS NOT NULL
         AND l_updated_at = g_sched_cache_at AND g_sched_cache IS NOT NULL THEN
         CALL mi_logger.info(
            p_logger_name   => c_Logger,
            p_message_text  => 'Расписание взято из кэша',
            p_inf_id        => NULL
         );
         RETURN g_sched_cache;
      END IF;

      -- Читаем JSON
      l_value := MI_prp.get_sys_property(c_Sched_Key, '{}');
      IF l_value IS NULL OR btrim(l_value) = '' THEN
         l_value := '{}';
      END IF;

      g_sched_cache    := l_value::jsonb;
      g_sched_cache_at := l_updated_at;
      /*
      CALL mi_logger.exit_f(
         p_logger_name   => c_Logger,
         p_message_text  => 'Расписание прочитано, длина ' || length(l_value),
         p_inf_id        => NULL
      );
      */
      RETURN g_sched_cache;

   EXCEPTION
      WHEN OTHERS THEN
         CALL mi_logger.error(
            p_logger_name   => c_Logger,
            p_message_text  => 'Ошибка чтения расписания',
            p_details_text  => SQLERRM,
            p_inf_id        => NULL
         );
         RETURN '{}'::jsonb;
   END;
   $$

   -- Сохранение расписания отправки в MI_prp
   CREATE PROCEDURE set_schedule(
      IN  p_entries  mi_0600_api.t_schedule_entry[],
      OUT p_ret_code integer,
      OUT p_ret_info varchar
   ) AS $$
      #package
   DECLARE
      l_json       jsonb := '{}'::jsonb;
      l_entry      mi_0600_api.t_schedule_entry;
      l_now        timestamptz := clock_timestamp();
      l_cmd_result mi_resultctx.exec_result;
   BEGIN
      CALL mi_logger.enter_f(
         p_logger_name   => c_Logger,
         p_function_name => 'set_schedule',
         p_message_text  => 'Запись расписания в MI_prp по ключу ' || c_Sched_Key,
         p_inf_id        => NULL
      );

      p_ret_code := RET_FAIL;
      p_ret_info := NULL;

      BEGIN
         IF p_entries IS NULL OR array_length(p_entries, 1) = 0 THEN
            p_ret_info := 'p_entries is null or empty';
            RETURN;
         END IF;

         FOREACH l_entry IN ARRAY p_entries
         LOOP
            IF l_entry.dow IS NULL OR l_entry.dow NOT BETWEEN 1 AND 7 THEN
               p_ret_info := 'Недопустимый день недели: ' || coalesce(l_entry.dow::varchar, '<NULL>') || ' (допустимо 1..7)';
               RETURN;
            END IF;

            IF l_entry.t_from >= l_entry.t_to THEN
               p_ret_info := 't_from должно быть меньше t_to';
               RETURN;
            END IF;

            l_json := jsonb_set(
               l_json,
               ARRAY[l_entry.dow::text],
               jsonb_build_object(
                  'from', to_char(l_entry.t_from, 'HH24:MI'),
                  'to',   to_char(l_entry.t_to,   'HH24:MI')
               )
            );
         END LOOP;

         CALL MI_prp.set_sys_property(c_Sched_Key,     l_json::text);
         CALL MI_prp.set_sys_property(c_Sched_Upd_Key, l_now::text);

         -- Сброс кэша
         g_sched_cache    := NULL;
         g_sched_cache_at := NULL;

         p_ret_code := RET_OK;

         -- Уведомление MI об изменении расписания
         BEGIN
            -- По какой-то причине падает в бесконечное зависание на шаге "QUERY_RECEIVE_X cor". Причина выясняется.
            CALL mi_mbus.send_command(
               p_result     => l_cmd_result,
               p_action     => 'SCHEDULE_CHANGE_NOTIFICATION',
               p_inf_id     => 601,
               p_req_id     => NULL,
               p_parameters => '{}'::jsonb
            );

            IF NOT l_cmd_result.is_success THEN
               CALL mi_logger.error(
                  p_logger_name   => c_Logger,
                  p_message_text  => 'Уведомление MI об изменении расписания не отправлено',
                  p_details_text  => coalesce(l_cmd_result.result_code, '<NULL>') || ': ' || coalesce(l_cmd_result.result_info, '<NULL>'),
                  p_inf_id        => 601
               );
            END IF;
         EXCEPTION
            WHEN OTHERS THEN
               CALL mi_logger.error(
                  p_logger_name   => c_Logger,
                  p_message_text  => 'Исключение при уведомлении MI об изменении расписания',
                  p_details_text  => SQLERRM,
                  p_inf_id        => 601
               );
         END;

      EXCEPTION
         WHEN OTHERS THEN
            p_ret_info := SQLERRM;
            CALL mi_logger.error(
               p_logger_name   => c_Logger,
               p_message_text  => 'Ошибка сохранения расписания',
               p_details_text  => SQLERRM,
               p_inf_id        => NULL
            );
      END;
      /*
      CALL mi_logger.exit_f(
         p_logger_name   => c_Logger,
         p_message_text  => format('ret_code=%s, info=%s', p_ret_code, p_ret_info),
         p_inf_id        => NULL
      );
      */
   END;
   $$

   CREATE PROCEDURE send_pending(
      OUT p_ret_code integer,
      OUT p_ret_info varchar
   ) AS $$
      #package
   DECLARE
      l_item       record;
      l_sub_ret    integer;
      l_sub_info   varchar;
      l_schedule   jsonb;
      l_dow        smallint;
      l_t_from     time;
      l_t_to       time;
      l_workday    integer;
      l_now_time   time;
      l_sent_req   integer := 0;
      l_failed_req integer := 0;
      l_sent_rsp   integer := 0;
      l_failed_rsp integer := 0;
      l_use_calendar boolean;
      l_use_sched    varchar;
      l_currency     varchar;
   BEGIN
      CALL mi_logger.enter_f(
         p_logger_name   => c_Logger,
         p_function_name => 'send_pending',
         p_message_text  => 'Запуск периодической отправки',
         p_inf_id        => NULL
      );

      p_ret_code := RET_FAIL;
      p_ret_info := NULL;

      BEGIN
         -- Чтение настройки использования календаря
         l_use_sched    := MI_prp.get_Wsp_Property(600, 'USE_SCHEDULE', c_Use_Schedule_Default);
         l_use_calendar := mi_utils.to_bool(l_use_sched);

         CALL mi_logger.info(
            p_logger_name   => c_Logger,
            p_message_text  => 'USE_SCHEDULE=' || l_use_sched || ', use_calendar=' || l_use_calendar,
            p_inf_id        => NULL
         );

         -- Проверка наличия неотправленных запросов
         PERFORM 1 FROM xxi.mi_req r
            WHERE r.status_cd = 0 AND r.inf_id IN (601, 603, 611)
         UNION ALL
         SELECT 1 FROM xxi.mi_rsp s
            JOIN xxi.mi_req r ON r.req_id = s.req_id
            WHERE s.status_cd = 1 AND r.inf_id IN (602, 604, 612)
            LIMIT 1;
         IF NOT FOUND THEN
            CALL mi_logger.info(
               p_logger_name   => c_Logger,
               p_message_text  => 'Нет запросов в статусе 0 или ответов в статусе 1, выход из функции',
               p_inf_id        => NULL
            );
            p_ret_code := RET_OK;
            RETURN;
         END IF;

         -- Проверка календаря
         IF l_use_calendar THEN
            -- Валюта календаря из настроек
            l_currency := MI_prp.get_Wsp_Property(600, 'CURRENCY', NULL);
            -- pcaliso.is_workday: 0 = рабочий день, 1 = нерабочий, < 0 = нет данных (инвертировано)
            l_workday := 1 - pcaliso.is_workday(l_currency, clock_timestamp()::date);

            IF l_workday = 0 THEN
               CALL mi_logger.info(
                  p_logger_name   => c_Logger,
                  p_message_text  => 'Нерабочий день по календарю, отправка пропущена',
                  p_inf_id        => NULL
               );
               p_ret_code := RET_OK;
               RETURN;
            ELSIF l_workday > 1 THEN
               CALL mi_logger.info(
                  p_logger_name   => c_Logger,
                  p_message_text  => 'Нет данных в календаре, день считается рабочим',
                  p_inf_id        => NULL
               );
            END IF;

            -- Проверка расписания
            l_schedule := mi_0600_api.get_schedule();
            l_dow      := extract(isodow FROM clock_timestamp())::smallint;

            IF l_schedule ? l_dow::text THEN
               l_t_from   := (l_schedule -> l_dow::text ->> 'from')::time;
               l_t_to     := (l_schedule -> l_dow::text ->> 'to')::time;
               l_now_time := clock_timestamp()::time;

               IF l_t_from IS NOT NULL AND l_t_to IS NOT NULL
                  AND NOT (l_now_time BETWEEN l_t_from AND l_t_to) THEN
                  CALL mi_logger.info(
                     p_logger_name   => c_Logger,
                     p_message_text  => format('Текущее время %s вне окна %s-%s, отправка пропущена',
                                               l_now_time, l_t_from, l_t_to),
                     p_inf_id        => NULL
                  );
                  p_ret_code := RET_OK;
                  RETURN;
               END IF;
            ELSE
               CALL mi_logger.info(
                  p_logger_name   => c_Logger,
                  p_message_text  => 'Расписание для текущего дня не задано, отправка без ограничений',
                  p_inf_id        => NULL
               );
            END IF;
         END IF;

         -- 1. Отправка запросов-инициаторов (отдельными транзакциями)
         FOR l_item IN
            SELECT r.req_id
               FROM xxi.mi_req r
               JOIN xxi.mi_inf i ON i.inf_id = r.inf_id
            WHERE r.status_cd = 0
               AND r.inf_id IN (601, 603, 611)
               AND i.initiator_cd = -1
         LOOP
            l_sub_ret  := NULL;
            l_sub_info := NULL;

            BEGIN AUTONOMOUS
               CALL mi_0600_api.send_request(l_item.req_id, l_sub_ret, l_sub_info);
            EXCEPTION
               WHEN OTHERS THEN
                  l_sub_ret  := RET_FAIL;
                  l_sub_info := SQLERRM;
                  CALL mi_logger.error(
                     p_logger_name   => c_Logger,
                     p_message_text  => 'Исключение при отправке req_id=' || l_item.req_id,
                     p_details_text  => SQLERRM,
                     p_inf_id        => NULL
                  );
            END;

            IF l_sub_ret = RET_OK THEN
               l_sent_req := l_sent_req + 1;
            ELSE
               l_failed_req := l_failed_req + 1;
               CALL mi_logger.error(
                  p_logger_name   => c_Logger,
                  p_message_text  => 'Ошибка отправки req_id=' || l_item.req_id,
                  p_details_text  => l_sub_info,
                  p_inf_id        => NULL
               );
            END IF;
         END LOOP;

         -- 2. Отправка ответов (отдельными транзакциями)
         FOR l_item IN
            SELECT s.rsp_id
               FROM xxi.mi_rsp s
               JOIN xxi.mi_req r ON r.req_id = s.req_id
               JOIN xxi.mi_inf i ON i.inf_id = r.inf_id
            WHERE s.status_cd = 1
               AND r.inf_id IN (602, 604, 612)
               AND i.initiator_cd = 1
         LOOP
            l_sub_ret  := NULL;
            l_sub_info := NULL;

            BEGIN AUTONOMOUS
               CALL mi_0600_api.send_response(l_item.rsp_id, l_sub_ret, l_sub_info);
            EXCEPTION
               WHEN OTHERS THEN
                  l_sub_ret  := RET_FAIL;
                  l_sub_info := SQLERRM;
                  CALL mi_logger.error(
                     p_logger_name   => c_Logger,
                     p_message_text  => 'Исключение при отправке rsp_id=' || l_item.rsp_id,
                     p_details_text  => SQLERRM,
                     p_inf_id        => NULL
                  );
            END;

            IF l_sub_ret = RET_OK THEN
               l_sent_rsp := l_sent_rsp + 1;
            ELSE
               l_failed_rsp := l_failed_rsp + 1;
               CALL mi_logger.error(
                  p_logger_name   => c_Logger,
                  p_message_text  => 'Ошибка отправки rsp_id=' || l_item.rsp_id,
                  p_details_text  => l_sub_info,
                  p_inf_id        => NULL
               );
            END IF;
         END LOOP;

         CALL mi_logger.info(
            p_logger_name   => c_Logger,
            p_message_text  => format('Отправлено: запросов %s (ошибок %s), ответов %s (ошибок %s)',
                                      l_sent_req, l_failed_req, l_sent_rsp, l_failed_rsp),
            p_inf_id        => NULL
         );

         p_ret_code := RET_OK;

      EXCEPTION
         WHEN OTHERS THEN
            p_ret_info := SQLERRM;
            CALL mi_logger.error(
               p_logger_name   => c_Logger,
               p_message_text  => 'Ошибка в send_pending',
               p_details_text  => SQLERRM,
               p_inf_id        => NULL
            );
      END;
      /*
      CALL mi_logger.exit_f(
         p_logger_name   => c_Logger,
         p_message_text  => format('ret_code=%s, info=%s', p_ret_code, p_ret_info),
         p_inf_id        => NULL
      );
      */
   END;
   $$

   -- Дневной расчёт без привязки к текущему времени.
   CREATE FUNCTION calc_schedule_day(p_day date) RETURNS jsonb AS $$
      #package
      #private
   DECLARE
      l_use      integer;
      l_workday  integer;
      l_currency varchar;
      l_begin    time;
      l_end      time;
   BEGIN
      l_use := CASE WHEN mi_utils.to_bool(mi_prp.get_wsp_property(600, 'USE_SCHEDULE', c_Use_Schedule_Default))
                    THEN 1 ELSE 0 END;
      IF l_use = 1 THEN
         l_currency := mi_prp.get_wsp_property(600, 'CURRENCY', NULL);
         -- Календарь возвращает 1 для нерабочего дня. Отсутствие данных считаем рабочим днём.
         l_workday := CASE WHEN pcaliso.is_workday(l_currency, p_day) = 1 THEN 0 ELSE 1 END;

         IF l_workday = 1 THEN
            SELECT min(coalesce(u.twrtstart::time, TIME '10:00')),
                   max(coalesce(u.twrtend::time, TIME '18:00'))
              INTO l_begin, l_end
              FROM xxi.usr u
             WHERE xxi_user.get_account_status(u.cusrlogname) = 'OPEN'
               AND u.dusrfire IS NULL
               AND NOT EXISTS (
                     SELECT 1
                       FROM xxi.usr_block_period b
                      WHERE b.user_id = u.iusrid
                        AND p_day BETWEEN b.date_from AND b.date_to
                   )
               AND odb_pkg.is_action(6144, u.iusrid) > 0;
         END IF;
      END IF;

      RETURN jsonb_build_object(
         'use', l_use,
         'workday', l_workday,
         'beg', to_char(p_day + l_begin, 'HH24:MI'),
         'end', to_char(p_day + l_end, 'HH24:MI')
      );
   END;
   $$

   -- Сначала берём общую со сбросом блокировку, затем повторяем чтение.
   CREATE FUNCTION load_schedule_day(p_day date, p_cache_key text) RETURNS jsonb AS $$
      #package
      #private
   DECLARE
      l_calc jsonb;
   BEGIN AUTONOMOUS
      CALL mi_cache_api.lock_global_key(c_Schedule_Lock_Ns, c_Schedule_Lock_Key);
      l_calc := mi_cache_api.get_global_json(c_Schedule_Cache_Ns, p_cache_key);
      IF l_calc IS NULL THEN
         l_calc := mi_0600_api.calc_schedule_day(p_day);
         CALL mi_cache_api.put_global_value(c_Schedule_Cache_Ns, p_cache_key, p_cache_json => l_calc::text);
      END IF;
      RETURN l_calc;
   END;
   $$

   -- Конфигурация расписания для внешнего микросервиса.
   CREATE PROCEDURE get_schedule_config(
      OUT p_use_schedule  integer,
      OUT p_is_workday    integer,
      OUT p_begin_time    time,
      OUT p_end_time      time,
      OUT p_schedule_info text,
      OUT p_resolved_date date,
      OUT p_ret_code      integer,
      OUT p_ret_info      varchar,
      IN  p_on_date       date DEFAULT NULL
   ) AS $$
      #package
   DECLARE
      l_moment   timestamp;
      l_day_text text;
      l_calc     jsonb;
      l_begin    time;
      l_end      time;
   BEGIN
      CALL mi_logger.enter_f(
         p_logger_name   => c_Logger,
         p_function_name => 'get_schedule_config',
         p_message_text  => 'Запрос конфигурации расписания, p_on_date=' || coalesce(p_on_date::text, '<NULL>'),
         p_inf_id        => NULL
      );

      p_use_schedule  := NULL;
      p_is_workday    := NULL;
      p_begin_time    := NULL;
      p_end_time      := NULL;
      p_schedule_info := NULL;
      p_resolved_date := NULL;
      p_ret_code      := RET_FAIL;
      p_ret_info      := NULL;

      BEGIN
         -- JDBC передаёт LocalDate. Явная дата означает полночь, NULL — текущий момент.
         l_moment := coalesce(p_on_date::timestamp, clock_timestamp()::timestamp);
         p_resolved_date := l_moment::date;
         l_day_text := to_char(p_resolved_date::timestamp, 'YYYY-MM-DD');

         l_calc := mi_cache_api.get_global_json(c_Schedule_Cache_Ns, l_day_text);
         IF l_calc IS NULL THEN
            l_calc := mi_0600_api.load_schedule_day(p_resolved_date, l_day_text);
         END IF;

         p_use_schedule := (l_calc ->> 'use')::integer;
         p_is_workday := (l_calc ->> 'workday')::integer;
         l_begin := (l_calc ->> 'beg')::time;
         l_end := (l_calc ->> 'end')::time;

         IF p_use_schedule = 0 THEN
            NULL;
         ELSIF p_is_workday = 0 THEN
            p_schedule_info := jsonb_build_object(
               'working', false, 'reason', 'nonWorkingDay', 'resolvedDate', l_day_text
            )::text;
         ELSIF date_trunc('minute', l_moment)::time BETWEEN l_begin AND l_end THEN
            p_begin_time := l_begin;
            p_end_time := l_end;
            p_schedule_info := jsonb_build_object(
               'working', true, 'resolvedDate', l_day_text,
               'day_beg', l_calc ->> 'beg', 'day_end', l_calc ->> 'end'
            )::text;
         ELSE
            p_schedule_info := jsonb_build_object(
               'working', false, 'reason', 'noUsersOnDuty', 'resolvedDate', l_day_text
            )::text;
         END IF;

         p_ret_code := RET_OK;
      EXCEPTION
         WHEN OTHERS THEN
            p_ret_info := SQLSTATE || ': ' || SQLERRM;
            CALL mi_logger.error(
               p_logger_name  => c_Logger,
               p_message_text => 'Ошибка в get_schedule_config',
               p_details_text => p_ret_info,
               p_inf_id       => NULL
            );
      END;

      CALL mi_logger.exit_f(
         p_logger_name   => c_Logger,
         p_function_name => 'get_schedule_config',
         p_message_text  => format('ret_code=%s, use_schedule=%s, is_workday=%s, resolved_date=%s, info=%s',
                                   p_ret_code, p_use_schedule, p_is_workday, p_resolved_date, p_ret_info),
         p_inf_id        => NULL
      );

   END;
   $$

   -- Сбрасывает дневные расчёты после изменения календаря или состава дежурных.
   CREATE PROCEDURE reset_schedule_cache() AS $$
      #package
   BEGIN AUTONOMOUS
      CALL mi_cache_api.lock_global_key(c_Schedule_Lock_Ns, c_Schedule_Lock_Key);
      CALL mi_cache_api.invalidate_global_namespace(c_Schedule_Cache_Ns);
      CALL mi_logger.info(
         p_logger_name  => c_Logger,
         p_message_text => 'reset_schedule_cache: кэш расписания сброшен',
         p_inf_id       => NULL
      );
   END;
   $$

   -- Выдаёт один входящий ZIP. Транзакцией управляет вызывающая сторона.
   CREATE PROCEDURE take_Zip (
      OUT p_itm_id    numeric,
      OUT p_inf_id    numeric,
      OUT p_czip_name varchar,
      OUT p_bzip_data bytea
   )
   AS 
      $procedure$
   BEGIN

      CALL mi_logger.enter_f (
         p_logger_name   => c_Logger,
         p_function_name => 'take_Zip',
         p_message_text  => 'Выдача одного входящего ZIP',
         p_inf_id        => NULL
      );

      WITH next_zip AS (
         SELECT a.itm_id, r.inf_id
           FROM xxi.mi_0600 a
           JOIN xxi.mi_req r ON r.req_id = a.req_id
          WHERE r.inf_id IN (602, 604, 612)
            AND a.taken_at IS NULL
            AND octet_length(a.bzip_data) > 0
          ORDER BY a.created_at, a.itm_id
          LIMIT 1
          FOR UPDATE OF a SKIP LOCKED
      )
      UPDATE xxi.mi_0600 a
         SET taken_at = clock_timestamp()
        FROM next_zip n
       WHERE a.itm_id = n.itm_id
      RETURNING a.itm_id, n.inf_id, a.czip_name, a.bzip_data
           INTO p_itm_id, p_inf_id, p_czip_name, p_bzip_data;

      CALL mi_logger.exit_f(
         p_logger_name   => c_Logger,
         p_function_name => 'take_Zip',
         p_message_text  => 'Zip_Name=' || coalesce(p_czip_name, '<NULL>'),
         p_inf_id        => p_inf_id,
         p_itm_id        => p_itm_id
      );

   END;
   $procedure$

   -- Подтверждает успешную обработку ZIP в транзакции take_Zip.
   CREATE PROCEDURE complete_Zip (
      IN  p_itm_id       numeric,
      OUT p_processed_at timestamptz
   ) AS $$
   BEGIN

      CALL mi_logger.enter_f (
         p_logger_name   => c_Logger,
         p_function_name => 'complete_Zip',
         p_message_text  => 'Подтверждение ZIP',
         p_itm_id        => p_itm_id
      );

      UPDATE xxi.mi_0600 a
         SET processed_at = clock_timestamp()
       WHERE a.itm_id = p_itm_id
         AND a.taken_at IS NOT NULL
         AND a.processed_at IS NULL
   RETURNING 
             a.processed_at INTO p_processed_at;

      IF NOT FOUND THEN

         SELECT a.processed_at
           INTO p_processed_at
           FROM xxi.mi_0600 a
          WHERE 
                a.itm_id = p_itm_id;
      END IF;

      CALL mi_logger.exit_f(
         p_logger_name   => c_Logger,
         p_function_name => 'complete_Zip',
         p_message_text  => 'processed_at=' || coalesce(p_processed_at::text, '<NULL>'),
         p_itm_id        => p_itm_id
      );

   END;
   $$

   -- Установка dsend_stamp
   CREATE PROCEDURE on_request_sent(p_req_id numeric) AS $$
      #package
   BEGIN

      UPDATE xxi.mi_0600
         SET dsend_stamp = clock_timestamp()
       WHERE req_id = p_req_id
         AND dsend_stamp IS NULL;

      IF FOUND THEN
         CALL mi_logger.info(
            p_logger_name  => c_Logger,
            p_message_text => 'MI_0600 request marked as sent, req_id=' || p_req_id,
            p_action_cd    => 'request_sent',
            p_req_id       => p_req_id
         );
      END IF;
   END;
   $$


CREATE PROCEDURE take_zip_with_itm_id( 
    IN p_inf_id numeric, 
   OUT p_itm_id numeric, 
   OUT p_czip_name character varying, 
   OUT p_bzip_data bytea
)
  LANGUAGE 
   plpgsql
AS 
$procedure$
   #package
BEGIN

      CALL mi_logger.enter_f (
         p_logger_name   => c_Logger,
         p_function_name => 'take_zip_with_itm_id',
         p_message_text  => 'Выдача одного входящего ZIP',
         p_inf_id        => p_inf_id
      );

      WITH next_zip AS (
         SELECT a.itm_id, r.inf_id
           FROM xxi.mi_0600 a
           JOIN xxi.mi_req r ON r.req_id = a.req_id
          WHERE r.inf_id = p_inf_id
            AND r.inf_id IN (602, 604, 612)
            AND a.taken_at IS NULL
            AND octet_length(a.bzip_data) > 0
          ORDER BY a.created_at, a.itm_id
          LIMIT 1
          FOR UPDATE OF a SKIP LOCKED
      )

      UPDATE xxi.mi_0600 a
         SET taken_at = clock_timestamp()
        FROM next_zip n
       WHERE a.itm_id = n.itm_id
      RETURNING a.itm_id, a.czip_name, a.bzip_data
           INTO p_itm_id, p_czip_name, p_bzip_data;

      CALL mi_logger.exit_f(
         p_logger_name   => c_Logger,
         p_function_name => 'take_zip_with_itm_id',
         p_message_text  => 'Zip_Name=' || coalesce(p_czip_name, '<NULL>'),
         p_inf_id        => p_inf_id,
         p_itm_id        => p_itm_id
      );

END;
$procedure$
;

COMMENT ON SCHEMA mi_0600_api IS 'MI-edo. ВС: 601,602,603,604,611,612. v1.3.0, {$Id$}'
;
