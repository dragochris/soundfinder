// SoundFinder Bridge as an Audio Unit instrument: on a track of its own it plays what SoundFinder plays, in time with
// the DAW, and tells SoundFinder the DAW's tempo, position and transport.
#include <AudioUnitSDK/MusicDeviceBase.h>

#include <AudioUnit/AudioUnitProperties.h>

#include "../shared/bridge_view.h"
#include "../shared/sf_bridge.h"

class BridgeAU final : public ausdk::MusicDeviceBase {
public:
    explicit BridgeAU(AudioComponentInstance instance) : ausdk::MusicDeviceBase(instance, 0, 1) {}

    OSStatus Initialize() override {
        UInt32 channels = Output(0).GetStreamFormat().mChannelsPerFrame;
        if (channels != 1 && channels != 2) return kAudioUnitErr_FormatNotSupported;
        if (OSStatus status = ausdk::MusicDeviceBase::Initialize(); status != noErr) return status;
        if (shared == nullptr) shared = sf_bridge_open();
        synced = false;
        sf_bridge_announce();
        return noErr;
    }

    void Cleanup() override {
        if (shared != nullptr) {
            sf_bridge_release(shared, identity());
            sf_bridge_close(shared);
            shared = nullptr;
        }
        sf_bridge_announce();
        ausdk::MusicDeviceBase::Cleanup();
    }

    OSStatus Reset(AudioUnitScope scope, AudioUnitElement element) override {
        synced = false;
        return ausdk::MusicDeviceBase::Reset(scope, element);
    }

    /// The window: what the Bridge is doing (bridge_view.mm).
    OSStatus GetPropertyInfo(AudioUnitPropertyID id, AudioUnitScope scope, AudioUnitElement element, UInt32 &size, bool &writable) override {
        if (id == kAudioUnitProperty_CocoaUI && scope == kAudioUnitScope_Global) {
            size = sizeof(AudioUnitCocoaViewInfo);
            writable = false;
            return noErr;
        }
        return ausdk::MusicDeviceBase::GetPropertyInfo(id, scope, element, size, writable);
    }

    OSStatus GetProperty(AudioUnitPropertyID id, AudioUnitScope scope, AudioUnitElement element, void *data) override {
        if (id == kAudioUnitProperty_CocoaUI && scope == kAudioUnitScope_Global) {
            CFBundleRef bundle = CFBundleGetBundleWithIdentifier(CFSTR("com.christiandragopersonalteam.SoundFinder.bridge.au"));
            if (bundle == nullptr) return kAudioUnitErr_InvalidProperty;
            // the host releases both
            auto *info = static_cast<AudioUnitCocoaViewInfo *>(data);
            info->mCocoaAUViewBundleLocation = CFBundleCopyBundleURL(bundle);
            info->mCocoaAUViewClass[0] = CFStringCreateWithCString(nullptr, sf_bridge_view_factory_name(), kCFStringEncodingUTF8);
            return noErr;
        }
        return ausdk::MusicDeviceBase::GetProperty(id, scope, element, data);
    }

    bool StreamFormatWritable(AudioUnitScope, AudioUnitElement) override { return !IsInitialized(); }
    [[nodiscard]] bool CanScheduleParameters() const AUSDK_RTSAFE override { return false; }
    bool SupportsTail() override { return true; }

    /// MIDI comes in, as to any instrument, and is let be: SoundFinder decides what plays.
    OSStatus StartNote(MusicDeviceInstrumentID, MusicDeviceGroupID, NoteInstanceID *note, UInt32,
                       const MusicDeviceNoteParams &) AUSDK_RTSAFE override {
        if (note != nullptr) *note = 0;
        return noErr;
    }
    OSStatus StopNote(MusicDeviceGroupID, NoteInstanceID, UInt32) AUSDK_RTSAFE override { return noErr; }

    /// No input; stereo out, or mono.
    UInt32 SupportedNumChannels(const AUChannelInfo **info) override {
        static const AUChannelInfo channels[] = {{0, 2}, {0, 1}};
        if (info != nullptr) *info = channels;
        return 2;
    }

    /// The audio thread: nothing here waits or allocates.
    OSStatus Render(AudioUnitRenderActionFlags &flags, const AudioTimeStamp &, UInt32 frames) AUSDK_RTSAFE override {
        AudioBufferList &output = Output(0).GetBufferList();
        for (UInt32 index = 0; index < output.mNumberBuffers; index++) {
            memset(output.mBuffers[index].mData, 0, output.mBuffers[index].mDataByteSize);
        }
        if (shared == nullptr || output.mNumberBuffers == 0) return noErr;
        double rate = Output(0).GetStreamFormat().mSampleRate;
        uint64_t now = mach_absolute_time();
        if (!synced) {
            frame = sf_bridge_first_frame(shared, now, rate, frames);
            synced = true;
        }
        if (!publish(now, rate)) {
            // another Bridge keeps the clock: stay with it
            uint64_t expected = sf_bridge_first_frame(shared, now, rate, frames);
            if (expected > frame + 4096 || frame > expected + 4096) frame = expected;
        }
        auto *left = static_cast<float *>(output.mBuffers[0].mData);
        auto *right = output.mNumberBuffers > 1 ? static_cast<float *>(output.mBuffers[1].mData) : nullptr;
        if (!sf_bridge_play(shared, frame, frames, left, right)) flags |= kAudioUnitRenderAction_OutputIsSilence;
        frame += frames;
        return noErr;
    }

private:
    uint64_t identity() const { return reinterpret_cast<uint64_t>(this); }

    bool publish(uint64_t now, double rate) {
        sf_bridge_tempo tempo = {};
        Float64 beat = 0, bpm = 0;
        if (CallHostBeatAndTempo(&beat, &bpm) == noErr && bpm > 0) {
            tempo.bpm = bpm;
            tempo.beat = beat;
        }
        Boolean playing = false;
        if (CallHostTransportState(&playing, nullptr, nullptr, nullptr, nullptr, nullptr) == noErr) tempo.playing = playing ? 1 : 0;
        Float32 numerator = 0;
        UInt32 denominator = 0;
        if (CallHostMusicalTimeLocation(nullptr, &numerator, &denominator, nullptr) == noErr) {
            tempo.numerator = static_cast<int32_t>(numerator);
            tempo.denominator = static_cast<int32_t>(denominator);
        }
        tempo.hostTime = now;
        tempo.sampleRate = rate;
        tempo.frame = frame;
        return sf_bridge_publish(shared, identity(), tempo);
    }

    sf_bridge_shared *shared = nullptr;
    /// The frame of the ring this block plays.
    uint64_t frame = 0;
    bool synced = false;
};

AUSDK_COMPONENT_ENTRY(ausdk::AUMusicDeviceFactory, BridgeAU)
