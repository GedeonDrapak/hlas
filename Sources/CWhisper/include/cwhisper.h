#pragma once
#include "whisper.h"

#define HLAS_ENCODER_UNAVAILABLE (-100)
int hlas_whisper_full_detected(struct whisper_context *ctx, struct whisper_full_params params);
