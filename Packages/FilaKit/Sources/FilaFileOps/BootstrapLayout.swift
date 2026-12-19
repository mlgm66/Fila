import Darwin

// MARK: - Bootstrap vocabulary

/// Which of the three jailbreak layouts we are running under, and how a path
/// has to be spelled for whoever is going to read it.
///
/// Mixing the two spellings up is the classic bootstrap-path bug, so each
/// direction is its own function and every call site names the one it means.
/// The rule, copied from iGhostVT (which took it from roothide's own NewTerm):
///
/// - The path handed to `posix_spawn` must be what the **kernel** wants, because
///   neither the kernel nor `filad` is linked against libvroot — `resolve`.
/// - Every path that goes *into the environment* must be in the bootstrap's own
///   vocabulary, because the programs that read it are vroot-linked under
///   roothide (unprefixed, the jbroot is their `/`) and prefix-compiled under
///   rootless (`/var/jb/...`) — `bootstrapPath` and `systemPath`.
package struct BootstrapLayout {
    enum Kind: Equatable {
        /// Rootful, or the Mac. Every mapping is the identity.
        case none
        /// A fixed prefix whose binaries speak real paths.
        case rootless(prefix: String)
        /// A randomly named jbroot whose binaries are vroot-linked, with the
        /// untouched iOS filesystem bridged back in at `/rootfs`.
        case roothide(jbroot: String)
    }

    /// Rootless bootstraps all agree on this, and their binaries carry it
    /// compiled in — so this literal, not whatever it resolves to, is what goes
    /// back into paths.
    static let rootlessPrefix = "/var/jb"

    let kind: Kind

    /// A layout stated outright. On a device every kind is derived from the
    /// daemon's own install root; the harness cannot make a `/var/jb` exist on
    /// the Mac, and the rootless remap is the whole of what needs testing.
    init(kind: Kind) {
        self.kind = kind
    }

    package init(installRoot: String) {
        var isBootstrap: Bool {
            // A jbroot has the daemon in it, at the layout `InstallRoot` peeled
            // off to get here. Without this check *any* non-empty prefix is
            // taken for a jbroot — including an app bundle, if the daemon is
            // ever shipped inside one again — and every path in the session
            // would be built against a directory that has no bootstrap in it.
            var info = stat()
            return stat(installRoot + "/usr/libexec", &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        }
        if installRoot.isEmpty {
            kind = .none
        } else if installRoot == Self.rootlessPrefix || (try? FilaPath.resolve(Self.rootlessPrefix)) == installRoot {
            // A rootless bootstrap may keep its files in a randomly named
            // directory with `/var/jb` symlinked at it, and `InstallRoot` is
            // canonical — so compare canonical against canonical and keep the
            // literal prefix, which is the one its binaries were built against.
            kind = .rootless(prefix: Self.rootlessPrefix)
        } else {
            kind = isBootstrap ? .roothide(jbroot: installRoot) : .none
        }
    }

    /// How the bootstrap's own programs spell one of *its* files.
    package func bootstrapPath(_ path: String) -> String {
        switch kind {
        case .none, .roothide: path
        case let .rootless(prefix): prefix + path
        }
    }

    /// How those same programs spell a file on the untouched iOS filesystem.
    func systemPath(_ path: String) -> String {
        switch kind {
        case .none, .rootless: path
        case .roothide: "/rootfs" + path
        }
    }

    /// A path in the bootstrap's vocabulary, as a syscall wants it.
    package func resolve(_ path: String) -> String {
        switch kind {
        case .none, .rootless: path
        case let .roothide(jbroot): path.hasPrefix("/") ? jbroot + path : path
        }
    }

    private static let navigationPrefix = "jbroot:"

    package func storedNavigationPath(_ path: String) -> String {
        guard let root = navigationRoot,
              let location = Self.navigationLocation(path, beside: root),
              location.root == Self.canonicalVarAlias(root)
        else { return path }
        return Self.navigationPrefix + location.suffix
    }

    package func restoredNavigationPath(_ path: String) -> String? {
        if path.hasPrefix(Self.navigationPrefix) {
            let suffix = String(path.dropFirst(Self.navigationPrefix.count))
            guard let root = navigationRoot, Self.isNavigationSuffix(suffix) else { return nil }
            return suffix == "/" ? root : resolve(suffix)
        }
        guard let root = navigationRoot,
              let location = Self.navigationLocation(path, beside: root)
        else { return path }
        if location.root != Self.canonicalVarAlias(root) {
            var info = stat()
            guard lstat(location.root, &info) != 0, errno == ENOENT else { return path }
        }
        return location.suffix == "/" ? root : resolve(location.suffix)
    }

    private var navigationRoot: String? {
        guard case let .roothide(root) = kind, Self.isRootHideName(FilaPath.name(of: root).utf8) else { return nil }
        return root
    }

    private static func navigationLocation(_ path: String, beside root: String) -> (root: String, suffix: String)? {
        let parent = FilaPath.directory(of: canonicalVarAlias(root)) + "/"
        let bytes = canonicalVarAlias(path).utf8
        guard bytes.starts(with: parent.utf8) else { return nil }
        let remainder = bytes.dropFirst(parent.utf8.count)
        let name = remainder.prefix { $0 != UInt8(ascii: "/") }
        guard isRootHideName(name) else { return nil }
        let tail = remainder.dropFirst(name.count)
        let suffix = tail.isEmpty ? "/" : String(decoding: tail, as: UTF8.self)
        guard isNavigationSuffix(suffix) else { return nil }
        return (parent + String(decoding: name, as: UTF8.self), suffix)
    }

    private static func isRootHideName(_ bytes: some Collection<UInt8>) -> Bool {
        let prefix = ".jbroot-".utf8
        return bytes.starts(with: prefix) && bytes.count == prefix.count + 16
            && bytes.dropFirst(prefix.count).allSatisfy { byte in
                (48 ... 57).contains(byte) || (65 ... 70).contains(byte) || (97 ... 102).contains(byte)
            }
    }

    private static func canonicalVarAlias(_ path: String) -> String {
        path.utf8.starts(with: "/var/".utf8) ? "/private" + path : path
    }

    private static func isNavigationSuffix(_ path: String) -> Bool {
        guard path.utf8.first == UInt8(ascii: "/"), !path.utf8.contains(0) else { return false }
        return !path.utf8.split(separator: UInt8(ascii: "/")).contains { component in
            component.elementsEqual(".".utf8) || component.elementsEqual("..".utf8)
        }
    }

    /// A kernel path passed as a program name to a bootstrap-linked shell.
    /// Bootstrap programs use their unprefixed name under roothide; programs
    /// outside that root are reached through its system-filesystem bridge.
    func programPath(_ path: String) -> String {
        guard case let .roothide(root) = kind else { return path }
        if path.hasPrefix(root + "/") {
            return String(path.dropFirst(root.count))
        }
        return systemPath(path)
    }

    func isExecutableFile(_ bootstrapPath: String) -> Bool {
        TerminalPlan.isExecutableFile(resolve(bootstrapPath))
    }
}
