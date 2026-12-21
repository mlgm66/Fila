import FilaClient
import Testing

struct ForegroundScenesTests {
    @Test func onlyFirstAndLastWindowChangeVisibility() {
        var scenes = ForegroundScenes()
        #expect(scenes.update("A", foreground: true) == true)
        #expect(scenes.update("A", foreground: true) == nil)
        #expect(scenes.update("B", foreground: true) == nil)
        #expect(scenes.update("A", foreground: false) == nil)
        #expect(scenes.update("A", foreground: false) == nil)
        #expect(scenes.isForeground)
        #expect(scenes.update("B", foreground: false) == false)
        #expect(!scenes.isForeground)
        #expect(scenes.update("A", foreground: true) == true)
    }

    @Test func initialBackgroundIsReportedOnce() {
        var scenes = ForegroundScenes()
        #expect(scenes.update("A", foreground: false) == false)
        #expect(scenes.update("B", foreground: false) == nil)
    }
}
