CREATE TABLE IF NOT EXISTS xxi.mi_cache (
   session_id text DEFAULT '*' NOT NULL,
   cache_ns   text NOT NULL,
   cache_key  text NOT NULL,
   cache_val  text,
   cache_json jsonb,
   dt_loaded  timestamptz DEFAULT clock_timestamp() NOT NULL,
   CONSTRAINT pk_mi_cache PRIMARY KEY (session_id, cache_ns, cache_key)
      USING INDEX TABLESPACE indexes,
   CONSTRAINT ck_mi_cache__session_id CHECK (octet_length(session_id) BETWEEN 1 AND 64),
   CONSTRAINT ck_mi_cache__ns CHECK (octet_length(cache_ns) BETWEEN 1 AND 100),
   CONSTRAINT ck_mi_cache__key CHECK (octet_length(cache_key) BETWEEN 1 AND 100),
   CONSTRAINT ck_mi_cache__val CHECK (octet_length(cache_val) <= 4000),
   CONSTRAINT ck_mi_cache__json CHECK (jsonb_typeof(cache_json) IN ('object', 'array'))
) TABLESPACE users
;
COMMENT ON TABLE xxi.mi_cache IS 'MI-edo. Общий и сессионный кэш. v1.0.0, {$Id$}'
;
COMMENT ON COLUMN xxi.mi_cache.session_id IS 'Идентификатор сессии. * означает общий кэш.'
;
COMMENT ON COLUMN xxi.mi_cache.cache_ns IS 'Пространство имён кэша.'
;
COMMENT ON COLUMN xxi.mi_cache.cache_key IS 'Ключ записи в пределах сессии и пространства имён.'
;
COMMENT ON COLUMN xxi.mi_cache.cache_val IS 'Скалярное значение.'
;
COMMENT ON COLUMN xxi.mi_cache.cache_json IS 'Структурированное значение в формате JSON.'
;
COMMENT ON COLUMN xxi.mi_cache.dt_loaded IS 'Время последней записи значения.'
;
