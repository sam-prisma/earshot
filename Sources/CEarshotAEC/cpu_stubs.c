/* WebRTC asks for CPU features to pick SSE2 or NEON paths; the generic C path is used on every Mac. */
int WebRtc_GetCPUInfo(int feature) { (void)feature; return 0; }
int (*WebRtc_GetCPUInfoNoASM)(int) = 0;
