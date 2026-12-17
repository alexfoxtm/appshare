// Load the Audio Server plug-in and exercise its input path without installing it.
#include <CoreAudio/AudioServerPlugIn.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <initializer_list>

#define CHECK(expression) do { if (!(expression)) { std::fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #expression); return 1; } } while (0)

int main(int argc, char** argv)
{
    CHECK(argc == 2);
    void* library = dlopen(argv[1], RTLD_NOW);
    if (!library) std::fprintf(stderr, "%s\n", dlerror());
    CHECK(library);
    using Entry = void* (*)(CFAllocatorRef, CFUUIDRef);
    auto entry = reinterpret_cast<Entry>(dlsym(library, "AppShareMicrophoneEntryPoint"));
    CHECK(entry);
    auto driver = static_cast<AudioServerPlugInDriverRef>(entry(kCFAllocatorDefault, kAudioServerPlugInTypeUUID));
    CHECK(driver);
    const auto methods = *driver;
    void* iface = nullptr;
    CHECK(methods->QueryInterface(driver, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &iface) == noErr && iface);

    const auto address = [](AudioObjectPropertySelector selector,
        AudioObjectPropertyScope scope = kAudioObjectPropertyScopeGlobal) {
        return AudioObjectPropertyAddress{selector, scope, kAudioObjectPropertyElementMain};
    };
    const auto get = [&](AudioObjectID object, AudioObjectPropertyAddress property, auto& output) {
        UInt32 size = 0;
        return methods->GetPropertyData(driver, object, getpid(), &property, 0, nullptr, sizeof(output), &size, &output) == noErr
            && size == sizeof(output);
    };
    AudioObjectID device = 0;
    CHECK(get(kAudioObjectPlugInObject, address(kAudioPlugInPropertyDeviceList), device) && device);
    CFStringRef uid = nullptr;
    CHECK(get(device, address(kAudioDevicePropertyDeviceUID), uid));
    CHECK(CFEqual(uid, CFSTR("net.waypair.appshare.microphone")));
    CFRelease(uid);
    CFStringRef name = nullptr;
    CHECK(get(device, address(kAudioObjectPropertyName), name));
    CHECK(CFEqual(name, CFSTR("AppShare Microphone")));
    CFRelease(name);
    CFStringRef manufacturer = nullptr;
    CHECK(get(device, address(kAudioObjectPropertyManufacturer), manufacturer));
    CHECK(CFEqual(manufacturer, CFSTR("AppShare")));
    CFRelease(manufacturer);
    const auto canBeDefault = [&](AudioObjectPropertyScope scope) {
        UInt32 allowed = 7;
        return get(device, address(kAudioDevicePropertyDeviceCanBeDefaultDevice, scope), allowed) ? int(allowed) : -1;
    };
    // Never a default device at load, and never for system sounds.
    CHECK(canBeDefault(kAudioObjectPropertyScopeInput) == 0 && canBeDefault(kAudioObjectPropertyScopeOutput) == 0);
    UInt32 systemDefault = 1;
    CHECK(get(device, address(kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioObjectPropertyScopeInput), systemDefault) && !systemDefault);
    UInt32 outputSize = 1;
    const auto out = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput);
    CHECK(methods->GetPropertyDataSize(driver, device, 0, &out, 0, nullptr, &outputSize) == noErr && !outputSize);
    AudioObjectID stream = 0;
    CHECK(get(device, address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput), stream) && stream);
    AudioStreamBasicDescription format{};
    CHECK(get(stream, address(kAudioStreamPropertyVirtualFormat), format));
    CHECK(format.mSampleRate == 48000 && format.mChannelsPerFrame == 1 && format.mFormatFlags == kAudioFormatFlagsNativeFloatPacked);

    const auto feed = address('slmf');
    const auto currentStatus = [&] {
        CFNumberRef value = nullptr;
        int status = -1;
        if (get(device, feed, value) && value) {
            CFNumberGetValue(value, kCFNumberIntType, &status);
            CFRelease(value);
        }
        return status;
    };
    const auto write = [&](const UInt8* bytes, CFIndex count, pid_t writer = getpid()) {
        CFDataRef data = CFDataCreate(kCFAllocatorDefault, bytes, count);
        const OSStatus status = methods->SetPropertyData(driver, device, writer, &feed, 0, nullptr, sizeof(data), &data);
        CFRelease(data);
        return status;
    };
    const auto setPlist = [&](AudioObjectPropertySelector selector, CFPropertyListRef value, pid_t writer = getpid()) {
        const auto property = address(selector);
        return methods->SetPropertyData(driver, device, writer, &property, 0, nullptr, sizeof(value), &value);
    };
    const auto getPlist = [&](AudioObjectPropertySelector selector, pid_t reader = getpid()) -> CFPropertyListRef {
        const auto property = address(selector);
        CFPropertyListRef value = nullptr;
        UInt32 size = 0;
        if (methods->GetPropertyData(driver, device, reader, &property, 0, nullptr, sizeof(value), &size, &value) != noErr) return nullptr;
        return value;
    };
    const auto number = [](int value) { return CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &value); };
    const auto pids = [&](std::initializer_list<int> list) {
        auto array = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
        for (int pid : list) { auto n = number(pid); CFArrayAppendValue(array, n); CFRelease(n); }
        return array;
    };

    // The private properties answer only the host (here: this process). Another client sees nothing.
    for (auto selector : {AudioObjectPropertySelector('slmf'), AudioObjectPropertySelector('slmr'),
                          AudioObjectPropertySelector('slmd'), AudioObjectPropertySelector('slma')}) {
        CHECK(getPlist(selector, 0) == nullptr);
    }
    {
        auto on = number(1);
        CHECK(setPlist('slmd', on, 0) == kAudioHardwareIllegalOperationError);
        CHECK(canBeDefault(kAudioObjectPropertyScopeInput) == 0);
        auto all = pids({getpid()});
        CHECK(setPlist('slma', all, 0) == kAudioHardwareIllegalOperationError);
        CFRelease(all);
        // The host's temporary default-input route: input only, and off again on request.
        CHECK(setPlist('slmd', on) == noErr);
        CHECK(canBeDefault(kAudioObjectPropertyScopeInput) == 1 && canBeDefault(kAudioObjectPropertyScopeOutput) == 0);
        CFRelease(on);
        auto off = number(0);
        CHECK(setPlist('slmd', off) == noErr && canBeDefault(kAudioObjectPropertyScopeInput) == 0);
        CFRelease(off);
    }

    // Two concurrent HAL clients: the shared app's reader and an unrelated one.
    const pid_t granted = getpid();
    const pid_t other = 99999;
    AudioServerPlugInClientInfo first{1, granted, true, CFSTR("net.waypair.test.granted")};
    AudioServerPlugInClientInfo second{2, other, true, CFSTR("net.waypair.test.other")};
    CHECK(methods->AddDeviceClient(driver, device, &first) == noErr);
    CHECK(methods->AddDeviceClient(driver, device, &second) == noErr);

    // The stages the HAL asks about, for every client: ReadInput and ProcessInput in place, nothing else (the
    // stream's native format is the canonical one, so no ConvertInput; no output stages on an input-only device).
    for (UInt32 client : {0u, 1u, 2u}) {
        for (UInt32 operation : {UInt32(kAudioServerPlugInIOOperationReadInput), UInt32(kAudioServerPlugInIOOperationConvertInput),
                                 UInt32(kAudioServerPlugInIOOperationProcessInput), UInt32(kAudioServerPlugInIOOperationProcessOutput),
                                 UInt32(kAudioServerPlugInIOOperationMixOutput), UInt32(kAudioServerPlugInIOOperationProcessMix),
                                 UInt32(kAudioServerPlugInIOOperationConvertMix), UInt32(kAudioServerPlugInIOOperationWriteMix)}) {
            Boolean willDo = 7, inPlace = 7;
            CHECK(methods->WillDoIOOperation(driver, device, client, operation, &willDo, &inPlace) == noErr);
            const bool expected = operation == kAudioServerPlugInIOOperationReadInput
                || operation == kAudioServerPlugInIOOperationProcessInput;
            CHECK(bool(willDo) == expected && bool(inPlace) == expected);
        }
    }

    CHECK(currentStatus() == 1);
    CHECK(methods->StartIO(driver, device, 1) == noErr && currentStatus() == 2);
    CHECK(methods->StartIO(driver, device, 2) == noErr && currentStatus() == 2);
    {
        auto readers = static_cast<CFArrayRef>(getPlist('slmr'));
        CHECK(readers && CFGetTypeID(readers) == CFArrayGetTypeID() && CFArrayGetCount(readers) == 2);
        bool sawGranted = false, sawOther = false;
        for (CFIndex i = 0; i < CFArrayGetCount(readers); ++i) {
            auto entry = static_cast<CFDictionaryRef>(CFArrayGetValueAtIndex(readers, i));
            int pid = 0;
            CFNumberGetValue(static_cast<CFNumberRef>(CFDictionaryGetValue(entry, CFSTR("pid"))), kCFNumberIntType, &pid);
            auto bundle = static_cast<CFStringRef>(CFDictionaryGetValue(entry, CFSTR("bundle")));
            if (pid == granted && CFEqual(bundle, CFSTR("net.waypair.test.granted"))) sawGranted = true;
            if (pid == other && CFEqual(bundle, CFSTR("net.waypair.test.other"))) sawOther = true;
        }
        CHECK(sawGranted && sawOther);
        CFRelease(readers);
    }

    mach_timebase_info_data_t info{};
    mach_timebase_info(&info);
    AudioServerPlugInIOCycleInfo cycle{};
    cycle.mInputTime.mFlags = kAudioTimeStampHostTimeValid;
    cycle.mInputTime.mHostTime = mach_absolute_time();
    const UInt64 start = std::llround(double(cycle.mInputTime.mHostTime) * double(info.numer) / double(info.denom) * 48000 / 1e9);
    const std::array<Float32, 3> signal{0.125f, -0.5f, 0.75f};
    std::array<UInt8, sizeof(start) + sizeof(signal)> payload{};
    std::memcpy(payload.data(), &start, sizeof(start));
    std::memcpy(payload.data() + sizeof(start), signal.data(), sizeof(signal));
    CHECK(write(payload.data(), payload.size()) == noErr);
    using Buffer = std::array<Float32, 3>;
    const Buffer silence{};
    const auto op = [&](UInt32 client, UInt32 operation, Buffer& buffer) {
        return methods->DoIOOperation(driver, device, stream, client, operation, buffer.size(), &cycle, buffer.data(), nullptr);
    };
    // The HAL's input pipeline (AudioServerPlugIn.h): ReadInput once for the whole device (client 0) into a
    // device-level buffer, which must never carry the feed, then a copy of it per reader, each processed in place by
    // ProcessInput under that reader's own client ID. `order` is the readers in the HAL's processing order.
    struct Cycle { bool ok = false; Buffer device{}; std::array<Buffer, 4> client{}; };
    const auto pipeline = [&](std::initializer_list<UInt32> order) {
        Cycle result;
        result.device.fill(9);
        if (op(0, kAudioServerPlugInIOOperationReadInput, result.device) != noErr) return result;
        for (UInt32 client : order) {
            auto& buffer = result.client[client];
            buffer = result.device;
            if (op(client, kAudioServerPlugInIOOperationProcessInput, buffer) != noErr) return result;
        }
        result.ok = true;
        return result;
    };
    // Every reader's own ReadInput (a HAL that reads per client) is silence too: only ProcessInput carries the feed.
    const auto rawPerClient = [&](UInt32 client) {
        Buffer buffer;
        buffer.fill(9);
        return op(client, kAudioServerPlugInIOOperationReadInput, buffer) == noErr && buffer == silence;
    };
    CHECK(write(payload.data(), payload.size(), 0) == kAudioHardwareIllegalOperationError);
    // Fail closed: nobody is allowed yet, so nobody hears the feed.
    {
        auto run = pipeline({1, 2});
        CHECK(run.ok && run.device == silence && run.client[1] == silence && run.client[2] == silence);
    }
    {
        auto list = pids({granted});
        CHECK(setPlist('slma', list) == noErr);
        CFRelease(list);
    }
    // Per client, not per device: the granted reader hears it while the denied concurrent client hears silence,
    // whether the HAL processes the denied reader before or after the granted one; the device-level read stays
    // silent; a client ID the device never started (3) or the device-wide 0 hears nothing.
    {
        auto before = pipeline({2, 1});
        CHECK(before.ok && before.device == silence && before.client[2] == silence && before.client[1] == signal);
        auto after = pipeline({1, 2, 3});
        CHECK(after.ok && after.device == silence && after.client[1] == signal && after.client[2] == silence
              && after.client[3] == silence);
        Buffer zero;
        zero.fill(9);
        CHECK(op(0, kAudioServerPlugInIOOperationProcessInput, zero) == noErr && zero == silence);
        for (UInt32 client : {0u, 1u, 2u, 3u}) CHECK(rawPerClient(client));
        // A HAL that reused one buffer for both readers: the denied reader's pass overwrites, never passes the feed on.
        Buffer shared = after.device;
        CHECK(op(1, kAudioServerPlugInIOOperationProcessInput, shared) == noErr && shared == signal);
        CHECK(op(2, kAudioServerPlugInIOOperationProcessInput, shared) == noErr && shared == silence);
        // No valid host time: silence.
        auto timed = cycle;
        cycle.mInputTime.mFlags = 0;
        auto untimed = pipeline({1});
        cycle = timed;
        CHECK(untimed.ok && untimed.client[1] == silence);
    }
    {
        // A malformed allow list clears it.
        auto bad = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
        CFArrayAppendValue(bad, CFSTR("x"));
        CHECK(setPlist('slma', bad) == noErr);
        CFRelease(bad);
        auto run = pipeline({1, 2});
        CHECK(run.ok && run.client[1] == silence && run.client[2] == silence);
        // Revoked means nothing left: allowed again, the reader hears no sample queued before the revocation.
        auto list = pids({granted});
        CHECK(setPlist('slma', list) == noErr);
        run = pipeline({1, 2});
        CHECK(run.ok && run.client[1] == silence && run.client[2] == silence);
        CHECK(write(payload.data(), payload.size()) == noErr);
        run = pipeline({2, 1});
        CHECK(run.ok && run.device == silence && run.client[1] == signal && run.client[2] == silence);
        // Revoked by an empty list: zero for every reader at once.
        auto none = pids({});
        CHECK(setPlist('slma', none) == noErr);
        CFRelease(none);
        run = pipeline({1, 2});
        CHECK(run.ok && run.device == silence && run.client[1] == silence && run.client[2] == silence);
        CHECK(setPlist('slma', list) == noErr);
        CFRelease(list);
        CHECK(write(payload.data(), payload.size()) == noErr);
        run = pipeline({1});
        CHECK(run.ok && run.client[1] == signal);
    }

    // Pass-through: while the phone's mic is off the same device forwards the Mac's previous input; while
    // it is on the same device carries the phone. The device is never removed, renamed or restarted, and
    // the handoff is a one-packet crossfade on the same sample clock.
    {
        constexpr UInt32 Span = 2880;     // six 10 ms packets, across both handoffs
        constexpr UInt32 Fade = 480;      // one 10 ms packet
        constexpr UInt32 PhoneStart = 960;
        constexpr UInt32 PhoneEnd = PhoneStart + 960;
        constexpr UInt32 Packet = 1024;
        const Float32 macLevel = 0.75f;
        const Float32 phoneLevel = 0.25f;
        const auto close = [](Float32 a, Float32 b) { return std::abs(a - b) < 1e-4f; };
        const double framesPerTick = double(info.numer) / double(info.denom) * 48000 / 1e9;
        const auto ticksFor = [&](UInt64 frame) { return UInt64(std::llround(double(frame) / framesPerTick)); };
        const auto writeAt = [&](AudioObjectPropertySelector selector, UInt64 at, UInt32 frames, Float32 level) {
            std::array<UInt8, sizeof(UInt64) + Packet * sizeof(Float32)> payload{};
            if (frames > Packet) return OSStatus(kAudioHardwareBadPropertySizeError);
            std::memcpy(payload.data(), &at, sizeof(at));
            for (UInt32 i = 0; i < frames; ++i) {
                std::memcpy(payload.data() + sizeof(at) + i * sizeof(Float32), &level, sizeof(level));
            }
            CFDataRef data = CFDataCreate(kCFAllocatorDefault, payload.data(), CFIndex(sizeof(at) + frames * sizeof(Float32)));
            const OSStatus status = setPlist(selector, data);
            CFRelease(data);
            return status;
        };
        const auto io = [&](UInt32 client, Float32* data, UInt32 frames) {
            return methods->DoIOOperation(driver, device, stream, client,
                kAudioServerPlugInIOOperationProcessInput, frames, &cycle, data, nullptr);
        };
        const auto ioAt = [&](UInt32 client, Float32* data, UInt32 frames, UInt64 frame) {
            AudioServerPlugInIOCycleInfo at = cycle;
            at.mInputTime.mHostTime = ticksFor(frame);
            return methods->DoIOOperation(driver, device, stream, client,
                kAudioServerPlugInIOOperationProcessInput, frames, &at, data, nullptr);
        };

        // A clean phone state: nothing queued, no envelope left from the tests above.
        CHECK(write(nullptr, 0) == noErr);
        CFStringRef uidBefore = nullptr;
        CHECK(get(device, address(kAudioDevicePropertyDeviceUID), uidBefore));
        const AudioObjectID streamBefore = stream;

        // A physical input other than this device turns the pass-through on.
        CHECK(setPlist('slmi', CFSTR("net.waypair.test.mac-input")) == noErr);
        for (UInt32 done = 0; done < Span; done += Packet) {
            CHECK(writeAt('slmm', start + done, std::min(Packet, Span - done), macLevel) == noErr);
        }
        CHECK(writeAt('slmf', start + PhoneStart, PhoneEnd - PhoneStart, phoneLevel) == noErr);
        // The phone's turn ends here; the last packet rings through the fade.
        CHECK(write(nullptr, 0) == noErr);

        std::array<Float32, Span> heard{};
        CHECK(io(1, heard.data(), Span) == noErr);
        // Phone off: the Mac's input is what the device carries.
        for (UInt32 i : {0u, 500u, PhoneStart - 1}) CHECK(close(heard[i], macLevel));
        // Every sample is present through both handoffs: no hole, and never outside the two sources.
        for (UInt32 i = 0; i < Span; ++i) {
            CHECK(heard[i] >= phoneLevel - 1e-4f && heard[i] <= macLevel + 1e-4f);
        }
        // Phone on: one packet from the Mac's input to the phone, then the phone.
        CHECK(heard[PhoneStart] < macLevel && heard[PhoneStart] > phoneLevel);
        for (UInt32 i = PhoneStart; i + 1 < PhoneStart + Fade; ++i) CHECK(heard[i + 1] <= heard[i] + 1e-6f);
        for (UInt32 i : {PhoneStart + Fade, PhoneStart + 800, PhoneEnd - 1}) CHECK(close(heard[i], phoneLevel));
        // Phone off: one packet back to the Mac's input.
        CHECK(heard[PhoneEnd] < macLevel && heard[PhoneEnd] > phoneLevel);
        for (UInt32 i = PhoneEnd; i + 1 < PhoneEnd + Fade; ++i) CHECK(heard[i + 1] >= heard[i] - 1e-6f);
        for (UInt32 i : {PhoneEnd + Fade, Span - 1}) CHECK(close(heard[i], macLevel));

        // A reader that was not granted the phone hears the Mac's input while the phone is off,
        // and nothing while the phone carries it: the Mac's room sound never leaks into the call.
        std::array<Float32, Span> denied{};
        CHECK(io(2, denied.data(), Span) == noErr);
        CHECK(close(denied[0], macLevel) && close(denied[Span - 1], macLevel));
        for (UInt32 i = PhoneStart; i < PhoneEnd + Fade - 1; ++i) CHECK(denied[i] == 0.f);

        // The device kept its identity and its running clients across the switch.
        CFStringRef uidAfter = nullptr;
        CHECK(get(device, address(kAudioDevicePropertyDeviceUID), uidAfter));
        CHECK(CFEqual(uidBefore, uidAfter) && streamBefore == stream);
        CFRelease(uidBefore);
        CFRelease(uidAfter);
        auto readersNow = static_cast<CFArrayRef>(getPlist('slmr'));
        CHECK(readersNow && CFArrayGetCount(readersNow) == 2);
        CFRelease(readersNow);

        // This device's own UID is refused: the microphone can never feed itself.
        CHECK(setPlist('slmi', CFSTR("net.waypair.appshare.microphone")) == noErr);
        const UInt64 feedbackAt = start + Span + 512;
        CHECK(writeAt('slmm', feedbackAt, 256, macLevel) == noErr);
        std::array<Float32, 256> loop{};
        CHECK(ioAt(1, loop.data(), 256, feedbackAt) == noErr);
        for (Float32 sample : loop) CHECK(sample == 0.f);

        // Back to the ordinary device for the rest of the fixture.
        CHECK(setPlist('slmi', CFSTR("")) == noErr);
    }

    CHECK(write(nullptr, 0) == noErr);
    {
        auto run = pipeline({1, 2});
        CHECK(run.ok && run.device == silence && run.client[1] == silence && run.client[2] == silence);
    }
    CHECK(methods->StopIO(driver, device, 2) == noErr && currentStatus() == 2);
    {
        auto readers = static_cast<CFArrayRef>(getPlist('slmr'));
        CHECK(readers && CFArrayGetCount(readers) == 1);
        CFRelease(readers);
    }
    CHECK(methods->StopIO(driver, device, 1) == noErr && currentStatus() == 1);
    {
        auto readers = static_cast<CFArrayRef>(getPlist('slmr'));
        CHECK(readers && CFArrayGetCount(readers) == 0);
        CFRelease(readers);
    }
    CHECK(methods->RemoveDeviceClient(driver, device, &first) == noErr);
    CHECK(methods->RemoveDeviceClient(driver, device, &second) == noErr);
    std::puts("Verified input-only HAL device, host-only route and reader properties, in-place ReadInput/ProcessInput stages, a silent device-level read, per-client ProcessInput gating in either order, nothing left after revocation and flush to silence.");
}
