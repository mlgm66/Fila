#if canImport(XPC)
    import FilaClient
    @testable import FilaPrivileged
    @testable import FilaProtocol
    import Foundation
    import Testing
    import XPC

    /// What a dead link takes with it when it goes.
    ///
    /// When `filad` exits, every request still in flight on its connection is
    /// answered with an error, each in its own reply block, and a request from
    /// another thread may build the replacement link between two of them. The
    /// daemon cancels every job a peer started when that peer's connection
    /// ends, so a late reply from the old link that cancelled the new one
    /// would stop a paste the user had just started on it.
    ///
    /// There is no daemon on the Mac, and that is enough here: the Mach
    /// service is not registered, so a connection is built and every request
    /// on it fails the way one to a daemon that just exited does.
    @Suite("Daemon link resets")
    struct DaemonLinkResetTests {
        @Test
        func visibilityDoesNotOpenOrReplaceConnection() async throws {
            let service = DaemonFileService(streams: FileEventStreams())
            for foreground in [true, false, true] {
                await withCheckedContinuation { done in
                    service.setAppForeground(foreground) { done.resume() }
                }
            }
            try service.queue.sync {
                let link = try service.activeConnection()
                #expect(link.generation == 1)
                service.setAppForeground(false) {}
                #expect(try service.activeConnection().connection === link.connection)
                service.invalidate(generation: link.generation)
                let next = try service.activeConnection()
                #expect(next.generation == 2)
                #expect(next.connection !== link.connection)
            }
        }

        @Test
        func `A stale link's failure leaves its replacement alone`() throws {
            let service = DaemonFileService(streams: FileEventStreams())
            try service.queue.sync {
                let stale = try service.activeConnection()
                service.invalidate(generation: stale.generation)
                let replacement = try service.activeConnection()
                #expect(replacement.connection !== stale.connection)
                service.invalidate(generation: stale.generation)
                #expect(try service.activeConnection().connection === replacement.connection)
            }
        }

        @Test
        func lossIsReportedOncePerConnection() async throws {
            let streams = FileEventStreams()
            let service = DaemonFileService(streams: streams)
            let expected = try service.queue.sync {
                let first = try service.activeConnection()
                service.invalidate(generation: first.generation)
                service.invalidate(generation: first.generation)
                let second = try service.activeConnection()
                #expect(second.connection !== first.connection)
                service.invalidate(generation: first.generation)
                #expect(try service.activeConnection().connection === second.connection)
                service.invalidate(generation: second.generation)
                return [first.generation, second.generation]
            }
            streams.finish()
            var lost: [UInt64] = []
            for await case let .disconnected(generation) in streams.jobEvents { lost.append(generation) }
            #expect(lost == expected)
        }

        @Test
        func staleCancellationCannotUseNewConnection() async throws {
            let service = DaemonFileService(streams: FileEventStreams())
            let id = try service.queue.sync {
                let old = try service.activeConnection()
                service.invalidate(generation: old.generation)
                let replacement = try service.activeConnection()
                #expect(replacement.generation != old.generation)
                return LocalJobID(1, generation: old.generation)
            }
            try await service.cancelJob(id)
        }

        @Test
        func `A request that fails drops the link it was sent on`() async throws {
            let service = DaemonFileService(streams: FileEventStreams())
            let first = try service.activeConnection()
            await #expect(throws: FilaFailure.self) {
                _ = try await service.hello()
            }
            // Dead for good, so the next request has to build a new one.
            #expect(try service.activeConnection().connection !== first.connection)
        }
    }
#endif
