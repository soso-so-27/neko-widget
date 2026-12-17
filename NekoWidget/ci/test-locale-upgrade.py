"""Exercise the deployed schema -> bilingual schema with synthetic local rows only."""
from pathlib import Path
import sqlite3
import unittest

ROOT = Path(__file__).resolve().parents[1]


class LocaleUpgrade(unittest.TestCase):
    def baseline(self, service, old, new):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.execute("PRAGMA foreign_keys = ON")
        changes = []
        for file in sorted((ROOT / service / "migrations").glob("[0-9]*.sql")):
            number = int(file.name.split("_", 1)[0])
            if number <= old:
                db.executescript(file.read_text(encoding="utf8"))
            elif number <= new:
                changes.append((number, file))
        self.assertEqual([n for n, _ in changes], list(range(old + 1, new + 1)))
        return db, changes

    def apply(self, db, changes):
        for _, file in changes:
            with self.subTest(migration=file.name):
                db.executescript(file.read_text(encoding="utf8"))
                self.assertEqual(db.execute("PRAGMA foreign_key_check").fetchall(), [])
        self.assertEqual(db.execute("PRAGMA integrity_check").fetchall(), [("ok",)])

    def test_old_contacts_and_receipt_revisions_survive(self):
        db, changes = self.baseline("PreservationService", 54, 55)
        for owner in ["first", "other", "legacy"]:
            db.execute("INSERT INTO pa_owners(owner_id,identity_key,created_at) VALUES(?,?,1)", (owner, owner))
        insert = """INSERT INTO pa_notice_contacts(owner_id,sealed_email,source,verified_at,updated_at,email_tag)
                    VALUES(?,?,'apple',2,3,?)"""
        for owner in ["first", "other"]:
            db.execute(insert, (owner, owner.encode(), "a" * 64))
        columns = "owner_id,sealed_email,source,verified_at,updated_at,email_tag"
        old = db.execute(f"SELECT {columns} FROM pa_notice_contacts ORDER BY owner_id").fetchall()
        self.apply(db, changes)
        db.execute("UPDATE pa_notice_contacts SET notice_language='en' WHERE owner_id='first'")
        self.assertEqual(db.execute(f"SELECT {columns} FROM pa_notice_contacts ORDER BY owner_id").fetchall(), old)
        db.execute(insert, ("legacy", b"legacy", "b" * 64))
        self.assertEqual(dict(db.execute("SELECT owner_id,notice_language FROM pa_notice_contacts")),
                         {"first": "en", "other": "ja", "legacy": "ja"})
        with self.assertRaises(sqlite3.IntegrityError):
            db.execute("UPDATE pa_notice_contacts SET notice_language='invalid'")

    def test_old_writes_keep_identity_and_do_not_grant_a_second_allowance(self):
        db, changes = self.baseline("SharingService", 95, 100)
        db.executescript("""
            INSERT INTO moment_space_lineages(id,created_at) VALUES('lineage',1);
            INSERT INTO moment_spaces(space_id,lineage_id,state,created_at,updated_at)
              VALUES('space','lineage','active',1,1);
            INSERT INTO moment_participants(id,space_id,role,state,created_at)
              VALUES('member','space','owner','active',1);
            INSERT INTO moment_devices(id,participant_id,agreement_public_key,signing_public_key,state,created_at)
              VALUES('phone','member','a','s','active',1),('old','member','aa','ss','active',1);
            INSERT INTO group_people VALUES('person','public','active',1);
            INSERT INTO group_person_devices VALUES('device','person','sign','key','auth','active',1,NULL);
            INSERT INTO family_notebook_spaces(id,generation,state,payer_person_id,created_at,updated_at)
              VALUES('family',1,'active','person',1,1);
            INSERT INTO family_notebook_crypto_rosters VALUES('family',1,'hash','{}');
            UPDATE family_notebook_quota_policy SET enabled=1,daily_operations=2;
            INSERT INTO family_representative_daily_usage VALUES('family',(unixepoch()+32400)/86400,2);
        """)
        subscription = """INSERT INTO apns_subscriptions(device_id,participant_id,environment,
            token_ciphertext,token_nonce,token_digest,encryption_key_id,created_at,updated_at,expires_at)
            VALUES(?,'member','development','ciphertext','nonce',?,'key',1,1,99)"""
        db.execute(subscription, ("phone", "digest"))
        append = """INSERT INTO family_notebook_crypto_operations
                    VALUES('family',?,?,1,'person','device','{"encrypted":"fixture"}')"""
        db.execute(append, (1, "op1"))
        old = db.execute("SELECT * FROM family_notebook_crypto_operations").fetchall()
        day = db.execute("SELECT day FROM family_notebook_daily_usage").fetchone()[0]
        self.apply(db, changes)
        self.assertEqual(db.execute("SELECT * FROM family_notebook_crypto_operations").fetchall(), old)
        self.assertEqual(db.execute("SELECT * FROM family_representative_daily_usage").fetchall(),
                         [("family", day, 2)])
        db.execute(subscription, ("old", "digest2"))
        self.assertEqual(db.execute("SELECT device_id,participant_id,language,token_digest "
                                    "FROM apns_subscriptions ORDER BY device_id").fetchall(),
                         [("old", "member", "ja", "digest2"), ("phone", "member", "ja", "digest")])
        # Simulate the first regional client adopting today's pre-existing bucket.
        db.execute("""INSERT INTO family_person_quota_clock(person_id,day,resets_at,zone,next_zone)
                      VALUES('person',?,unixepoch()+3600,'Asia/Tokyo','America/Los_Angeles')""", (day,))
        db.execute(append, (2, "op2"))
        with self.assertRaisesRegex(sqlite3.IntegrityError, "family_quota_daily_operations"):
            db.execute(append, (3, "op3"))
        # Rolling back only the worker leaves a usable, forward-compatible schema.
        db.execute("UPDATE family_person_quota_clock SET resets_at=unixepoch()-1")
        db.execute(append, (3, "op3"))
        self.assertEqual(db.execute("SELECT day,next_zone FROM family_person_quota_clock").fetchone(),
                         (day + 1, "America/Los_Angeles"))
        self.assertEqual(db.execute("SELECT day,operations FROM family_notebook_daily_usage ORDER BY day").fetchall(),
                         [(day, 2), (day + 1, 1)])
        self.assertEqual(db.execute("SELECT operations FROM family_notebook_usage").fetchone(), (3,))
        self.assertEqual(db.execute("PRAGMA foreign_key_check").fetchall(), [])


if __name__ == "__main__":
    unittest.main()
