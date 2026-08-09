import AppKit
import CryptoKit
import Foundation
import SwiftUI

/// Loads and caches **per-email** profile photos.
///
/// Priority:
/// 1. Chrome signed-in Google `picture_url` (real account photos from Preferences)
/// 2. Disk cache under `~/.ai-spending/avatars/`
/// 3. Direct fetch of that Google lh3 URL
/// 4. Never reuse a shared “organization headshot” across emails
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
    /// email(lower) → Google picture URL from Chrome Preferences
    private var chromePictureURLs: [String: String] = [:]
    private var chromeIndexLoaded = false

    func image(for email: String) -> NSImage? {
        let key = email.lowercased()
        if let img = images[key] { return img }
        Task { await ensureLoaded(email: key) }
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

        ensureChromeIndex()

        // Prefer fresh Google URL over stale disk (so we don't keep a wrong shared headshot)
        if let urlStr = chromePictureURLs[key],
           let url = URL(string: urlStr.replacingOccurrences(of: "=s96-c", with: "=s256-c-ns")
                .replacingOccurrences(of: "=s96-c-ns", with: "=s256-c-ns")) {
            if let img = await fetchImage(url: url, minBytes: 800) {
                saveToDisk(email: key, image: img)
                images[key] = img
                return
            }
            // try original size string
            if let url2 = URL(string: urlStr), let img = await fetchImage(url: url2, minBytes: 800) {
                saveToDisk(email: key, image: img)
                images[key] = img
                return
            }
        }

        if let disk = loadFromDisk(email: key) {
            images[key] = disk
            return
        }

        // Last resort: monogram only (do NOT assign one headshot to every email)
    }

    /// Force re-fetch all known emails (clears wrong caches).
    func invalidateAll() {
        images.removeAll()
        chromeIndexLoaded = false
        chromePictureURLs.removeAll()
        // Remove hashed jpg caches but keep debug dumps / antonio-256 if present
        if let files = try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil) {
            for f in files {
                let n = f.lastPathComponent
                // 16-char hex hashes we write
                if n.count == 20 && n.hasSuffix(".jpg") {
                    try? FileManager.default.removeItem(at: f)
                }
            }
        }
    }

    // MARK: - Chrome Preferences (real per-account Google photos)

    private func ensureChromeIndex() {
        guard !chromeIndexLoaded else { return }
        chromeIndexLoaded = true
        var map: [String: String] = [:]
        let chromeRoot = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/Google/Chrome")
        guard let profiles = try? FileManager.default.contentsOfDirectory(
            at: chromeRoot, includingPropertiesForKeys: nil
        ) else {
            chromePictureURLs = map
            return
        }
        for profileDir in profiles {
            let pref = profileDir.appendingPathComponent("Preferences")
            guard let data = try? Data(contentsOf: pref),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            // Chrome stores signed-in accounts under "account_info" as an array of dicts
            guard let accounts = json["account_info"] as? [[String: Any]] else { continue }
            for acc in accounts {
                guard let email = (acc["email"] as? String)?.lowercased(), email.contains("@") else { continue }
                let pic = (acc["last_downloaded_image_url_with_size"] as? String)
                    ?? (acc["picture_url"] as? String)
                if let pic, pic.hasPrefix("http") {
                    // Prefer higher-res URL when we see s96
                    let hi = pic
                        .replacingOccurrences(of: "=s96-c-ns", with: "=s256-c-ns")
                        .replacingOccurrences(of: "=s96-c", with: "=s256-c")
                    map[email] = hi
                }
            }
        }
        chromePictureURLs = map
    }

    /// Debug / tests
    func chromePictureURL(for email: String) -> String? {
        ensureChromeIndex()
        return chromePictureURLs[email.lowercased()]
    }

    // MARK: - Disk

    private func cacheFile(email: String) -> URL {
        let digest = SHA256.hash(data: Data(email.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDir.appendingPathComponent("\(hex.prefix(16)).jpg")
    }

    private func loadFromDisk(email: String) -> NSImage? {
        let f = cacheFile(email: email)
        guard FileManager.default.fileExists(atPath: f.path) else { return nil }
        // Also accept pre-seeded google_<email>.jpg from tooling
        return NSImage(contentsOf: f)
    }

    private func saveToDisk(email: String, image: NSImage) {
        let f = cacheFile(email: email)
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88])
        else { return }
        try? data.write(to: f, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
    }

    private func fetchImage(url: URL, minBytes: Int) async -> NSImage? {
        var req = URLRequest(url: url)
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        req.timeoutInterval = 10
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

// MARK: - SwiftUI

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
