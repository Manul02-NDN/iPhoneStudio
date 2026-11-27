#import "StudioVST3Host.h"

#if TARGET_OS_OSX

#import <CoreFoundation/CoreFoundation.h>
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

namespace vst3 {

using int8 = int8_t;
using uint8 = uint8_t;
using int16 = int16_t;
using uint16 = uint16_t;
using int32 = int32_t;
using uint32 = uint32_t;
using int64 = int64_t;
using uint64 = uint64_t;
using tresult = int32_t;
using TUID = int8_t[16];
using char8 = char;
using char16 = uint16_t;
using FIDString = const char*;

static constexpr tresult kResultOk = 0;
static constexpr tresult kResultTrue = 0;
static constexpr tresult kResultFalse = 1;
static constexpr tresult kNoInterface = -1;
static constexpr tresult kNotImplemented = 3;

#define MAKE_UID(name, l1, l2, l3, l4) \
    static constexpr TUID name = { \
        int8(((uint32_t)(l1) >> 24) & 0xFF), int8(((uint32_t)(l1) >> 16) & 0xFF), int8(((uint32_t)(l1) >> 8) & 0xFF), int8((uint32_t)(l1) & 0xFF), \
        int8(((uint32_t)(l2) >> 24) & 0xFF), int8(((uint32_t)(l2) >> 16) & 0xFF), int8(((uint32_t)(l2) >> 8) & 0xFF), int8((uint32_t)(l2) & 0xFF), \
        int8(((uint32_t)(l3) >> 24) & 0xFF), int8(((uint32_t)(l3) >> 16) & 0xFF), int8(((uint32_t)(l3) >> 8) & 0xFF), int8((uint32_t)(l3) & 0xFF), \
        int8(((uint32_t)(l4) >> 24) & 0xFF), int8(((uint32_t)(l4) >> 16) & 0xFF), int8(((uint32_t)(l4) >> 8) & 0xFF), int8((uint32_t)(l4) & 0xFF)  \
    }

MAKE_UID(kFUnknownIID,        0x00000000, 0x00000000, 0xC0000000, 0x00000046);
MAKE_UID(kIPluginBaseIID,     0x22888DDB, 0x156E45AE, 0x8358B348, 0x08190629);
MAKE_UID(kIPluginFactoryIID,  0x7A4D811C, 0x52114A1F, 0xAED9D2EE, 0x0B43BF9F);
MAKE_UID(kIBStreamIID,        0xC3BF6EA2, 0x30994752, 0x9B6BF990, 0x1EE33E9B);
MAKE_UID(kIComponentIID,      0xE831FF31, 0xF2D54301, 0x928EBBEE, 0x25697802);
MAKE_UID(kIAudioProcessorIID, 0x42043F99, 0xB7DA453C, 0xA569E79D, 0x9AAEC33D);
MAKE_UID(kIEditControllerIID, 0xDCD7BBE3, 0x7742448D, 0xA874AACC, 0x979C759E);
MAKE_UID(kIConnectionPointIID,0x70A4156F, 0x6E6E4026, 0x989148BF, 0xAA60D8D1);
MAKE_UID(kIPlugViewIID,       0x5BC32507, 0xD06049EA, 0xA6151B52, 0x2B755B29);
MAKE_UID(kIPlugFrameIID,      0x367FAF01, 0xAFA94693, 0x8D4DA2A0, 0xED0882A3);
MAKE_UID(kIHostApplicationIID,0x58E595CC, 0xDB2D4969, 0x8B6AAF8C, 0x36A664E5);

static inline bool uidEqual(const TUID a, const TUID b) {
    return std::memcmp(a, b, 16) == 0;
}

class FUnknown {
public:
    virtual tresult queryInterface(const TUID _iid, void** obj) = 0;
    virtual uint32 addRef() = 0;
    virtual uint32 release() = 0;
};

struct PFactoryInfo {
    char8 vendor[64];
    char8 url[256];
    char8 email[128];
    int32 flags;
};

struct PClassInfo {
    TUID cid;
    int32 cardinality;
    char8 category[32];
    char8 name[64];
};

class IPluginFactory : public FUnknown {
public:
    virtual tresult getFactoryInfo(PFactoryInfo* info) = 0;
    virtual int32 countClasses() = 0;
    virtual tresult getClassInfo(int32 index, PClassInfo* info) = 0;
    virtual tresult createInstance(FIDString cid, FIDString _iid, void** obj) = 0;
};

class IPluginBase : public FUnknown {
public:
    virtual tresult initialize(FUnknown* context) = 0;
    virtual tresult terminate() = 0;
};

class IBStream : public FUnknown {
public:
    enum IStreamSeekMode { kIBSeekSet = 0, kIBSeekCur, kIBSeekEnd };
    virtual tresult read(void* buffer, int32 numBytes, int32* numBytesRead = nullptr) = 0;
    virtual tresult write(void* buffer, int32 numBytes, int32* numBytesWritten = nullptr) = 0;
    virtual tresult seek(int64 pos, int32 mode, int64* result = nullptr) = 0;
    virtual tresult tell(int64* pos) = 0;
};

enum MediaTypes { kAudio = 0, kEvent = 1 };
enum BusDirections { kInput = 0, kOutput = 1 };
enum BusTypes { kMain = 0, kAux = 1 };
enum IoModes { kSimple = 0, kAdvanced, kOfflineProcessing };

struct BusInfo {
    int32 mediaType;
    int32 direction;
    int32 channelCount;
    char16 name[128];
    int32 busType;
    uint32 flags;
};

struct RoutingInfo {
    int32 mediaType;
    int32 busIndex;
    int32 tag;
};

class IComponent : public IPluginBase {
public:
    virtual tresult getControllerClassId(TUID classId) = 0;
    virtual tresult setIoMode(int32 mode) = 0;
    virtual int32 getBusCount(int32 type, int32 dir) = 0;
    virtual tresult getBusInfo(int32 type, int32 dir, int32 index, BusInfo& bus) = 0;
    virtual tresult getRoutingInfo(RoutingInfo& inInfo, RoutingInfo& outInfo) = 0;
    virtual tresult activateBus(int32 type, int32 dir, int32 index, uint8 state) = 0;
    virtual tresult setActive(uint8 state) = 0;
    virtual tresult setState(IBStream* state) = 0;
    virtual tresult getState(IBStream* state) = 0;
};

enum SymbolicSampleSizes { kSample32 = 0, kSample64 = 1 };
enum ProcessModes { kRealtime = 0, kPrefetch = 1, kOffline = 2 };

struct ProcessSetup {
    int32 processMode;
    int32 symbolicSampleSize;
    int32 maxSamplesPerBlock;
    double sampleRate;
};

struct AudioBusBuffers {
    int32 numChannels;
    uint64 silenceFlags;
    union {
        float** channelBuffers32;
        double** channelBuffers64;
    };
};

struct ProcessData {
    int32 processMode;
    int32 symbolicSampleSize;
    int32 numSamples;
    int32 numInputs;
    int32 numOutputs;
    AudioBusBuffers* inputs;
    AudioBusBuffers* outputs;
    void* inputParameterChanges;
    void* outputParameterChanges;
    void* inputEvents;
    void* outputEvents;
    void* processContext;
};

class IAudioProcessor : public FUnknown {
public:
    virtual tresult setBusArrangements(uint64* inputs, int32 numIns, uint64* outputs, int32 numOuts) = 0;
    virtual tresult getBusArrangement(int32 dir, int32 index, uint64& arr) = 0;
    virtual tresult canProcessSampleSize(int32 symbolicSampleSize) = 0;
    virtual uint32 getLatencySamples() = 0;
    virtual tresult setupProcessing(ProcessSetup& setup) = 0;
    virtual tresult setProcessing(uint8 state) = 0;
    virtual tresult process(ProcessData& data) = 0;
    virtual uint32 getTailSamples() = 0;
};

struct ViewRect {
    int32 left = 0;
    int32 top = 0;
    int32 right = 0;
    int32 bottom = 0;
    int32 getWidth() const { return right - left; }
    int32 getHeight() const { return bottom - top; }
};

class IPlugFrame;

class IPlugView : public FUnknown {
public:
    virtual tresult isPlatformTypeSupported(FIDString type) = 0;
    virtual tresult attached(void* parent, FIDString type) = 0;
    virtual tresult removed() = 0;
    virtual tresult onWheel(float distance) = 0;
    virtual tresult onKeyDown(char16 key, int16 keyCode, int16 modifiers) = 0;
    virtual tresult onKeyUp(char16 key, int16 keyCode, int16 modifiers) = 0;
    virtual tresult getSize(ViewRect* size) = 0;
    virtual tresult onSize(ViewRect* newSize) = 0;
    virtual tresult onFocus(uint8 state) = 0;
    virtual tresult setFrame(IPlugFrame* frame) = 0;
    virtual tresult canResize() = 0;
    virtual tresult checkSizeConstraint(ViewRect* rect) = 0;
};

class IPlugFrame : public FUnknown {
public:
    virtual tresult resizeView(IPlugView* view, ViewRect* newSize) = 0;
};

class IEditController : public IPluginBase {
public:
    virtual tresult setComponentState(IBStream* state) = 0;
    virtual tresult setState(IBStream* state) = 0;
    virtual tresult getState(IBStream* state) = 0;
    virtual int32 getParameterCount() = 0;
    virtual tresult getParameterInfo(int32 paramIndex, void* info) = 0;
    virtual tresult getParamStringByValue(uint32 id, double valueNormalized, char16* string) = 0;
    virtual tresult getParamValueByString(uint32 id, char16* string, double& valueNormalized) = 0;
    virtual double normalizedParamToPlain(uint32 id, double valueNormalized) = 0;
    virtual double plainParamToNormalized(uint32 id, double plainValue) = 0;
    virtual double getParamNormalized(uint32 id) = 0;
    virtual tresult setParamNormalized(uint32 id, double value) = 0;
    virtual tresult setComponentHandler(void* handler) = 0;
    virtual IPlugView* createView(FIDString name) = 0;
};

class IConnectionPoint : public FUnknown {
public:
    virtual tresult connect(IConnectionPoint* other) = 0;
    virtual tresult disconnect(IConnectionPoint* other) = 0;
    virtual tresult notify(void* message) = 0;
};

class IHostApplication : public FUnknown {
public:
    virtual tresult getName(char16* name) = 0;
    virtual tresult createInstance(TUID cid, TUID _iid, void** obj) = 0;
};

// Concrete Host Implementations
class MemoryStream final : public IBStream {
public:
    MemoryStream() = default;
    explicit MemoryStream(const uint8_t* bytes, size_t len) : data_(bytes, bytes + len) {}

