-- Old group clients and workers can still insert their original nine-column rows.
CREATE TABLE group_push_language (
    space_id TEXT NOT NULL,
    device_id TEXT NOT NULL,
    language TEXT NOT NULL CHECK (language IN ('en', 'ja')),
    PRIMARY KEY (space_id, device_id),
    FOREIGN KEY (space_id, device_id) REFERENCES group_push_subscriptions(space_id, device_id) ON DELETE CASCADE
) STRICT;
ALTER TABLE apns_subscriptions ADD COLUMN language TEXT NOT NULL DEFAULT 'ja' CHECK (language IN ('en', 'ja'));
