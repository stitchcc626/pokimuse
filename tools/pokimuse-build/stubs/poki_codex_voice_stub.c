/* Build-time fallback for the optional Codex Voice subscription backend. */
#include <stdbool.h>
typedef void (*PokiCodexEvent)(const char *message);
bool poki_codex_start(const char *home, PokiCodexEvent event) { (void)home; (void)event; return false; }
bool poki_codex_send(const char *message) { (void)message; return false; }
