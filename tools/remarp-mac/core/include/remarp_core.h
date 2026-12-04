#ifndef REMARP_CORE_H
#define REMARP_CORE_H

/* One JSON request in, one JSON reply out ({"ok": true, "result": ...} or
   {"ok": false, "error": "..."}). Free every reply with remarp_free. */
char *remarp_call(const char *request);
void remarp_free(char *reply);

#endif
