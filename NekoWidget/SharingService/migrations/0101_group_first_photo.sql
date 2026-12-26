PRAGMA foreign_keys = ON;

-- 2026-12-26: a first window can be made and invited to without Plus, and
-- its owner's first photo is delivered once someone else has joined. Going
-- on needs the owner's Plus as before. The Worker uses these tables only
-- while GROUP_FIRST_PHOTO_RUNTIME_ENABLED is YES; the existing checks and
-- triggers are left as they are for the gate-OFF path and for old Worker
-- code. No room, membership, billing fact, or photo is rewritten.

-- One row per person: their first photo delivered to a window they own,
-- with or without Plus. It does not come back after Plus ends.
CREATE TABLE group_first_photo_uses (
    person_id TEXT PRIMARY KEY REFERENCES group_people(id),
    space_id TEXT NOT NULL,
    moment_id TEXT NOT NULL,
    used_at INTEGER NOT NULL
) STRICT;

-- Owners who have already delivered a photo have used theirs.
INSERT INTO group_first_photo_uses(person_id,space_id,moment_id,used_at)
SELECT person_id,space_id,id,committed_at FROM (
    SELECT m.person_id,g.space_id,g.id,g.committed_at,
        ROW_NUMBER() OVER (PARTITION BY m.person_id ORDER BY g.committed_at,g.id) AS n
    FROM group_moments g JOIN group_members m ON m.participant_id=g.sender_participant_id
    WHERE m.role='owner' AND g.committed_at IS NOT NULL
) WHERE n=1;

CREATE TABLE group_creation_first_window_checks (
    id TEXT PRIMARY KEY,
    space_id TEXT NOT NULL REFERENCES group_windows(space_id),
    owner_person_id TEXT NOT NULL REFERENCES group_people(id),
    store_environment TEXT CHECK (store_environment IN ('Production','Sandbox')),
    accept_sandbox_in_production INTEGER NOT NULL DEFAULT 0 CHECK (
        accept_sandbox_in_production IN (0,1)
        AND (accept_sandbox_in_production = 0 OR store_environment IS 'Production')
    )
) STRICT;

-- Plus as before; without it, only a person's one window, and only while
-- their first photo is unused.
CREATE TRIGGER group_creation_first_window_policy BEFORE INSERT ON group_creation_first_window_checks
BEGIN
    SELECT (CASE WHEN NOT EXISTS (SELECT 1 FROM group_windows WHERE space_id=NEW.space_id AND owner_person_id=NEW.owner_person_id)
        THEN RAISE(ABORT,'group_billing_connection_invalid') END);
    SELECT (CASE WHEN (SELECT COUNT(*) FROM group_members WHERE person_id=NEW.owner_person_id AND role='owner' AND state='active')>5
        THEN RAISE(ABORT,'group_owned_window_limit') END);
    SELECT (CASE WHEN NOT EXISTS (
        SELECT 1 FROM group_verified_plus_people WHERE person_id=NEW.owner_person_id
            AND (environment=NEW.store_environment
                OR (NEW.store_environment='Production' AND NEW.accept_sandbox_in_production=1 AND environment='Sandbox')))
        AND ((SELECT COUNT(*) FROM group_members WHERE person_id=NEW.owner_person_id AND role='owner' AND state='active')<>1
            OR EXISTS (SELECT 1 FROM group_first_photo_uses WHERE person_id=NEW.owner_person_id))
        THEN RAISE(ABORT,'group_owner_plus_required') END);
END;

CREATE TABLE group_delivery_first_photo_checks (
    id TEXT PRIMARY KEY,
    space_id TEXT NOT NULL REFERENCES group_windows(space_id),
    actor_person_id TEXT NOT NULL REFERENCES group_people(id),
    moment_id TEXT NOT NULL,
    checked_at INTEGER NOT NULL,
    store_environment TEXT CHECK (store_environment IN ('Production','Sandbox')),
    accept_sandbox_in_production INTEGER NOT NULL DEFAULT 0 CHECK (
        accept_sandbox_in_production IN (0,1)
        AND (accept_sandbox_in_production = 0 OR store_environment IS 'Production')
    )
) STRICT;

-- The owner's Plus delivers for everyone as before. Without it, only the
-- owner's first photo, and only once someone else is in the window: a photo
-- delivered earlier never reaches a person who joins later. The use is
-- recorded in the same transaction as the commit that it allowed.
CREATE TRIGGER group_delivery_first_photo_policy BEFORE INSERT ON group_delivery_first_photo_checks
BEGIN
    SELECT (CASE WHEN NOT EXISTS (
        SELECT 1 FROM group_window_owner_policy w JOIN group_verified_plus_people p ON p.person_id=w.owner_person_id
        WHERE w.space_id=NEW.space_id
            AND (p.environment=NEW.store_environment
                OR (NEW.store_environment='Production' AND NEW.accept_sandbox_in_production=1 AND p.environment='Sandbox')))
        AND (NOT EXISTS (SELECT 1 FROM group_window_owner_policy w WHERE w.space_id=NEW.space_id AND w.owner_person_id=NEW.actor_person_id)
            OR EXISTS (SELECT 1 FROM group_first_photo_uses WHERE person_id=NEW.actor_person_id))
        THEN RAISE(ABORT,'group_window_paused') END);
    SELECT (CASE WHEN NOT EXISTS (
        SELECT 1 FROM group_window_owner_policy w JOIN group_verified_plus_people p ON p.person_id=w.owner_person_id
        WHERE w.space_id=NEW.space_id
            AND (p.environment=NEW.store_environment
                OR (NEW.store_environment='Production' AND NEW.accept_sandbox_in_production=1 AND p.environment='Sandbox')))
        AND NOT EXISTS (SELECT 1 FROM group_members m WHERE m.space_id=NEW.space_id AND m.state='active' AND m.person_id<>NEW.actor_person_id)
        THEN RAISE(ABORT,'group_first_photo_needs_member') END);
    INSERT OR IGNORE INTO group_first_photo_uses(person_id,space_id,moment_id,used_at)
        SELECT NEW.actor_person_id,NEW.space_id,NEW.moment_id,NEW.checked_at
        WHERE EXISTS (SELECT 1 FROM group_window_owner_policy w WHERE w.space_id=NEW.space_id AND w.owner_person_id=NEW.actor_person_id);
END;
