import AppKit
import CryptoKit
import Foundation

/// Loads and caches profile photos for subscription emails.
/// Chain: disk cache → unavatar.io (Google/Gravatar/GitHub) → optional local headshot fallback.
@MainActor
final class AvatarCache: ObservableObject {
    static let shared = AvatarCache()

    @Published private(set) var images: [String: NSImage] = [:]

    private let cacheDir: URL = {
        let u = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".ai-spending/avatars", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    private var inFlight = Set<String>()

    /// Known local headshot used when Google will not expose a public Gmail photo.
    private var bundledHeadshot: URL? {
        let candidates = [
            URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Projects/live-spending-tracker/design/avatars/antonio-256.jpg"),
            URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Academia/W&M/aura-se-lab.github.io/assets/img/antonio.jpg"),
            cacheDir.appendingPathComponent("antonio-256.jpg"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func image(for email: String) -> NSImage? {
        let key = email.lowercased()
        if let img = images[key] { return img }
        // Kick off load
        Task { await ensureLoaded(email: key) }
        // Synchronous disk hit
        if let disk = loadFromDisk(email: key) {
            images[key] = disk
            return disk
        }
        return nil
    }

    func ensureLoaded(email: String) async {
        let key = email.lowercased()
        if images[key] != nil { return }
        if inFlight.contains(key) { return }
        inFlight.insert(key)
        defer { inFlight.remove(key) }

        if let disk = loadFromDisk(email: key) {
            images[key] = disk
            return
        }

        // Remote chain
        let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key
        var urls: [URL] = [
            URL(string: "https://unavatar.io/\(encoded)")!,
        ]
        if key.hasSuffix("@gmail.com") || key.hasSuffix("@googlemail.com") {
            urls.insert(URL(string: "https://unavatar.io/google/\(encoded)")!, at: 0)
        }
        let local = key.split(separator: "@").first.map(String.init) ?? ""
        if !local.isEmpty {
            urls.append(URL(string: "https://unavatar.io/github/\(local)")!)
            urls.append(URL(string: "https://github.com/\(local).png?size=128")!)
        }

        for url in urls {
            if let img = await fetchImage(url: url, minBytes: 2500) {
                saveToDisk(email: key, image: img)
                images[key] = img
                return
            }
        }

        // Personal Antonio emails → public headshot fallback
        if isOperatorPersonal(key), let head = bundledHeadshot,
           let img = NSImage(contentsOf: head) {
            saveToDisk(email: key, image: img)
            images[key] = img
        }
    }

    private func isOperatorPersonal(_ email: String) -> Bool {
        email.contains("amastro") || email.contains("antonio") || email.contains("mastropaolo")
            || email.contains("aura.se.lab")
    }

    private func cacheFile(email: String) -> URL {
        let digest = SHA256.hash(data: Data(email.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDir.appendingPathComponent("\(hex.prefix(16)).jpg")
    }

    private func loadFromDisk(email: String) -> NSImage? {
        let f = cacheFile(email: email)
        guard FileManager.default.fileExists(atPath: f.path) else { return nil }
        return NSImage(contentsOf: f)
    }

    private func saveToDisk(email: String, image: NSImage) {
        let f = cacheFile(email: email)
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { return }
        try? data.write(to: f, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
    }

    private func fetchImage(url: URL, minBytes: Int) async -> NSImage? {
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X) SpendTracker/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 8
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            guard data.count >= minBytes else { return nil }
            return NSImage(data: data)
        } catch {
            return nil
        }
    }
}

/// SwiftUI bridge for a circular/rounded account photo.
import SwiftUI

struct AccountAvatarView: View {
    let email: String
    var size: CGFloat = 44
    var colorIndex: Int = 0
    var monogram: String = "?"
    @ObservedObject private var cache = AvatarCache.shared

    private var palette: [Color] {
        [
            Color(red: 0.35, green: 0.50, blue: 0.85),
            Color(red: 0.25, green: 0.65, blue: 0.45),
            Color(red: 0.80, green: 0.58, blue: 0.22),
            Color(red: 0.55, green: 0.40, blue: 0.80),
        ]
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            palette[colorIndex % palette.count],
                            palette[colorIndex % palette.count].opacity(0.55),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            if let img = cache.image(for: email) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            } else {
                Text(monogram)
                    .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.95))
            }
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
        .task(id: email) {
            await cache.ensureLoaded(email: email)
        }
    }
}
