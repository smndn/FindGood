#if os(macOS)
import Foundation
import ImageIO

/// Installed local software exporter for the Mac alpha. No download, shell, network input,
/// user script, or backend processing is involved. The app does not install it.
enum LocalVideoExport {
    static var executable: URL? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
}
#endif
