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
// The Mac's previous physical input, forwarded while the phone's mic is off. Same payload as Feed (host-only).
constexpr AudioObjectPropertySelector MacFeed = 'slmm';
// That physical input's device UID (host-only). A valid UID other than this device turns the pass-through on;
// this device's own UID is refused, so the microphone can never feed itself.
constexpr AudioObjectPropertySelector MacSource = 'slmi';
constexpr char DeviceUID[] = "net.waypair.appshare.microphone";
// The handoff between the Mac's input and the phone's voice: one 10 ms packet, so no gap is longer than that.
constexpr UInt64 FadeFrames = SampleRate / 100;
// A short underrun between two packets is held at the last sample; a longer one is a real gap and stays silent.
constexpr UInt64 MaxHoldFrames = SampleRate / 10;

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
        RegisterCustomProperty(MacFeed, *this, &Microphone::Status, &Microphone::WriteMac);
        RegisterCustomProperty(MacSource, *this, &Microphone::MacSourceValue, &Microphone::SetMacSource);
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
        if (operation == kAudioServerPlugInIOOperationProcessInput && cycle) Fill(dest, frames, *cycle, client);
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
            ClearAll();
            NotifyPropertyChanged(Feed);
        }
        return result;
    }

private:
    // Real-time thread: a busy lock or a cycle time outside the ring leaves the silence in place.
    void Fill(Float32* dest, UInt32 frames, const AudioServerPlugInIOCycleInfo& cycle, UInt32 client)
    {
        if (!(cycle.mInputTime.mFlags & kAudioTimeStampHostTimeValid)) return;
        const UInt64 start = ClockFrame(cycle.mInputTime.mHostTime);
        const UInt64 now = ClockFrame(mach_absolute_time());
        if (start + RingFrames <= now || start > now + RingFrames) return;
        bool reader = false;
        bool allowed = false;
        {
            std::unique_lock<std::mutex> readers(readersMutex_, std::try_to_lock);
            if (!readers || client == 0) return;
            const auto found = readers_.find(client);
            reader = found != readers_.end() && found->second.pid > 0;
            allowed = reader && allowed_.count(found->second.pid);
        }
        if (!reader) return;
        const bool passthrough = passthrough_.load(std::memory_order_acquire);
        std::unique_lock<std::mutex> lock(mutex_, std::try_to_lock);
        if (!lock) return;
        for (UInt32 i = 0; i < frames; ++i) {
            const UInt64 tag = start + i;
            if (!passthrough) {
                if (allowed) dest[i] = SampleAt(ring_, tag);
                continue;
            }
            const Float32 gain = Gain(tag);
            // While the phone carries the input only a granted reader hears anything; the Mac's input never
            // reaches a process that was not granted the phone.
            if (gain > 0 && !allowed) continue;
            const Float32 mac = SampleAt(macRing_, tag);
            const Float32 phone = SampleAt(ring_, tag);
            dest[i] = mac + (phone - mac) * gain;
        }
    }

    struct Sample {
        UInt64 tag = 0;
        Float32 sample = 0;
    };

    struct Ring {
        std::array<Sample, RingFrames> samples{};
        UInt64 lastTag = 0;
        Float32 lastSample = 0;
        bool haveLast = false;
    };

    static Float32 SampleAt(const Ring& ring, UInt64 tag)
    {
        const auto& slot = ring.samples[tag % RingFrames];
        return slot.tag == tag ? slot.sample : 0;
    }

    // 0 while the phone is off, 1 while it carries the input, and a one-packet ramp at each handoff.
    // Derived from the tags alone, so every concurrent reader computes the same envelope.
    Float32 Gain(UInt64 tag) const
    {
        const UInt64 on = phoneOnTag_.load(std::memory_order_acquire);
        if (!on) return 0;
        const UInt64 off = phoneOffTag_.load(std::memory_order_acquire);
        if (off > on && tag >= off) {
            const UInt64 age = tag - off;
            return age >= FadeFrames ? 0.f : 1.f - Float32(age + 1) / Float32(FadeFrames);
        }
        if (tag >= on) {
            const UInt64 age = tag - on;
            return age >= FadeFrames ? 1.f : Float32(age + 1) / Float32(FadeFrames);
        }
        return 0.f;
    }

    struct Reader {
        int count = 0;
        pid_t pid = 0;
        std::string bundle;
    };

    static bool IsPrivate(AudioObjectPropertySelector selector)
    {
        return selector == Feed || selector == Readers || selector == Routable || selector == Allowed
            || selector == MacFeed || selector == MacSource;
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
        // The Mac's own input is not the phone's voice, so only the phone ring is dropped.
        if (revoked) ClearPhone();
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
        params.DeviceUID = DeviceUID;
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

    // The phone's voice. UInt64 little-endian absolute host-clock frame, followed by mono Float32 samples.
    // An empty payload ends the phone's turn: the handoff keeps its last packet for the crossfade.
    void Write(CFPropertyListRef value) { WriteRing(ring_, value, true); }

    // The Mac's previous physical input, in the same shape. An empty payload clears it.
    void WriteMac(CFPropertyListRef value) { WriteRing(macRing_, value, false); }

    void WriteRing(Ring& ring, CFPropertyListRef value, bool phone)
    {
        if (!value || CFGetTypeID(value) != CFDataGetTypeID()) return;
        const auto data = static_cast<CFDataRef>(value);
        const auto length = size_t(CFDataGetLength(data));
        if (length == 0) {
            std::lock_guard lock(mutex_);
            if (phone && passthrough_.load(std::memory_order_acquire) && phoneLive_) {
                // Keep the last packet ringing through the fade instead of cutting to the Mac's input.
                phoneOffTag_.store(phoneEnd_, std::memory_order_release);
                phoneLive_ = false;
                Hold(ring, phoneEnd_, FadeFrames);
            } else {
                ring = {};
                if (phone) EndPhone();
            }
            return;
        }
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
        // A short underrun between packets holds the last sample; the join itself is never a hole.
        if (ring.haveLast && start > ring.lastTag + 1) {
            const UInt64 gap = std::min<UInt64>(start - (ring.lastTag + 1), MaxHoldFrames);
            for (UInt64 tag = ring.lastTag + 1; tag < ring.lastTag + 1 + gap; ++tag) {
                ring.samples[tag % RingFrames] = {tag, ring.lastSample};
            }
        }
        for (size_t i = 0; i < count; ++i) {
            Float32 sample;
            std::memcpy(&sample, bytes + sizeof(start) + i * sizeof(Float32), sizeof(sample));
            const UInt64 tag = start + i;
            ring.samples[tag % RingFrames] = {tag, std::isfinite(sample) ? std::clamp(sample, -1.f, 1.f) : 0};
        }
        if (!ring.haveLast || start + count - 1 >= ring.lastTag) {
            ring.lastTag = start + count - 1;
            Float32 last;
            std::memcpy(&last, bytes + length - sizeof(Float32), sizeof(last));
            ring.lastSample = std::isfinite(last) ? std::clamp(last, -1.f, 1.f) : 0;
            ring.haveLast = true;
        }
        if (phone) {
            if (!phoneLive_) {
                phoneOnTag_.store(start, std::memory_order_release);
                phoneLive_ = true;
            }
            phoneEnd_ = start + count;
        }
    }

    void Hold(Ring& ring, UInt64 from, UInt64 count)
    {
        if (!ring.haveLast) return;
        for (UInt64 tag = from; tag < from + count; ++tag) ring.samples[tag % RingFrames] = {tag, ring.lastSample};
        ring.lastTag = std::max(ring.lastTag, from + count - 1);
    }

    void EndPhone()
    {
        phoneLive_ = false;
        phoneOnTag_.store(0, std::memory_order_release);
        phoneOffTag_.store(0, std::memory_order_release);
        phoneEnd_ = 0;
    }

    // Drops the phone's voice, and its envelope with it. The Mac's input ring is untouched.
    void ClearPhone()
    {
        std::lock_guard lock(mutex_);
        ring_ = {};
        EndPhone();
    }

    void ClearAll()
    {
        std::lock_guard lock(mutex_);
        ring_ = {};
        macRing_ = {};
        EndPhone();
    }

    CFPropertyListRef MacSourceValue() const
    {
        std::lock_guard lock(sourceMutex_);
        return CFStringCreateWithCString(kCFAllocatorDefault, macSourceUID_.c_str(), kCFStringEncodingUTF8);
    }

    // A CFString device UID. Anything else, the empty string, or this device's own UID turns the
    // pass-through off (fail closed), so the microphone can never feed itself.
    void SetMacSource(CFPropertyListRef value)
    {
        std::string uid;
        std::array<char, 512> buffer{};
        if (value && CFGetTypeID(value) == CFStringGetTypeID()
            && CFStringGetCString(static_cast<CFStringRef>(value), buffer.data(), buffer.size(), kCFStringEncodingUTF8)) {
            uid = buffer.data();
        }
        const bool on = !uid.empty() && uid != DeviceUID;
        {
            std::lock_guard lock(sourceMutex_);
            macSourceUID_ = uid;
        }
        passthrough_.store(on, std::memory_order_release);
        {
            std::lock_guard lock(mutex_);
            if (!on) {
                macRing_ = {};
            } else if (phoneLive_) {
                // Turning it on mid-call fades in from the Mac's input instead of jumping.
                phoneOnTag_.store(ClockFrame(mach_absolute_time()), std::memory_order_release);
            }
        }
        NotifyPropertyChanged(MacSource);
    }

    std::shared_ptr<aspl::Stream> input_;
    double framesPerTick_ = 0;
    std::atomic<bool> reading_ = false;
    std::mutex mutex_;
    Ring ring_;
    Ring macRing_;
    std::atomic<UInt64> phoneOnTag_{0};
    std::atomic<UInt64> phoneOffTag_{0};
    bool phoneLive_ = false; // under mutex_
    UInt64 phoneEnd_ = 0;    // under mutex_
    std::atomic<bool> passthrough_{false};
    mutable std::mutex sourceMutex_;
    std::string macSourceUID_;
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
