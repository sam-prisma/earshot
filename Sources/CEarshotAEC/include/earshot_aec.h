#ifndef EARSHOT_AEC_H
#define EARSHOT_AEC_H
#include <stdint.h>
/// Offline echo cancellation of a whole recording (WebRTC legacy AEC, BSD-3, from webrtc-audio-processing 0.3.1).
/// mic: your microphone; ref: the call audio your speakers played. Both 16 kHz mono int16, n samples. out: n samples.
/// delay: samples the mic lags the reference (estimate with cross-correlation first; it matters: 0 or 2x leaves echo).
/// frame: ignored (always 160 = 10 ms). tail: 4096 turns on the extended filter (recommended), less uses the normal one.
/// residual: suppression mode 0 conservative, 1 moderate (recommended), 2 aggressive. Returns 0 on success.
int earshot_aec_process(const int16_t *mic, const int16_t *ref, long n, long delay,
                        int frame, int tail, int residual, int16_t *out);
/// Same, with a delay that can change: delays[i] applies from sample i*hop (hop 16000 = one value per second).
int earshot_aec_process_track(const int16_t *mic, const int16_t *ref, long n, const long *delays, long ndelays, long hop,
                              int tail, int residual, int16_t *out);
#endif
