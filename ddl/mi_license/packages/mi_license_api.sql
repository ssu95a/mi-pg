CREATE OR REPLACE PACKAGE mi_license_api

   CREATE FUNCTION __init__() RETURNS void AS $$
   DECLARE
      version CONSTANT varchar(100) := '1.1.0';
   BEGIN
      NULL;
   END;
   $$

   CREATE FUNCTION get_version() RETURNS varchar AS $$
   BEGIN
      RETURN version;
   END;
   $$

   /* Проверяет доступность лицензии по справочнику ядра. */
   CREATE FUNCTION check_license(p_lic_id integer) RETURNS boolean AS $$
   BEGIN
      RETURN qtrn.get_bank_name(issc => p_lic_id) IS NOT NULL;
   END;
   $$

   /* Возвращает зарегистрированные лицензии указанного вида по возрастанию ID. */
   CREATE FUNCTION get_licenses(p_lic_kind char) RETURNS integer[] AS $$
   BEGIN
      RETURN ARRAY(
         SELECT l.lic_id
           FROM xxi.mi_lic l
          WHERE l.lic_kind = p_lic_kind
          ORDER BY l.lic_id
      );
   END;
   $$

   /* Возвращает зарегистрированные лицензии указанного вида, доступные в ядре. */
   CREATE FUNCTION get_available_licenses(p_lic_kind char) RETURNS integer[] AS $$
   BEGIN
      RETURN ARRAY(
         SELECT l.lic_id
           FROM xxi.mi_lic l
          WHERE l.lic_kind = p_lic_kind
            AND mi_license_api.check_license(l.lic_id)
          ORDER BY l.lic_id
      );
   END;
   $$
;

COMMENT ON SCHEMA mi_license_api IS 'MI-edo. API ведения и проверки лицензий. 1.1.0 {$Id$}';
