#include "include/cwhisper.h"

// The reviewed whisper.cpp archive defines a strong implementation in the
// same object as whisper_full. Stock archives use the ordinary decode path.
__attribute__((weak))
int hlas_whisper_full_detected(struct whisper_context *ctx, struct whisper_full_params params) {
    (void)ctx;
    (void)params;
    return HLAS_ENCODER_UNAVAILABLE;
}
