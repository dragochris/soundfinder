// The Bridge's window in the DAW: no settings, only what it is doing. Shared by the VST3 and the Audio Unit; each
// bundle gives the classes a name of its own (SF_VIEW, SF_VIEW_FACTORY), as both can be loaded in the same host.
#import <AppKit/AppKit.h>
#import <AudioUnit/AUCocoaUIView.h>

#include "bridge_view.h"
#include "sf_bridge.h"

static const CGFloat viewWidth = 360, viewHeight = 104;

/// English, or Italian when the Mac is in Italian (as SoundFinder).
static NSString *text(NSString *english, NSString *italian) {
    NSString *language = NSLocale.preferredLanguages.firstObject ?: @"en";
    return [language hasPrefix:@"it"] ? italian : english;
}

@interface SF_VIEW : NSView
@end

@implementation SF_VIEW {
    sf_bridge_shared *_shared;
    NSTextField *_status, *_detail;
    NSView *_light;
    NSTimer *_timer;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    NSTextField *title = [NSTextField labelWithString:@"SoundFinder Bridge"];
    title.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    _status = [NSTextField labelWithString:@""];
    _status.font = [NSFont systemFontOfSize:13];
    _detail = [NSTextField labelWithString:@""];
    _detail.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    _detail.textColor = NSColor.secondaryLabelColor;
    _light = [[NSView alloc] init];
    _light.wantsLayer = YES;
    _light.layer.cornerRadius = 4;
    for (NSView *view in @[title, _status, _detail, _light]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:view];
    }
    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:18],
        [title.topAnchor constraintEqualToAnchor:self.topAnchor constant:16],
        [_light.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [_light.centerYAnchor constraintEqualToAnchor:_status.centerYAnchor],
        [_light.widthAnchor constraintEqualToConstant:8],
        [_light.heightAnchor constraintEqualToConstant:8],
        [_status.leadingAnchor constraintEqualToAnchor:_light.trailingAnchor constant:8],
        [_status.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-18],
        [_status.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:10],
        [_detail.leadingAnchor constraintEqualToAnchor:_status.leadingAnchor],
        [_detail.topAnchor constraintEqualToAnchor:_status.bottomAnchor constant:4],
    ]];
    [self refresh];
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [_timer invalidate];
    _timer = nil;
    if (self.window == nil) return;
    __weak SF_VIEW *weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *) { [weakSelf refresh]; }];
}

- (void)dealloc {
    [_timer invalidate];
    sf_bridge_close(_shared);
}

- (void)refresh {
    if (_shared == NULL) _shared = sf_bridge_attach();
    sf_bridge_tempo tempo = {};
    uint64_t now = mach_absolute_time();
    bool fresh = _shared != NULL && sf_bridge_read(_shared, now, &tempo) && tempo.sampleRate > 0;
    bool sounding = false;
    if (fresh) {
        // SoundFinder writes a little ahead of where the DAW plays
        double seconds = now > tempo.hostTime ? (double)(now - tempo.hostTime) / (double)_shared->ticksPerSecond : 0;
        uint64_t playhead = tempo.frame + (uint64_t)(seconds * tempo.sampleRate);
        uint64_t start = __atomic_load_n(&_shared->start, __ATOMIC_ACQUIRE), end = sf_bridge_end(_shared);
        sounding = start < end && end > playhead && end - playhead < SF_BRIDGE_FRAMES / 2;
    }
    NSColor *color;
    if (!fresh) {
        _status.stringValue = text(@"Waiting for the DAW's audio", @"In attesa dell'audio della DAW");
        color = NSColor.systemOrangeColor;
    } else if (sounding) {
        _status.stringValue = text(@"SoundFinder plays on this track", @"SoundFinder suona su questa traccia");
        color = NSColor.systemGreenColor;
    } else {
        _status.stringValue = text(@"Ready: play a sound in SoundFinder", @"Pronto: suona un suono in SoundFinder");
        color = NSColor.tertiaryLabelColor;
    }
    _light.layer.backgroundColor = color.CGColor;
    if (!fresh) {
        _detail.stringValue = @"";
        return;
    }
    NSString *rate = [NSString stringWithFormat:@"%g kHz", tempo.sampleRate / 1000];
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:rate];
    if (tempo.bpm > 0) [parts addObject:[NSString stringWithFormat:@"%.2f BPM", tempo.bpm]];
    if (tempo.numerator > 0 && tempo.denominator > 0) [parts addObject:[NSString stringWithFormat:@"%d/%d", tempo.numerator, tempo.denominator]];
    [parts addObject:tempo.playing ? text(@"playing", @"in riproduzione") : text(@"stopped", @"fermo")];
    _detail.stringValue = [parts componentsJoinedByString:@" · "];
}

@end

void *sf_bridge_view_create(void) {
    return (__bridge_retained void *)[[SF_VIEW alloc] initWithFrame:NSMakeRect(0, 0, viewWidth, viewHeight)];
}

void sf_bridge_view_attach(void *view, void *parent) {
    NSView *ours = (__bridge NSView *)view, *host = (__bridge NSView *)parent;
    ours.frame = NSMakeRect(0, 0, viewWidth, viewHeight);
    [host addSubview:ours];
}

void sf_bridge_view_release(void *view) {
    NSView *ours = (__bridge_transfer NSView *)view;
    [ours removeFromSuperview];
}

int sf_bridge_view_width(void) { return (int)viewWidth; }
int sf_bridge_view_height(void) { return (int)viewHeight; }

#ifdef SF_VIEW_FACTORY
/// What an Audio Unit host asks for the window (kAudioUnitProperty_CocoaUI).
@interface SF_VIEW_FACTORY : NSObject <AUCocoaUIBase>
@end

@implementation SF_VIEW_FACTORY
- (unsigned)interfaceVersion { return 0; }
- (NSView *)uiViewForAudioUnit:(AudioUnit)unit withSize:(NSSize)size {
    (void)unit;
    (void)size;
    return [[SF_VIEW alloc] initWithFrame:NSMakeRect(0, 0, viewWidth, viewHeight)];
}
@end

const char *sf_bridge_view_factory_name(void) { return NSStringFromClass([SF_VIEW_FACTORY class]).UTF8String; }
#endif
