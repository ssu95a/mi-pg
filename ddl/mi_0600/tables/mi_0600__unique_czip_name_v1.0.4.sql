CREATE UNIQUE INDEX IF NOT EXISTS ux_mi_0600__czip_name
   ON xxi.mi_0600 (czip_name)
   TABLESPACE indexes
;
DROP INDEX IF EXISTS xxi.ix_mi_0600__czip_name
;
COMMENT ON TABLE xxi.mi_0600 IS 'MI-edo. ЭДО с ФНС. Элементы запросов (ZIP-архивы) ВС: 601–604, 611, 612. v1.0.4, {$Id$}'
;