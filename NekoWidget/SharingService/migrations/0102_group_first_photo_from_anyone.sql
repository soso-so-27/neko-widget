PRAGMA foreign_keys = ON;

-- 2026-12-28: the one photo a window without Plus delivers may come from
-- anyone in it, not only from its owner. A person who lives apart from the
-- cat makes the window and invites the family at home; the family sends the
-- photo. The count stays one per owner, the rest of 0101 is unchanged, and
-- the Worker needs no new code: it already inserts this check on commit.
-- No room, membership, billing fact, or photo is rewritten.
DROP TRIGGER group_delivery_first_photo_policy;

-- Owners whose windows already hold a photo from anyone have had theirs.
INSERT OR IGNORE INTO group_first_photo_uses(person_id,space_id,moment_id,used_at)
SELECT owner_person_id,space_id,id,committed_at FROM (
    SELECT w.owner_person_id,g.space_id,g.id,g.committed_at,
        ROW_NUMBER() OVER (PARTITION BY w.owner_person_id ORDER BY g.committed_at,g.id) AS n
    FROM group_moments g JOIN group_windows w ON w.space_id=g.space_id
    WHERE g.committed_at IS NOT NULL
) WHERE n=1;

-- The owner's Plus delivers for everyone as before. Without it, one photo
-- per owner, from any member, and only once someone else is in the window:
-- a photo delivered earlier never reaches a person who joins later. The use
-- is recorded on the owner, in the same transaction as the commit it allowed.
CREATE TRIGGER group_delivery_first_photo_policy BEFORE INSERT ON group_delivery_first_photo_checks
BEGIN
    SELECT (CASE WHEN NOT EXISTS (
        SELECT 1 FROM group_window_owner_policy w JOIN group_verified_plus_people p ON p.person_id=w.owner_person_id
        WHERE w.space_id=NEW.space_id
            AND (p.environment=NEW.store_environment
                OR (NEW.store_environment='Production' AND NEW.accept_sandbox_in_production=1 AND p.environment='Sandbox')))
        AND (NOT EXISTS (SELECT 1 FROM group_window_owner_policy w WHERE w.space_id=NEW.space_id)
            OR EXISTS (SELECT 1 FROM group_window_owner_policy w JOIN group_first_photo_uses u ON u.person_id=w.owner_person_id
                WHERE w.space_id=NEW.space_id))
        THEN RAISE(ABORT,'group_window_paused') END);
    SELECT (CASE WHEN NOT EXISTS (
        SELECT 1 FROM group_window_owner_policy w JOIN group_verified_plus_people p ON p.person_id=w.owner_person_id
        WHERE w.space_id=NEW.space_id
            AND (p.environment=NEW.store_environment
                OR (NEW.store_environment='Production' AND NEW.accept_sandbox_in_production=1 AND p.environment='Sandbox')))
        AND NOT EXISTS (SELECT 1 FROM group_members m WHERE m.space_id=NEW.space_id AND m.state='active' AND m.person_id<>NEW.actor_person_id)
        THEN RAISE(ABORT,'group_first_photo_needs_member') END);
    INSERT OR IGNORE INTO group_first_photo_uses(person_id,space_id,moment_id,used_at)
        SELECT w.owner_person_id,NEW.space_id,NEW.moment_id,NEW.checked_at
        FROM group_window_owner_policy w WHERE w.space_id=NEW.space_id;
END;
