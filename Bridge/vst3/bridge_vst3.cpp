// SoundFinder Bridge as a VST3 instrument: on a track of its own it plays what SoundFinder plays, in time with the
// DAW, and tells SoundFinder the DAW's tempo, position and transport. One object is both the processor and the edit
// controller, with no parameters; its window only says what it is doing.
#define INIT_CLASS_IID
#include "pluginterfaces/base/ibstream.h"
#include "pluginterfaces/base/ipluginbase.h"
#include "pluginterfaces/gui/iplugview.h"
#include "pluginterfaces/vst/ivstaudioprocessor.h"
#include "pluginterfaces/vst/ivstcomponent.h"
#include "pluginterfaces/vst/ivsteditcontroller.h"
#include "pluginterfaces/vst/ivstprocesscontext.h"
#include "pluginterfaces/vst/vsttypes.h"

#include "../shared/bridge_view.h"
#include "../shared/sf_bridge.h"

#include <CoreFoundation/CoreFoundation.h>
#include <atomic>
#include <cstring>

using namespace Steinberg;
using namespace Steinberg::Vst;

namespace {

// Identifies this plug-in to hosts: never change it, or projects lose it.
const FUID effectID(0x5346424Eu, 0x52494447u, 0x45564F4Du, 0x00000001u);

void copyName(String128 target, const char *name) {
    int index = 0;
    for (; name[index] != 0 && index < 127; index++) target[index] = static_cast<char16>(name[index]);
    target[index] = 0;
}

/// The window: what the Bridge is doing (bridge_view.mm), a fixed size.
class BridgeView : public IPlugView {
public:
    virtual ~BridgeView() {
        if (view != nullptr) sf_bridge_view_release(view);
    }

    tresult PLUGIN_API queryInterface(const TUID iid, void **object) override {
        if (FUnknownPrivate::iidEqual(iid, FUnknown::iid) || FUnknownPrivate::iidEqual(iid, IPlugView::iid)) {
            *object = this;
            addRef();
            return kResultOk;
        }
        *object = nullptr;
        return kNoInterface;
    }
    uint32 PLUGIN_API addRef() override { return ++references; }
    uint32 PLUGIN_API release() override {
        uint32 left = --references;
        if (left == 0) delete this;
        return left;
    }

    tresult PLUGIN_API isPlatformTypeSupported(FIDString type) override {
        return std::strcmp(type, kPlatformTypeNSView) == 0 ? kResultTrue : kResultFalse;
    }
    tresult PLUGIN_API attached(void *parent, FIDString type) override {
        if (parent == nullptr || isPlatformTypeSupported(type) != kResultTrue) return kResultFalse;
        if (view == nullptr) view = sf_bridge_view_create();
        sf_bridge_view_attach(view, parent);
        return kResultOk;
    }
    tresult PLUGIN_API removed() override {
        if (view != nullptr) sf_bridge_view_release(view);
        view = nullptr;
        return kResultOk;
    }
    tresult PLUGIN_API onWheel(float) override { return kResultFalse; }
    tresult PLUGIN_API onKeyDown(char16, int16, int16) override { return kResultFalse; }
    tresult PLUGIN_API onKeyUp(char16, int16, int16) override { return kResultFalse; }
    tresult PLUGIN_API getSize(ViewRect *size) override {
        if (size == nullptr) return kInvalidArgument;
        *size = ViewRect(0, 0, sf_bridge_view_width(), sf_bridge_view_height());
        return kResultOk;
    }
    tresult PLUGIN_API onSize(ViewRect *) override { return kResultOk; }
    tresult PLUGIN_API onFocus(TBool) override { return kResultOk; }
    tresult PLUGIN_API setFrame(IPlugFrame *) override { return kResultOk; }
    tresult PLUGIN_API canResize() override { return kResultFalse; }
    tresult PLUGIN_API checkSizeConstraint(ViewRect *rect) override { return getSize(rect); }

private:
    std::atomic<uint32> references{1};
    void *view = nullptr;
};

class BridgeInstrument : public IComponent, public IAudioProcessor, public IProcessContextRequirements, public IEditController {
public:
    virtual ~BridgeInstrument() = default;

    // FUnknown
    tresult PLUGIN_API queryInterface(const TUID iid, void **object) override {
        if (FUnknownPrivate::iidEqual(iid, FUnknown::iid) || FUnknownPrivate::iidEqual(iid, IPluginBase::iid) ||
            FUnknownPrivate::iidEqual(iid, IComponent::iid)) {
            *object = static_cast<IComponent *>(this);
        } else if (FUnknownPrivate::iidEqual(iid, IAudioProcessor::iid)) {
            *object = static_cast<IAudioProcessor *>(this);
        } else if (FUnknownPrivate::iidEqual(iid, IProcessContextRequirements::iid)) {
            *object = static_cast<IProcessContextRequirements *>(this);
        } else if (FUnknownPrivate::iidEqual(iid, IEditController::iid)) {
            *object = static_cast<IEditController *>(this);
        } else {
            *object = nullptr;
            return kNoInterface;
        }
        addRef();
        return kResultOk;
    }
    uint32 PLUGIN_API addRef() override { return ++references; }
    uint32 PLUGIN_API release() override {
        uint32 left = --references;
        if (left == 0) delete this;
        return left;
    }

