/* SPDX-License-Identifier: GPL-3.0-or-later */
/* The one log callback of the engines linked together in MikageEngines.
 * Every engine's own interface is in its own header beside this one. */
#ifndef MIKAGE_ENGINES_LOG_H
#define MIKAGE_ENGINES_LOG_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* `engine` is "Siglus", "FVP", "YURIS", "SOFTPAL" or "Engines" (a crate
 * several of them use, such as wgpu, or a panic). `level`: 1 error, 2
 * warning, 3 information. The strings are UTF-8 and valid during the call,
 * which can come from any thread. */
typedef void (*MikageEnginesLogCallback)(const char *engine, int32_t level,
                                         const char *target, const char *message);

/* Sends the engines' log records, and panics, to `callback`; NULL stops
 * them. Call it before any other function of the framework: the first
 * logger set in a process stays. BGI, CMVS and Silky keep their own
 * callbacks. */
void mikage_engines_set_log_callback(MikageEnginesLogCallback callback);

#ifdef __cplusplus
}
#endif

#endif
