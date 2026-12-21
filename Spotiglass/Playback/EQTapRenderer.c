// See EQTapRenderer.h. Nothing on the IO path allocates, locks or makes a system call.

#include "EQTapRenderer.h"

#include <stdatomic.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

/// Frames filtered per step; a longer IO cycle is filtered in several steps.
#define EQ_TAP_CHUNK_FRAMES 512

struct EQTapRenderer {
    /// Written by `Publish`, read by the IO thread under the seqlock in `sequence`.
    EQCoefficientFrame shared;
    /// IO-thread state.
    EQDSPState dsp;
    uint64_t appliedSequence;
    _Atomic uint64_t renderedCycles;
};

EQTapRenderer *EQTapRenderer_Create(void) {
    EQTapRenderer *renderer = calloc(1, sizeof(EQTapRenderer));
    // A few hundred bytes: out of memory here, nothing else would run either.
    if (!renderer) abort();
    EQDSP_Reset(&renderer->dsp);
    atomic_init(&renderer->shared.sequence, 0);
    atomic_init(&renderer->renderedCycles, 0);
    return renderer;
}

void EQTapRenderer_Destroy(EQTapRenderer *renderer) { free(renderer); }

void EQTapRenderer_Publish(EQTapRenderer *renderer,
                           const float *bandCoefficients,
                           float preampLinear,
                           uint32_t sampleRateHz,
                           uint32_t enabledMask) {
    if (!renderer || !bandCoefficients) return;
    uint64_t sequence = atomic_load_explicit(&renderer->shared.sequence, memory_order_relaxed);
    // Odd while writing: a reader that sees it keeps its last frame for this cycle.
    atomic_store_explicit(&renderer->shared.sequence, sequence + 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    renderer->shared.preampLinear = preampLinear;
    memcpy(renderer->shared.bandCoeffs, bandCoefficients, sizeof(renderer->shared.bandCoeffs));
    renderer->shared.sampleRateHz = sampleRateHz;
    renderer->shared.enabledMask = enabledMask;
    atomic_store_explicit(&renderer->shared.sequence, sequence + 2, memory_order_release);
}

uint64_t EQTapRenderer_RenderedCycles(const EQTapRenderer *renderer) {
    if (!renderer) return 0;
    return atomic_load_explicit(&((EQTapRenderer *)renderer)->renderedCycles, memory_order_relaxed);
}

/// The newest complete frame, or NULL when nothing new was published (or a write is under way):
/// the DSP then keeps the frame it has.
static const EQCoefficientFrame *takeNewFrame(EQTapRenderer *renderer, EQCoefficientFrame *scratch) {
    uint64_t before = atomic_load_explicit(&renderer->shared.sequence, memory_order_acquire);
    if (before == 0 || (before & 1) || before == renderer->appliedSequence) return NULL;
    scratch->preampLinear = renderer->shared.preampLinear;
    memcpy(scratch->bandCoeffs, renderer->shared.bandCoeffs, sizeof(scratch->bandCoeffs));
    scratch->sampleRateHz = renderer->shared.sampleRateHz;
    scratch->enabledMask = renderer->shared.enabledMask;
    atomic_thread_fence(memory_order_acquire);
    uint64_t after = atomic_load_explicit(&renderer->shared.sequence, memory_order_relaxed);
    if (after != before) return NULL;
    renderer->appliedSequence = before;
    return scratch;
}

typedef struct {
    const float *left;
    const float *right;
    uint32_t stride;
    uint32_t frames;
} StereoSource;

/// The tap's stream: the last input buffer with data. Stereo is one interleaved buffer, or two
/// mono buffers in a row; a single mono buffer plays on both sides.
static int findTapSource(const AudioBufferList *input, StereoSource *source) {
    if (!input) return 0;
    for (int index = (int)input->mNumberBuffers - 1; index >= 0; --index) {
        const AudioBuffer *buffer = &input->mBuffers[index];
        if (!buffer->mData || buffer->mDataByteSize == 0 || buffer->mNumberChannels == 0) continue;
        const float *samples = buffer->mData;
        uint32_t channels = buffer->mNumberChannels;
        source->frames = buffer->mDataByteSize / (uint32_t)(sizeof(float) * channels);
        source->stride = channels;
        if (channels >= 2) {
            source->left = samples;
            source->right = samples + 1;
            return 1;
        }
        source->left = samples;
        source->right = samples;
        if (index > 0) {
            const AudioBuffer *previous = &input->mBuffers[index - 1];
            if (previous->mData && previous->mNumberChannels == 1 && previous->mDataByteSize == buffer->mDataByteSize) {
                source->left = previous->mData;
            }
        }
        return 1;
    }
    return 0;
}

static void writeOutput(AudioBufferList *output, const float *stereo, uint32_t offset, uint32_t frames) {
    AudioBuffer *first = &output->mBuffers[0];
    if (!first->mData || first->mNumberChannels == 0) return;
    if (first->mNumberChannels >= 2) {
        float *samples = first->mData;
        uint32_t channels = first->mNumberChannels;
        for (uint32_t frame = 0; frame < frames; ++frame) {
            samples[(offset + frame) * channels] = stereo[frame * 2];
            samples[(offset + frame) * channels + 1] = stereo[frame * 2 + 1];
        }
        return;
    }
    AudioBuffer *second = output->mNumberBuffers > 1 ? &output->mBuffers[1] : NULL;
    int hasRight = second && second->mData && second->mNumberChannels == 1;
    float *left = first->mData;
    float *right = hasRight ? second->mData : NULL;
    for (uint32_t frame = 0; frame < frames; ++frame) {
        if (right) {
            left[offset + frame] = stereo[frame * 2];
            right[offset + frame] = stereo[frame * 2 + 1];
        } else {
            left[offset + frame] = 0.5f * (stereo[frame * 2] + stereo[frame * 2 + 1]);
        }
    }
}

void EQTapRenderer_Render(EQTapRenderer *renderer, const AudioBufferList *input, AudioBufferList *output) {
    if (!renderer || !output || output->mNumberBuffers == 0) return;
    for (uint32_t index = 0; index < output->mNumberBuffers; ++index) {
        if (output->mBuffers[index].mData) memset(output->mBuffers[index].mData, 0, output->mBuffers[index].mDataByteSize);
    }
    atomic_fetch_add_explicit(&renderer->renderedCycles, 1, memory_order_relaxed);

    StereoSource source;
    if (!findTapSource(input, &source)) return;
    const AudioBuffer *first = &output->mBuffers[0];
    if (first->mNumberChannels == 0) return;
    uint32_t outputFrames = first->mDataByteSize / (uint32_t)(sizeof(float) * first->mNumberChannels);
    uint32_t frames = source.frames < outputFrames ? source.frames : outputFrames;

    EQCoefficientFrame scratch;
    const EQCoefficientFrame *newFrame = takeNewFrame(renderer, &scratch);
    float stereo[EQ_TAP_CHUNK_FRAMES * 2];
    for (uint32_t offset = 0; offset < frames; offset += EQ_TAP_CHUNK_FRAMES) {
        uint32_t count = frames - offset < EQ_TAP_CHUNK_FRAMES ? frames - offset : EQ_TAP_CHUNK_FRAMES;
        for (uint32_t frame = 0; frame < count; ++frame) {
            stereo[frame * 2] = source.left[(offset + frame) * source.stride];
            stereo[frame * 2 + 1] = source.right[(offset + frame) * source.stride];
        }
        // Without any published frame the DSP leaves the sound as it is.
        EQDSP_Apply(&renderer->dsp, newFrame, stereo, count);
        newFrame = NULL;
        writeOutput(output, stereo, offset, count);
    }
}

OSStatus EQTapRenderer_IOProc(AudioObjectID device,
                              const AudioTimeStamp * now,
                              const AudioBufferList *inputData,
                              const AudioTimeStamp * inputTime,
                              AudioBufferList *outputData,
                              const AudioTimeStamp * outputTime,
                              void *_Nullable clientData) {
    (void)device;
    (void)now;
    (void)inputTime;
    (void)outputTime;
    EQTapRenderer_Render((EQTapRenderer *)clientData, inputData, outputData);
    return noErr;
}

OSStatus EQTapRenderer_UseOnlyLastInputStream(AudioObjectID device, AudioDeviceIOProcID _Nullable proc) {
    AudioObjectPropertyAddress streams = {
        kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    OSStatus status = AudioObjectGetPropertyDataSize(device, &streams, 0, NULL, &size);
    if (status != noErr) return status;
    UInt32 count = size / (UInt32)sizeof(AudioStreamID);
    if (count <= 1) return noErr;
    // The output device's own inputs (a headset microphone) stay off; only the tap runs.
    UInt32 usageSize = (UInt32)(offsetof(AudioHardwareIOProcStreamUsage, mStreamIsOn) + count * sizeof(UInt32));
    AudioHardwareIOProcStreamUsage *usage = calloc(1, usageSize);
    if (!usage) return kAudioHardwareUnspecifiedError;
    usage->mIOProc = (void *)proc;
    usage->mNumberStreams = count;
    usage->mStreamIsOn[count - 1] = 1;
    AudioObjectPropertyAddress address = {
        kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain};
    status = AudioObjectSetPropertyData(device, &address, 0, NULL, usageSize, usage);
    free(usage);
    return status;
}
