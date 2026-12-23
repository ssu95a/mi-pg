-- Запускать в psql, когда сессия A напечатает namespace прогона.
\set ON_ERROR_STOP on
\prompt 'Namespace прогона из сессии A: ' smoke_ns
SELECT set_config('mi_cache_test.ns', :'smoke_ns', false),
       set_config('application_name', 'b:' || :'smoke_ns', false);
SET statement_timeout = '2min';

BEGIN ISOLATION LEVEL READ COMMITTED;

DO $$
DECLARE
   l_ns text := current_setting('mi_cache_test.ns');
BEGIN
   IF mi_cache_api.get_global_value(l_ns, 'scope') IS DISTINCT FROM 'global'
      OR mi_cache_api.get_value(l_ns, 'scope') IS NOT NULL
   THEN
      RAISE EXCEPTION 'Глобальная запись недоступна или видна запись другой сессии';
   END IF;

   IF mi_cache_api.get_global_value(l_ns, 'race') IS NOT NULL THEN
      RAISE EXCEPTION 'Чтение увидело незавершённую запись сессии A';
   END IF;

   CALL mi_cache_api.put_value(l_ns, 'scope', 'b');
   CALL mi_cache_api.invalidate_global_key(l_ns, 'remove_in_b');
   CALL mi_cache_api.put_global_value(l_ns, 'race', 'from-b');

   IF mi_cache_api.get_global_value(l_ns, 'race') IS DISTINCT FROM 'from-b'
      OR mi_cache_api.get_global_value(l_ns, 'remove_in_b') IS NOT NULL
   THEN
      RAISE EXCEPTION 'Чтение не увидело результат upsert или инвалидации до отката вызова';
   END IF;
END;
$$;

ROLLBACK;

DO $$
DECLARE
   l_ns text := current_setting('mi_cache_test.ns');
BEGIN
   IF mi_cache_api.get_value(l_ns, 'scope') IS DISTINCT FROM 'b'
      OR mi_cache_api.get_global_value(l_ns, 'remove_in_b') IS NOT NULL
      OR mi_cache_api.get_global_value(l_ns, 'race') IS DISTINCT FROM 'from-b'
      OR (SELECT count(*) FROM xxi.mi_cache
           WHERE session_id = '*' AND cache_ns = l_ns AND cache_key = 'race') <> 1
   THEN
      RAISE EXCEPTION 'Upsert или инвалидация не сохранились после отката';
   END IF;

   CALL mi_cache_api.invalidate_namespace(l_ns);
   IF mi_cache_api.get_value(l_ns, 'scope') IS NOT NULL
      OR mi_cache_api.get_global_value(l_ns, 'scope') IS DISTINCT FROM 'global'
   THEN
      RAISE EXCEPTION 'Сессионная инвалидация задела глобальную запись';
   END IF;
END;
$$;

\echo MI_CACHE_UPSERT_B=PASS
\prompt 'Когда A напечатает, что держит refresh, нажмите Enter в B: ' smoke_continue

BEGIN ISOLATION LEVEL READ COMMITTED;
BEGIN AUTONOMOUS;
CALL mi_cache_api.lock_global_key(:'smoke_ns' || '.LOCK', 'refresh');
COMMIT AUTONOMOUS;
ROLLBACK;

\echo MI_CACHE_LOCK_COMMIT_B=PASS
\prompt 'Когда A напечатает, что держит ключ пространства имён, нажмите Enter в B: ' smoke_continue

BEGIN ISOLATION LEVEL READ COMMITTED;
BEGIN AUTONOMOUS;
CALL mi_cache_api.lock_global_key(:'smoke_ns' || '.LOCK', NULL);
COMMIT AUTONOMOUS;
ROLLBACK;

\echo MI_CACHE_SESSION_B=PASS
RESET statement_timeout;
RESET application_name;
RESET mi_cache_test.ns;
\unset smoke_ns
\unset smoke_continue
