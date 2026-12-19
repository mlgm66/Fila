#if canImport(XPC)
    import Foundation
    import XPC

    // MARK: - Failure

    public extension FilaFailure {
        func encode(into reply: xpc_object_t) {
            xpc_dictionary_set_int64(reply, FilaWireKey.code, code.rawValue)
            xpc_dictionary_set_int64(reply, FilaWireKey.errno, Int64(systemError))
            if let path {
                xpc_dictionary_set_string(reply, FilaWireKey.path, path)
            }
            if let reason {
                xpc_dictionary_set_string(reply, FilaWireKey.failureReason, reason.rawValue)
            }
            if !recoveryPaths.isEmpty {
                let paths = xpc_array_create(nil, 0)
                for path in recoveryPaths.prefix(2) {
                    xpc_array_set_string(paths, FilaXPC.arrayAppend, path)
                }
                xpc_dictionary_set_value(reply, FilaWireKey.recoveryPaths, paths)
            }
        }

        /// The failure a reply carries, or nil when it says `.success`.
        static func decode(_ reply: xpc_object_t) -> FilaFailure? {
            let outcome = decodeOutcome(reply)
            return outcome.code == .success ? nil : outcome
        }

        internal static func decodeOutcome(_ reply: xpc_object_t) -> FilaFailure {
            let code = FilaReplyCode(rawValue: xpc_dictionary_get_int64(reply, FilaWireKey.code)) ?? .operationFailed
            let paths: [String] = if let array = xpc_dictionary_get_array(reply, FilaWireKey.recoveryPaths) {
                (0 ..< min(2, xpc_array_get_count(array))).compactMap { index in
                    xpc_array_get_string(array, index).map { String(cString: $0) }
                }
            } else {
                []
            }
            return FilaFailure(
                code: code,
                systemError: Int32(truncatingIfNeeded: xpc_dictionary_get_int64(reply, FilaWireKey.errno)),
                path: xpc_dictionary_get_string(reply, FilaWireKey.path).map { String(cString: $0) },
                reason: xpc_dictionary_get_string(reply, FilaWireKey.failureReason)
                    .flatMap { FilaFailureReason(rawValue: String(cString: $0)) },
                recoveryPaths: paths,
            )
        }
    }
#endif
