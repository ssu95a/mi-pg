ALTER TABLE xxi.mi_0600
   ADD COLUMN IF NOT EXISTS taken_at timestamptz,
   ADD COLUMN IF NOT EXISTS processed_at timestamptz
;
COMMENT ON COLUMN xxi.mi_0600.taken_at IS
   'Дата и время взятия входящего ZIP-архива в обработку исполнительным модулем'
;
COMMENT ON COLUMN xxi.mi_0600.processed_at IS
   'Дата и время успешного завершения обработки входящего ZIP-архива исполнительным модулем'
;
COMMENT ON TABLE xxi.mi_0600 IS 'MI-edo. ЭДО с ФНС. Элементы запросов (ZIP-архивы) ВС: 601–604, 611, 612. v1.0.3, {$Id$}'
;
