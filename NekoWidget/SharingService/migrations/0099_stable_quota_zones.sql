-- Existing windows keep their live end. A legacy family inherits the original JST baseline.
ALTER TABLE family_photo_quota_clock ADD COLUMN zone TEXT NOT NULL DEFAULT 'Asia/Tokyo';
ALTER TABLE family_person_quota_clock ADD COLUMN zone TEXT NOT NULL DEFAULT 'Asia/Tokyo';
ALTER TABLE family_person_quota_clock ADD COLUMN next_zone TEXT;
