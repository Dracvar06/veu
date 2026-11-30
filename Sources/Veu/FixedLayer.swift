import AppKit

/// Keeps a window still when you swipe between desktops or full-screen apps.
///
/// A normal window that shows on every desktop still slides away with the old desktop during
/// the swipe, so the fake notch drifts off while the real one stays put. Putting the window in a
/// private window-server space of its own, drawn above all desktops, keeps it fixed over the
/// notch (boringNotch does the same). These are private macOS calls; if they ever disappear,
/// the window just slides again.
enum FixedLayer {
    private typealias Connection = Int32
    private typealias SpaceID = Int

    @_silgen_name("_CGSDefaultConnection")
    private static func defaultConnection() -> Connection
    @_silgen_name("CGSSpaceCreate")
    private static func spaceCreate(_ cid: Connection, _ flags: Int, _ options: NSDictionary?) -> SpaceID
    @_silgen_name("CGSSpaceSetAbsoluteLevel")
    private static func spaceSetAbsoluteLevel(_ cid: Connection, _ space: SpaceID, _ level: Int)
    @_silgen_name("CGSShowSpaces")
    private static func showSpaces(_ cid: Connection, _ spaces: NSArray)
    @_silgen_name("CGSAddWindowsToSpaces")
    private static func addWindowsToSpaces(_ cid: Connection, _ windows: NSArray, _ spaces: NSArray)
    @_silgen_name("CGSCopySpacesForWindows")
    private static func copySpacesForWindows(_ cid: Connection, _ mask: Int, _ windows: NSArray) -> Unmanaged<NSArray>?

    private static let space: SpaceID = {
        let cid = defaultConnection()
        let id = spaceCreate(cid, 1, nil)
        spaceSetAbsoluteLevel(cid, id, Int(Int32.max))  // above every desktop
        showSpaces(cid, [id] as NSArray)
        return id
    }()

    private static var added: Set<Int> = []

    /// Moves `window` into the fixed layer (once it's on screen and has a window number).
    static func pin(_ window: NSWindow) {
        let number = window.windowNumber
        guard number > 0, !added.contains(number) else { return }
        addWindowsToSpaces(defaultConnection(), [number] as NSArray, [space] as NSArray)
        added.insert(number)
        Log.write("notch window pinned to fixed layer: \(isPinned(window))")
    }

    /// Whether the window really is in the fixed layer (for the log and the test).
    static func isPinned(_ window: NSWindow) -> Bool {
        // 0xF = every kind of space, including made-up ones like this layer.
        let spaces = copySpacesForWindows(defaultConnection(), 0xF, [window.windowNumber] as NSArray)?
            .takeRetainedValue() as? [Int] ?? []
        return spaces.contains(space)
    }
}
