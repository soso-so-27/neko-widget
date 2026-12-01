-- The last explicit app language for this verified contact. Language changes
-- do not change the address revision or invalidate a delivery receipt.
ALTER TABLE pa_notice_contacts ADD COLUMN notice_language TEXT NOT NULL DEFAULT 'ja'
  CHECK (notice_language IN ('ja', 'en'));
