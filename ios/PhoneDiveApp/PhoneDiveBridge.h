#ifndef PhoneDiveBridge_h
#define PhoneDiveBridge_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

uint64_t phonedive_launch_bundle(const char *bundle_id);
int32_t phonedive_launch_poll(uint64_t id, bool clear);
bool phonedive_launch_available(void);
int32_t phonedive_launch_ms(uint64_t id, bool service);
bool phonedive_refresh_apps(void);
int32_t phonedive_installed_apps_copy(uint8_t *out, size_t cap);

#endif