    tresult queryInterface(const TUID _iid, void** obj) override {
        if (uidEqual(_iid, kIBStreamIID) || uidEqual(_iid, kFUnknownIID)) {
            addRef();
            *obj = static_cast<IBStream*>(this);
            return kResultOk;
        }
        *obj = nullptr;
        return kNoInterface;
    }
    uint32 addRef() override { return ++refs_; }
    uint32 release() override {
        uint32 r = --refs_;
        if (r == 0) delete this;
        return r;
    }

    tresult read(void* buffer, int32 numBytes, int32* numBytesRead) override {
        if (!buffer || numBytes < 0) return -1;
        size_t avail = (pos_ < data_.size()) ? (data_.size() - pos_) : 0;
        size_t toRead = std::min<size_t>(avail, size_t(numBytes));
        if (toRead > 0) {
            std::memcpy(buffer, data_.data() + pos_, toRead);
            pos_ += toRead;
        }
        if (numBytesRead) *numBytesRead = int32(toRead);
        return kResultOk;
    }
    tresult write(void* buffer, int32 numBytes, int32* numBytesWritten) override {
        if (!buffer || numBytes < 0) return -1;
        size_t endPos = pos_ + size_t(numBytes);
        if (endPos > data_.size()) data_.resize(endPos);
        if (numBytes > 0) std::memcpy(data_.data() + pos_, buffer, size_t(numBytes));
        pos_ += size_t(numBytes);
        if (numBytesWritten) *numBytesWritten = numBytes;
        return kResultOk;
    }
    tresult seek(int64 pos, int32 mode, int64* result) override {
        int64 next = 0;
        if (mode == kIBSeekSet) next = pos;
        else if (mode == kIBSeekCur) next = int64(pos_) + pos;
        else if (mode == kIBSeekEnd) next = int64(data_.size()) + pos;
        pos_ = size_t(std::max<int64>(0, next));
        if (result) *result = int64(pos_);
        return kResultOk;
    }
    tresult tell(int64* pos) override {
        if (pos) *pos = int64(pos_);
        return kResultOk;
    }

