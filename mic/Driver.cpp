// Adapted from Glass Microphone (Nathan Tarasiuk, MIT) and built on libASPL (MIT).
#include <aspl/Driver.hpp>
#include <CoreAudio/AudioServerPlugIn.h>
#include <Security/Security.h>
#include <mach/mach_time.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mutex>
#include <map>
#include <set>
#include <string>

namespace {
#ifdef APPSHARE_HOST_DEVELOPMENT_SIGNED
#include "HostSigningRequirement.hpp"

bool HasHardenedRuntime(SecCodeRef guest)
{
    CFDictionaryRef information = nullptr;
    if (SecCodeCopySigningInformation(guest, kSecCSDynamicInformation, &information) != errSecSuccess || !information) return false;
    const auto number = [information](CFStringRef key, SInt32& value) {
        const auto raw = CFDictionaryGetValue(information, key);
        return raw && CFGetTypeID(raw) == CFNumberGetTypeID()
            && CFNumberGetValue(static_cast<CFNumberRef>(raw), kCFNumberSInt32Type, &value);
    };
    SInt32 signature = 0;
    SInt32 status = 0;
    const bool hardened = number(kSecCodeInfoFlags, signature) && (signature & kSecCodeSignatureRuntime)
        && number(kSecCodeInfoStatus, status) && !(status & kSecCodeStatusDebugged);
    CFRelease(information);
    return hardened;
}
#endif

constexpr UInt32 SampleRate = 48000;
constexpr size_t RingFrames = 32768;
constexpr size_t MaxPacketFrames = 1024;
constexpr AudioObjectPropertySelector Feed = 'slmf';
// The processes reading the input now (pid, bundle ID), so the host can bind demand to the shared app.
constexpr AudioObjectPropertySelector Readers = 'slmr';
// Whether the input may be the Mac's default input. Off at load; only the host turns it on, for a share's
// temporary default-input route, so macOS never picks this device on its own (a USB mic unplugged, for example).
constexpr AudioObjectPropertySelector Routable = 'slmd';
// The reader pids that may hear the feed (host-only write). Every other client renders silence, even while an
// authorized one reads. Empty at load: nothing is heard until the host names a reader.
constexpr AudioObjectPropertySelector Allowed = 'slma';

bool IsFeedWriter(pid_t pid)
{
    if (pid <= 0) return false;
#ifdef APPSHARE_MIC_TEST_ONLY
    // A test calls the plug-in interface in-process. A real HAL client runs outside coreaudiod.
    return pid == getpid();
#else
    static const SecRequirementRef requirement = [] {
#ifdef APPSHARE_HOST_DEVELOPMENT_SIGNED
        auto text = CFStringCreateWithCString(kCFAllocatorDefault, HostSigningRequirement, kCFStringEncodingUTF8);
#else
        std::string expression;
        for (auto hash : {APPSHARE_HOST_HASH_ARM64, APPSHARE_HOST_HASH_INTEL}) {
            if (!*hash) continue;
            if (!expression.empty()) expression += " or ";
            expression += std::string("cdhash H\"") + hash + "\"";
        }
        auto text = CFStringCreateWithCString(kCFAllocatorDefault, expression.c_str(), kCFStringEncodingUTF8);
#endif
        SecRequirementRef result = nullptr;
        if (text) {
            SecRequirementCreateWithString(text, kSecCSDefaultFlags, &result);
            CFRelease(text);
        }
        return result;
    }();
    if (!requirement) return false;
    const auto number = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &pid);
    if (!number) return false;
    const void* keys[] = {kSecGuestAttributePid};
    const void* values[] = {number};
    const auto attributes = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFRelease(number);
    if (!attributes) return false;
    SecCodeRef guest = nullptr;
    const auto found = SecCodeCopyGuestWithAttributes(nullptr, attributes, kSecCSDefaultFlags, &guest);
    CFRelease(attributes);
    if (found != errSecSuccess || !guest) return false;
    bool valid = SecCodeCheckValidity(guest, kSecCSDefaultFlags, requirement) == errSecSuccess;
#ifdef APPSHARE_HOST_DEVELOPMENT_SIGNED
    valid = valid && HasHardenedRuntime(guest);
#endif
    CFRelease(guest);
    return valid;
#endif
}

