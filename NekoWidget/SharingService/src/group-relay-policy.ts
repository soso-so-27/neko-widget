// Shared by the application and its separately scheduled relay-only Worker.
export const GROUP_RELAY_KEY=/^groups\/v3\/[A-Za-z0-9_-]{22}\/[A-Za-z0-9_-]{22}\/[A-Za-z0-9_-]{43}$/u;
export const GROUP_UNRECEIVED_SECONDS=30*86400;
export const GROUP_ACK_SECONDS=7*86400;

// SQL equivalent for the group_moments alias m. SQLite text length and GLOB
// can stop at a NUL. Check the byte length as well for these ASCII fields.
export const GROUP_RELAY_PATH_SQL=`m.object_key='groups/v3/'||m.space_id||'/'||m.id||'/'||m.ciphertext_sha256
  AND length(CAST(m.space_id AS BLOB))=22 AND length(CAST(m.id AS BLOB))=22
  AND length(CAST(m.ciphertext_sha256 AS BLOB))=43
  AND instr(m.object_key,char(0))=0
  AND (m.space_id||m.id||m.ciphertext_sha256) NOT GLOB '*[^A-Za-z0-9_-]*'`;