    const std::vector<uint8_t>& bytes() const { return data_; }

private:
    std::atomic<uint32> refs_{1};
    std::vector<uint8_t> data_;
    size_t pos_ = 0;
};

class HostApplication final : public IHostApplication {
public:
    tresult queryInterface(const TUID _iid, void** obj) override {
        if (uidEqual(_iid, kIHostApplicationIID) || uidEqual(_iid, kFUnknownIID)) {
            addRef();
            *obj = static_cast<IHostApplication*>(this);
            return kResultOk;
        }
        *obj = nullptr;
        return kNoInterface;
    }
    uint32 addRef() override { return ++refs_; }
    uint32 release() override {
        uint32 r = --refs_;
        if (r == 0) delete this;
        return r;
    }
    tresult getName(char16* name) override {
        const char* app = "iPhone Studio";
        for (int i = 0; app[i] != 0; ++i) name[i] = uint16(app[i]);
        name[13] = 0;
        return kResultOk;
    }
    tresult createInstance(TUID, TUID, void** obj) override {
        if (obj) *obj = nullptr;
        return kNotImplemented;
    }
private:
    std::atomic<uint32> refs_{1};
};

class PlugFrame final : public IPlugFrame {
public:
    explicit PlugFrame(__weak NSView *view) : view_(view) {}
    tresult queryInterface(const TUID _iid, void** obj) override {
        if (uidEqual(_iid, kIPlugFrameIID) || uidEqual(_iid, kFUnknownIID)) {
            addRef();
            *obj = static_cast<IPlugFrame*>(this);
            return kResultOk;
        }
        *obj = nullptr;
        return kNoInterface;
    }
    uint32 addRef() override { return ++refs_; }
    uint32 release() override {
        uint32 r = --refs_;
        if (r == 0) delete this;
        return r;
    }
    tresult resizeView(IPlugView* view, ViewRect* newSize) override {
        if (!newSize) return -1;
        CGFloat w = std::max<CGFloat>(100.0, newSize->getWidth());
        CGFloat h = std::max<CGFloat>(80.0, newSize->getHeight());
        __weak NSView *weakV = view_;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSView *v = weakV;
            if (!v) return;
            [v setFrameSize:NSMakeSize(w, h)];
            if (v.window) {
                NSRect frame = v.window.frame;
                NSRect contentRect = [v.window contentRectForFrameRect:frame];
                CGFloat dy = h - contentRect.size.height;
                contentRect.size = NSMakeSize(w, h);
                contentRect.origin.y -= dy;
                NSRect nextWindowFrame = [v.window frameRectForContentRect:contentRect];
                [v.window setFrame:nextWindowFrame display:YES];
            }
        });
        if (view) view->onSize(newSize);
        return kResultOk;
    }
