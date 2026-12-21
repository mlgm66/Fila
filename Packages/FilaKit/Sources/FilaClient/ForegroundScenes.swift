public struct ForegroundScenes {
    private var visible: Set<String> = []
    private var reported: Bool?

    public init() {}

    public var isForeground: Bool { !visible.isEmpty }

    public mutating func update(_ scene: String, foreground: Bool) -> Bool? {
        if foreground {
            visible.insert(scene)
        } else {
            visible.remove(scene)
        }
        guard reported != isForeground else { return nil }
        reported = isForeground
        return reported
    }
}