    // IPluginBase (IComponent's and IEditController's)
    tresult PLUGIN_API initialize(FUnknown *) override {
        if (shared == nullptr) shared = sf_bridge_open();
        return kResultOk;
    }
    tresult PLUGIN_API terminate() override {
        if (shared != nullptr) {
            sf_bridge_release(shared, instance());
            sf_bridge_close(shared);
            shared = nullptr;
        }
        return kResultOk;
    }

    // IComponent
    tresult PLUGIN_API getControllerClassId(TUID) override { return kNotImplemented; }
    tresult PLUGIN_API setIoMode(IoMode) override { return kResultOk; }
    /// A stereo output, and a MIDI input that hosts expect of an instrument (nothing listens to it).
    int32 PLUGIN_API getBusCount(MediaType type, BusDirection direction) override {
        return (type == kAudio && direction == kOutput) || (type == kEvent && direction == kInput) ? 1 : 0;
    }
    tresult PLUGIN_API getBusInfo(MediaType type, BusDirection direction, int32 index, BusInfo &bus) override {
        if (index != 0 || getBusCount(type, direction) == 0) return kInvalidArgument;
        bus.mediaType = type;
        bus.direction = direction;
        bus.channelCount = type == kAudio ? 2 : 1;
        copyName(bus.name, type == kAudio ? "Output" : "MIDI In");
        bus.busType = kMain;
        bus.flags = BusInfo::kDefaultActive;
        return kResultOk;
    }
    tresult PLUGIN_API getRoutingInfo(RoutingInfo &, RoutingInfo &) override { return kNotImplemented; }
    tresult PLUGIN_API activateBus(MediaType, BusDirection, int32, TBool) override { return kResultOk; }
    tresult PLUGIN_API setActive(TBool) override {
        synced = false;
        sf_bridge_announce();
        return kResultOk;
    }
    tresult PLUGIN_API setState(IBStream *) override { return kResultOk; }   // nothing to keep yet
    tresult PLUGIN_API getState(IBStream *) override { return kResultOk; }

    // IAudioProcessor
    tresult PLUGIN_API setBusArrangements(SpeakerArrangement *inputs, int32 inputCount, SpeakerArrangement *outputs, int32 outputCount) override {
        (void)inputs;
        return inputCount == 0 && outputCount == 1 && outputs[0] == SpeakerArr::kStereo ? kResultTrue : kResultFalse;
    }
    tresult PLUGIN_API getBusArrangement(BusDirection direction, int32 index, SpeakerArrangement &arrangement) override {
        if (direction != kOutput || index != 0) return kInvalidArgument;
        arrangement = SpeakerArr::kStereo;
        return kResultOk;
    }
    tresult PLUGIN_API canProcessSampleSize(int32 size) override { return size == kSample32 ? kResultTrue : kResultFalse; }
    uint32 PLUGIN_API getLatencySamples() override { return 0; }
    tresult PLUGIN_API setupProcessing(ProcessSetup &setup) override {
        sampleRate = setup.sampleRate;
        synced = false;
        return kResultOk;
    }
    tresult PLUGIN_API setProcessing(TBool) override { return kResultOk; }
    uint32 PLUGIN_API getTailSamples() override { return kNoTail; }

    uint32 PLUGIN_API getProcessContextRequirements() override {
        return kNeedProjectTimeMusic | kNeedTempo | kNeedTimeSignature | kNeedTransportState;
    }

    /// The audio thread: nothing here waits or allocates.
    tresult PLUGIN_API process(ProcessData &data) override {
        if (data.numOutputs == 0 || data.numSamples <= 0) return kResultOk;
        AudioBusBuffers &out = data.outputs[0];
        for (int32 channel = 0; channel < out.numChannels; channel++) {
            std::memset(out.channelBuffers32[channel], 0, sizeof(Sample32) * static_cast<size_t>(data.numSamples));
        }
        out.silenceFlags = (1ull << out.numChannels) - 1;
        if (shared == nullptr || sampleRate <= 0 || out.numChannels == 0) return kResultOk;
        uint64_t now = mach_absolute_time();
        if (!synced) {
            frame = sf_bridge_first_frame(shared, now, sampleRate, static_cast<uint32_t>(data.numSamples));
            synced = true;
        }
        if (!publish(data.processContext, now)) {
            // another Bridge keeps the clock: stay with it
            uint64_t expected = sf_bridge_first_frame(shared, now, sampleRate, static_cast<uint32_t>(data.numSamples));
            if (expected > frame + 4096 || frame > expected + 4096) frame = expected;
        }
        float *right = out.numChannels > 1 ? out.channelBuffers32[1] : nullptr;
        if (sf_bridge_play(shared, frame, static_cast<uint32_t>(data.numSamples), out.channelBuffers32[0], right)) out.silenceFlags = 0;
        frame += static_cast<uint64_t>(data.numSamples);
        return kResultOk;
    }

