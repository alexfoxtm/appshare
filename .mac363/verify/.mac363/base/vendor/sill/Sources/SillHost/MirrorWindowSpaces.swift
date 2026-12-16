import AppKit
import ApplicationServices
import ObjectiveC

// Adapted from L-K-M/Rememoru 0.2.0 (Unlicense), revision
// 2d3ca08cb2164d20a42ebbef7d2d925ef207ca0b: SkyLight, BridgedOperations, AXWindow and WindowElements.
// Only direct moves between known user desktops. Never activate, create or reorder Spaces.
@MainActor
enum MirrorWindowSpaces {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Memberships = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias SpaceType = @convention(c) (Int32, UInt64) -> Int32
    private typealias WindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
    private typealias FromToken = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    private static let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let services = dlopen("/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices", RTLD_LAZY)
    private static func symbol<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as: T.Type) -> T? {
        guard let handle, let address = dlsym(handle, name) else { return nil }
        return unsafeBitCast(address, to: T.self)
    }
    private static let connection = symbol(sky, "SLSMainConnectionID", as: Connection.self)
    private static let memberships = symbol(sky, "SLSCopySpacesForWindows", as: Memberships.self)
    private static let spaceType = symbol(sky, "SLSSpaceGetType", as: SpaceType.self)
    private static let windowID = symbol(services, "_AXUIElementGetWindow", as: WindowID.self)
    private static let fromToken = symbol(services, "_AXUIElementCreateWithRemoteToken", as: FromToken.self)

    static func userSpace(_ id: UInt64) -> Bool {
        guard id > 0, let cid = connection?() else { return false }
        return spaceType?(cid, id) == 0
    }

    // The result for multiple windows is the union. Query exactly one and reject sticky windows.
    static func space(of id: UInt32) -> UInt64? {
        guard let cid = connection?(),
              let result = memberships?(cid, 7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber],
              result.count == 1, let space = result.first?.uint64Value, userSpace(space) else { return nil }
        return space
    }

    private static let initialize = NSSelectorFromString("initWithWindows:spaceID:")
    private static let perform = NSSelectorFromString("performWithWMBridgeDelegate")
    private static let operation: AnyClass? = {
        guard sky != nil, let cls = NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation"),
              let initMethod = class_getInstanceMethod(cls, initialize),
              let runMethod = class_getInstanceMethod(cls, perform),
              let initType = method_getTypeEncoding(initMethod), let runType = method_getTypeEncoding(runMethod),
              VirtualDisplay.TypeEncoding.normalized(String(cString: initType)) == "@@:@Q",
              VirtualDisplay.TypeEncoding.normalized(String(cString: runType)) == "v@:" else { return nil }
        return cls
    }()
    static var canMove: Bool { operation != nil }

    // +alloc and -init exchange a retained pointer without an intervening ARC release.
    // Submission is asynchronous. The caller must verify membership before declaring success.
    static func submit(_ id: UInt32, from source: UInt64, to target: UInt64, allowed: () -> Bool) -> Bool {
        typealias Alloc = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
        typealias Init = @convention(c) (UnsafeMutableRawPointer, Selector, NSArray, UInt64) -> UnsafeMutableRawPointer?
        typealias Run = @convention(c) (AnyObject, Selector) -> Void
        guard let cls = operation, source != target, userSpace(target),
              let allocMethod = class_getClassMethod(cls, NSSelectorFromString("alloc")),
              let initMethod = class_getInstanceMethod(cls, initialize),
              let runMethod = class_getInstanceMethod(cls, perform) else { return false }
        let allocate = unsafeBitCast(method_getImplementation(allocMethod), to: Alloc.self)
        let make = unsafeBitCast(method_getImplementation(initMethod), to: Init.self)
        let run = unsafeBitCast(method_getImplementation(runMethod), to: Run.self)
        guard let allocated = allocate(cls, NSSelectorFromString("alloc")),
              let raw = make(allocated, initialize, [NSNumber(value: id)] as NSArray, target) else { return false }
        let operation = Unmanaged<AnyObject>.fromOpaque(raw).takeRetainedValue()
        guard space(of: id) == source, allowed() else { return false }
        run(operation, perform)
        return true
    }

    static func matches(_ element: AXUIElement, id: UInt32, pid: pid_t) -> Bool {
        var owner: pid_t = 0
        var number: UInt32 = 0
        return AXUIElementGetPid(element, &owner) == .success && owner == pid
            && windowID?(element, &number) == .success && number == id
    }

    // kAXWindows often omits inactive desktops. Keep one bounded scan per owner, yielding
    // between slices. Descendants can report their window's number, so require AXWindow too.
    final class Index {
        private var elements: [UInt32: AXUIElement] = [:]
        private var scanned = Set<pid_t>()

        @MainActor
        func element(id: UInt32, pid: pid_t, hidden: Set<UInt32>, allowed: () -> Bool) async -> AXUIElement? {
            guard allowed(), let windowID else { return nil }
            if scanned.insert(pid).inserted {
                let access = ScopedAXAccess()
                guard let listed = access.read(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement]
                else { return nil }
                for element in listed {
                    var number: UInt32 = 0
                    guard access.prepare(element), windowID(element, &number) == .success, number > 0 else { continue }
                    elements[number] = element
                }
                var missing = hidden.subtracting(elements.keys)
                if !missing.isEmpty, let fromToken {
                    var token = Data(count: 20)
                    token.withUnsafeMutableBytes { raw in
                        raw.storeBytes(of: pid, toByteOffset: 0, as: Int32.self)
                        raw.storeBytes(of: Int32(0x636f_636f), toByteOffset: 8, as: Int32.self)
                    }
                    let deadline = ContinuousClock.now + .milliseconds(350)
                    var slice = ContinuousClock.now
                    for n in UInt64(0)..<0x7fff {
                        if missing.isEmpty || ContinuousClock.now >= deadline { break }
                        if ContinuousClock.now - slice >= .milliseconds(8) {
                            await Task.yield()
                            guard allowed() else { return nil }
                            slice = ContinuousClock.now
                        }
                        token.withUnsafeMutableBytes { $0.storeBytes(of: n, toByteOffset: 12, as: UInt64.self) }
                        var number: UInt32 = 0
                        guard let element = fromToken(token as CFData)?.takeRetainedValue(),
                              AXUIElementSetMessagingTimeout(element, 0.015) == .success,
                              windowID(element, &number) == .success, missing.contains(number),
                              ScopedAXAccess().read(element, kAXRoleAttribute) as? String == kAXWindowRole,
                              matches(element, id: number, pid: pid) else { continue }
                        missing.remove(number)
                        elements[number] = element
                    }
                }
            }
            guard allowed(), let element = elements[id], matches(element, id: id, pid: pid) else { return nil }
            return element
        }
    }
}
