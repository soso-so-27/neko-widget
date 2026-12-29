-- みんなに公開するまど。受け取る人の名前や端末の情報は持たない。
CREATE TABLE windows (
  id TEXT PRIMARY KEY,
  owner_key_hash TEXT NOT NULL,
  name TEXT NOT NULL,
  subtitle TEXT NOT NULL,
  place TEXT,
  link TEXT,
  status TEXT NOT NULL CHECK (status IN ('pending', 'active', 'paused', 'removed')),
  verified INTEGER NOT NULL DEFAULT 0 CHECK (verified IN (0, 1)),
  receiver_limit INTEGER NOT NULL CHECK (receiver_limit >= 1),
  photo_limit INTEGER NOT NULL CHECK (photo_limit >= 1),
  created_at INTEGER NOT NULL
);
CREATE TABLE photos (
  window_id TEXT NOT NULL REFERENCES windows(id),
  id TEXT NOT NULL,
  sha256 TEXT NOT NULL,
  width INTEGER NOT NULL,
  height INTEGER NOT NULL,
  cat_name TEXT NOT NULL,
  caption TEXT,
  published_at INTEGER NOT NULL,
  withdrawn_at INTEGER,
  PRIMARY KEY (window_id, id)
);
CREATE INDEX photos_recent ON photos (window_id, published_at);
-- token_hash は「まどのID＋端末が作った乱数」の SHA-256。人にも端末にも結び付かない。
CREATE TABLE receivers (
  window_id TEXT NOT NULL REFERENCES windows(id),
  token_hash TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (window_id, token_hash)
);
CREATE TABLE reports (
  window_id TEXT NOT NULL REFERENCES windows(id),
  photo_id TEXT NOT NULL,
  reason TEXT NOT NULL,
  reporter_hash TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  resolved_at INTEGER,
  PRIMARY KEY (window_id, photo_id, reporter_hash)
);
CREATE TABLE creations (
  day TEXT PRIMARY KEY,
  count INTEGER NOT NULL
);
