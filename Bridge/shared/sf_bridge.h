// What the SoundFinder Bridge plug-in and the application share: a block of shared memory where the plug-in writes
// the DAW's tempo, position, transport and audio clock from the audio thread, and SoundFinder writes the sound it
// plays, for every Bridge in the project to play on its track.
//
// The plug-in side never blocks: no locks, no allocation, no system calls after opening. A sequence number tells a
// reader of the tempo when it read half a write (it then reads again). With several Bridge plug-ins in a project,
// the first one writes the tempo and the clock and the others wait; when it goes quiet for a second, the next takes
// over. All of them play the sound.
//
// The sound is a ring of stereo frames, numbered by the clock: the writing plug-in counts every frame it plays, and
// SoundFinder writes the frames a little ahead of it, so frame `f` is heard when the DAW reaches frame `f`.
#ifndef SF_BRIDGE_H
#define SF_BRIDGE_H

#include <fcntl.h>
#include <mach/mach_time.h>
#include <notify.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define SF_BRIDGE_NAME "/soundfinder.bridge.2"
#define SF_BRIDGE_MAGIC 0x53464252u   // "SFBR"
#define SF_BRIDGE_VERSION 2u
/// Frames in the ring (a power of two): about a third of a second at 48 kHz. SoundFinder stays at most a quarter of
/// it ahead of the DAW, so a frame is never written while a plug-in can still read the one it replaces.
#define SF_BRIDGE_FRAMES 16384u

typedef struct {
    /// 0 when the DAW gives no tempo.
    double bpm;
    /// Quarter notes since the start of the song, at `hostTime`.
    double beat;
    /// mach_absolute_time of that moment.
    uint64_t hostTime;
    /// Time signature.
    int32_t numerator;
    int32_t denominator;
    uint32_t playing;
    uint32_t reserved;
    /// The DAW's sample rate.
    double sampleRate;
    /// The frame of the ring the DAW plays at `hostTime`.
    uint64_t frame;
} sf_bridge_tempo;

typedef struct {
    uint32_t magic;
    uint32_t version;
    /// mach ticks in a second, so nobody has to ask on the audio thread.
    uint64_t ticksPerSecond;
    /// The plug-in instance that writes (0: none).
    uint64_t owner;
    /// Last time it wrote.
    uint64_t heartbeat;
    /// Odd while a write is going on.
    uint64_t sequence;
    sf_bridge_tempo tempo;
    /// Written by SoundFinder: the frames from `start` up to `end` (not included) hold its sound.
    uint64_t start;
    uint64_t end;
    /// Left and right, frame `f` at `f % SF_BRIDGE_FRAMES`.
    float samples[];
} sf_bridge_shared;

#define SF_BRIDGE_SIZE (sizeof(sf_bridge_shared) + sizeof(float) * 2 * SF_BRIDGE_FRAMES)

/// The block's size, for Swift (which does not see the macro).
static inline size_t sf_bridge_size(void) { return SF_BRIDGE_SIZE; }

/// Readies a fresh block (all zero) for use.
static inline void sf_bridge_init(sf_bridge_shared *shared) {
    if (__atomic_load_n(&shared->magic, __ATOMIC_ACQUIRE) == SF_BRIDGE_MAGIC) return;
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    shared->version = SF_BRIDGE_VERSION;
    shared->ticksPerSecond = (uint64_t)(1000000000.0 * timebase.denom / timebase.numer);
    __atomic_store_n(&shared->magic, SF_BRIDGE_MAGIC, __ATOMIC_RELEASE);
}

static inline sf_bridge_shared *sf_bridge_map(int flags) {
    int file = shm_open(SF_BRIDGE_NAME, flags, 0600);
    if (file < 0) return NULL;
    if (flags & O_CREAT) (void)ftruncate(file, (off_t)SF_BRIDGE_SIZE);   // fails harmlessly when it has its size
    struct stat info;
    if (fstat(file, &info) != 0 || info.st_size < (off_t)SF_BRIDGE_SIZE) {
        close(file);
        return NULL;
    }
    void *memory = mmap(NULL, SF_BRIDGE_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0);
    close(file);
    if (memory == MAP_FAILED) return NULL;
    sf_bridge_shared *shared = (sf_bridge_shared *)memory;
    sf_bridge_init(shared);
    return shared;
}

/// For the plug-in: maps the block, making it if nobody has yet. NULL when it fails.
static inline sf_bridge_shared *sf_bridge_open(void) { return sf_bridge_map(O_RDWR | O_CREAT); }

/// For SoundFinder: maps the block if a plug-in has made it. NULL when there is none.
static inline sf_bridge_shared *sf_bridge_attach(void) { return sf_bridge_map(O_RDWR); }

static inline void sf_bridge_close(sf_bridge_shared *shared) {
    if (shared) munmap(shared, SF_BRIDGE_SIZE);
}

/// What a plug-in posts when the DAW starts or stops it, so SoundFinder looks at once instead of now and then.
static inline const char *sf_bridge_notification(void) { return "com.christiandragopersonalteam.SoundFinder.bridge"; }

/// For the plug-in, never on the audio thread.
static inline void sf_bridge_announce(void) { notify_post(sf_bridge_notification()); }

