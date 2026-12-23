-- Запускать в двух psql от одного пользователя, после установки таблицы и пакета.
-- Первый запускать в сессии A. При прерывании сделать ROLLBACK в обеих сессиях,
-- затем очистить только namespace, напечатанный этим скриптом, через purge_expired.
\set ON_ERROR_STOP on
SELECT 'MI_CACHE_SMOKE.' || gen_random_uuid()::text AS smoke_ns
\gset
SELECT set_config('mi_cache_test.ns', :'smoke_ns', false);
\echo Namespace прогона: :smoke_ns

BEGIN ISOLATION LEVEL READ COMMITTED;

INSERT INTO xxi.mi_cache (cache_ns, cache_key, cache_val)
VALUES (:'smoke_ns', 'caller_only', 'uncommitted');

DO $$
DECLARE
   l_ns text := current_setting('mi_cache_test.ns');
BEGIN
   IF mi_cache_api.get_global_value(l_ns, 'caller_only') IS DISTINCT FROM 'uncommitted' THEN
      RAISE EXCEPTION 'Чтение не увидело собственную незавершённую запись';
   END IF;

   CALL mi_cache_api.put_global_value(l_ns, 'scope', 'global');
   CALL mi_cache_api.put_value(l_ns, 'scope', 'a');
   CALL mi_cache_api.put_global_value(l_ns, 'remove_in_b', 'global');

   IF mi_cache_api.get_global_value(l_ns, 'scope') IS DISTINCT FROM 'global'
      OR mi_cache_api.get_value(l_ns, 'scope') IS DISTINCT FROM 'a'
   THEN
      RAISE EXCEPTION 'Чтение не увидело автономную запись до завершения транзакции вызова';
   END IF;
END;
$$;

ROLLBACK;

DO $$
DECLARE
   l_ns text := current_setting('mi_cache_test.ns');
BEGIN
   IF mi_cache_api.get_global_value(l_ns, 'caller_only') IS NOT NULL THEN
      RAISE EXCEPTION 'Собственная незавершённая запись сохранилась после отката';
   END IF;

   IF mi_cache_api.get_value(l_ns, 'scope') IS DISTINCT FROM 'a'
      OR mi_cache_api.get_global_value(l_ns, 'scope') IS DISTINCT FROM 'global'
   THEN
      RAISE EXCEPTION 'Откат вызова удалил сессионную или глобальную запись';
   END IF;

   CALL mi_cache_api.put_global_value(l_ns, 'scope');
   CALL mi_cache_api.put_global_value(l_ns, 'scope', 'scalar', '{"mixed":true}');
   CALL mi_cache_api.put_global_value(l_ns, 'scope', repeat('x', 4001));
   CALL mi_cache_api.put_global_value(l_ns, 'scope', p_cache_json => '{broken');
   CALL mi_cache_api.put_global_value(l_ns, 'scope', p_cache_json => '123');
   CALL mi_cache_api.put_global_value(l_ns, repeat('x', 101), 'invalid key');

   IF mi_cache_api.get_global_value(l_ns, 'scope') IS DISTINCT FROM 'global'
      OR mi_cache_api.get_global_value(l_ns, NULL) IS NOT NULL
   THEN
      RAISE EXCEPTION 'Некорректный ввод изменил запись или вернул значение';
   END IF;

   CALL mi_cache_api.put_global_value(l_ns, 'type', 'scalar');
   CALL mi_cache_api.put_global_value(l_ns, 'type', p_cache_json => '{"kind":"json"}');

   IF mi_cache_api.get_global_value(l_ns, 'type') IS NOT NULL
      OR mi_cache_api.get_global_json(l_ns, 'type') IS DISTINCT FROM '{"kind":"json"}'::jsonb
   THEN
      RAISE EXCEPTION 'Запись JSON не заменила скаляр';
   END IF;

   CALL mi_cache_api.put_global_value(l_ns, 'type', 'scalar-again');

   IF mi_cache_api.get_global_json(l_ns, 'type') IS NOT NULL
      OR mi_cache_api.get_global_value(l_ns, 'type') IS DISTINCT FROM 'scalar-again'
   THEN
      RAISE EXCEPTION 'Запись скаляра не заменила JSON';
   END IF;

   CALL mi_cache_api.put_value(l_ns, 'private_json', p_cache_json => '[1]');
   IF mi_cache_api.get_json(l_ns, 'private_json') IS DISTINCT FROM '[1]'::jsonb THEN
      RAISE EXCEPTION 'Сессионный JSON не прочитан';
   END IF;
   CALL mi_cache_api.invalidate_key(l_ns, 'private_json');
   IF mi_cache_api.get_json(l_ns, 'private_json') IS NOT NULL THEN
      RAISE EXCEPTION 'Сессионный JSON не удалён';
   END IF;

   CALL mi_cache_api.put_global_value(l_ns || '.OTHER', 'scope', 'other');
   CALL mi_cache_api.invalidate_global_namespace(l_ns || '.OTHER');
   IF mi_cache_api.get_global_value(l_ns || '.OTHER', 'scope') IS NOT NULL
      OR mi_cache_api.get_global_value(l_ns, 'scope') IS DISTINCT FROM 'global'
   THEN
      RAISE EXCEPTION 'Глобальная инвалидация затронула другое пространство имён';
   END IF;
