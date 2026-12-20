// Shared by the application and its separately scheduled relay-only Worker.
export const GROUP_RELAY_KEY=/^groups\/v3\/[A-Za-z0-9_-]{22}\/[A-Za-z0-9_-]{22}\/[A-Za-z0-9_-]{43}$/u;
export const GROUP_UNRECEIVED_SECONDS=30*86400;
export const GROUP_ACK_SECONDS=7*86400;
