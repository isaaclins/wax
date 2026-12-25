import Combine
import XCTest

@testable import Spotiglass

@MainActor
final class CommandPaletteViewModelActionsTests: XCTestCase {
    func testApplyExternalQueryResetsCategoryAndRefreshes() async {
        let viewModel = CommandPaletteViewModel()
        viewModel.searchCategoryFilter = .tracks
        viewModel.applyExternalQuery("artist:foo")
        XCTAssertEqual(viewModel.query, "artist:foo")
        XCTAssertEqual(viewModel.searchCategoryFilter, .all)
    }

    func testQueryDidChangeFromTextFieldSkipsWhenLegacyPrefixNormalized() async {
        let viewModel = CommandPaletteViewModel()
        viewModel.show()
        viewModel.query = "@artist"
        viewModel.refresh()
        await viewModel.waitForSearchCompletion()
        // A second refresh would find the same query answered and not search again, but it redraws the panel.
        var panelRuns = 0
        let panel = viewModel.objectWillChange.sink { panelRuns += 1 }
        defer { panel.cancel() }
        viewModel.queryDidChangeFromTextField()
        await viewModel.waitForSearchCompletion()
        XCTAssertEqual(panelRuns, 0, "Suppress flag should skip duplicate refresh after @ normalization")
    }

    func testMoveSelectionClampsAndNoOpsOnEmpty() {
        let viewModel = CommandPaletteViewModel()
        viewModel.moveSelection(delta: 1)
        XCTAssertEqual(viewModel.selectedIndex, 0)

        let item = CommandPaletteItem(
            id: "a",
            title: "A",
            subtitle: nil,
            iconSystemName: "music.note",
            section: .tracks,
            keywords: [],
            action: {}
        )
        viewModel.testingReplaceSections([(.tracks, [item])])
        viewModel.selectedIndex = 0
        viewModel.moveSelection(delta: 5)
        XCTAssertEqual(viewModel.selectedIndex, 0)
        viewModel.moveSelection(delta: -1)
        XCTAssertEqual(viewModel.selectedIndex, 0)
    }

    func testExecuteSelectionHidesThePalette() async {
        let viewModel = CommandPaletteViewModel()
        viewModel.show()
        let closing = CommandPaletteItem(
            id: "close",
            title: "Close",
            subtitle: nil,
            iconSystemName: "gear",
            section: .commands,
            keywords: [],
            action: {}
        )
        viewModel.testingReplaceSections([(.commands, [closing])])
        viewModel.selectedIndex = 0
        await viewModel.executeSelection()
        XCTAssertFalse(viewModel.isPresented)
    }

    func testSetAvailableSearchCategoriesInvalidatesFilterAndRefreshes() async {
        let viewModel = CommandPaletteViewModel()
        var callCount = 0
        viewModel.searchProvider = { _, _ in
            callCount += 1
            return CommandPaletteSearchResults()
        }
        viewModel.show()
        viewModel.searchCategoryFilter = .tracks
        viewModel.query = "abc"
        viewModel.setAvailableSearchCategories([.artists, .myPlaylists], refreshIfFilterInvalidated: true)
        XCTAssertEqual(viewModel.searchCategoryFilter, .artists)
        await viewModel.waitForSearchCompletion()
        XCTAssertGreaterThanOrEqual(callCount, 1)
    }

    func testCommandScopeFiltersStaticItems() async {
        let viewModel = CommandPaletteViewModel()
        viewModel.staticItemsProvider = {
            [
                CommandPaletteItem(
                    id: "match", title: "Play Next", subtitle: nil, iconSystemName: "forward", section: .commands,
                    keywords: ["queue"], action: {}),
                CommandPaletteItem(
                    id: "other", title: "Settings", subtitle: nil, iconSystemName: "gear", section: .commands,
                    keywords: [], action: {}),
            ]
        }
        viewModel.show()
        viewModel.query = ">play"
        viewModel.refresh()
        await viewModel.waitForSearchCompletion()
        XCTAssertEqual(viewModel.sections.count, 1)
        XCTAssertEqual(viewModel.sections.first?.items.map(\.id), ["match"])
    }

    func testPerformSearchGenericErrorSetsErrorText() async {
        let viewModel = CommandPaletteViewModel()
        viewModel.searchProvider = { _, _ in
            struct Sample: Error {}
            throw Sample()
        }
        viewModel.show()
        viewModel.query = "abcd"
        viewModel.refresh()
        await viewModel.waitForSearchCompletion()
        XCTAssertNotNil(viewModel.error?.message)
        XCTAssertTrue(viewModel.sections.isEmpty)
    }
}
