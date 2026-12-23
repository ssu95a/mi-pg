CREATE UNIQUE INDEX IF NOT EXISTS ux_mi_req__0600_delivery
   ON xxi.mi_req (inf_id, (coalesce(original_request_uuid, message_uuid)))
   TABLESPACE indexes
   WHERE inf_id IN (602, 604, 612)
     AND coalesce(original_request_uuid, message_uuid) IS NOT NULL
;
COMMENT ON TABLE xxi.mi_req IS
   'MI-edo. Реестр запросов. Таблица единого реестра. v1.0.4, {$Id$}'
;

