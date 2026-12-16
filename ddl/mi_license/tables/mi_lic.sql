CREATE TABLE IF NOT EXISTS xxi.mi_lic (
   lic_id        integer NOT NULL,
   lic_kind      char(1) NOT NULL,
   au_session_id numeric(38) NOT NULL DEFAULT sys_context('USERENV', 'SESSIONID')::numeric,
   created_at    timestamptz NOT NULL DEFAULT clock_timestamp(),
   CONSTRAINT pk_mi_lic PRIMARY KEY (lic_id) USING INDEX TABLESPACE indexes,
   CONSTRAINT fk_mi_lic__ssc FOREIGN KEY (lic_id)
      REFERENCES xxi."SSC" (issccode) ON DELETE CASCADE
) TABLESPACE users;

COMMENT ON TABLE xxi.mi_lic IS 'MI-edo. Список используемых лицензий. 1.1.0 {$Id$}';
COMMENT ON COLUMN xxi.mi_lic.lic_id IS 'Идентификатор лицензии из справочника SSC';
COMMENT ON COLUMN xxi.mi_lic.lic_kind IS 'Вид лицензии';
COMMENT ON COLUMN xxi.mi_lic.au_session_id IS 'Идентификатор сессии аудита при регистрации лицензии';
COMMENT ON COLUMN xxi.mi_lic.created_at IS 'Дата и время регистрации лицензии';
