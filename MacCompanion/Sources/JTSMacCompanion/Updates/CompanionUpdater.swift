import AppKit
import CryptoKit
import Foundation
import JTSCompanionTransport

/// Pure decision for one signed index: this Companion only ever moves to a higher version.
enum CompanionUpdateOutcome: Equatable {
    case notPublished
    case upToDate(installed: String)
    case available(PackagesIndex.Package)

    static let component = "mac-companion"
    static let platform = "macos-universal"

    static func evaluate(_ index: PackagesIndex, installedVersion: String) throws -> CompanionUpdateOutcome {
        guard let package = index.package(component: component, platform: platform) else { return .notPublished }
        return try PackagesIndex.compareVersions(package.version, installedVersion) == .orderedDescending
            ? .available(package) : .upToDate(installed: installedVersion)
    }
}

/// Manual "check for updates" against the relay this Mac is configured for. The relay is only a
/// mirror; the index must carry the release signature sealed into this app bundle.
@MainActor
final class CompanionUpdater: ObservableObject {
    @Published private(set) var status = "尚未检查更新"
    @Published private(set) var available: PackagesIndex.Package?
    @Published private(set) var busy = false
    @Published var relayOrigin: String {
        didSet { defaults.set(relayOrigin, forKey: Self.originKey) }
    }

    static let originKey = "companion.update-relay-origin.v1"
    static let sequenceKey = "companion.update-index-sequence.v1"
    private let defaults: UserDefaults
    private let releaseKey: P256.Signing.PublicKey?
    let installedVersion: String

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        relayOrigin = defaults.string(forKey: Self.originKey) ?? ""
        installedVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
        releaseKey = bundle.url(forResource: "companion-release-public", withExtension: "pem")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            .flatMap { try? PackagesIndex.publicKey(pem: $0) }
        if releaseKey == nil { status = "这个版本没有内置发布公钥，不能检查更新。" }
    }

    var canCheck: Bool { releaseKey != nil && !busy && !relayOrigin.isEmpty }

    /// Fills the relay address from the configured system-sharing route when none was entered.
    func adoptRelayOrigin(_ origin: String?) {
        if relayOrigin.isEmpty, let origin { relayOrigin = origin }
    }

    func check() async {
        guard let releaseKey, let client = makeClient() else { return }
        busy = true; available = nil; status = "正在检查…"
        defer { busy = false }
        do {
            let lastSequence = Int64(defaults.integer(forKey: Self.sequenceKey))
            guard let index = try await client.index(publicKey: releaseKey, minimumSequence: lastSequence) else {
                status = "这个 relay 还没有发布安装包。"; return
            }
            defaults.set(Int(index.sequence), forKey: Self.sequenceKey)
            switch try CompanionUpdateOutcome.evaluate(index, installedVersion: installedVersion) {
            case .notPublished: status = "这个 relay 没有 Mac Companion 安装包。"
            case .upToDate(let installed): status = "已是最新版本 \(installed)。"
            case .available(let package):
                available = package
                status = "有新版本 \(package.version)（当前 \(installedVersion)），签名已验证。"
            }
        } catch PackagesIndexError.staleSequence {
            status = "relay 上的安装包清单比这台 Mac 见过的旧，已拒绝。"
        } catch let error as PackagesIndexError {
            status = "安装包清单校验失败（\(error)），没有下载任何文件。"
        } catch {
            status = "无法连接 relay：\(error.localizedDescription)"
        }
    }

    func downloadAndInstall() async {
        guard let package = available, let client = makeClient() else { return }
        busy = true; status = "正在下载 \(package.fileName)…"
        defer { busy = false }
        do {
            let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("JTS Companion Updates", isDirectory: true)
            let file = try await client.download(package, into: folder)
            status = "已下载并核对 SHA-256，正在打开安装器。Companion 会先退出，安装完成后再打开。"
            NSWorkspace.shared.open(file)
            // Like install.sh, never let the installer overwrite a running Companion bundle.
            try? await Task.sleep(for: .seconds(1.5))
            NSApp.terminate(nil)
        } catch PackagesIndexError.digestMismatch {
            status = "下载的文件和签名清单不一致，已丢弃。"
        } catch {
            status = "下载失败：\(error.localizedDescription)"
        }
    }

    private func makeClient() -> RelayPackagesClient? {
        guard let url = URL(string: relayOrigin.trimmingCharacters(in: .whitespacesAndNewlines)),
              let endpoint = try? RelayEndpoint(url) else {
            status = "relay 地址无效，请填写 https:// 开头的地址。"; return nil
        }
        return RelayPackagesClient(endpoint: endpoint)
    }
}
