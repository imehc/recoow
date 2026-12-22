import SwiftUI
import UIKit

struct PhotoThumbnailView: View {
    let imageReference: ImageReference
    let systemImage: String
    var size: CGFloat = AppDesign.listIconSize

    @State private var loadedImage: UIImage?
    @State private var loadedReference: ImageReference?

    init(imageReference: ImageReference, systemImage: String, size: CGFloat = AppDesign.listIconSize) {
        self.imageReference = imageReference
        self.systemImage = systemImage
        self.size = size
    }

    init(imageData: Data?, systemImage: String, size: CGFloat = AppDesign.listIconSize) {
        self.imageReference = ImageReference(data: imageData, assetID: nil)
        self.systemImage = systemImage
        self.size = size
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
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(AppPalette.neutral)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppPalette.background)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: AppDesign.iconCornerRadius))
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
        let scale = UIScreen.main.scale
        return max(1, min(Int((size * scale * 2).rounded()), 1024))
    }

    private struct LoadKey: Equatable {
        let reference: ImageReference
        let pixelSize: Int
    }
}
