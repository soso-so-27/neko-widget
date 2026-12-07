-- One row per claimed six-hour slot. Existing Workers can continue using the previous schema.
CREATE TABLE pa_intake_cost_history (
  slot INTEGER PRIMARY KEY,
  checked_at INTEGER NOT NULL,
  result TEXT NOT NULL,
  provider TEXT NOT NULL,
  stage TEXT NOT NULL,
  reason TEXT NOT NULL,
  http_status INTEGER,
  forecast_yen INTEGER
);
CREATE TRIGGER pa_intake_cost_history_trim AFTER INSERT ON pa_intake_cost_history
BEGIN
  DELETE FROM pa_intake_cost_history WHERE slot IN
    (SELECT slot FROM pa_intake_cost_history ORDER BY slot DESC LIMIT -1 OFFSET 60);
END;
