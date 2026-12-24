import SnapshotTesting
import SwiftUI
import XCTest
@testable import InstaBlog

@MainActor
final class JournalPhotoSurfaceSnapshotTests: XCTestCase {
    func testPhotoPlaceholdersInLightMode() {
        checkPhotoPlaceholders(style: .light)
    }

    func testPhotoPlaceholdersInDarkMode() {
        checkPhotoPlaceholders(style: .dark)
    }

    private func checkPhotoPlaceholders(style: UIUserInterfaceStyle, testName: String = #function) {
        let palettePhoto = PhotoItemDisplay(
            date: Date(timeIntervalSince1970: 0),
            caption: "Harbour view",
            palette: .harbour
        )
        let unavailablePhoto = PhotoItemDisplay(
            date: Date(timeIntervalSince1970: 0),
            caption: "Unavailable",
            availability: .unavailable
        )
        let surface = HStack(spacing: 12) {
            JournalPhotoSurface(photo: palettePhoto, scaling: .fill)
            JournalPhotoSurface(photo: unavailablePhoto, scaling: .fit)
        }
        .padding()
        .frame(width: 360, height: 240)
        .background(Color(uiColor: .systemBackground))

        // The host's safe area affects SwiftUI positioning even with a fixed device layout.
        let host = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        let traits = UITraitCollection {
            $0.userInterfaceStyle = style
            $0.displayScale = 3
        }
        assertSnapshot(
            of: surface, as: .image(layout: .device(config: .iPhone13), traits: traits),
            named: "iPhone-on-\(host)", testName: testName
        )
        assertSnapshot(
            of: surface, as: .image(layout: .device(config: .iPadPro11), traits: traits),
            named: "iPad-on-\(host)", testName: testName
        )
    }
}
