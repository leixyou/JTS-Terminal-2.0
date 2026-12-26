import SwiftUI

struct CompanionUpdateView: View {
    @ObservedObject var updater: CompanionUpdater

    var body: some View {
        Section("软件更新") {
            LabeledContent("当前版本", value: updater.installedVersion)
            TextField("relay 地址", text: $updater.relayOrigin, prompt: Text("https://relay.example.com"))
                .disabled(updater.busy)
            HStack {
                Text(updater.status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                if updater.available != nil {
                    Button("下载并安装（会退出 Companion）") { Task { await updater.downloadAndInstall() } }
                        .buttonStyle(.borderedProminent).disabled(updater.busy)
                }
                Button("检查更新") { Task { await updater.check() } }.disabled(!updater.canCheck)
            }
            Text("安装包从 relay 下载，但只有带发布签名、哈希一致的版本才会打开安装器，不会自动降级。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
