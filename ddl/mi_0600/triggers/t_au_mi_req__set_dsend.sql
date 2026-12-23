CREATE SCHEMA IF NOT EXISTS mi_request_trg
;
-- Триггерная функция: метка отправки при установке статуса SENT.
CREATE OR REPLACE FUNCTION mi_request_trg.tf_au_mi_req__set_dsend()
RETURNS trigger AS $$
BEGIN
   CALL mi_0600_api.on_request_sent(NEW.req_id);
   RETURN NEW;
END;
$$ 
LANGUAGE plpgsql
;
COMMENT ON FUNCTION mi_request_trg.tf_au_mi_req__set_dsend() IS 'MI-edo. Установка времени отправки ZIP. v1.1.0, {$Id$}'
;
-- Триггер на mi_req
CREATE OR REPLACE TRIGGER t_au_mi_req__set_dsend
AFTER UPDATE OF status_cd ON xxi.mi_req
FOR EACH ROW
WHEN (NEW.status_cd = 3)
EXECUTE FUNCTION mi_request_trg.tf_au_mi_req__set_dsend()
;
COMMENT ON TRIGGER t_au_mi_req__set_dsend ON xxi.mi_req IS 'MI-edo. Метка отправки ZIP при установке статуса SENT. v1.1.0, {$Id$}'
;
