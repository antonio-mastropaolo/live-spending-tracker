import AppKit
import CryptoKit
import Foundation
import SwiftUI

/// Loads and caches **per-email** profile photos.
///
/// Priority:
/// 1. Chrome signed-in Google `picture_url` (real account photos from Preferences)
/// 2. Hashed disk cache `~/.ai-spending/avatars/<sha16>.jpg`
/// 3. Seeded aliases: `google_<email>.jpg`, design/avatars, brand marks (Kimi/Grok)
/// 4. Direct fetch of that Google lh3 URL
/// 5. Never reuse a shared “organization headshot” across emails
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

    /// Bundled design avatars next to the project (dev) or Application Support seeds.
    private let designAvatarDir: URL = {
        // Prefer repo design/avatars when developing from source tree
        let candidates = [
            URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Projects/live-spending-tracker/design/avatars"),
            Bundle.main.bundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("design/avatars"),
        ]
        for c in candidates where FileManager.default.fileExists(atPath: c.path) {
            return c
        }
        return URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".ai-spending/avatars")
    }()

    private var inFlight = Set<String>()
    /// email(lower) → Google picture URL from Chrome Preferences
    private var chromePictureURLs: [String: String] = [:]
    private var chromeIndexLoaded = false

    /// Explicit email → relative seed filename (under cacheDir or designAvatarDir).
    private let seedFiles: [String: [String]] = [
        "amastro1996@gmail.com": [
            "google_amastro1996_at_gmail_com.jpg",
            "amastro1996.jpg",
            "antonio-256.jpg",
        ],
        "aura.se.lab@gmail.com": [
            "google_aura_se_lab_at_gmail_com.jpg",
            "aura.se.lab.jpg",
        ],
        "antoniomastropaolo1@gmail.com": [
            "google_antoniomastropaolo1_at_gmail_com.jpg",
            "antoniomastropaolo1.jpg",
            "antonio-256.jpg",
        ],
        "amastropaolo@wm.edu": [
            "google_amastropaolo_at_wm_edu.jpg",
            "amastropaolo-wm.jpg",
        ],
        "kimi@moonshot.cn": [
            "brand_kimi.jpg",
            "01a9e0d4ec355308.jpg",
        ],
        "grok@x.ai": [
            "brand_grok.jpg",
            "a82363f00b73ad45.jpg",
        ],
    ]

    func image(for email: String) -> NSImage? {
        let key = email.lowercased()
        if let img = images[key] { return img }
        Task { await ensureLoaded(email: key) }
        if let disk = loadFromDisk(email: key) {
            images[key] = disk
            return disk
        }
        if let seeded = loadSeeded(email: key) {
            images[key] = seeded
            // Persist to hash path so next launch is O(1)
            saveToDisk(email: key, image: seeded)
            return seeded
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

        if let seeded = loadSeeded(email: key) {
            saveToDisk(email: key, image: seeded)
            images[key] = seeded
            return
        }

        // Product brand generated marks for synthetic seats
        if let brand = brandMark(for: key) {
            saveToDisk(email: key, image: brand)
            images[key] = brand
            return
        }

        // Last resort: monogram only (do NOT assign one headshot to every email)
    }

    /// Force re-fetch all known emails (clears wrong caches).
    func invalidateAll() {
        images.removeAll()
        chromeIndexLoaded = false
        chromePictureURLs.removeAll()
        // Remove hashed jpg caches but keep debug dumps / antonio-256 / brands if present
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
        return NSImage(contentsOf: f)
    }

    /// google_* seeds, design/avatars, brand marks.
    private func loadSeeded(email: String) -> NSImage? {
        let key = email.lowercased()
        var names = seedFiles[key] ?? []

        // Auto google_ alias: google_amastro1996_at_gmail_com.jpg
        let googleAlias = "google_" + key
            .replacingOccurrences(of: "@", with: "_at_")
            .replacingOccurrences(of: ".", with: "_")
            + ".jpg"
        names.append(googleAlias)

        // Local-part from design folder
        if let local = key.split(separator: "@").first {
            names.append("\(local).jpg")
            names.append("thumb-\(local).jpg")
        }

        let dirs = [cacheDir, designAvatarDir]
        for name in names {
            for dir in dirs {
                let url = dir.appendingPathComponent(name)
                if let img = NSImage(contentsOf: url), (img.size.width * img.size.height) > 1 {
                    return img
                }
            }
        }
        return nil
    }

    /// In-app generated brand tile when no file exists (Kimi / Grok synthetic seats).
    private func brandMark(for email: String) -> NSImage? {
        let key = email.lowercased()
        let spec: (NSColor, String)? = {
            if key.contains("kimi") || key.contains("moonshot") {
                return (NSColor(calibratedRed: 0.49, green: 0.36, blue: 1.0, alpha: 1), "K")
            }
            if key.contains("grok") || key.contains("x.ai") {
                return (NSColor(calibratedRed: 0.91, green: 0.72, blue: 0.14, alpha: 1), "G")
            }
            return nil
        }()
        guard let (color, letter) = spec else { return nil }

        let size: CGFloat = 256
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocus()
        color.setFill()
        let path = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: size, height: size),
                                xRadius: 72, yRadius: 72)
        path.fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 120, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let s = letter as NSString
        let ts = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: (size - ts.width) / 2, y: (size - ts.height) / 2 - 8),
               withAttributes: attrs)
        img.unlockFocus()
        return img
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
            Color(red: 0.49, green: 0.36, blue: 1.00), // Kimi purple
            Color(red: 0.91, green: 0.72, blue: 0.14), // Grok gold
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
