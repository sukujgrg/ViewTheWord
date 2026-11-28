#ifndef VIEWTHEWORD_NDI_SDK_BRIDGE_H
#define VIEWTHEWORD_NDI_SDK_BRIDGE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Private to the helper target. No vendor types or entry points enter the app.
typedef struct viewtheword_ndi viewtheword_ndi;
viewtheword_ndi *viewtheword_ndi_open(const char *verified_path, char *error, size_t error_size);
const char *viewtheword_ndi_version(viewtheword_ndi *ndi);
bool viewtheword_ndi_create_sender(viewtheword_ndi *ndi, const char *name);
const char *viewtheword_ndi_source_name(viewtheword_ndi *ndi);
int viewtheword_ndi_connections(viewtheword_ndi *ndi);
// Async buffer remains borrowed until the NEXT send/flush/destroy RETURNS.
void viewtheword_ndi_send_bgra(viewtheword_ndi *ndi, void *bytes, int width, int height,
                         int stride, int64_t timecode);
void viewtheword_ndi_send_yuv(viewtheword_ndi *ndi, void *bytes, int width, int height,
                       int stride, bool alpha, int64_t timecode);
void viewtheword_ndi_flush(viewtheword_ndi *ndi);
void viewtheword_ndi_send_audio(viewtheword_ndi *ndi, const void *planar_pcm, int64_t sample_time);
void viewtheword_ndi_close(viewtheword_ndi *ndi);

#if DEBUG
// Loopback qualification only; no receiver path is present in Release builds.
bool viewtheword_ndi_create_probe(viewtheword_ndi *ndi, const char *source, bool audio_only);
int viewtheword_ndi_probe_frame(viewtheword_ndi *ndi, void *bytes, size_t capacity,
                           int64_t *timecode);
typedef struct {
    int samples; int sample_rate; int64_t timecode;
    double left; double right; double left_rms; double right_rms;
    int64_t dropped_frames; int queued_frames;
} viewtheword_ndi_audio_observation;
int viewtheword_ndi_probe_audio(viewtheword_ndi *ndi, viewtheword_ndi_audio_observation *observation);
#endif
#endif
