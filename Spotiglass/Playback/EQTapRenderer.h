// The equalizer's real-time half (#1223): takes the sound of Wax's own players from a Core Audio
// process tap, runs it through the 10-band cascade and writes it to the output device.
//
// The renderer is the client data of the IO procedure on Wax's private aggregate device (the
// output device plus the tap). Everything called from the IO thread is lock-free and allocates
// nothing; coefficients arrive through a seqlock written from the main thread.

#ifndef WAX_EQ_TAP_RENDERER_H
#define WAX_EQ_TAP_RENDERER_H

#include <CoreAudio/CoreAudio.h>
#include <stdint.h>

#include "../../SpotiglassEQDriver/SpotiglassEQDSP.h"

#ifdef __cplusplus
extern "C" {
#endif

CF_ASSUME_NONNULL_BEGIN

typedef struct EQTapRenderer EQTapRenderer;

/// A renderer that passes the sound through unchanged until coefficients are published.
EQTapRenderer *EQTapRenderer_Create(void);
void EQTapRenderer_Destroy(EQTapRenderer *renderer);

/// Publishes a new filter set: 50 floats (b0, b1, b2, a1, a2 per band), the preamp as a linear
/// gain, the sample rate the filters were designed for and the band mask (0 = preamp only).
/// Called from one thread at a time; the IO thread picks it up on its next cycle.
void EQTapRenderer_Publish(EQTapRenderer *renderer,
                           const float *bandCoefficients,
                           float preampLinear,
                           uint32_t sampleRateHz,
                           uint32_t enabledMask);

/// How many IO cycles rendered sound so far. Lets the route tell a running device from one
/// that stopped calling.
uint64_t EQTapRenderer_RenderedCycles(const EQTapRenderer *renderer);

/// Renders one cycle: the tap's stereo sound from `input`, filtered, into the first two channels
/// of `output`; every other output channel is silent. The tap is the last input stream that has
/// data (the aggregate lists the output device's own inputs first, and those are switched off).
void EQTapRenderer_Render(EQTapRenderer *renderer,
                          const AudioBufferList *_Nullable input,
                          AudioBufferList *output);

/// Turns off every input stream of `device` for `proc` but the last one, the tap: the output
/// device's own inputs (a headset's microphone) are never started.
OSStatus EQTapRenderer_UseOnlyLastInputStream(AudioObjectID device, AudioDeviceIOProcID _Nullable proc);

/// `AudioDeviceIOProc` for the aggregate device; `clientData` is the renderer.
OSStatus EQTapRenderer_IOProc(AudioObjectID device,
                              const AudioTimeStamp * now,
                              const AudioBufferList *inputData,
                              const AudioTimeStamp * inputTime,
                              AudioBufferList *outputData,
                              const AudioTimeStamp * outputTime,
                              void *_Nullable clientData);

CF_ASSUME_NONNULL_END

#ifdef __cplusplus
}
#endif

#endif
