create or replace package mi_0010_api

CREATE FUNCTION __init__()
	RETURNS void
AS
$init$
DECLARE
	/*
		Entry point логики вида сведений 0010
	*/
	cVersion  CONSTANT varchar(100) := '$Id: {1.0.1} {06.10.2026} Sulimoff$';

	cPkg_Name CONSTANT varchar(20 ) := 'mi_0010_Api'; 
	cLogger   CONSTANT varchar(20 ) := 'mi.0010'; 

	ret_OK    CONSTANT int4 := 0;
	ret_FAIL  CONSTANT int4 := -1;

	cInf_id   CONSTANT numeric := 10::numeric;

BEGIN
	raise debug 'Package "%" - % - initialized', cPkg_Name, cVersion;
END;
$init$


/* Версия */
CREATE FUNCTION get_Version()
	RETURNS 
		varchar
AS
$function$
	#package
BEGIN
	RETURN cVersion;
END;
$function$


/* 
   Построить json-person из параметров
*/
CREATE FUNCTION build_Json_Person (

   in p_last_name   varchar,
   in p_first_name  varchar,
   in p_middle_name varchar,

   in p_inn varchar,

   in p_birth_date 	 date,
   in p_death_date	 date,

   in p_doc_Type_Id	 numeric,
   in p_doc_Series	 varchar,
   in p_doc_Number	 varchar,
   in p_doc_Issue_Date date
)
	RETURNS 
      jsonb
AS
$function$
   #package
   #private
DECLARE
   l_json jsonb;
BEGIN
   l_json :=
      jsonb_build_object (
         'last_name',      p_last_name,
         'first_name',     p_first_name,
         'middle_name',    p_middle_name,
         'birth_date',     p_birth_date,
         'death_date',		p_death_date,
         'doc_type_id',    p_doc_Type_Id,
         'doc_ser',        p_doc_series,
         'doc_num',        p_doc_number,
         'doc_issue_date', p_doc_issue_date,
         'inn', 				p_inn
      );

   RETURN jsonb_strip_nulls(l_json);

END;
$function$


/*
	Сохранить доп атрибуты для клиента
	по настройке сохраняем также 
	для связанных по 17 связи клиентов
*/
create procedure save_Cus_Attrs (
	p_itm_Id   IN  numeric,
	p_iCusNum  IN  numeric
)
AS
$procedure$
	#package
DECLARE

	l_update17Lnk boolean := MI_prp.get_Inf_Property( 23, 'INF_23_UPDATE_17_LNK', '0' ) <> '1';

	c_attr_Info CURSOR 
	for
		SELECT Rec_Num, rec_date,
				 zags_Code, zags_Name, iPr_dBth, iPr_dDth, 
				 to_char( DeReg_Date,'DD.MM.YYYY' ) cDeReg
		  FROM xxi.mi_0010
		 WHERE 
				 itm_Id = p_itm_Id;

	l_row record;

	l_ret int4;

	l_cus_Id	  numeric;
	l_ids_List numeric[] := '{}';

begin

		open c_attr_info; 
			fetch c_attr_info into l_row; 
				close c_attr_info;

		if l_update17Lnk then

			l_ids_List := array (
				SELECT icusnum FROM (
					SELECT id_cus_parent AS icusnum FROM cus_lnk WHERE id_Lnk_Type = 17 AND id_Cus_child = p_iCusNum
					UNION
				  	SELECT id_cus_child FROM cus_lnk WHERE id_Lnk_Type = 17 AND id_Cus_parent = p_iCusNum
				  	UNION
				  	SELECT p_iCusNum
				) t
			);

		else
			l_ids_List := l_ids_List || p_iCusNum;
		end if;

		foreach l_cus_Id in array l_ids_List
		loop
		
			l_ret := pcusattr.set_cli_add_attr( l_cus_Id, NULL, 329, l_row.rec_date::varchar );
			
			IF l_row.Rec_Num IS NOT NULL THEN
				l_ret := pcusattr.set_cli_add_attr( l_cus_Id, 699, 700, l_row.Rec_Num::varchar );
			END IF;
			IF l_row.rec_date IS NOT NULL THEN
				l_ret := pcusattr.set_cli_add_attr( l_cus_Id, 699, 701, l_row.rec_Date::varchar);
			END IF;
			IF l_row.zags_name IS NOT NULL THEN
				l_ret := pcusattr.set_cli_add_attr( l_cus_Id, 699, 702, l_row.zags_name );
			END IF;
			IF l_row.zags_code IS NOT NULL THEN
				l_ret := pcusattr.set_cli_add_attr( l_cus_Id, 699, 703, l_row.zags_code );
			END IF;                                                                                                              
			IF l_row.iPr_dBth IS NOT NULL THEN
				l_ret := pcusattr.set_cli_add_attr( l_cus_Id, 699, 704, l_row.iPr_dBth::varchar );
			END IF;
			IF l_row.iPr_dDth IS NOT NULL THEN
				l_ret := pcusattr.set_cli_add_attr( l_cus_Id, 699, 705, l_row.iPr_dDth::varchar );
			END IF;
			IF l_row.cDeReg IS NOT NULL THEN
				l_ret := pcusattr.set_cli_add_attr( l_cus_Id, 699, 709, l_row.cDeReg );
			END IF;

		end loop;
	
