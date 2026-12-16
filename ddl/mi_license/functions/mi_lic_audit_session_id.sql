CREATE OR REPLACE FUNCTION xxi.mi_lic_audit_session_id()
RETURNS numeric
LANGUAGE plpgsql
AS $$
   #import auditing
BEGIN
   RETURN auditing.v_id_session;
END;
$$;

COMMENT ON FUNCTION xxi.mi_lic_audit_session_id() IS
   'MI-edo. Идентификатор сессии аудита для регистрации лицензии. 1.1.0 {$Id$}';