class Microphone final : public aspl::Device
{
public:
    explicit Microphone(const std::shared_ptr<aspl::Context>& context)
        : aspl::Device(context, Parameters())
    {
        mach_timebase_info_data_t info{};
        mach_timebase_info(&info);
        framesPerTick_ = double(info.numer) / double(info.denom) * SampleRate / 1e9;
        RegisterCustomProperty(Feed, *this, &Microphone::Status, &Microphone::Write);
        RegisterCustomProperty(Readers, *this, &Microphone::ReaderList);
        RegisterCustomProperty(Routable, *this, &Microphone::RoutableValue, &Microphone::SetRoutable);
        RegisterCustomProperty(Allowed, *this, &Microphone::AllowedList, &Microphone::SetAllowed);
    }

    void Setup()
    {
        aspl::StreamParameters stream;
        stream.Direction = aspl::Direction::Input;
        stream.Format = {SampleRate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked,
            sizeof(Float32), 1, sizeof(Float32), 1, 32, 0};
        input_ = AddStreamAsync(stream);
    }

    OSStatus SetPropertyData(AudioObjectID object, pid_t client, const AudioObjectPropertyAddress* address,
        UInt32 qualifierLength, const void* qualifier, UInt32 length, const void* value) override
    {
        if (IsPrivate(address->mSelector) && !IsFeedWriter(client)) return kAudioHardwareIllegalOperationError;
        return aspl::Device::SetPropertyData(object, client, address, qualifierLength, qualifier, length, value);
    }

    OSStatus GetPropertyData(AudioObjectID object, pid_t client, const AudioObjectPropertyAddress* address,
        UInt32 qualifierLength, const void* qualifier, UInt32 length, UInt32* actualLength, void* value) const override
    {
        if (IsPrivate(address->mSelector) && !IsFeedWriter(client)) return kAudioHardwareIllegalOperationError;
        // Input only: never a default output, whatever the route says.
        if (address->mSelector == kAudioDevicePropertyDeviceCanBeDefaultDevice
            && address->mScope == kAudioObjectPropertyScopeOutput) {
            if (length < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
            *static_cast<UInt32*>(value) = 0;
            *actualLength = sizeof(UInt32);
            return noErr;
        }
        return aspl::Device::GetPropertyData(object, client, address, qualifierLength, qualifier, length, actualLength, value);
    }

protected:
    // The HAL's input stages (AudioServerPlugIn.h): ReadInput moves the device's ring into the main buffer, may run
    // once for the whole device (under any client ID, 0 included) and its result may be shared by every reader.
    // ProcessInput then runs per client on that client's buffer in the canonical format, which is this stream's
    // native format (mono Float32 packed), so no ConvertInput stage exists. The feed therefore never enters the
    // device-level buffer: ReadInput is always silence, and only ProcessInput for an allowed reader's own client
    // writes it, overwriting the whole buffer either way. If the HAL ever skipped ProcessInput, everyone would hear
    // silence (fail closed), never the feed.
    OSStatus WillDoIOOperationImpl(UInt32, UInt32 operation, Boolean* willDo, Boolean* inPlace) override
    {
        const bool input = operation == kAudioServerPlugInIOOperationReadInput
            || operation == kAudioServerPlugInIOOperationProcessInput;
        *willDo = input && input_;
        *inPlace = input && input_;
        return noErr;
    }

    OSStatus DoIOOperationImpl(AudioObjectID stream, UInt32 client, UInt32 operation, UInt32 frames,
        const AudioServerPlugInIOCycleInfo* cycle, void* out, void*) override
    {
        if (operation != kAudioServerPlugInIOOperationReadInput
            && operation != kAudioServerPlugInIOOperationProcessInput) return noErr;
        if (!input_ || stream != input_->GetID() || !out || frames > RingFrames) return kAudioHardwareIllegalOperationError;
        auto dest = static_cast<Float32*>(out);
        std::fill(dest, dest + frames, 0.f);
        if (operation == kAudioServerPlugInIOOperationProcessInput && cycle && Hears(client)) Fill(dest, frames, *cycle);
        return noErr;
    }

    OSStatus StartIOImpl(UInt32 client, UInt32 prior) override
    {
        const auto result = aspl::Device::StartIOImpl(client, prior);
        if (result == noErr) {
            const auto info = GetClientByID(client);
            std::lock_guard lock(readersMutex_);
            auto& reader = readers_[client];
            reader.count += 1;
            if (info) { reader.pid = info->GetProcessID(); reader.bundle = info->GetBundleID(); }
        }
        if (result == noErr && prior == 0) {
            reading_ = true;
            NotifyPropertyChanged(Feed);
        }
        return result;
    }

    OSStatus StopIOImpl(UInt32 client, UInt32 remaining) override
    {
        const auto result = aspl::Device::StopIOImpl(client, remaining);
        if (result == noErr) {
            std::lock_guard lock(readersMutex_);
            const auto found = readers_.find(client);
            if (found != readers_.end() && --found->second.count <= 0) readers_.erase(found);
        }
        if (remaining == 0) {
            {
                std::lock_guard lock(readersMutex_);
                readers_.clear();
            }
            reading_ = false;
            Clear();
            NotifyPropertyChanged(Feed);
        }
        return result;
    }

private:
    // Real-time thread: a busy lock or a cycle time outside the ring leaves the silence in place.
    void Fill(Float32* dest, UInt32 frames, const AudioServerPlugInIOCycleInfo& cycle)
    {
        if (!(cycle.mInputTime.mFlags & kAudioTimeStampHostTimeValid)) return;
        const UInt64 start = ClockFrame(cycle.mInputTime.mHostTime);
        const UInt64 now = ClockFrame(mach_absolute_time());
        if (start + RingFrames <= now || start > now + RingFrames) return;
        std::unique_lock<std::mutex> lock(mutex_, std::try_to_lock);
        if (!lock) return;
        for (UInt32 i = 0; i < frames; ++i) {
            const UInt64 tag = start + i;
            const auto& slot = ring_[tag % RingFrames];
            if (slot.tag == tag && tag) dest[i] = slot.sample;
        }
    }

    struct Sample {
        UInt64 tag = 0;
        Float32 sample = 0;
    };

    struct Reader {
        int count = 0;
        pid_t pid = 0;
        std::string bundle;
    };

    static bool IsPrivate(AudioObjectPropertySelector selector)
    {
        return selector == Feed || selector == Readers || selector == Routable || selector == Allowed;
    }

    // [{"pid": Int, "bundle": String}] for each client with IO running. Only the host reads it.
    CFPropertyListRef ReaderList() const
    {
        std::lock_guard lock(readersMutex_);
        auto list = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
        for (const auto& [id, reader] : readers_) {
            int pid = reader.pid;
            auto number = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &pid);
            auto bundle = CFStringCreateWithCString(kCFAllocatorDefault, reader.bundle.c_str(), kCFStringEncodingUTF8);
            if (!bundle) bundle = CFSTR("");
            const void* keys[] = {CFSTR("pid"), CFSTR("bundle")};
            const void* values[] = {number, bundle};
            auto entry = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 2,
                &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            CFRelease(number);
            CFRelease(bundle);
            if (entry) { CFArrayAppendValue(list, entry); CFRelease(entry); }
        }
        return list;
    }

