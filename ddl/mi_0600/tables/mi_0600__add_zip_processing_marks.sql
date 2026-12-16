ALTER TABLE xxi.mi_0600
   ADD COLUMN IF NOT EXISTS taken_at timestamptz,
   ADD COLUMN IF NOT EXISTS processed_at timestamptz;

COMMENT ON COLUMN xxi.mi_0600.taken_at IS 'Время взятия входящего ZIP в обработку';
COMMENT ON COLUMN xxi.mi_0600.processed_at IS 'Время успешного завершения обработки входящего ZIP';
