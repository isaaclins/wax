// EQCoefficientFrame.h
//
// One set of equalizer coefficients as the C filter reads it. Mirrors the
// fields of `EQCoefficientFrame` in `Spotiglass/Playback/EQCoefficients.swift`.
//
// The main thread writes it into the tap renderer (EQTapRenderer.c) under a
// seqlock and the IO thread copies it out:
//
//   1. Snapshot `sequence`. If odd, the writer is mid-update; keep the
//      previous coefficients this cycle.
//   2. Copy the payload into a stack-local frame.
//   3. Snapshot `sequence` again. If it changed between (1) and (3), the
//      payload may be torn; keep the previous coefficients this cycle.

#ifndef SPOTIGLASS_EQ_COEFFICIENT_FRAME_H
#define SPOTIGLASS_EQ_COEFFICIENT_FRAME_H

#include <stdatomic.h>
#include <stdint.h>

#define SPOTIGLASS_EQ_BAND_COUNT       10
#define SPOTIGLASS_EQ_COEFFS_PER_BAND  5
#define SPOTIGLASS_EQ_COEFF_FLOATS \
    (SPOTIGLASS_EQ_BAND_COUNT * SPOTIGLASS_EQ_COEFFS_PER_BAND)

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    /// Seqlock counter. Even = stable, odd = writer is mid-update.
    /// Read via two atomic loads bracketing the payload memcpy.
    _Atomic uint64_t sequence;

    /// Multiplied with the input sample before the band cascade.
    /// Linear (already converted from dB on the Swift side).
    float preampLinear;

    /// 10 bands * 5 coefficients (b0, b1, b2, a1, a2). a0 is implicit 1.
    /// Transposed direct-form-II is the most numerically-stable choice
    /// for fixed-point cascades; the filter uses the same form so the
    /// state z1/z2 history is consistent across rate changes.
    float bandCoeffs[SPOTIGLASS_EQ_COEFF_FLOATS];

    /// The output device's sample rate the coefficients were derived for.
    /// On a rate change, the app re-derives coefficients and rewrites.
    uint32_t sampleRateHz;

    /// Bit i = band i enabled. Currently always 0xFFFF_FFFF in production;
    /// reserved for future per-band bypass without recomputing coefficients.
    uint32_t enabledMask;
} EQCoefficientFrame;

#ifdef __cplusplus
}
#endif

#endif // SPOTIGLASS_EQ_COEFFICIENT_FRAME_H