/// Writes the tempo and the clock for plug-in `instance` (not 0). Safe on the audio thread. False when another
/// instance is writing.
static inline bool sf_bridge_publish(sf_bridge_shared *shared, uint64_t instance, sf_bridge_tempo tempo) {
    uint64_t now = tempo.hostTime;
    uint64_t owner = __atomic_load_n(&shared->owner, __ATOMIC_ACQUIRE);
    if (owner != instance) {
        uint64_t beat = __atomic_load_n(&shared->heartbeat, __ATOMIC_ACQUIRE);
        bool quiet = now > beat && now - beat > shared->ticksPerSecond;
        if (owner != 0 && !quiet) return false;
        if (!__atomic_compare_exchange_n(&shared->owner, &owner, instance, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return false;
    }
    uint64_t sequence = __atomic_load_n(&shared->sequence, __ATOMIC_RELAXED);
    __atomic_store_n(&shared->sequence, sequence + 1, __ATOMIC_RELAXED);
    __atomic_thread_fence(__ATOMIC_RELEASE);
    shared->tempo = tempo;
    __atomic_store_n(&shared->sequence, sequence + 2, __ATOMIC_RELEASE);
    __atomic_store_n(&shared->heartbeat, now, __ATOMIC_RELEASE);
    return true;
}

/// A plug-in going away lets the next one write at once.
static inline void sf_bridge_release(sf_bridge_shared *shared, uint64_t instance) {
    uint64_t expected = instance;
    __atomic_compare_exchange_n(&shared->owner, &expected, 0, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

/// The latest tempo and clock, unless no plug-in has written for a second (`now` in mach ticks).
static inline bool sf_bridge_read(const sf_bridge_shared *shared, uint64_t now, sf_bridge_tempo *tempo) {
    for (int attempt = 0; attempt < 64; attempt++) {
        uint64_t before = __atomic_load_n(&shared->sequence, __ATOMIC_ACQUIRE);
        if (before & 1) continue;
        *tempo = shared->tempo;
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        if (__atomic_load_n(&shared->sequence, __ATOMIC_RELAXED) == before) {
            uint64_t beat = __atomic_load_n(&shared->heartbeat, __ATOMIC_ACQUIRE);
            return beat != 0 && (now < beat || now - beat <= shared->ticksPerSecond);
        }
    }
    return false;
}

/// The frame a plug-in plays in a block of `block` frames starting `now`: the one of the plug-in that writes the clock,
/// when there is one, so they all play the same frame at the same moment; else past anything SoundFinder wrote. The
/// DAW plays all its tracks' blocks together, so the time since the clock was written is a whole number of blocks.
static inline uint64_t sf_bridge_first_frame(const sf_bridge_shared *shared, uint64_t now, double sampleRate, uint32_t block) {
    sf_bridge_tempo tempo;
    bool fresh = sf_bridge_read(shared, now, &tempo);
    if (fresh && tempo.sampleRate == sampleRate && now >= tempo.hostTime && block > 0) {
        double frames = (double)(now - tempo.hostTime) / (double)shared->ticksPerSecond * sampleRate;
        return tempo.frame + (uint64_t)(frames / block + 0.5) * block;
    }
    return __atomic_load_n(&shared->end, __ATOMIC_ACQUIRE) + SF_BRIDGE_FRAMES;
}

/// For the plug-in: SoundFinder's sound for the frames from `frame`, added to `left` and `right`. Safe on the audio
/// thread. False when there was none (all silence).
static inline bool sf_bridge_play(const sf_bridge_shared *shared, uint64_t frame, uint32_t count, float *left, float *right) {
    uint64_t end = __atomic_load_n(&shared->end, __ATOMIC_ACQUIRE);
    uint64_t start = __atomic_load_n(&shared->start, __ATOMIC_ACQUIRE);
    bool any = false;
    for (uint32_t index = 0; index < count; index++) {
        uint64_t at = frame + index;
        if (at < start || at >= end || end - at >= SF_BRIDGE_FRAMES / 2) continue;
        const float *sample = shared->samples + 2 * (at % SF_BRIDGE_FRAMES);
        left[index] += sample[0];
        if (right) right[index] += sample[1];
        any = true;
    }
    return any;
}

/// For SoundFinder: the next frame it writes.
static inline uint64_t sf_bridge_end(const sf_bridge_shared *shared) {
    return __atomic_load_n(&shared->end, __ATOMIC_ACQUIRE);
}

/// For SoundFinder: starts writing again at `frame`, after a pause or when it fell behind; what was there goes.
static inline void sf_bridge_restart(sf_bridge_shared *shared, uint64_t frame) {
    __atomic_store_n(&shared->start, frame, __ATOMIC_RELEASE);
    __atomic_store_n(&shared->end, frame, __ATOMIC_RELEASE);
}

/// For SoundFinder: `count` more frames of its sound, at the end.
static inline void sf_bridge_write(sf_bridge_shared *shared, const float *left, const float *right, uint32_t count) {
    uint64_t end = __atomic_load_n(&shared->end, __ATOMIC_RELAXED);
    for (uint32_t index = 0; index < count; index++) {
        float *sample = shared->samples + 2 * ((end + index) % SF_BRIDGE_FRAMES);
        sample[0] = left[index];
        sample[1] = right ? right[index] : left[index];
    }
    __atomic_store_n(&shared->end, end + count, __ATOMIC_RELEASE);
}

#endif
