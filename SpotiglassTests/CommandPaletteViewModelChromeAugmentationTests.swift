import XCTest

@testable import Spotiglass

@MainActor
final class CommandPaletteViewModelChromeAugmentationTests: XCTestCase {
    func testKeepsPaletteOpenSkipsHide() async {
        let viewModel = CommandPaletteViewModel()
        viewModel.staticItemsProvider = {
            [
                CommandPaletteItem(
                    id: "stays-open",
                    title: "Stays Open",
                    subtitle: nil,
                    iconSystemName: "arrow.right",
                    section: .commands,
                    keywords: [],
                    keepsPaletteOpen: true
                ) {}
            ]
        }
        viewModel.show()
        viewModel.query = ">"
        viewModel.refresh()
        await viewModel.waitForSearchCompletion()

        XCTAssertEqual(viewModel.visibleItems.count, 1)
        await viewModel.executeSelection()
        XCTAssertTrue(viewModel.isPresented, "Items with keepsPaletteOpen should not dismiss the palette")
    }

    func testSetAvailableSearchCategoriesCoercesThisPlaylistWhenSegmentRemoved() {
        let viewModel = CommandPaletteViewModel()
        viewModel.setAvailableSearchCategories(
            CommandPaletteSearchCategory.footerOrder(includeThisPlaylist: true), refreshIfFilterInvalidated: false)
        viewModel.searchCategoryFilter = .thisPlaylist
        viewModel.setAvailableSearchCategories(
            CommandPaletteSearchCategory.footerOrder(includeThisPlaylist: false), refreshIfFilterInvalidated: false)
        XCTAssertEqual(viewModel.searchCategoryFilter, .all)
    }
}