    // IEditController: nothing to edit
    tresult PLUGIN_API setComponentState(IBStream *) override { return kResultOk; }
    int32 PLUGIN_API getParameterCount() override { return 0; }
    tresult PLUGIN_API getParameterInfo(int32, ParameterInfo &) override { return kInvalidArgument; }
    tresult PLUGIN_API getParamStringByValue(ParamID, ParamValue, String128) override { return kInvalidArgument; }
    tresult PLUGIN_API getParamValueByString(ParamID, TChar *, ParamValue &) override { return kInvalidArgument; }
    ParamValue PLUGIN_API normalizedParamToPlain(ParamID, ParamValue value) override { return value; }
    ParamValue PLUGIN_API plainParamToNormalized(ParamID, ParamValue value) override { return value; }
    ParamValue PLUGIN_API getParamNormalized(ParamID) override { return 0; }
    tresult PLUGIN_API setParamNormalized(ParamID, ParamValue) override { return kResultOk; }
    tresult PLUGIN_API setComponentHandler(IComponentHandler *) override { return kResultOk; }
    IPlugView *PLUGIN_API createView(FIDString name) override {
        return name != nullptr && std::strcmp(name, ViewType::kEditor) == 0 ? new BridgeView() : nullptr;
    }

private:
    uint64_t instance() const { return reinterpret_cast<uint64_t>(this); }

    /// Tempo, position, transport and the clock, when this is the Bridge that writes them.
    bool publish(const ProcessContext *context, uint64_t now) {
        sf_bridge_tempo tempo = {};
        if (context != nullptr) {
            if ((context->state & ProcessContext::kTempoValid) != 0) tempo.bpm = context->tempo;
            if ((context->state & ProcessContext::kProjectTimeMusicValid) != 0) tempo.beat = context->projectTimeMusic;
            tempo.playing = (context->state & ProcessContext::kPlaying) != 0 ? 1 : 0;
            if ((context->state & ProcessContext::kTimeSigValid) != 0) {
                tempo.numerator = context->timeSigNumerator;
                tempo.denominator = context->timeSigDenominator;
            }
        }
        tempo.hostTime = now;
        tempo.sampleRate = sampleRate;
        tempo.frame = frame;
        return sf_bridge_publish(shared, instance(), tempo);
    }

    std::atomic<uint32> references{1};
    sf_bridge_shared *shared = nullptr;
    double sampleRate = 0;
    /// The frame of the ring this block plays.
    uint64_t frame = 0;
    bool synced = false;
};

class Factory : public IPluginFactory2 {
public:
    tresult PLUGIN_API queryInterface(const TUID iid, void **object) override {
        if (FUnknownPrivate::iidEqual(iid, FUnknown::iid) || FUnknownPrivate::iidEqual(iid, IPluginFactory::iid) ||
            FUnknownPrivate::iidEqual(iid, IPluginFactory2::iid)) {
            *object = this;
            return kResultOk;
        }
        *object = nullptr;
        return kNoInterface;
    }
    uint32 PLUGIN_API addRef() override { return 1; }
    uint32 PLUGIN_API release() override { return 1; }

    tresult PLUGIN_API getFactoryInfo(PFactoryInfo *info) override {
        *info = PFactoryInfo("SoundFinder", "", "", PFactoryInfo::kUnicode);
        return kResultOk;
    }
    int32 PLUGIN_API countClasses() override { return 1; }
    tresult PLUGIN_API getClassInfo(int32 index, PClassInfo *info) override {
        if (index != 0) return kInvalidArgument;
        TUID cid;
        effectID.toTUID(cid);
        *info = PClassInfo(cid, PClassInfo::kManyInstances, kVstAudioEffectClass, "SoundFinder Bridge");
        return kResultOk;
    }
    tresult PLUGIN_API getClassInfo2(int32 index, PClassInfo2 *info) override {
        if (index != 0) return kInvalidArgument;
        TUID cid;
        effectID.toTUID(cid);
        *info = PClassInfo2(cid, PClassInfo::kManyInstances, kVstAudioEffectClass, "SoundFinder Bridge", 0, PlugType::kInstrumentSampler,
                            "SoundFinder", "0.9.1", kVstVersionString);
        return kResultOk;
    }
    tresult PLUGIN_API createInstance(FIDString cid, FIDString iid, void **object) override {
        TUID ours;
        effectID.toTUID(ours);
        if (!FUnknownPrivate::iidEqual(cid, ours)) {
            *object = nullptr;
            return kNoInterface;
        }
        auto *effect = new BridgeInstrument();
        TUID wanted;
        std::memcpy(wanted, iid, sizeof(TUID));
        tresult result = effect->queryInterface(wanted, object);
        effect->release();
        return result;
    }
};

Factory factory;

} // namespace

extern "C" {
SMTG_EXPORT_SYMBOL IPluginFactory *PLUGIN_API GetPluginFactory() { return &factory; }
SMTG_EXPORT_SYMBOL bool bundleEntry(CFBundleRef) { return true; }
SMTG_EXPORT_SYMBOL bool bundleExit(void) { return true; }
}
