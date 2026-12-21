import FilaBackendUI
import Testing

@Suite("列表密度与安全区")
struct FileListLayoutTests {
    @Test func standardRowsRetainExistingMetrics() {
        let layout = FileListLayout()
        #expect(!layout.compact)
        #expect(layout.iconSize == 30)
        #expect(layout.verticalPadding == 8)
        #expect(layout.itemSpacing == 12)
        #expect(layout.lineSpacing == 2)
        #expect(layout.badgeSize == 12)
    }

    @Test func compactRowsRetainReadableBadgesAndHitArea() {
        let layout = FileListLayout(compact: true)
        #expect(layout.iconSize == 22)
        #expect(layout.badgeSize == 10)
        #expect(layout.verticalPadding == 4)
        #expect(layout.lineSpacing == 1)
        #expect(layout.itemSpacing == 10)
        #expect(layout.minimumHeight >= 40)
        #expect(layout.minimumHeight < FileListLayout().minimumHeight)
    }

    @Test func marginsFollowTheAvailableColumn() {
        #expect(FileListLayout.margin(width: 0, regularWidth: false) == 16)
        #expect(FileListLayout.margin(width: 320, regularWidth: false) == 16)
        #expect(FileListLayout.margin(width: 413.5, regularWidth: false) == 16)
        #expect(FileListLayout.margin(width: 414, regularWidth: false) == 20)
        #expect(FileListLayout.margin(width: 390, regularWidth: true) == 20)
        #expect(FileListLayout.margin(width: 820, regularWidth: true) == 20)
    }

    @Test func accessoryOnlyReducesItsOwnSide() {
        for regular in [true, false] {
            for width in [320.0, 430.0, 768.0] {
                #expect(FileListLayout.margin(width: width, regularWidth: regular, besideAccessory: true) == 8)
                #expect(FileListLayout.margin(width: width, regularWidth: regular) >= 16)
            }
        }
    }
}
