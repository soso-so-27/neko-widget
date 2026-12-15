-- Old workers append directly, without calling familyQuotaClock. Advance
-- expired windows inside the same write, BEFORE checking the allowance.
-- Keep the last scheduled boundary, use 24h periods only during rollback.
-- A zone-aware worker sets the civil boundary before either trigger runs.
-- Never reset an active allowance or discard a queued zone change.

DROP TRIGGER family_notebook_quota_admit;
CREATE TRIGGER family_notebook_quota_admit BEFORE INSERT ON family_notebook_crypto_operations
BEGIN
  UPDATE family_person_quota_clock
     SET day=day+1+((unixepoch()-resets_at)/86400),
         resets_at=resets_at+(1+((unixepoch()-resets_at)/86400))*86400
   WHERE person_id=NEW.actor_person_id AND resets_at<=unixepoch();
  SELECT (CASE WHEN NOT EXISTS(SELECT 1 FROM family_notebook_quota_policy WHERE singleton=1)
    OR NOT EXISTS(SELECT 1 FROM family_notebook_usage WHERE family_id=NEW.family_id)
    THEN RAISE(ABORT,'family_notebook_quota_unavailable') END);
  SELECT (CASE WHEN (SELECT enabled FROM family_notebook_quota_policy)=1 AND
    (SELECT operations FROM family_notebook_usage WHERE family_id=NEW.family_id)+1>(SELECT maximum_operations FROM family_notebook_quota_policy)
    THEN RAISE(ABORT,'family_quota_total_operations') END);
  SELECT (CASE WHEN (SELECT enabled FROM family_notebook_quota_policy)=1 AND
    (SELECT bytes FROM family_notebook_usage WHERE family_id=NEW.family_id)+length(CAST(NEW.packet AS BLOB))>(SELECT maximum_bytes FROM family_notebook_quota_policy)
    THEN RAISE(ABORT,'family_quota_total_bytes') END);
  SELECT (CASE WHEN (SELECT enabled FROM family_notebook_quota_policy)=1 AND
    COALESCE((SELECT operations FROM family_notebook_daily_usage WHERE person_id=NEW.actor_person_id AND day=COALESCE((SELECT day FROM family_person_quota_clock WHERE person_id=NEW.actor_person_id),(unixepoch()+32400)/86400)),0)+1>(SELECT daily_operations FROM family_notebook_quota_policy)
    THEN RAISE(ABORT,'family_quota_daily_operations') END);
  SELECT (CASE WHEN (SELECT enabled FROM family_notebook_quota_policy)=1 AND
    COALESCE((SELECT bytes FROM family_notebook_daily_usage WHERE person_id=NEW.actor_person_id AND day=COALESCE((SELECT day FROM family_person_quota_clock WHERE person_id=NEW.actor_person_id),(unixepoch()+32400)/86400)),0)+length(CAST(NEW.packet AS BLOB))>(SELECT daily_bytes FROM family_notebook_quota_policy)
    THEN RAISE(ABORT,'family_quota_daily_bytes') END);
END;

DROP TRIGGER family_representative_asset_limit;
CREATE TRIGGER family_representative_asset_limit BEFORE INSERT ON family_representative_assets
BEGIN
  UPDATE family_photo_quota_clock
     SET day=day+1+((NEW.created_at-resets_at)/86400),
         resets_at=resets_at+(1+((NEW.created_at-resets_at)/86400))*86400
   WHERE family_id=NEW.family_id AND resets_at<=NEW.created_at;
 SELECT (CASE WHEN NOT EXISTS(SELECT 1 FROM family_representative_slots WHERE family_id=NEW.family_id AND slot_id=NEW.slot_id AND state='active' AND revision=NEW.revision-1)
 THEN RAISE(ABORT,'revision_conflict') END);
 SELECT (CASE WHEN EXISTS(SELECT 1 FROM family_representative_assets WHERE family_id=NEW.family_id AND slot_id=NEW.slot_id AND state IN ('reserved','uploaded','retired'))
 THEN RAISE(ABORT,'photo_cleanup_pending') END);
 SELECT (CASE WHEN COALESCE((SELECT uploads FROM family_representative_daily_usage WHERE family_id=NEW.family_id AND day=COALESCE((SELECT day FROM family_photo_quota_clock WHERE family_id=NEW.family_id),(NEW.created_at+32400)/86400)),0)>=20
 THEN RAISE(ABORT,'photo_daily_limit') END);
END;
