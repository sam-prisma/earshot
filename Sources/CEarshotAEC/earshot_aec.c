#include "earshot_aec.h"
#include "webrtc/modules/audio_processing/aec/include/echo_cancellation.h"
#include "webrtc/modules/audio_processing/aec/echo_cancellation_internal.h"
#include "webrtc/modules/audio_processing/aec/aec_core.h"
#include <stdlib.h>
#include <string.h>
// frame must be 160 (10 ms at 16 kHz). tail: unused for the legacy AEC except as flag: >=4096 enables the extended filter.
// residual: NLP mode 0 conservative, 1 moderate, 2 aggressive. delay: samples the mic lags the reference.
int earshot_aec_process(const int16_t *mic, const int16_t *ref, long n, long delay,
                        int frame, int tail, int residual, int16_t *out) {
    if (!mic || !ref || !out || n <= 0) return -1;
    frame = 160;
    void *h = WebRtcAec_Create();
    if (!h) return -2;
    if (WebRtcAec_Init(h, 16000, 16000) != 0) { WebRtcAec_Free(h); return -2; }
    AecConfig cfg; cfg.nlpMode = (int16_t)residual; cfg.skewMode = kAecFalse; cfg.metricsMode = kAecFalse; cfg.delay_logging = kAecFalse;
    WebRtcAec_set_config(h, cfg);
    AecCore *core = ((Aec *)h)->aec;
    WebRtcAec_enable_extended_filter(core, tail >= 4096);
    WebRtcAec_enable_delay_agnostic(core, 1);
    float nf[160], rf[160], of[160];
    const float *nb[1] = { nf }; float *ob[1] = { of };
    long pre = delay - 320; if (pre < 0) pre = 0;   // shift the reference most of the way, leave 20 ms for the AEC
    int ms = (int)((delay - pre) / 16);
    for (long i = 0; i < n; i += frame) {
        long k = (n - i < frame) ? n - i : frame;
        for (long j = 0; j < frame; j++) {
            long s = i + j - pre;
            rf[j] = (j < k && s >= 0 && s < n) ? (float)ref[s] : 0.f;
            nf[j] = j < k ? (float)mic[i + j] : 0.f;
        }
        WebRtcAec_BufferFarend(h, rf, frame);
        if (WebRtcAec_Process(h, nb, 1, ob, frame, (int16_t)ms, 0) != 0) { WebRtcAec_Free(h); return -3; }
        for (long j = 0; j < k; j++) { float v = of[j]; out[i + j] = (int16_t)(v > 32767.f ? 32767 : v < -32768.f ? -32768 : v); }
    }
    WebRtcAec_Free(h);
    return 0;
}

// Same, but the delay may change over the recording: delays[i] applies from sample i*hop (hop e.g. 16000 = 1 s).
int earshot_aec_process_track(const int16_t *mic, const int16_t *ref, long n, const long *delays, long ndelays, long hop,
                              int tail, int residual, int16_t *out) {
    if (!mic || !ref || !out || n <= 0 || !delays || ndelays <= 0 || hop <= 0) return -1;
    const int frame = 160;
    void *h = WebRtcAec_Create();
    if (!h) return -2;
    if (WebRtcAec_Init(h, 16000, 16000) != 0) { WebRtcAec_Free(h); return -2; }
    AecConfig cfg; cfg.nlpMode = (int16_t)residual; cfg.skewMode = kAecFalse; cfg.metricsMode = kAecFalse; cfg.delay_logging = kAecFalse;
    WebRtcAec_set_config(h, cfg);
    AecCore *core = ((Aec *)h)->aec;
    WebRtcAec_enable_extended_filter(core, tail >= 4096);
    WebRtcAec_enable_delay_agnostic(core, 1);
    float nf[160], rf[160], of[160];
    const float *nb[1] = { nf }; float *ob[1] = { of };
    for (long i = 0; i < n; i += frame) {
        long di = i / hop; if (di >= ndelays) di = ndelays - 1;
        long pre = delays[di] - 320; if (pre < 0) pre = 0;
        int ms = (int)((delays[di] - pre) / 16);
        long k = (n - i < frame) ? n - i : frame;
        for (long j = 0; j < frame; j++) {
            long s = i + j - pre;
            rf[j] = (j < k && s >= 0 && s < n) ? (float)ref[s] : 0.f;
            nf[j] = j < k ? (float)mic[i + j] : 0.f;
        }
        WebRtcAec_BufferFarend(h, rf, frame);
        if (WebRtcAec_Process(h, nb, 1, ob, frame, (int16_t)ms, 0) != 0) { WebRtcAec_Free(h); return -3; }
        for (long j = 0; j < k; j++) { float v = of[j]; out[i + j] = (int16_t)(v > 32767.f ? 32767 : v < -32768.f ? -32768 : v); }
    }
    WebRtcAec_Free(h);
    return 0;
}