private:
    std::atomic<uint32> refs_{1};
    __weak NSView *view_;
};

static NSString* uidToHex(const TUID uid) {
    NSMutableString *hex = [NSMutableString stringWithCapacity:32];
    for (int i = 0; i < 16; ++i) {
        [hex appendFormat:@"%02X", (uint8_t)uid[i]];
    }
    return hex;
}

static bool hexToUid(NSString *hex, TUID outUid) {
    if (hex.length != 32) return false;
    const char *cstr = hex.UTF8String;
    for (int i = 0; i < 16; ++i) {
        unsigned int byteVal = 0;
        if (sscanf(cstr + i * 2, "%02x", &byteVal) != 1) return false;
        outUid[i] = int8_t(byteVal & 0xFF);
    }
    return true;
}

using BundleEntryFn = bool (*)(CFBundleRef);
using BundleExitFn = void (*)();
using GetPluginFactoryFn = IPluginFactory* (*)();

static CFBundleRef loadVST3Bundle(NSString *bundlePath, IPluginFactory **outFactory) {
    NSURL *url = [NSURL fileURLWithPath:bundlePath];
    CFBundleRef bundle = CFBundleCreate(kCFAllocatorDefault, (__bridge CFURLRef)url);
    if (!bundle) return nullptr;
    if (!CFBundleLoadExecutable(bundle)) {
        CFRelease(bundle);
        return nullptr;
    }
    auto entry = (BundleEntryFn)CFBundleGetFunctionPointerForName(bundle, CFSTR("bundleEntry"));
    if (entry) entry(bundle);
    auto getFactory = (GetPluginFactoryFn)CFBundleGetFunctionPointerForName(bundle, CFSTR("GetPluginFactory"));
    if (!getFactory) {
        CFRelease(bundle);
        return nullptr;
    }
    IPluginFactory *factory = getFactory();
    if (!factory) {
        CFRelease(bundle);
        return nullptr;
    }
    if (outFactory) *outFactory = factory;
    return bundle;
}

} // namespace vst3