END;
$procedure$


/* */
CREATE PROCEDURE apply_Request (

   in p_message_uuid          uuid,
   in p_original_request_uuid uuid,
   in p_correlation_id        uuid,

   in p_request_time          timestamptz,

   in p_payload_text          text,

  out p_ret_code              int4,
  out p_ret_info              varchar
)
AS
$procedure$
   #package
declare

   cFunc constant varchar(50) := cPkg_Name || '.apply_Request'::varchar;

   l_payLoad jsonb;

   l_req_Id numeric(12);
   l_itm_Id numeric(12);
   l_rsp_Id numeric(12);

   l_original_request_uuid uuid; -- для проверки дубликатов


   l_person_Id   numeric(12);
   l_person_J    jsonb;

   l_doc_Typ_Cod varchar;
   l_doc_Typ_Num numeric;
   l_doc_Ser_num varchar;
   l_doc_Ser     varchar;
   l_doc_Num     varchar;

   l_cTaxReq_Id varchar;

   l_update17Lnk numeric := MI_prp.get_Inf_Property( 23, 'INF_23_UPDATE_17_LNK', '0' )::numeric;

   l_res_code int4;
   l_res_info varchar;

   l_send_result MI_resultCtx.exec_Result;

begin

   CALL MI_logger.enter_f( cLogger, cFunc, 'p_message_uuid = ' || p_message_uuid || ', p_original_request_uuid = ' || p_original_request_uuid);

   p_ret_code := ret_Fail;
   p_ret_info := NULL;

   /*
    * Регистрация item + request на ответ
    */
   <<registration>>
   BEGIN AUTONOMOUS

      <<main>>
      BEGIN

         /*
          * Валидация входных параметров.
          */
         IF p_message_uuid IS NULL THEN
            p_ret_info := 'p_message_uuid is null';
            EXIT main;
         END IF;

         IF p_request_time IS NULL THEN
            p_ret_info := '"p_request_time" is null';
            EXIT main;
         END IF;

         IF p_original_request_uuid IS NULL THEN
            p_ret_info := 'p_original_request_uuid is null';
            EXIT main;
         END IF;

         IF p_payload_text IS NULL OR btrim(p_payload_text) = ''
         THEN
            p_ret_info := 'p_payload_text is null';
            EXIT main;
         END IF;

         /*
          * Payload.
          */
         CALL MI_item_Result_Api.parse_Json_Payload(
            p_payload_text,
            l_payLoad,
            p_ret_code,
            p_ret_Info
         );

         IF p_ret_code <> ret_OK THEN
            EXIT main;
         END IF;


         l_ctaxreq_Id := btrim(l_payLoad ->> 'idRequest');

         IF l_ctaxreq_Id IS NULL OR l_ctaxreq_Id = ''
         THEN
            p_ret_info :='"idRequest" is null or empty in payload';
            EXIT main;
         END IF;


         /*
          * Запрос уже мог быть зарегистрирован раньше.
          * Также поднимаем и req_id, и itm_id.
          */
         SELECT
            r.req_id,
            i.itm_id,
            r.original_request_uuid
         INTO
            l_req_id,
            l_itm_id,
            l_original_request_uuid
         FROM xxi.mi_req r
         JOIN xxi.mi_0010 i
           ON i.req_id = r.req_id
        WHERE r.inf_id = 10
          AND r.ctaxreq_id = l_ctaxreq_id
        LIMIT 1;


         IF l_req_id IS NOT NULL THEN

            if l_original_request_uuid = p_original_request_uuid then

               p_ret_code := ret_OK;
               p_ret_info := 'already registered; req_id=' || l_req_id || '; itm_id=' || l_itm_id || ', original_request_uuid=' || p_original_request_uuid;

               EXIT main;

            end if;

            declare
               l_parent_req_id numeric(12) := l_req_id;
            begin

               -- дубликат по бизнес Id, делаем новую запись, со ссылкой на предыдущую
                l_req_id := MI_Request_Api.create_Request (
                   p_inf_id                => 10,
                   p_correlation_id        => p_correlation_id,
                   p_original_request_uuid => p_original_request_uuid,
                   p_ctaxreq_id            => null,
                   p_message_uuid          => p_message_uuid,
                   p_status_cd             => 1,
                   p_parent_req_id         => l_parent_req_id
                );

                p_ret_code := ret_OK;
                p_ret_info := 'duplicate registered; req_id=' || l_req_id || '; parent_req_id=' || l_parent_req_id || '; itm_id=' || l_itm_id;

             end;

             EXIT main;

         END IF;

         /*
          * Тип документа.
          */
         l_doc_Typ_Cod := replace( l_payLoad -> 'identityDocument' ->> 'docType', ' ', '' );

         SELECT MIN(pud.iPudId)
           INTO l_doc_Typ_Num
           FROM pud
          WHERE pud.cpudCode9 = l_doc_Typ_Cod
            AND pud.ipuduse = 0;

         IF l_doc_Typ_Num IS NULL THEN

            p_ret_Info := 'Не удается по коду "' || l_doc_Typ_Cod || '" определить тип ДУЛа в таблице pud';
            EXIT main;

         END IF;


         /*
          * Серия/номер документа.
          */
         IF l_doc_Typ_Cod = '21' THEN

            l_doc_Ser_num := replace( l_payLoad -> 'identityDocument' ->> 'seriesNumber', ' ', '' );
            l_doc_Ser 	  := SUBSTR(l_doc_Ser_num, 1, 4);
            l_doc_Num 	  := SUBSTR(l_doc_Ser_num, 5);

         ELSE

            l_doc_Ser_num := l_payLoad -> 'identityDocument' ->> 'seriesNumber';
            l_doc_Ser := trim( REGEXP_SUBSTR( l_doc_Ser_num,  '\w*'   ));
            l_doc_Num := trim( REGEXP_SUBSTR( l_doc_Ser_num, '\s+\w*' ));

         END IF;


         IF l_doc_Num IS NULL THEN
            l_doc_Num := l_doc_Ser;
            l_doc_Ser := NULL;
         END IF;


         /*
          * Person.
          */
         l_person_J :=
            MI_0010_Api.build_Json_Person(

               l_payLoad -> 'fullName' ->> 'family',
               l_payLoad -> 'fullName' ->> 'firstName',
               l_payLoad -> 'fullName' ->> 'patronymic',
               l_payLoad ->> 'inn',
               NULLIF(
                  l_payLoad ->> 'birthDate', ''
               )::date,
               NULLIF(
                  l_payLoad ->> 'deathDate',''
               )::date,

               l_doc_Typ_Num,
               l_doc_Ser,
               l_doc_Num,

               NULLIF( l_payLoad -> 'identityDocument' ->> 'issueDate', '' )::date
            );

         l_person_id := mi_person_Api.get_Or_Create( cInf_id, l_person_J );

         /*
          * Заголовок запроса.
          */
         l_req_Id :=
            MI_Request_Api.create_Request(
               p_inf_id                => cInf_id,
               p_correlation_id        => p_correlation_id,
               p_original_request_uuid => p_original_request_uuid,
               p_ctaxreq_id            => l_ctaxreq_id,
               p_message_uuid          => p_message_uuid,
               p_status_cd             => 1::numeric
            );

         /*
          * Item запроса.
          */
         INSERT INTO xxi.mi_0010 (
            req_id,
            message_uuid,
            person_id,
            rec_num,
            rec_date,
            zags_code,
            zags_name,
            dereg_date,
            ipr_dbth,
            ipr_ddth,
            ipr_cus17
         )
         VALUES (
            l_req_Id,
            p_message_uuid,
            l_person_id,
            l_payLoad  ->> 'actRecordNumber',
            (l_payLoad ->> 'actRecordDate')::date,
            l_payLoad  ->> 'registryOfficeCode',
            l_payLoad  ->> 'registryOfficeName',
            (l_payLoad ->> 'deregistrationDate')::date,
            (l_payLoad ->> 'birthDateFlag')::numeric,
            (l_payLoad ->> 'deathDateFlag')::numeric,
            l_update17Lnk
         )
         RETURNING itm_Id
              INTO l_itm_Id;

         p_ret_code := ret_OK;
         p_ret_info := 'registered; req_id=' || l_req_Id || '; itm_id=' || l_itm_Id;

      END main;


      /*
       * Если request/item зарегистрирован,
       * в той же AT создаём response.
       */
      IF p_ret_code = ret_OK THEN

         l_rsp_id := MI_Response_Api.create_response (

               p_req_id      => l_req_id,
               p_itm_id      => l_itm_id,

               p_category_cd => 'SUCCESS',
               p_result_code => 'OK',

               p_result_info => p_ret_info,

               p_payload     => jsonb_build_object( 'confirmed_at', clock_timestamp() ) );

         CALL MI_Response_Api.to_ready(
            p_rsp_id   => l_rsp_id,
            p_res_code => l_res_code,
            p_res_info => l_res_info
         );

         /*
          * Не частичный NEW response.
          * Ошибка откатывает всю AT.
          */
         IF l_res_code <> ret_OK THEN
            RAISE EXCEPTION 'Ошибка перевода business response в READY: %', coalesce( l_res_info, 'unknown error' );
         END IF;

      END IF;

   EXCEPTION
      WHEN OTHERS THEN

         /*
          * Exception все откатит
          */
         p_ret_code := ret_Fail;
         p_ret_info := SQLERRM;

         CALL mi_logger.error(
         	p_logger_name  => cPkg_Name,
            p_message_text => 'Ошибка регистрации request/item/response. ' || cFunc,
            p_details_text => SQLERRM,

            p_inf_id       => cInf_id,
            p_req_id       => l_req_id,
            p_itm_id       => l_itm_id,
            p_rsp_id       => l_rsp_id
         );

   END registration; -- AT-commit


   /*
    * Transaction уже завершена. req/item/rsp READY зафиксированы.
    */
   IF p_ret_code = ret_OK AND l_rsp_id IS NOT NULL
   THEN

      BEGIN

         CALL mi_mbus.send_response( l_rsp_id, l_send_result );

         IF NOT l_send_result.is_success THEN

            CALL mi_logger.error(
               p_logger_name  => cPkg_Name,
               p_message_text => 'Business response оставлен READY: ошибка отправки в XXL. ' || cFunc,
               p_details_text => coalesce( l_send_result.result_info, 'неизвестная ошибка' ),

               p_inf_id => cInf_id,
               p_req_id => l_req_id,
               p_itm_id => l_itm_id,
               p_rsp_id => l_rsp_id
            );

         END IF;


      EXCEPTION
         WHEN OTHERS THEN

            CALL mi_logger.error( p_logger_name  => cPkg_Name, p_message_text => 'Business response оставлен READY: ошибка отправки в XXL. ' || cFunc, p_details_text => SQLERRM,
               p_inf_id => cInf_id,
               p_req_id => l_req_id,
               p_itm_id => l_itm_id,
               p_rsp_id => l_rsp_id
            );

      END;

   END IF;

   CALL MI_logger.exit_f( p_logger_name=>cLogger, p_function_name => cFunc, p_message_text=>cFunc, p_details_text=>'p_ret_code = ' || coalesce( p_ret_code::text, 'null' ) || ', p_ret_info = ' || coalesce( p_ret_info, 'null' ) );

END;
$procedure$


; -- end_Of_Package

COMMENT ON SCHEMA mi_0010_api IS 'Package mi_0010_api {$Id$}'
;