    // Real-time thread: never blocks; an unknown client, a busy lock or no grant all mean silence.
    bool Hears(UInt32 client) const
    {
        std::unique_lock<std::mutex> lock(readersMutex_, std::try_to_lock);
        if (!lock || client == 0) return false;
        const auto found = readers_.find(client);
        return found != readers_.end() && found->second.pid > 0 && allowed_.count(found->second.pid);
    }

    CFPropertyListRef AllowedList() const
    {
        std::lock_guard lock(readersMutex_);
        auto list = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
        for (pid_t pid : allowed_) {
            int value = pid;
            auto number = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &value);
            CFArrayAppendValue(list, number);
            CFRelease(number);
        }
        return list;
    }

    // [Int] pids; anything malformed clears the list (fail closed).
    void SetAllowed(CFPropertyListRef value)
    {
        std::set<pid_t> next;
        if (value && CFGetTypeID(value) == CFArrayGetTypeID()) {
            const auto list = static_cast<CFArrayRef>(value);
            const auto count = std::min<CFIndex>(CFArrayGetCount(list), 64);
            for (CFIndex i = 0; i < count; ++i) {
                const auto item = CFArrayGetValueAtIndex(list, i);
                int pid = 0;
                if (!item || CFGetTypeID(item) != CFNumberGetTypeID()
                    || !CFNumberGetValue(static_cast<CFNumberRef>(item), kCFNumberIntType, &pid) || pid <= 0) {
                    next.clear();
                    break;
                }
                next.insert(pid);
            }
        }
        bool revoked = false;
        {
            std::lock_guard lock(readersMutex_);
            revoked = !std::includes(next.begin(), next.end(), allowed_.begin(), allowed_.end());
            allowed_ = std::move(next);
        }
        // A reader taken off the list never hears a sample queued while it was on it, even if allowed again.
        if (revoked) Clear();
    }

    CFPropertyListRef RoutableValue() const
    {
        int value = GetCanBeDefaultDevice() ? 1 : 0;
        return CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &value);
    }

    void SetRoutable(CFPropertyListRef value)
    {
        if (!value || CFGetTypeID(value) != CFNumberGetTypeID()) return;
        int on = 0;
        CFNumberGetValue(static_cast<CFNumberRef>(value), kCFNumberIntType, &on);
        SetCanBeDefaultDevice(on == 1);
        NotifyPropertyChanged(Routable);
    }

    static aspl::DeviceParameters Parameters()
    {
        aspl::DeviceParameters params;
        params.Name = "AppShare Microphone";
        params.Manufacturer = "AppShare";
        params.DeviceUID = "net.waypair.appshare.microphone";
        params.ModelUID = "net.waypair.appshare.microphone.model";
        params.SampleRate = SampleRate;
        params.ChannelCount = 1;
        params.CanBeDefault = false;
        params.CanBeDefaultForSystemSounds = false;
        return params;
    }

    UInt64 ClockFrame(UInt64 ticks) const
    {
        return static_cast<UInt64>(std::llround(double(ticks) * framesPerTick_));
    }

    CFPropertyListRef Status() const
    {
        int status = reading_ ? 2 : 1;
        return CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &status);
    }

    // UInt64 little-endian absolute host-clock frame, followed by mono Float32 samples.
    // An empty payload synchronously clears every in-flight sample.
    void Write(CFPropertyListRef value)
    {
        if (!value || CFGetTypeID(value) != CFDataGetTypeID()) return;
        const auto data = static_cast<CFDataRef>(value);
        const auto length = size_t(CFDataGetLength(data));
        if (length == 0) { Clear(); return; }
        if (!reading_ || length <= sizeof(UInt64) || length > sizeof(UInt64) + MaxPacketFrames * sizeof(Float32)
            || (length - sizeof(UInt64)) % sizeof(Float32)) return;
        UInt64 start;
        const UInt8* bytes = CFDataGetBytePtr(data);
        std::memcpy(&start, bytes, sizeof(start));
        const UInt64 now = ClockFrame(mach_absolute_time());
        const auto count = (length - sizeof(start)) / sizeof(Float32);
        if (start < now - std::min<UInt64>(now, RingFrames) || start > now + RingFrames - count) return;
        std::lock_guard lock(mutex_);
        if (!reading_) return;
        for (size_t i = 0; i < count; ++i) {
            Float32 sample;
            std::memcpy(&sample, bytes + sizeof(start) + i * sizeof(Float32), sizeof(sample));
            const UInt64 tag = start + i;
            ring_[tag % RingFrames] = {tag, std::isfinite(sample) ? std::clamp(sample, -1.f, 1.f) : 0};
        }
    }

    void Clear()
    {
        std::lock_guard lock(mutex_);
        ring_.fill({});
    }

    std::shared_ptr<aspl::Stream> input_;
    double framesPerTick_ = 0;
    std::atomic<bool> reading_ = false;
    std::mutex mutex_;
    std::array<Sample, RingFrames> ring_{};
    mutable std::mutex readersMutex_;
    std::map<UInt32, Reader> readers_;
    std::set<pid_t> allowed_;
};

std::shared_ptr<aspl::Driver> CreateDriver()
{
    auto context = std::make_shared<aspl::Context>(std::make_shared<aspl::Tracer>(aspl::Tracer::Mode::Noop));
    auto microphone = std::make_shared<Microphone>(context);
    microphone->Setup();
    auto plugin = std::make_shared<aspl::Plugin>(context);
    plugin->AddDevice(microphone);
    return std::make_shared<aspl::Driver>(context, plugin);
}
} // namespace

extern "C" void* AppShareMicrophoneEntryPoint(CFAllocatorRef, CFUUIDRef type)
{
    if (!CFEqual(type, kAudioServerPlugInTypeUUID)) return nullptr;
    static const auto driver = CreateDriver();
    return driver->GetReference();
}
