import XCTest
import SwiftUI
import AppKit
// The app's PRODUCT_NAME is "Claude Watch", so its Swift module is Claude_Watch. Importing that
// name directly rather than renaming the module, since the module name is not worth changing on a
// shipping app that owns an irreplaceable store.
@testable import Claude_Watch

/// Guards the settings window against needing a scrollbar.
///
/// `Form` is backed by a scroll view, so the hosted view's `fittingSize` only ever reports the frame
/// it was asked for and says nothing about whether the content fits. The question that decides
/// whether the user has to scroll is whether the scroll view's document is taller than its visible
/// clip area, so that is what these tests compare.
@MainActor
final class SettingsLayoutTests: XCTestCase {

    /// Room the form must keep spare for the rows that appear only in some states: the login-item
    /// approval button (~28), a login-item error label (~32), the data-error section including its
    /// own padding (~60), and the backup status line (~16). The measurement below already includes
    /// whichever login-item advice this machine reports, so only the rest is counted here.
    private let worstCaseConditionalRows: CGFloat = 136

    private func findScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let found = findScrollView(in: subview) { return found }
        }
        return nil
    }

    /// Measures how tall the settings form's content is at the width the window ships with.
    ///
    /// The host window is made deliberately tall so the scroll view never clips: content height
    /// depends on the *width* (that is what wraps the captions), and clipping would hide exactly the
    /// overflow being measured. The measured height is then compared against the shipped window
    /// height, not against this oversized one.
    private func measureFormContentHeight() throws -> CGFloat {
        let harness = try IngestTestHarness()
        let view = SettingsView(pollingService: harness.polling)
            .modelContainer(harness.container)

        let window = NSWindow(
            contentRect: NSRect(
                x: 0, y: 0,
                width: AppConstants.settingsWindowWidth,
                height: AppConstants.settingsWindowMinHeight * 3
            ),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()

        let scroll = try XCTUnwrap(
            findScrollView(in: host),
            "expected Form to be backed by a scroll view; if that changed, this test needs rewriting"
        )
        let content = try XCTUnwrap(scroll.documentView?.frame.height)
        XCTAssertGreaterThan(content, 0, "could not measure the form's content height")
        return content
    }

    func testSettingsContentFitsInTheWindowItActuallyGets() throws {
        let content = try measureFormContentHeight()
        let available = AppConstants.settingsWindowMinHeight
        print("settings form — content \(content)pt, window \(available)pt")

        XCTAssertLessThanOrEqual(
            content, available,
            "the form needs \(content)pt but the window is \(available)pt, so it scrolls — raise "
                + "AppConstants.settingsWindowMinHeight or trim the copy"
        )
    }

    func testSettingsKeepsRoomForTheRowsThatOnlyAppearSometimes() throws {
        let content = try measureFormContentHeight()
        let spare = AppConstants.settingsWindowMinHeight - content

        XCTAssertGreaterThanOrEqual(
            spare, worstCaseConditionalRows,
            "only \(spare)pt spare, but the login-item approval button and the advice and error "
                + "labels can add about \(worstCaseConditionalRows)pt — on a machine showing those, "
                + "settings would scroll again"
        )
    }
}
