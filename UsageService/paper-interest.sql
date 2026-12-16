CREATE TABLE IF NOT EXISTS paper_a5_20p_5980_v1(choice TEXT PRIMARY KEY CHECK(choice IN ('wouldBuy','lowerPrice','digital')),total INTEGER NOT NULL DEFAULT 0 CHECK(total>=0)) WITHOUT ROWID;
INSERT OR IGNORE INTO paper_a5_20p_5980_v1(choice) VALUES ('wouldBuy'),('lowerPrice'),('digital');