@interface StudioVST3PluginDescriptor ()
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, copy, readwrite) NSString *vendor;
@property (nonatomic, copy, readwrite) NSString *category;
@property (nonatomic, copy, readwrite) NSString *bundlePath;
@property (nonatomic, copy, readwrite) NSString *classIDHex;
@end

@implementation StudioVST3PluginDescriptor
@end

@interface StudioVST3PluginInstance () {
    CFBundleRef _bundle;
    vst3::IPluginFactory *_factory;
    vst3::HostApplication *_hostApp;
    vst3::IComponent *_component;
    vst3::IAudioProcessor *_processor;
    vst3::IEditController *_controller;
    vst3::IPlugView *_plugView;
    vst3::PlugFrame *_plugFrame;
    BOOL _controllerIsSeparate;
    int32_t _maxBlockSize;
    std::vector<float> _scratchInL;
    std::vector<float> _scratchInR;
    std::vector<float> _scratchOutL;
    std::vector<float> _scratchOutR;
    std::mutex _processLock;
}
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, copy, readwrite) NSString *bundlePath;
@property (nonatomic, copy, readwrite) NSString *classIDHex;
@end

@implementation StudioVST3PluginInstance

- (nullable instancetype)initWithBundlePath:(NSString *)bundlePath
                                 classIDHex:(NSString *)classIDHex
                                 sampleRate:(double)sampleRate
                               maxBlockSize:(int32_t)maxBlockSize
                                      error:(NSError * _Nullable * _Nullable)error {
    self = [super init];
    if (!self) return nil;
    _bundlePath = [bundlePath copy];
    _classIDHex = [classIDHex copy];
    _maxBlockSize = std::max<int32_t>(512, maxBlockSize);

    vst3::TUID cid{};
    if (!vst3::hexToUid(classIDHex, cid)) {
        if (error) *error = [NSError errorWithDomain:@"StudioVST3Host" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Invalid VST3 class ID"}];
        return nil;
    }

    vst3::IPluginFactory *factory = nullptr;
    CFBundleRef bundle = vst3::loadVST3Bundle(bundlePath, &factory);
    if (!bundle || !factory) {
        if (error) *error = [NSError errorWithDomain:@"StudioVST3Host" code:2 userInfo:@{NSLocalizedDescriptionKey: @"Unable to load VST3 bundle"}];
        return nil;
    }
    _bundle = bundle;
    _factory = factory;
    _hostApp = new vst3::HostApplication();

    // Find name from class info
    _name = [[bundlePath lastPathComponent] stringByDeletingPathExtension];
    vst3::int32 count = _factory->countClasses();
    for (vst3::int32 i = 0; i < count; ++i) {
        vst3::PClassInfo ci{};
        if (_factory->getClassInfo(i, &ci) == vst3::kResultOk && vst3::uidEqual(ci.cid, cid)) {
            _name = [NSString stringWithUTF8String:ci.name] ?: _name;
            break;
        }
    }

    void *compPtr = nullptr;
    if (_factory->createInstance(reinterpret_cast<const char *>(cid), reinterpret_cast<const char *>(vst3::kIComponentIID), &compPtr) != vst3::kResultOk || !compPtr) {
        if (error) *error = [NSError errorWithDomain:@"StudioVST3Host" code:3 userInfo:@{NSLocalizedDescriptionKey: @"VST3 createInstance failed"}];
        [self shutdown];
        return nil;
    }
    _component = static_cast<vst3::IComponent *>(compPtr);
    if (_component->initialize(static_cast<vst3::IHostApplication *>(_hostApp)) != vst3::kResultOk) {
        if (error) *error = [NSError errorWithDomain:@"StudioVST3Host" code:4 userInfo:@{NSLocalizedDescriptionKey: @"VST3 initialize failed"}];
        [self shutdown];
        return nil;
    }

    void *procPtr = nullptr;
    if (_component->queryInterface(vst3::kIAudioProcessorIID, &procPtr) != vst3::kResultOk || !procPtr) {
        if (error) *error = [NSError errorWithDomain:@"StudioVST3Host" code:5 userInfo:@{NSLocalizedDescriptionKey: @"VST3 does not expose IAudioProcessor"}];
        [self shutdown];
        return nil;
    }
    _processor = static_cast<vst3::IAudioProcessor *>(procPtr);

    void *ctrlPtr = nullptr;
    if (_component->queryInterface(vst3::kIEditControllerIID, &ctrlPtr) == vst3::kResultOk && ctrlPtr) {
        _controller = static_cast<vst3::IEditController *>(ctrlPtr);
        _controllerIsSeparate = NO;
    } else {
        vst3::TUID ctrlCid{};
        if (_component->getControllerClassId(ctrlCid) == vst3::kResultOk) {
            if (_factory->createInstance(reinterpret_cast<const char *>(ctrlCid), reinterpret_cast<const char *>(vst3::kIEditControllerIID), &ctrlPtr) == vst3::kResultOk && ctrlPtr) {
                _controller = static_cast<vst3::IEditController *>(ctrlPtr);
                _controller->initialize(static_cast<vst3::IHostApplication *>(_hostApp));
                _controllerIsSeparate = YES;
                void *cpComp = nullptr, *cpCtrl = nullptr;
                if (_component->queryInterface(vst3::kIConnectionPointIID, &cpComp) == vst3::kResultOk &&
                    _controller->queryInterface(vst3::kIConnectionPointIID, &cpCtrl) == vst3::kResultOk &&
                    cpComp && cpCtrl) {
                    auto *c1 = static_cast<vst3::IConnectionPoint *>(cpComp);
                    auto *c2 = static_cast<vst3::IConnectionPoint *>(cpCtrl);
                    c1->connect(c2);
                    c2->connect(c1);
                    c1->release();
                    c2->release();
                } else {
                    if (cpComp) static_cast<vst3::IConnectionPoint *>(cpComp)->release();
                    if (cpCtrl) static_cast<vst3::IConnectionPoint *>(cpCtrl)->release();
                }
                auto *stateSync = new vst3::MemoryStream();
                if (_component->getState(stateSync) == vst3::kResultOk) {
                    stateSync->seek(0, vst3::IBStream::kIBSeekSet, nullptr);
                    _controller->setComponentState(stateSync);
                }
                stateSync->release();
            }
        }
    }

    uint64_t stereoArr = 0x3; // kSpeakerL | kSpeakerR
    _processor->setBusArrangements(&stereoArr, 1, &stereoArr, 1);
    _component->activateBus(vst3::kAudio, vst3::kInput, 0, 1);
    _component->activateBus(vst3::kAudio, vst3::kOutput, 0, 1);

    vst3::ProcessSetup setup{};
    setup.processMode = vst3::kRealtime;
    setup.symbolicSampleSize = vst3::kSample32;
    setup.maxSamplesPerBlock = _maxBlockSize;
    setup.sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    _processor->setupProcessing(setup);
    _component->setActive(1);
    _processor->setProcessing(1);

    _scratchInL.assign(size_t(_maxBlockSize), 0.0f);
    _scratchInR.assign(size_t(_maxBlockSize), 0.0f);
    _scratchOutL.assign(size_t(_maxBlockSize), 0.0f);
    _scratchOutR.assign(size_t(_maxBlockSize), 0.0f);
    return self;
}

- (void)dealloc {
    [self shutdown];
}

- (void)shutdown {
    [self detachEditorView];
    std::lock_guard<std::mutex> lk(_processLock);
    if (_processor) {
        _processor->setProcessing(0);
        _processor->release();
        _processor = nullptr;
    }
    if (_component) {
        _component->setActive(0);
    }
    if (_controller) {
        if (_controllerIsSeparate) _controller->terminate();
        _controller->release();
        _controller = nullptr;
    }
    if (_component) {
        _component->terminate();
        _component->release();
        _component = nullptr;
    }
    if (_hostApp) {
        _hostApp->release();
        _hostApp = nullptr;
    }
    if (_factory) {
        _factory->release();
        _factory = nullptr;
    }
    if (_bundle) {
        CFRelease(_bundle);
        _bundle = nullptr;
    }
}

- (void)processLeft:(float *)left right:(float *)right frameCount:(int32_t)frameCount {
    if (_bypassed || !left || !right || frameCount <= 0) return;
    std::lock_guard<std::mutex> lk(_processLock);
    if (!_processor) return;

    int32_t offset = 0;
    while (offset < frameCount) {
        int32_t n = std::min<int32_t>(frameCount - offset, _maxBlockSize);
        std::memcpy(_scratchInL.data(), left + offset, size_t(n) * sizeof(float));
        std::memcpy(_scratchInR.data(), right + offset, size_t(n) * sizeof(float));
        std::fill(_scratchOutL.begin(), _scratchOutL.begin() + n, 0.0f);
        std::fill(_scratchOutR.begin(), _scratchOutR.begin() + n, 0.0f);

        float *inPtrs[2] = { _scratchInL.data(), _scratchInR.data() };
        float *outPtrs[2] = { _scratchOutL.data(), _scratchOutR.data() };

        vst3::AudioBusBuffers inBus{2, 0, {inPtrs}};
        vst3::AudioBusBuffers outBus{2, 0, {outPtrs}};

        vst3::ProcessData data{};
        data.processMode = vst3::kRealtime;
        data.symbolicSampleSize = vst3::kSample32;
        data.numSamples = n;
        data.numInputs = 1;
        data.numOutputs = 1;
        data.inputs = &inBus;
        data.outputs = &outBus;

        if (_processor->process(data) == vst3::kResultOk) {
            std::memcpy(left + offset, _scratchOutL.data(), size_t(n) * sizeof(float));
            std::memcpy(right + offset, _scratchOutR.data(), size_t(n) * sizeof(float));
        }
        offset += n;
    }
}

- (nullable NSData *)saveStateData {
    std::lock_guard<std::mutex> lk(_processLock);
    if (!_component) return nil;
    auto *stream = new vst3::MemoryStream();
    vst3::tresult res = _component->getState(stream);
    NSData *out = nil;
    if (res == vst3::kResultOk && !stream->bytes().empty()) {
        out = [NSData dataWithBytes:stream->bytes().data() length:stream->bytes().size()];
    }
    stream->release();
    return out;
}

- (BOOL)restoreStateData:(NSData *)stateData {
    if (!stateData || stateData.length == 0) return NO;
    std::lock_guard<std::mutex> lk(_processLock);
    if (!_component) return NO;
    auto *stream = new vst3::MemoryStream(static_cast<const uint8_t *>(stateData.bytes), stateData.length);
    vst3::tresult res = _component->setState(stream);
    if (_controller) {
        stream->seek(0, vst3::IBStream::kIBSeekSet, nullptr);
        _controller->setComponentState(stream);
    }
    stream->release();
    return res == vst3::kResultOk;
}

- (nullable NSView *)createEditorViewWithPreferredSize:(NSSize *)outSize {
    if (!_controller) return nil;
    [self detachEditorView];

    vst3::IPlugView *view = _controller->createView("editor");
    if (!view) return nil;
    if (view->isPlatformTypeSupported("NSView") != vst3::kResultOk) {
        view->release();
        return nil;
    }

    vst3::ViewRect vr{};
    view->getSize(&vr);
    CGFloat w = std::max<CGFloat>(300.0, vr.getWidth());
    CGFloat h = std::max<CGFloat>(200.0, vr.getHeight());
    if (outSize) *outSize = NSMakeSize(w, h);

    NSView *hostView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
    _plugFrame = new vst3::PlugFrame(hostView);
    view->setFrame(_plugFrame);
    if (view->attached((__bridge void *)hostView, "NSView") != vst3::kResultOk) {
        view->setFrame(nullptr);
        view->release();
        _plugFrame->release();
        _plugFrame = nullptr;
        return nil;
    }
    _plugView = view;
    return hostView;
}

- (void)detachEditorView {
    if (_plugView) {
        _plugView->removed();
        _plugView->setFrame(nullptr);
        _plugView->release();
        _plugView = nullptr;
    }
    if (_plugFrame) {
        _plugFrame->release();
        _plugFrame = nullptr;
    }
}

@end

@implementation StudioVST3Host

+ (NSArray<StudioVST3PluginDescriptor *> *)discoverInstalledVST3Plugins {
    NSMutableArray<StudioVST3PluginDescriptor *> *results = [NSMutableArray array];
    NSArray<NSString *> *roots = @[
        @"/Library/Audio/Plug-Ins/VST3",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Audio/Plug-Ins/VST3"]
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    for (NSString *root in roots) {
        NSDirectoryEnumerator *en = [fm enumeratorAtPath:root];
        NSString *relPath = nil;
        while ((relPath = [en nextObject]) != nil) {
            if (![[relPath lowercaseString] hasSuffix:@".vst3"]) continue;
            [en skipDescendants];
            NSString *fullPath = [root stringByAppendingPathComponent:relPath];
            vst3::IPluginFactory *factory = nullptr;
            CFBundleRef bundle = vst3::loadVST3Bundle(fullPath, &factory);
            if (!bundle || !factory) continue;

            vst3::PFactoryInfo fi{};
            factory->getFactoryInfo(&fi);
            NSString *vendor = [NSString stringWithUTF8String:fi.vendor] ?: @"VST3";

            vst3::int32 count = factory->countClasses();
            for (vst3::int32 i = 0; i < count; ++i) {
                vst3::PClassInfo ci{};
                if (factory->getClassInfo(i, &ci) != vst3::kResultOk) continue;
                NSString *cat = [NSString stringWithUTF8String:ci.category] ?: @"";
                if (![cat isEqualToString:@"Audio Module Class"]) continue;

                NSString *cidHex = vst3::uidToHex(ci.cid);
                NSString *dedupKey = [NSString stringWithFormat:@"%@|%@", fullPath, cidHex];
                if ([seen containsObject:dedupKey]) continue;
                [seen addObject:dedupKey];

                StudioVST3PluginDescriptor *desc = [[StudioVST3PluginDescriptor alloc] init];
                desc.name = [NSString stringWithUTF8String:ci.name] ?: [[fullPath lastPathComponent] stringByDeletingPathExtension];
                desc.vendor = vendor;
                desc.category = cat;
                desc.bundlePath = fullPath;
                desc.classIDHex = cidHex;
                [results addObject:desc];
            }
            factory->release();
            CFRelease(bundle);
        }
    }

    [results sortUsingComparator:^NSComparisonResult(StudioVST3PluginDescriptor *a, StudioVST3PluginDescriptor *b) {
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
    return results;
}

@end

#else

@implementation StudioVST3PluginDescriptor
@end

@implementation StudioVST3PluginInstance
- (nullable instancetype)initWithBundlePath:(NSString *)bundlePath classIDHex:(NSString *)classIDHex sampleRate:(double)sampleRate maxBlockSize:(int32_t)maxBlockSize error:(NSError **)error { return nil; }
- (void)processLeft:(float *)left right:(float *)right frameCount:(int32_t)frameCount {}
- (nullable NSData *)saveStateData { return nil; }
- (BOOL)restoreStateData:(NSData *)stateData { return NO; }
- (void)shutdown {}
@end

@implementation StudioVST3Host
+ (NSArray<StudioVST3PluginDescriptor *> *)discoverInstalledVST3Plugins { return @[]; }
@end

#endif
