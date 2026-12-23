#ifndef PhoneDiveBridge_h
#define PhoneDiveBridge_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Direct app launch & iOS 17–27.x installation_proxy discovery (quick-launch.rs)
uint64_t phonedive_launch_bundle(const char *bundle_id);
int32_t phonedive_launch_poll(uint64_t id, bool clear);
bool phonedive_launch_available(void);
int32_t phonedive_launch_ms(uint64_t id, bool service);
bool phonedive_refresh_apps(void);
int32_t phonedive_installed_apps_copy(uint8_t *out, size_t cap);

// On-device Cryptex1 Developer Disk Image download, Apple TSS signing & mount (phone-ddi.rs)
uint64_t skyphone_prepare_ddi(const char *device);
bool skyphone_arm_ddi(uint64_t token);
uint8_t skyphone_ddi_stage(uint64_t token);
size_t skyphone_ddi_failure(uint64_t token, uint8_t *out, size_t capacity);
void skyphone_finish_ddi(uint64_t token);
void skyphone_set_ddi_dir(const char *path);

// Deterministic key-release tracking (key-completion.rs)
typedef void (*PhoneDiveKeyCallback)(uint64_t id, bool success);
bool skydive_track_key(uint64_t id, PhoneDiveKeyCallback callback);
void skydive_cancel_key(uint64_t id);

// Native iOS Accessibility UI Tree over RSD DTX (ax-tree.rs)
bool phonedive_ax_tree_available(void);
bool phonedive_ax_connected(void);
int32_t phonedive_ax_front_pid(void);
void phonedive_ax_reopen(void);
uint64_t phonedive_ax_tree_now_ms(void);
uint64_t phonedive_ax_tree_request(bool force);
uint64_t phonedive_ax_tree_seq(void);
uint64_t phonedive_ax_tree_arrived_ms(void);
int32_t phonedive_ax_tree_copy_json(uint8_t *out, size_t cap);
int32_t phonedive_ax_tree_status_copy(uint8_t *out, size_t cap);

// Native single-call batch ASCII typing, touch-path gestures, and ScreenCaptureKit PNG pause (fast-input.rs)
typedef void (*PhoneDiveFastCallback)(uint64_t id, bool success);
bool phonedive_fast_input_available(void);
void phonedive_set_png_paused(bool paused);
uint64_t phonedive_type_ascii(const char *utf8, uint32_t inter_key_ms, PhoneDiveFastCallback callback);
uint64_t phonedive_type_layout(const uint16_t *words, size_t count, uint32_t inter_key_ms, PhoneDiveFastCallback callback);
uint64_t phonedive_perform_touch_path(const double *xs, const double *ys, const uint32_t *delays_ms, size_t count, uint32_t hold_start_ms, PhoneDiveFastCallback callback);
uint64_t phonedive_perform_shortcut(uint8_t kind, PhoneDiveFastCallback callback);
void phonedive_cancel_fast_op(uint64_t id);

// Custom WebRTC RTCAudioDevice for Skydive ScreenCaptureKit mic streaming (SkydiveSoloAudio.m)
#ifdef __OBJC__
#import "SkydiveSoloAudio.h"
#endif

#endif