END;
$$;

INSERT INTO xxi.mi_cache (cache_ns, cache_key, cache_val, dt_loaded)
VALUES (:'smoke_ns', 'old', 'old', clock_timestamp() - interval '1 day');

DO $$
DECLARE
   l_ns    text := current_setting('mi_cache_test.ns');
   l_count integer;
BEGIN
   CALL mi_cache_api.purge_expired(l_ns, clock_timestamp() - interval '1 hour', l_count);
   IF l_count IS DISTINCT FROM 1 OR mi_cache_api.get_global_value(l_ns, 'old') IS NOT NULL
      OR mi_cache_api.get_global_value(l_ns, 'scope') IS DISTINCT FROM 'global'
   THEN
      RAISE EXCEPTION 'Очистка должна удалить только устаревшую запись';
   END IF;
END;
$$;

BEGIN ISOLATION LEVEL READ COMMITTED;

-- Незавершённая вставка заставляет upsert сессии B ждать тот же PK.
INSERT INTO xxi.mi_cache (cache_ns, cache_key, cache_val)
VALUES (:'smoke_ns', 'race', 'from-a');

\prompt 'Запустите test_cache_session_b.sql с этим namespace. Когда B ждёт upsert, нажмите Enter в A: ' smoke_continue

DO $$
BEGIN
   IF NOT EXISTS (
      SELECT 1 FROM pg_stat_activity a
       WHERE a.application_name = 'b:' || current_setting('mi_cache_test.ns')
         AND pg_backend_pid() = ANY(pg_blocking_pids(a.pid))
   ) THEN
      RAISE EXCEPTION 'Сессия B не ждёт сессию A на upsert';
   END IF;
END;
$$;

COMMIT;

BEGIN ISOLATION LEVEL READ COMMITTED;
BEGIN AUTONOMOUS;
CALL mi_cache_api.lock_global_key(:'smoke_ns' || '.LOCK', 'refresh');

\echo Сессия A держит refresh. Продолжайте B.
\prompt 'Когда B ждёт refresh, нажмите Enter в A: ' smoke_continue

DO $$
BEGIN
   IF NOT EXISTS (
      SELECT 1 FROM pg_stat_activity a
       WHERE a.application_name = 'b:' || current_setting('mi_cache_test.ns')
         AND a.wait_event = 'advisory'
         AND pg_backend_pid() = ANY(pg_blocking_pids(a.pid))
   ) THEN
      RAISE EXCEPTION 'Сессия B не ждёт advisory lock refresh';
   END IF;
END;
$$;

COMMIT AUTONOMOUS;
\prompt 'Когда B напечатает MI_CACHE_LOCK_COMMIT_B=PASS, нажмите Enter в A: ' smoke_continue
ROLLBACK;

BEGIN ISOLATION LEVEL READ COMMITTED;
BEGIN AUTONOMOUS;
CALL mi_cache_api.lock_global_key(:'smoke_ns' || '.LOCK', NULL);

\echo Сессия A держит ключ пространства имён. Продолжайте B.
\prompt 'Когда B ждёт ключ пространства имён, нажмите Enter в A: ' smoke_continue

DO $$
BEGIN
   IF NOT EXISTS (
      SELECT 1 FROM pg_stat_activity a
       WHERE a.application_name = 'b:' || current_setting('mi_cache_test.ns')
         AND a.wait_event = 'advisory'
         AND pg_backend_pid() = ANY(pg_blocking_pids(a.pid))
   ) THEN
      RAISE EXCEPTION 'Сессия B не ждёт advisory lock пространства имён';
   END IF;
END;
$$;

ROLLBACK AUTONOMOUS;
\prompt 'Когда B напечатает MI_CACHE_SESSION_B=PASS, нажмите Enter в A: ' smoke_continue
ROLLBACK;

DO $$
DECLARE
   l_ns    text := current_setting('mi_cache_test.ns');
   l_count integer;
BEGIN
   IF mi_cache_api.get_value(l_ns, 'scope') IS DISTINCT FROM 'a'
      OR mi_cache_api.get_global_value(l_ns, 'scope') IS DISTINCT FROM 'global'
      OR mi_cache_api.get_global_value(l_ns, 'remove_in_b') IS NOT NULL
      OR mi_cache_api.get_global_value(l_ns, 'race') IS DISTINCT FROM 'from-b'
   THEN
      RAISE EXCEPTION 'Неверное состояние кэша после завершения сессии B';
   END IF;

   CALL mi_cache_api.purge_expired(l_ns, 'infinity'::timestamptz, l_count);
   IF l_count IS DISTINCT FROM 4 OR EXISTS (SELECT 1 FROM xxi.mi_cache WHERE cache_ns = l_ns) THEN
      RAISE EXCEPTION 'Ожидалось удаление четырёх записей прогона, удалено %', l_count;
   END IF;
END;
$$;

\echo MI_CACHE_SESSION_A=PASS
RESET mi_cache_test.ns;
\unset smoke_ns
\unset smoke_continue
