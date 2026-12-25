import AppKit
import Sparkle
import XCTest

@testable import Spotiglass

/// #764: updating from 0.8.83 to 0.8.88 showed only 0.8.88's line. The notes below are what
/// those releases shipped, in the layout the release script now embeds
/// (scripts/update_notes_history.py; its tests build this same text from the real feeds).
final class SkippedVersionsReleaseNotesTests: XCTestCase {
    private let embedded = """
        0.8.88
        • Opening or closing the queue no longer makes the sidebar and page redraw.

        0.8.87
        • Volume keys now change the loudness with the equalizer on, even on USB DAC and HDMI outputs.

        0.8.86
        • You can remove the equalizer driver now, and your Mac's sound no longer gets stuck on a device that plays nothing.

        0.8.84
        • Hiding or showing the sidebar with ⌘S now responds almost instantly.

        0.8.83
        • Clicking a song in an album keeps the rest of the album queued.

        0.8.9
        • Wax remembers the window size.

        """

    private let sparkleText = NSAttributedString(
        string: "ignored",
        attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.textColor]
    )

    /// Leaves out 0.8.9 too: it is older than 0.8.83 even though "9" sorts after "83" as text.
    func testUpdatingFrom0_8_83ListsEveryVersionUpTo0_8_88NewestFirst() throws {
        let text = try XCTUnwrap(
            SkippedVersionsReleaseNotes.text(for: embedded, installedVersion: "0.8.83", replacing: sparkleText)
        )

        XCTAssertEqual(
            text.string,
            """
            0.8.88
            • Opening or closing the queue no longer makes the sidebar and page redraw.

            0.8.87
            • Volume keys now change the loudness with the equalizer on, even on USB DAC and HDMI outputs.

            0.8.86
            • You can remove the equalizer driver now, and your Mac's sound no longer gets stuck on a device that plays nothing.

            0.8.84
            • Hiding or showing the sidebar with ⌘S now responds almost instantly.

            """
        )
        let heading = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(heading.fontDescriptor.symbolicTraits.contains(.bold))
        let bodyStart = (text.string as NSString).range(of: "• Opening").location
        let body = try XCTUnwrap(text.attribute(.font, at: bodyStart, effectiveRange: nil) as? NSFont)
        XCTAssertFalse(body.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertEqual(body.pointSize, 13)
    }

    func testOneVersionBehindLooksAsBefore() throws {
        let text = try XCTUnwrap(
            SkippedVersionsReleaseNotes.text(for: embedded, installedVersion: "0.8.87", replacing: sparkleText)
        )
        XCTAssertEqual(text.string, "• Opening or closing the queue no longer makes the sidebar and page redraw.\n")
    }

    /// Releases before #764 embedded their own notes only: Sparkle's text stays.
    func testNotesWithoutVersionLinesKeepSparklesText() {
        XCTAssertNil(
            SkippedVersionsReleaseNotes.text(
                for: "• Opening or closing the queue no longer makes the sidebar and page redraw.\n",
                installedVersion: "0.8.83",
                replacing: sparkleText
            )
        )
        XCTAssertNil(
            SkippedVersionsReleaseNotes.text(
                for: "Small fixes behind the scenes.\n", installedVersion: "0.8.83", replacing: sparkleText)
        )
    }

    func testANoteThatMentionsAVersionIsNotAHeading() {
        let notes = "0.9.1\n• Playlists made in 0.9.0 open again.\n"
        XCTAssertEqual(
            SkippedVersionsReleaseNotes.sections(of: notes),
            [.init(version: "0.9.1", notes: "• Playlists made in 0.9.0 open again.")]
        )
    }

    /// The release script ends a cut list with a pointer inside the oldest section, so only
    /// someone older than every listed version sees it.
    func testThePointerToOlderNotesShowsOnlyBelowTheOldestListedVersion() {
        let notes = embedded + "\nNotes for older versions: https://github.com/isaaclins/wax/releases\n"
        let older = SkippedVersionsReleaseNotes.text(for: notes, installedVersion: "0.8.1", replacing: sparkleText)
        XCTAssertTrue(
            older?.string.hasSuffix(
                "0.8.9\n• Wax remembers the window size.\n\nNotes for older versions: https://github.com/isaaclins/wax/releases\n"
            ) == true)
        let recent = SkippedVersionsReleaseNotes.text(for: notes, installedVersion: "0.8.83", replacing: sparkleText)
        XCTAssertFalse(recent?.string.contains("Notes for older versions") ?? true)
    }

    /// Sparkle asks its delegate by selector: a Swift name that only nearly matches the
    /// requirement compiles and is never called.
    func testSparkleFindsTheDelegateMethod() {
        XCTAssertTrue(
            SkippedVersionsReleaseNotesDelegate().responds(
                to: #selector(
                    SPUStandardUserDriverDelegate.standardUserDriverWillShowReleaseNotesText(
                        _:forUpdate:withBundleDisplayVersion:bundleVersion:))
            )
        )
    }
}
