CREATE OR REPLACE PACKAGE mi_cache_api

   /** */
   CREATE FUNCTION __init__() RETURNS void 
   AS 
   $init$
   DECLARE
      c_Pkg_Name       CONSTANT varchar(100) := 'mi_cache_api'; 
      c_version        CONSTANT varchar(100) := '1.0.0';
      c_logger         CONSTANT varchar(50 ) := 'mi.cache';

      c_global_session CONSTANT text := '*';

   BEGIN
      raise debug 'Package "%" - % - initialized', c_Pkg_Name, c_Version;
   END;
   $init$


   /* */
   CREATE FUNCTION get_version() 
      RETURNS varchar 
   AS 
   $function$
      #package
   BEGIN
      RETURN c_version;
   END;
   $function$


   /* */
   CREATE FUNCTION current_cache_session() 
      RETURNS text 
   AS 
   $function$
      #package
      #private
   DECLARE
   BEGIN
      return SYS_CONTEXT('USERENV','SESSIONID')::text;
   END;
   $function$


   /* */
   CREATE PROCEDURE warn_input(
      IN p_action    varchar,
      IN p_reason    text,
      IN p_cache_ns  text,
      IN p_cache_key text DEFAULT NULL
   ) 
   AS 
   $procedure$
      #package
      #private
   BEGIN
      CALL mi_logger.warn (
         p_logger_name  => c_logger,
         p_action_cd    => p_action,
         p_message_text => format('%s, ns=%s, key=%s', p_reason, coalesce( left(p_cache_ns, 100), '<NULL>' ), coalesce( left(p_cache_key, 100 ), '<NULL>') )::varchar 
      );
   END;
   $procedure$


   /* */
   CREATE FUNCTION valid_namespace(p_action varchar, p_cache_ns text) 
      RETURNS boolean
   AS 
   $function$
      #package
      #private
   BEGIN
      
      IF nullif(btrim(p_cache_ns), '') IS NULL OR octet_length(p_cache_ns) > 100 THEN
         CALL mi_cache_api.warn_input(p_action, 'Пространство имён должно занимать от 1 до 100 байт', p_cache_ns);
         RETURN false;
      END IF;
      
      RETURN true;

   END;
   $function$


   /* */
   CREATE FUNCTION valid_key(p_action varchar, p_cache_ns text, p_cache_key text) 
      RETURNS boolean 
   AS 
   $function$
      #package
      #private
   BEGIN
      IF NOT mi_cache_api.valid_namespace(p_action, p_cache_ns) THEN
         RETURN false;
      END IF;

      IF nullif(btrim(p_cache_key), '') IS NULL OR octet_length(p_cache_key) > 100 THEN
         CALL mi_cache_api.warn_input(p_action, 'Ключ должен занимать от 1 до 100 байт', p_cache_ns, p_cache_key);
         RETURN false;
      END IF;

      RETURN true;
   END;
   $function$


   /* */
   CREATE FUNCTION read_entry (
      p_session_id text,
      p_cache_ns   text,
      p_cache_key  text,
      p_as_json    boolean
   )
   RETURNS 
      text 
   AS 
   $function$
      #package
      #private
   DECLARE
      l_value  text;
      l_action varchar := CASE WHEN p_as_json THEN 'get_json' ELSE 'get_value' END;
   BEGIN

      IF NOT mi_cache_api.valid_key(l_action, p_cache_ns, p_cache_key) THEN
         RETURN NULL;
      END IF;

      -- Читаем в текущей транзакции.
      SELECT CASE WHEN p_as_json THEN c.cache_json::text ELSE c.cache_val END
        INTO l_value
        FROM xxi.mi_cache c
       WHERE c.session_id = p_session_id
         AND c.cache_ns = p_cache_ns
         AND c.cache_key = p_cache_key;

      RETURN l_value;

   END;
   $function$


   /* */
   CREATE PROCEDURE store_entry(
      IN p_session_id text,
      IN p_cache_ns   text,
      IN p_cache_key  text,
      IN p_cache_val  text,
      IN p_cache_json text
   ) 
   AS 
   $procedure$
      #package
      #private
   DECLARE
      l_cache_val text := nullif( p_cache_val, '' );
      l_json      jsonb;
   BEGIN

      IF NOT mi_cache_api.valid_key('put', p_cache_ns, p_cache_key) THEN
         RETURN;
      END IF;

      IF (l_cache_val IS NULL) = (p_cache_json IS NULL) THEN
         CALL mi_cache_api.warn_input('put', 'Задайте ровно одно значение, скаляр или JSON', p_cache_ns, p_cache_key);
         RETURN;
      END IF;

      IF octet_length(l_cache_val) > 4000 THEN
         CALL mi_cache_api.warn_input('put', 'Скалярное значение превышает 4000 байт', p_cache_ns, p_cache_key);
         RETURN;
      END IF;

      IF p_cache_json IS NOT NULL THEN
         BEGIN
            l_json := p_cache_json::jsonb;
         EXCEPTION
            WHEN data_exception THEN
               CALL mi_cache_api.warn_input('put', 'Некорректный JSON', p_cache_ns, p_cache_key);
               RETURN;
         END;

         IF jsonb_typeof(l_json) NOT IN ('object', 'array') THEN
            CALL mi_cache_api.warn_input('put', 'Ожидается объект или массив JSON', p_cache_ns, p_cache_key);
            RETURN;
         END IF;
      END IF;

      BEGIN AUTONOMOUS

         INSERT INTO 
            xxi.mi_cache (session_id, cache_ns, cache_key, cache_val, cache_json)
         VALUES
            (p_session_id, p_cache_ns, p_cache_key, l_cache_val, l_json)
         ON 
            CONFLICT (session_id, cache_ns, cache_key) 
            DO UPDATE
            SET cache_val  = EXCLUDED.cache_val,
                cache_json = EXCLUDED.cache_json,
                dt_loaded  = clock_timestamp();
      END;
      
   END;
   $procedure$


   /* */
   CREATE PROCEDURE delete_entries(
      IN p_session_id text,
      IN p_cache_ns   text,
      IN p_cache_key  text,
      IN p_whole_ns   boolean
   )
   AS 
   $procedure$
      #package
      #private
   BEGIN
      IF p_whole_ns THEN
         IF NOT mi_cache_api.valid_namespace('invalidate_namespace', p_cache_ns) THEN
            RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Некорректное пространство имён кэша';
         END IF;
      ELSIF NOT mi_cache_api.valid_key('invalidate_key', p_cache_ns, p_cache_key) THEN
         RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Некорректный ключ или пространство имён кэша';
      END IF;

      BEGIN AUTONOMOUS
         DELETE FROM xxi.mi_cache c
          WHERE c.session_id = p_session_id
            AND c.cache_ns = p_cache_ns
            AND (p_whole_ns OR c.cache_key = p_cache_key);
      END;
   END;
   $procedure$


   /* */
   CREATE FUNCTION get_value(p_cache_ns text, p_cache_key text) RETURNS text AS $$
      #package
   BEGIN
      RETURN mi_cache_api.read_entry(mi_cache_api.current_cache_session(), p_cache_ns, p_cache_key, false);
   END;
   $$

   CREATE FUNCTION get_global_value(p_cache_ns text, p_cache_key text) RETURNS text AS $$
      #package
   BEGIN
      RETURN mi_cache_api.read_entry(c_global_session, p_cache_ns, p_cache_key, false);
   END;
   $$

   CREATE FUNCTION get_json(p_cache_ns text, p_cache_key text) RETURNS jsonb AS $$
      #package
   BEGIN
      RETURN mi_cache_api.read_entry(mi_cache_api.current_cache_session(), p_cache_ns, p_cache_key, true)::jsonb;
   END;
   $$

   CREATE FUNCTION get_global_json(p_cache_ns text, p_cache_key text) RETURNS jsonb AS $$
      #package
   BEGIN
      RETURN mi_cache_api.read_entry(c_global_session, p_cache_ns, p_cache_key, true)::jsonb;
   END;
   $$

   CREATE PROCEDURE put_value(
      IN p_cache_ns   text,
      IN p_cache_key  text,
      IN p_cache_val  text DEFAULT NULL,
      IN p_cache_json text DEFAULT NULL
   ) AS $$
      #package
   BEGIN
      CALL mi_cache_api.store_entry(
         mi_cache_api.current_cache_session(), p_cache_ns, p_cache_key, p_cache_val, p_cache_json
      );
   END;
   $$

   CREATE PROCEDURE put_global_value(
      IN p_cache_ns   text,
      IN p_cache_key  text,
      IN p_cache_val  text DEFAULT NULL,
      IN p_cache_json text DEFAULT NULL
   ) AS $$
      #package
   BEGIN
      CALL mi_cache_api.store_entry(c_global_session, p_cache_ns, p_cache_key, p_cache_val, p_cache_json);
   END;
   $$

   CREATE PROCEDURE invalidate_key(IN p_cache_ns text, IN p_cache_key text) AS $$
      #package
   BEGIN
      CALL mi_cache_api.delete_entries(mi_cache_api.current_cache_session(), p_cache_ns, p_cache_key, false);
   END;
   $$

   CREATE PROCEDURE invalidate_global_key(IN p_cache_ns text, IN p_cache_key text) AS $$
      #package
   BEGIN
      CALL mi_cache_api.delete_entries(c_global_session, p_cache_ns, p_cache_key, false);
   END;
   $$

   CREATE PROCEDURE invalidate_namespace(IN p_cache_ns text) AS $$
      #package
   BEGIN
      CALL mi_cache_api.delete_entries(mi_cache_api.current_cache_session(), p_cache_ns, NULL, true);
   END;
   $$

   CREATE PROCEDURE invalidate_global_namespace(IN p_cache_ns text) AS $$
      #package
   BEGIN
      CALL mi_cache_api.delete_entries(c_global_session, p_cache_ns, NULL, true);
   END;
   $$

   -- Блокировка принадлежит транзакции вызова. NULL обозначает отдельный ключ
   -- пространства имён. Все участники должны брать один и тот же ключ.
   CREATE PROCEDURE lock_global_key(IN p_cache_ns text, IN p_cache_key text) AS $$
      #package
   BEGIN
      IF p_cache_key IS NULL THEN
         IF NOT mi_cache_api.valid_namespace('lock_global_key', p_cache_ns) THEN
            RETURN;
         END IF;
      ELSIF NOT mi_cache_api.valid_key('lock_global_key', p_cache_ns, p_cache_key) THEN
         RETURN;
      END IF;

      PERFORM pg_catalog.pg_advisory_xact_lock(
         pg_catalog.hashtextextended(
            pg_catalog.jsonb_build_array('mi_cache_api', p_cache_ns, p_cache_key)::text COLLATE "C", 0
         )
      );
   END;
   $$

   CREATE PROCEDURE purge_expired(
      IN  p_cache_ns      text,
      IN  p_loaded_before timestamptz,
      OUT p_deleted_count integer
   ) AS $$
      #package
   BEGIN
      IF p_cache_ns IS NOT NULL AND NOT mi_cache_api.valid_namespace('purge_expired', p_cache_ns) THEN
         RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Некорректное пространство имён кэша';
      END IF;

      IF p_loaded_before IS NULL THEN
         CALL mi_cache_api.warn_input('purge_expired', 'Дата очистки должна быть задана', p_cache_ns);
         RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Дата очистки кэша должна быть задана';
      END IF;

      BEGIN AUTONOMOUS
         DELETE FROM xxi.mi_cache c
          WHERE (p_cache_ns IS NULL OR c.cache_ns = p_cache_ns)
            AND c.dt_loaded < p_loaded_before;

         GET DIAGNOSTICS p_deleted_count = ROW_COUNT;
      END;
   END;
   $$
;

COMMENT ON SCHEMA mi_cache_api IS 'MI-edo. API общего и сессионного кэша. v1.0.0, {$Id$}';
