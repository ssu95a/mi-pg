CREATE UNIQUE INDEX IF NOT EXISTS ux_mi_0600__czip_name
   ON xxi.mi_0600 (czip_name)
   TABLESPACE indexes;

DROP INDEX IF EXISTS xxi.ix_mi_0600__czip_name;
