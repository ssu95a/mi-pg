create or replace package MI_Item_Result_Api

CREATE TYPE Item_Result AS (
   ires_code numeric,
   cres_info text
)


/* Инициализация пакета */
CREATE FUNCTION __init__()
    RETURNS void
AS
$init$
DECLARE

   cVersion     CONSTANT varchar(100) := '1.1.0';

   cPkg_Name    CONSTANT varchar(20 ) := 'MI_Item_Result_Api'; 
   cLogger      CONSTANT varchar(20 ) := 'mi.req.itm'; 

   ret_OK       CONSTANT int4 := 0;
   ret_FAIL     CONSTANT int4 := -1;

BEGIN
    RAISE DEBUG 'Package "MI_resultCtx" - % - initialized', cVersion;
END;
$init$


/* Версия */
CREATE FUNCTION get_Version()
    RETURNS varchar
AS
$function$
   #package
BEGIN
   RETURN cVersion;
END;
$function$


/* */
CREATE PROCEDURE parse_Json_Payload (
   in p_payload_text text,
  out p_payload_json jsonb, 
  out p_ret_Code     int4, 
  out p_ret_Info     varchar 
)
AS 
$procedure$
   #package
DECLARE
   cFunc CONSTANT varchar := cPkg_Name || '.parse_Json_Payload';
BEGIN
   p_payload_json := p_payload_text::jsonb;
   p_ret_Code     := ret_Ok;
EXCEPTION
   WHEN OTHERS THEN
      DECLARE
         ex TS.T_StackedDiagnostics;
      BEGIN
        GET STACKED DIAGNOSTICS                       
            ex.RETURNED_SQLSTATE    = RETURNED_SQLSTATE,  
            ex.MESSAGE_TEXT         = MESSAGE_TEXT,
            ex.PG_EXCEPTION_DETAIL  = PG_EXCEPTION_DETAIL,
            ex.PG_EXCEPTION_HINT    = PG_EXCEPTION_HINT,
            ex.PG_EXCEPTION_CONTEXT = PG_EXCEPTION_CONTEXT;   
      
         p_ret_info := 'p_payload_text is not valid JSON: ' || TS.WhenOthersError( cFunc, ex );
         p_ret_Code := ret_Fail;
      END; 
END;
$procedure$


/* Закрывает запрос если все итемы закрыты */
CREATE PROCEDURE try_Complete_Request (
   in  p_item_table regclass,
   in  p_req_id     numeric,
  out  p_row_count  int4
)
AS
$procedure$
   #package
   #private
BEGIN
   EXECUTE format(
      $sql$
      UPDATE xxi.mi_req r
         SET status_cd = 1
       WHERE r.status_cd = 3
         AND r.req_id = $1
         AND NOT EXISTS (
               SELECT 1
                 FROM %s i
                WHERE i.req_id = r.req_id
                  AND i.message_uuid IS NULL
         )
      $sql$,
      p_item_table
   )
   USING p_req_id;

   GET DIAGNOSTICS p_row_count = ROW_COUNT;

END;
$procedure$

/* */
CREATE PROCEDURE apply_Item_Result (

   in p_item_Table        regclass,
   in p_payload_Mapper    regproc,

   in p_request_uuid      uuid,
   in p_message_uuid      uuid,
   in p_item_uuid         uuid,

   in p_response_kind     int4,

   in p_response_code     varchar,
   in p_response_info     varchar,
   in p_response_details  text,
   in p_response_time     timestamptz,

   in p_payload_text      text,

  out p_ret_code          int4,
  out p_ret_info          varchar,
  
   in p_payload_type      varchar DEFAULT 'json'
)
AS 
$procedure$
   #package
DECLARE

   c_Already_applied      CONSTANT int4 := 1;
   c_Other_applied        CONSTANT int4 := 2;

   l_itm_id               numeric(12);
   l_req_Id               numeric(12);

   l_current_message_uuid uuid;

   l_payload_type         varchar;
   l_payload_json         jsonb;
   l_payload_xml          xml;

   l_item_Result          MI_Item_Result_Api.item_Result;

   l_row_Count            int4;

