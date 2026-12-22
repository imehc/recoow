import SwiftUI
import UIKit

struct PhotoSquareImageView: View {
    let imageReference: ImageReference
    let systemImage: String

    @State private var loadedImage: UIImage?
    @State private var loadedReference: ImageReference?

    init(imageReference: ImageReference, systemImage: String) {
        self.imageReference = imageReference
        self.systemImage = systemImage
    }

    init(imageData: Data?, systemImage: String) {
        self.imageReference = ImageReference(data: imageData, assetID: nil)
        self.systemImage = systemImage
    }

    var body: some View {
        let pixelSize = preferredPixelSize
        let resolvedImage = currentImage(pixelSize: pixelSize)

        Group {
            if let resolvedImage {
                Image(uiImage: resolvedImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: systemImage)
                    .font(.largeTitle)
                    .foregroundStyle(AppPalette.neutral)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppPalette.background)
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(1, contentMode: .fit)
        .clipShape(.rect(cornerRadius: AppDesign.cornerRadius))
        .accessibilityHidden(true)
        .task(id: LoadKey(reference: imageReference, pixelSize: pixelSize)) {
            if let cached = ThumbnailImageLoader.cachedImage(for: imageReference, preferredPixelSize: pixelSize) {
                loadedImage = cached
                loadedReference = imageReference
                return
            }
            let decoded = await ThumbnailImageLoader.loadImage(for: imageReference, preferredPixelSize: pixelSize)
            guard !Task.isCancelled else { return }
            loadedImage = decoded
            loadedReference = imageReference
        }
    }

    private func currentImage(pixelSize: Int) -> UIImage? {
        if loadedReference == imageReference, let loadedImage {
            return loadedImage
        }
        return ThumbnailImageLoader.cachedImage(for: imageReference, preferredPixelSize: pixelSize)
    }

    private var preferredPixelSize: Int {
        let bounds = UIScreen.main.bounds
        return max(1, min(Int((bounds.width * UIScreen.main.scale).rounded()), 1536))
    }

    private struct LoadKey: Equatable {
        let reference: ImageReference
        let pixelSize: Int
    }
}
