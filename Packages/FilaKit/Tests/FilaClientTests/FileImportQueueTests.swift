@testable import FilaClient
import Foundation
import Testing

@MainActor
@Suite("Open In")
struct FileImportQueueTests {
    @Test
    func `Background deliveries wait for the receiving window and resume exactly once`() async {
        let queue = FileImportQueue()
        let url = URL(fileURLWithPath: "/tmp/task.txt")
        var results: [URL] = []
        queue.enqueue([url]) { results += $0.map(\.url) }
        #expect(queue.task == nil)
        queue.isActive = true
        queue.isActive = false
        await queue.task?.value
        #expect(results.isEmpty)
        queue.enqueue([url]) { results += $0.map(\.url) }
        queue.isActive = true
        queue.isActive = true
        await queue.task?.value
        #expect(results == [url])
    }

    @Test
    func `Bursts collapse duplicate paths but retain different folders and serialize arrivals`() async {
        let queue = FileImportQueue()
        queue.isActive = true
        let a = URL(fileURLWithPath: "/tmp/a/one")
        let b = URL(fileURLWithPath: "/tmp/b/one")
        let c = URL(fileURLWithPath: "/tmp/b/two")
        var batches: [[URL]] = []
        func receive(_ batch: [FileImportQueue.Source]) async {
            batches.append(batch.map(\.url))
            if batches.count == 1 {
                queue.enqueue([b, c], receive: receive)
                await Task.yield()
                #expect(batches.count == 1)
            }
        }
        queue.enqueue([a, a, URL(string: "https://example.org")!], receive: receive)
        queue.enqueue([a, b], receive: receive)
        await queue.task?.value
        #expect(batches == [[a, b], [c]])
        #expect(queue.task == nil)
        queue.enqueue([a], receive: receive)
        await queue.task?.value
        #expect(batches.last == [a])
        #expect(batches.count == 3)
    }
}
