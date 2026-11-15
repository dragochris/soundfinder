// A tiny VST3 host: loads the built plug-in as a DAW would, twice, plays blocks with a tempo, and checks it has a
// window, SoundFinder's channel got the tempo and the clock, and both instances play the sound SoundFinder wrote,
// from the same frame.
// Usage: host_vst3 <path to the .vst3 bundle's binary>
#define INIT_CLASS_IID
#include "pluginterfaces/base/ipluginbase.h"
#include "pluginterfaces/gui/iplugview.h"
#include "pluginterfaces/vst/ivstaudioprocessor.h"
#include "pluginterfaces/vst/ivstcomponent.h"
#include "pluginterfaces/vst/ivsteditcontroller.h"
#include "pluginterfaces/vst/ivstprocesscontext.h"
#include "pluginterfaces/vst/vsttypes.h"

#include "../shared/sf_bridge.h"

#include <CoreFoundation/CoreFoundation.h>
#include <cstdio>
#include <dlfcn.h>

using namespace Steinberg;
using namespace Steinberg::Vst;

static int failures = 0;
static void check(bool ok, const char *what) {
    printf("  %s  %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) failures++;
}

/// One Bridge, as a DAW holds it: set up for stereo at 48 kHz, playing blocks of 512 frames.
struct Instance {
    IComponent *component = nullptr;
    IAudioProcessor *processor = nullptr;
    IEditController *controller = nullptr;
    bool ready = false;
    float left[512] = {}, right[512] = {};

    Instance(IPluginFactory *factory, const TUID cid) {
        if (factory->createInstance(cid, IComponent::iid, reinterpret_cast<void **>(&component)) != kResultOk || component == nullptr) return;
        if (component->initialize(nullptr) != kResultOk) return;
        if (component->queryInterface(IAudioProcessor::iid, reinterpret_cast<void **>(&processor)) != kResultOk) return;
        if (component->queryInterface(IEditController::iid, reinterpret_cast<void **>(&controller)) != kResultOk) return;
        SpeakerArrangement stereo = SpeakerArr::kStereo;
        if (processor->canProcessSampleSize(kSample32) != kResultTrue || processor->setBusArrangements(nullptr, 0, &stereo, 1) != kResultTrue) return;
        ProcessSetup setup = {kRealtime, kSample32, 512, 48000};
        if (processor->setupProcessing(setup) != kResultOk) return;
        component->setActive(true);
        processor->setProcessing(true);
        ready = true;
    }

    void process(bool playing) {
        float *outs[2] = {left, right};
        AudioBusBuffers out = {};
        out.numChannels = 2;
        out.channelBuffers32 = outs;
        ProcessContext context = {};
        context.state = ProcessContext::kTempoValid | ProcessContext::kProjectTimeMusicValid | ProcessContext::kTimeSigValid;
        if (playing) context.state |= ProcessContext::kPlaying;
        context.tempo = 128;
        context.projectTimeMusic = 16;
        context.timeSigNumerator = 3;
        context.timeSigDenominator = 4;
        ProcessData data = {};
        data.processMode = kRealtime;
        data.symbolicSampleSize = kSample32;
        data.numSamples = 512;
        data.numOutputs = 1;
        data.outputs = &out;
        data.processContext = &context;
        if (processor->process(data) != kResultOk) failures++;
    }

    bool silent() const {
        for (int index = 0; index < 512; index++) if (left[index] != 0 || right[index] != 0) return false;
        return true;
    }

    void close() {
        if (component == nullptr) return;
        processor->setProcessing(false);
        component->setActive(false);
        component->terminate();
        controller->release();
        processor->release();
        component->release();
        component = nullptr;
    }
};

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    void *module = dlopen(argv[1], RTLD_NOW);
    check(module != nullptr, "the bundle loads");
    if (module == nullptr) { puts(dlerror()); return 1; }
    auto entry = reinterpret_cast<bool (*)(CFBundleRef)>(dlsym(module, "bundleEntry"));
    auto getFactory = reinterpret_cast<IPluginFactory *(PLUGIN_API *)()>(dlsym(module, "GetPluginFactory"));
    check(entry != nullptr && dlsym(module, "bundleExit") != nullptr && getFactory != nullptr, "exports bundleEntry, bundleExit, GetPluginFactory");
    if (entry == nullptr || getFactory == nullptr) return 1;
    entry(nullptr);
    IPluginFactory *factory = getFactory();
    check(factory != nullptr && factory->countClasses() == 1, "one class");
    PClassInfo info;
    factory->getClassInfo(0, &info);
    printf("        %s, %s\n", info.name, info.category);
    check(strcmp(info.category, kVstAudioEffectClass) == 0, "an audio module");
    PClassInfo2 info2;
    IPluginFactory2 *factory2 = nullptr;
    if (factory->queryInterface(IPluginFactory2::iid, reinterpret_cast<void **>(&factory2)) == kResultOk && factory2 != nullptr) {
        factory2->getClassInfo2(0, &info2);
        check(strstr(info2.subCategories, "Instrument") != nullptr, "an instrument");
    } else {
        check(false, "an instrument");
    }

    Instance first(factory, info.cid), second(factory, info.cid);
    check(first.ready && second.ready, "two instances, set up");
    check(first.component->getBusCount(kAudio, kInput) == 0 && first.component->getBusCount(kAudio, kOutput) == 1 &&
          first.component->getBusCount(kEvent, kInput) == 1, "no audio in, one stereo out, MIDI in");
    IPlugView *view = first.controller->createView(ViewType::kEditor);
    ViewRect size;
    check(view != nullptr && view->isPlatformTypeSupported(kPlatformTypeNSView) == kResultTrue &&
          view->getSize(&size) == kResultOk && size.getWidth() > 0 && size.getHeight() > 0 && view->canResize() == kResultFalse,
          "a window, in an NSView, of a fixed size");
    if (view != nullptr) view->release();

    // SoundFinder writes a ramp a little ahead of where the first Bridge starts
    sf_bridge_shared *shared = sf_bridge_attach();
    check(shared != nullptr, "the shared block is there");
    if (shared == nullptr) return 1;
    first.process(true);
    sf_bridge_tempo tempo = {};
    check(sf_bridge_read(shared, mach_absolute_time(), &tempo), "SoundFinder's channel has it");
    check(tempo.bpm == 128 && tempo.beat == 16 && tempo.playing == 1 && tempo.numerator == 3 && tempo.denominator == 4, "tempo, position, play, 3/4");
    check(tempo.sampleRate == 48000, "the sample rate");
    uint64_t next = tempo.frame + 512;
    sf_bridge_restart(shared, next);
    float left[512], right[512];
    for (int index = 0; index < 512; index++) { left[index] = (index + 1) * 0.001f; right[index] = -(index + 1) * 0.001f; }
    sf_bridge_write(shared, left, right, 512);

    second.process(true);
    check(second.silent(), "nothing before SoundFinder's sound starts");
    first.process(true);
    second.process(true);
    check(memcmp(first.left, left, sizeof left) == 0 && memcmp(first.right, right, sizeof right) == 0, "the first Bridge plays it, to the frame");
    check(memcmp(second.left, left, sizeof left) == 0 && memcmp(second.right, right, sizeof right) == 0, "and the second one too");
    first.process(true);
    check(first.silent(), "silence once it has played");

    first.close();
    second.process(true);
    check(sf_bridge_read(shared, mach_absolute_time(), &tempo), "the second one keeps the clock going");
    second.close();
    check(__atomic_load_n(&shared->owner, __ATOMIC_ACQUIRE) == 0, "gone: the place is free");
    sf_bridge_close(shared);
    printf(failures == 0 ? "ALL OK\n" : "%d FAILURES\n", failures);
    return failures == 0 ? 0 : 1;
}
