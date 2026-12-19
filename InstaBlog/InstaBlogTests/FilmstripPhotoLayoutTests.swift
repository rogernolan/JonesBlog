import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import InstaBlog

struct FilmstripPhotoLayoutTests {
    @MainActor
    @Test(arguments: [CGFloat(362), CGFloat(744), CGFloat(1_400)])
    func galleryHasItsFinalHeightOnFirstLayoutAndAfterResize(width: CGFloat) {
        let host = UIHostingController(
            rootView: PhotoFilmstripLayout(maximumHeight: 712, trailingPeekWidth: 50) {
                GeometryReader { _ in Color.clear }
            }
        )

        for proposedWidth in [width, width / 2, width] {
            let size = host.sizeThatFits(in: CGSize(width: proposedWidth, height: 10_000))
            #expect(abs(size.width - proposedWidth) < 0.001)
            // Hosting rounds the measured height to screen pixels.
            #expect(abs(size.height - min(712, (proposedWidth - 50) / (4 / 3))) <= 1)
            #expect(host.sizeThatFits(in: CGSize(width: proposedWidth, height: 10_000)) == size)
        }
    }

    @Test func usesPersistedPixelDimensionsWithoutReadingTheImageFile() {
        let photo = PhotoItemDisplay(
            date: .now,
            localImagePath: "/missing/image.jpg",
            pixelWidth: 4_000,
            pixelHeight: 3_000
        )

        #expect(abs(FilmstripPhotoLayout(photo: photo).sourceAspectRatio - (4.0 / 3.0)) < 0.0001)
    }

    @Test func preservesStandardAndIntermediateCameraAspectRatios() {
        #expect(
            FilmstripPhotoLayout(sourceAspectRatio: 3 / 4).clampedAspectRatio
                == FilmstripPhotoLayout.portraitAspectRatio
        )
        #expect(FilmstripPhotoLayout(sourceAspectRatio: 1).clampedAspectRatio == 1)
        #expect(
            FilmstripPhotoLayout(sourceAspectRatio: 4 / 3).clampedAspectRatio
                == FilmstripPhotoLayout.landscapeAspectRatio
        )
    }

    @Test func clampsPanoramasAndTallScreenshotsToCameraAspectRatios() {
        #expect(
            FilmstripPhotoLayout(sourceAspectRatio: 3).clampedAspectRatio
                == FilmstripPhotoLayout.landscapeAspectRatio
        )
        #expect(
            FilmstripPhotoLayout(sourceAspectRatio: 1 / 3).clampedAspectRatio
                == FilmstripPhotoLayout.portraitAspectRatio
        )
    }

    @Test func matchesExistingLandscapeHeightUntilItReachesTheMaximum() {
        #expect(
            FilmstripPhotoLayout.stripHeight(
                availableWidth: 362,
                maximumHeight: 260,
                trailingPeekWidth: 50
            ) == 234
        )
        #expect(
            FilmstripPhotoLayout.stripHeight(
                availableWidth: 600,
                maximumHeight: 260,
                trailingPeekWidth: 50
            ) == 260
        )
    }

    @Test func portraitLedGalleryIsLimitedByTheNextLandscapePhotoWidth() {
        let height = FilmstripPhotoLayout.stripHeight(
            availableWidth: 744,
            maximumHeight: 1_000,
            trailingPeekWidth: 50
        )
        #expect(abs(height - 520.5) < 0.001)
    }

    @Test func maximumPhotoHeightReservesVerticalInsets() {
        #expect(
            FilmstripPhotoLayout.maximumPhotoHeight(for: CGSize(width: 1_024, height: 744)) == 712
        )
    }
}
