/* Build-time fallback when the Rust PokiLauncher is not built. Keeps the app linkable; automation reports unavailable. */
#include "poki_launcher.h"
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stdbool.h>
PokiLauncher *poki_launcher_new(const char *config_json, poki_event_cb cb, void *context) { (void)config_json; (void)cb; (void)context; return (PokiLauncher *)calloc(1, 1); }
int32_t poki_launcher_start(PokiLauncher *launcher) { (void)launcher; return -1; }
void poki_launcher_restart(PokiLauncher *launcher) { (void)launcher; }
void poki_launcher_stop(PokiLauncher *launcher) { (void)launcher; }
char *poki_launcher_status(PokiLauncher *launcher) { (void)launcher; return strdup("{\"state\":\"failed\",\"detail\":\"launcher omitted in beta build\"}"); }
void poki_launcher_free(PokiLauncher *launcher) { free(launcher); }
void poki_string_free(char *text) { free(text); }
void poki_set_remote_pairing_port(uint16_t port) { (void)port; }
void poki_set_pairing_port_search(bool searching) { (void)searching; }
PokiPairing *poki_pair_start(const char *config_json, poki_event_cb cb, void *context) { (void)config_json; (void)cb; (void)context; return (PokiPairing *)calloc(1, 1); }
void poki_pair_cancel(PokiPairing *pairing) { free(pairing); }
int32_t poki_signer_set_vault(poki_vault_get_cb get, poki_vault_set_cb set, poki_vault_delete_cb del, void *context) { (void)get; (void)set; (void)del; (void)context; return 0; }
int32_t poki_signer_call(const char *request_json, poki_event_cb cb, void *context) { (void)request_json; (void)cb; (void)context; return -1; }
int32_t poki_history_call(const char *request_json, poki_event_cb cb, void *context) { (void)request_json; (void)cb; (void)context; return -1; }
void poki_history_cancel(void) {}
int32_t poki_history_policy(const char *lists_json) { (void)lists_json; return 0; }
void poki_history_pause(bool on) { (void)on; }
void poki_history_hurry(uint32_t seconds) { (void)seconds; }
uint64_t poki_history_check(bool replace) { (void)replace; return 0; }
