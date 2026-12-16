CREATE UNIQUE INDEX IF NOT EXISTS ux_mi_req__0600_delivery
   ON xxi.mi_req (inf_id, (coalesce(original_request_uuid, message_uuid)))
   TABLESPACE indexes
   WHERE inf_id IN (602, 604, 612)
     AND coalesce(original_request_uuid, message_uuid) IS NOT NULL;
