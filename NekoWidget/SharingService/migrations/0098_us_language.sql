-- A report carries the chosen app language, never the device region or an identity.
CREATE TABLE group_report_english_intake (
    report_id TEXT PRIMARY KEY REFERENCES group_reports(id) ON DELETE CASCADE
) STRICT;
CREATE TABLE group_report_english_cases (
    report_id TEXT PRIMARY KEY REFERENCES group_report_records(report_id) ON DELETE CASCADE
) STRICT;
CREATE TRIGGER group_report_copy_language AFTER INSERT ON group_report_records
WHEN EXISTS (SELECT 1 FROM group_report_english_intake WHERE report_id = NEW.report_id)
BEGIN
    INSERT INTO group_report_english_cases(report_id) VALUES (NEW.report_id);
END;

CREATE TABLE family_photo_report_english_intake (
    report_id TEXT PRIMARY KEY REFERENCES family_photo_reports(report_id) ON DELETE CASCADE
) STRICT;
CREATE TABLE family_photo_report_english_cases (
    report_id TEXT PRIMARY KEY REFERENCES family_photo_report_records(report_id) ON DELETE CASCADE
) STRICT;
CREATE TRIGGER family_photo_report_copy_language AFTER INSERT ON family_photo_report_records
WHEN EXISTS (SELECT 1 FROM family_photo_report_english_intake WHERE report_id = NEW.report_id)
BEGIN
    INSERT INTO family_photo_report_english_cases(report_id) VALUES (NEW.report_id);
END;

CREATE TABLE family_push_language (
    space_id TEXT NOT NULL,
    device_id TEXT NOT NULL,
    language TEXT NOT NULL CHECK (language IN ('en', 'ja')),
    PRIMARY KEY (space_id, device_id),
    FOREIGN KEY (space_id, device_id) REFERENCES family_push_subscriptions(space_id, device_id) ON DELETE CASCADE
) STRICT;
CREATE TABLE group_join_push_language (
    space_id TEXT NOT NULL,
    device_id TEXT NOT NULL,
    language TEXT NOT NULL CHECK (language IN ('en', 'ja')),
    PRIMARY KEY (space_id, device_id),
    FOREIGN KEY (space_id, device_id) REFERENCES group_join_push_subscriptions(space_id, device_id) ON DELETE CASCADE
) STRICT;
