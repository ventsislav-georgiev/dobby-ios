// #1112: what the audio callback does with the sound of a tap. It runs on the system's real-time thread, so it is plain C:
// no lock, no allocation, no call out. One writer (the callback), one reader (MacSound.swift). Memory only: at most two
// seconds, then the newest is left out, which the frame numbers show as a hole.
#ifndef SoundRing_h
#define SoundRing_h

#include <CoreAudio/CoreAudio.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>

#pragma clang assume_nonnull begin

typedef struct {
    uint32_t taken, channels, slotFrames, slots;  // channels in the tap's buffer; channels kept (1 or 2)
    float *data;
    uint64_t *first;  // per slot: number of its first frame
    uint32_t *count;  // per slot: its frames
    uint64_t head, tail;  // slots written, slots read
    uint64_t next;  // number of the next frame
    uint64_t calls;  // how often the callback ran
    double ticks;  // of the host's clock in a frame
    double expected, due;  // the writer's: the sample time and the host time the next call should have
} SoundRing;

static inline void sound_ring_free(SoundRing *_Nullable r) {
    if (!r) return;
    free(r->data); free(r->first); free(r->count); free(r);
}

static inline SoundRing *_Nullable sound_ring_make(double rate, uint32_t taken, uint32_t slotFrames, uint64_t next) {
    SoundRing *r = (SoundRing *)calloc(1, sizeof(SoundRing));
    if (!r) return NULL;
    r->taken = taken;
    r->channels = taken > 1 ? 2 : 1;
    r->slotFrames = slotFrames;
    r->slots = (uint32_t)(2 * rate / slotFrames);
    r->data = (float *)calloc((size_t)r->slots * slotFrames * r->channels, sizeof(float));
    r->first = (uint64_t *)calloc(r->slots, sizeof(uint64_t));
    r->count = (uint32_t *)calloc(r->slots, sizeof(uint32_t));
    r->next = next;
    r->expected = -1;
    r->ticks = AudioGetHostClockFrequency() / rate;
    if (!r->data || !r->first || !r->count) { sound_ring_free(r); return NULL; }
    return r;
}

static inline uint64_t sound_ring_next(const SoundRing *r) { return __atomic_load_n(&r->next, __ATOMIC_ACQUIRE); }
static inline uint64_t sound_ring_calls(const SoundRing *r) { return __atomic_load_n(&r->calls, __ATOMIC_ACQUIRE); }

/// The AudioDeviceIOProc; `client` is the ring. The tap's stream is the last one of the device.
static inline OSStatus sound_ring_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                                       const AudioTimeStamp *time, AudioBufferList *output,
                                       const AudioTimeStamp *outputTime, void *_Nullable client) {
    (void)device; (void)now; (void)output; (void)outputTime;
    SoundRing *r = (SoundRing *)client;
    __atomic_fetch_add(&r->calls, 1, __ATOMIC_RELEASE);
    if (input->mNumberBuffers == 0) return noErr;
    const AudioBuffer *b = &input->mBuffers[input->mNumberBuffers - 1];
    if (!b->mData || b->mNumberChannels != r->taken) return noErr;
    const float *from = (const float *)b->mData;
    uint32_t left = b->mDataByteSize / (uint32_t)sizeof(float) / r->taken;
    uint64_t next = r->next;
    double at = time->mSampleTime;
    // The system skipped sound: a hole. Its sample clock also jumps by seconds when the last process stops, and then no
    // time has passed and nothing is missing.
    double host = (double)time->mHostTime;
    if (r->expected >= 0 && at > r->expected && at - r->expected <= (host - r->due) / r->ticks + left) next += (uint64_t)(at - r->expected);
    r->due = host + left * r->ticks;
    r->expected = at + left;
    while (left > 0) {
        uint32_t n = left < r->slotFrames ? left : r->slotFrames;
        uint64_t head = r->head;
        if (head - __atomic_load_n(&r->tail, __ATOMIC_ACQUIRE) < r->slots) {
            uint32_t slot = (uint32_t)(head % r->slots);
            float *to = r->data + (size_t)slot * r->slotFrames * r->channels;
            for (uint32_t i = 0; i < n; i++) for (uint32_t c = 0; c < r->channels; c++) to[i * r->channels + c] = from[i * r->taken + c];
            r->first[slot] = next;
            r->count[slot] = n;
            __atomic_store_n(&r->head, head + 1, __ATOMIC_RELEASE);
        }
        next += n;
        from += (size_t)n * r->taken;
        left -= n;
    }
    __atomic_store_n(&r->next, next, __ATOMIC_RELEASE);
    return noErr;
}

/// The reader: the next frames without a hole between them, at most `most`, as 24 bit little endian. A float holds every
/// 24 bit sample exactly, so what the app played comes out as it was. 0: nothing there.
static inline uint32_t sound_ring_take(SoundRing *r, uint8_t *to, uint32_t most, uint64_t *first, bool *loud) {
    uint32_t done = 0;
    uint64_t tail = r->tail;
    while (tail < __atomic_load_n(&r->head, __ATOMIC_ACQUIRE)) {
        uint32_t slot = (uint32_t)(tail % r->slots), n = r->count[slot];
        if (done == 0) *first = r->first[slot];
        else if (r->first[slot] != *first + done) break;
        if (done + n > most) break;
        const float *from = r->data + (size_t)slot * r->slotFrames * r->channels;
        for (uint32_t i = 0; i < n * r->channels; i++) {
            float v = from[i] * 8388608.0f;
            int32_t s = v >= 8388607.0f ? 8388607 : v <= -8388608.0f ? -8388608 : v == v ? (int32_t)lrintf(v) : 0;
            if (s != 0) *loud = true;
            *to++ = (uint8_t)s; *to++ = (uint8_t)(s >> 8); *to++ = (uint8_t)(s >> 16);
        }
        done += n;
        __atomic_store_n(&r->tail, ++tail, __ATOMIC_RELEASE);
    }
    return done;
}

#pragma clang assume_nonnull end


#endif