BEGIN

   call MI_logger.enter_f( cLogger, cPkg_Name || '.apply_Item_Result', 
      'p_item_Table = ' || p_item_Table::varchar || ', p_request_uuid = ' || p_request_uuid || ', p_item_uuid = ' || p_item_uuid || ', p_response_kind = ' || p_response_kind || ', p_response_code = ' || p_response_code 
   );

   p_ret_code := ret_Fail;
   p_ret_info := NULL;

   l_payload_type := lower(coalesce(nullif(btrim(p_payload_type), ''), 'json'));

   IF p_request_uuid IS NULL THEN
      p_ret_info := 'p_request_uuid is null';
      RETURN;
   END IF;

   IF p_message_uuid IS NULL THEN
      p_ret_info := 'p_message_uuid is null';
      RETURN;
   END IF;

   IF p_item_uuid IS NULL THEN
      p_ret_info := 'p_item_uuid is null';
      RETURN;
   END IF;

   IF p_response_kind IS NULL THEN
      p_ret_info := 'p_response_kind is null';
      RETURN;
   END IF;

   IF p_response_time IS NULL THEN
      p_ret_info := 'p_response_time is null';
      RETURN;
   END IF;

   if p_response_kind not in (ret_OK,ret_Fail) then
      p_ret_info := 'unsupported p_response_kind: ' || p_response_kind;
      RETURN;
   end if;

   if l_payload_type not in ('json','xml','text') then
      p_ret_info := 'unsupported p_payload_type: ' || l_payload_type || ' (supported: json, xml, text)';
      RETURN;
   end if;

   IF p_item_table = to_regclass('xxi.mi_0600') THEN
      -- to_Sent блокирует заголовок перед обновлением элемента триггером.
      PERFORM 1
        FROM xxi.mi_req r
        JOIN xxi.mi_0600 i ON i.req_id = r.req_id
       WHERE r.external_uuid = p_request_uuid
         AND i.external_uuid = p_item_uuid
         AND r.inf_id IN (601, 603, 611)
       FOR UPDATE OF r;
   END IF;

   EXECUTE format(
      $sql$
      SELECT i.itm_id,
             i.message_uuid,
             i.req_id
        FROM xxi.mi_req r
        JOIN %s i
          ON i.req_id = r.req_id
       WHERE r.external_uuid = $1
         AND i.external_uuid = $2
       FOR UPDATE OF i
      $sql$,
      p_item_table
   )
   INTO l_itm_id,
        l_current_message_uuid,
        l_req_Id
   USING p_request_uuid,
         p_item_uuid;

   IF l_itm_id IS NULL THEN
      p_ret_info := 'item not found: table=' || p_item_table || ', request_uuid=' || p_request_uuid || ', item_uuid=' || p_item_uuid;
      RETURN;

   END IF;

   IF l_current_message_uuid IS NOT NULL 
   THEN

      -- пытаемся завершить весь запрос, если вдруг не 
      call MI_Item_Result_Api.try_Complete_Request( p_item_Table, l_req_Id, l_row_Count );

      IF l_current_message_uuid = p_message_uuid THEN
         p_ret_code := c_Already_applied;
         p_ret_info := 'Item already applied';
         
         RETURN;

      END IF;

      p_ret_info := 'item already applied by another message: current_message_uuid=' || l_current_message_uuid || ', new_message_uuid=' || p_message_uuid;
      p_ret_code := c_Other_applied;

      RETURN;

   END IF;

   IF p_response_kind = ret_OK
   THEN

      IF p_payload_text IS NULL OR btrim(p_payload_text) = '' THEN
         p_ret_info := 'p_payload_text is null or empty for successful item';

         RETURN;

      END IF;

      IF l_payload_type = 'json' THEN

         -- разбор PayLoad
         DECLARE
            l_parse_ret_code int4;
            l_parse_ret_info varchar;
         BEGIN

            call MI_Item_Result_Api.parse_Json_Payload( p_payload_text, l_payload_json, l_parse_ret_code, l_parse_ret_info );

            IF l_parse_ret_code IS DISTINCT FROM ret_OK THEN
               p_ret_info := coalesce( l_parse_ret_info, 'JSON payload parsing failed');
            
               RETURN;
            
            END IF;

         END;

         -- маппинг payload
         BEGIN

            EXECUTE format( 'SELECT * FROM %s($1,$2)', p_payload_Mapper )
               INTO l_item_Result
              USING l_itm_Id, l_payload_json;

            EXCEPTION
               WHEN others THEN
                  GET STACKED DIAGNOSTICS
                      p_ret_info = MESSAGE_TEXT;

                  p_ret_info := 'successful payload business mapping failed: ' || p_ret_info;

            RETURN;

         END;

      ELSIF l_payload_type = 'xml' THEN

         -- Проверка на валидность XML и приведение к типу xml
         BEGIN
            l_payload_xml := p_payload_text::xml;
         EXCEPTION
            WHEN others THEN
               GET STACKED DIAGNOSTICS
                   p_ret_info = MESSAGE_TEXT;

               p_ret_info := 'p_payload_text is not valid XML: ' || p_ret_info;
               RETURN;
         END;

         -- маппинг payload
         BEGIN

            EXECUTE format( 'SELECT * FROM %s($1,$2)', p_payload_Mapper )
               INTO l_item_Result
              USING l_itm_Id, l_payload_xml;

            EXCEPTION
               WHEN others THEN
                  GET STACKED DIAGNOSTICS
                      p_ret_info = MESSAGE_TEXT;

                  p_ret_info := 'successful payload business mapping failed: ' || p_ret_info;

            RETURN;

         END;

      ELSE -- text: передаём как есть, без обертки и без проверок

         BEGIN

            EXECUTE format( 'SELECT * FROM %s($1,$2)', p_payload_Mapper )
               INTO l_item_Result
              USING l_itm_Id, p_payload_text;

            EXCEPTION
               WHEN others THEN
                  GET STACKED DIAGNOSTICS
                      p_ret_info = MESSAGE_TEXT;

                  p_ret_info := 'successful payload business mapping failed: ' || p_ret_info;

            RETURN;

         END;

      END IF;

   ELSE -- p_response_kind = ret_FAIL

      IF p_payload_text IS NOT NULL THEN
         p_ret_info := 'p_payload_text must be null for failed item';
         RETURN;
      END IF;   

      IF p_response_code IS NULL OR btrim(p_response_code) = '' THEN
         p_ret_info := 'p_response_code is null or empty for failed item';
         RETURN;
      END IF;

      l_item_Result.iRes_Code := ret_Fail;
      l_item_Result.cRes_Info := COALESCE( NULLIF(p_response_info, ''), NULLIF(p_response_details, ''), p_response_code );

   END IF;

   EXECUTE format(
      $sql$
      UPDATE %s
         SET ires_code    = $1,
             cres_info    = $2,
             tres_time    = $3,
             message_uuid = $4,
             error_code   = $5
       WHERE itm_id = $6
         AND message_uuid IS NULL
      $sql$,
      p_item_Table
   )
   USING l_item_Result.ires_Code,
         l_item_Result.cres_Info,
         p_response_time,
         p_message_uuid,
         CASE
            WHEN p_response_kind = ret_Fail
            THEN p_response_code
                 ELSE NULL
         END,
         l_itm_id;

   GET DIAGNOSTICS l_row_count = ROW_COUNT;

   IF l_row_count <> 1 THEN
      p_ret_info := 'item outcome was not applied, table=' || p_item_table || ', row_count=' || l_row_count;
      CALL MI_logger.exit_f(
         p_logger_name   => cLogger,
         p_function_name => cPkg_Name || '.apply_Item_Result',
         p_message_text  => p_ret_info,
         p_req_id        => l_req_Id,
         p_itm_id        => l_itm_Id
      );
      RETURN;
   END IF;

   -- пытаемся завершить весь запрос 
   call MI_Item_Result_Api.try_Complete_Request( p_item_Table, l_req_Id, l_row_Count );

   if l_row_Count = 1 then
      call MI_logger.info( cLogger, 'Request is closed', p_req_id =>l_req_Id, p_itm_id => l_itm_Id );
   end if;

   p_ret_code := ret_OK;
   --p_ret_info := 'applied';
   p_ret_info := 'applied' || '; req_id=' || l_req_Id || '; request_completed_row_count=' || l_row_Count;

   CALL MI_logger.exit_f(
      p_logger_name   => cLogger,
      p_function_name => cPkg_Name || '.apply_Item_Result',
      p_message_text  => p_ret_info,
      p_req_id        => l_req_Id,
      p_itm_id        => l_itm_Id
   );

END;
$procedure$
; -- end_of_Package
COMMENT ON SCHEMA MI_Item_Result_Api IS 'MI-edo. API ответов на запрос. v1.1.0, {$Id$}'
;
