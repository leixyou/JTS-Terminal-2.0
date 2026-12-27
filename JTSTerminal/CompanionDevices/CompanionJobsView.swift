#if ENABLE_RDP_2
import AppKit
import Foundation
import SwiftUI
import JTSCompanionIPC

struct CompanionJobsView: View {
    let model: CompanionDevicesModel
    let route: CompanionDeviceRoute
    let language: AppLanguage
    @Environment(\.colorScheme) private var colorScheme
    @State private var script = ""
    @State private var directory = "C:\\"
    @State private var timeoutMinutes = 5
    @State private var allowDisconnected = false
    @State private var selectedJob: UUID?

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private func t(_ en: String, _ zh: String) -> String { language.localized(en, zh) }

    var body: some View {
        ObsidianCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(t("PowerShell Tasks", "PowerShell 任务"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    Text(t("Runs with worker account permissions", "以 Windows 工作账户权限执行"))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.mutedText)
                }

                HStack(spacing: 8) {
                    Text(t("Directory", "目录"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    ObsidianInputWell(placeholder: "C:\\", text: $directory, monospaced: true)
                        .accessibilityIdentifier("companion-job-directory")
                }

                ObsidianInsetWell(paddingHorizontal: 8, paddingVertical: 6) {
                    TextEditor(text: $script)
                        .font(.system(size: 12, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .foregroundStyle(palette.primaryText)
                        .frame(minHeight: 88, maxHeight: 160)
                        .accessibilityLabel(t("PowerShell script", "PowerShell 脚本"))
                        .accessibilityIdentifier("companion-job-script")
                }

                HStack(spacing: 12) {
                    Stepper(t("Deadline: \(timeoutMinutes) min", "最长 \(timeoutMinutes) 分钟"), value: $timeoutMinutes, in: 1...1440)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                    Toggle(t("Continue after disconnect", "断开后继续运行"), isOn: $allowDisconnected)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    Button(t("Run Task", "运行任务")) {
                        let submittedScript = script
                        let submittedDirectory = directory
                        let seconds = timeoutMinutes * 60
                        let detached = allowDisconnected
                        let target = route.deviceID
                        Task {
                            await model.connectAndVerifySavedGrant(deviceID: target)
                            if let id = await model.submitJob(script: submittedScript, directory: submittedDirectory,
                                timeoutSeconds: seconds, allowDisconnected: detached, deviceID: target) {
                                selectedJob = id
                                script = ""
                                await model.followSubmittedJob(
                                    id,
                                    deviceID: target,
                                    pollLimitSeconds: min(max(15, seconds + 5), 900)
                                )
                            }
                        }
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                    .disabled(route.busy || model.busy || script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("companion-job-submit")
                }

                if !route.jobs.isEmpty {
                    Rectangle().fill(palette.hairline).frame(height: 1)
                    VStack(spacing: 0) {
                        ForEach(Array(route.jobs.enumerated()), id: \.element.id) { index, job in
                            if index > 0 {
                                Rectangle().fill(palette.hairline).frame(height: 1)
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Button {
                                        selectedJob = selectedJob == job.id ? nil : job.id
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: selectedJob == job.id ? "chevron.down" : "chevron.right")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(palette.mutedText)
                                            Text(job.id.uuidString.lowercased())
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(palette.primaryText)
                                                .lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(.plain)

                                    Spacer()

                                    if let verified = job.verifiedAt {
                                        Text(verified.formatted(date: .omitted, time: .shortened))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(palette.mutedText)
                                    }

                                    ObsidianStatusPill(text: stateLabel(job), tone: stateTone(job), dot: job.receipt?.state == .running)
                                }
                                if selectedJob == job.id {
                                    details(job)
                                }
                            }
                            .padding(.vertical, 10)
                        }
                    }
                } else {
                    Text(t("No tasks saved for this device.", "此设备尚无已保存的任务。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.mutedText)
                }
            }
        }
        .onChange(of: route.deviceID) { _, _ in script = ""; selectedJob = nil; allowDisconnected = false }
        .onDisappear { script = "" }
    }

    @ViewBuilder private func details(_ job: CompanionDeviceJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(t("Grant", "授权")): \(job.metadata.grantID.uuidString.lowercased().prefix(8))…")
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(job.metadata.grantID.uuidString.lowercased(), forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)
                .help(t("Copy full grant ID", "复制完整授权 ID"))
                Text("· \(t("Deadline", "截止")): \(job.metadata.deadline.formatted(date: .omitted, time: .shortened))")
                if job.isPastDeadline && !job.isTerminal {
                    ObsidianStatusPill(text: t("Past Deadline", "已过截止时间"), tone: .amber)
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(palette.mutedText)

            if let error = job.errorCode {
                VStack(alignment: .leading, spacing: 2) {
                    Text(error).font(.system(size: 11, design: .monospaced)).foregroundStyle(palette.rose)
                    if let hint = jobErrorHint(error) {
                        Text(hint).font(.system(size: 11)).foregroundStyle(palette.secondaryText)
                    }
                }
            }
            if let code = job.receipt?.resultCode {
                Text(code).font(.system(size: 11, design: .monospaced)).foregroundStyle(palette.secondaryText).textSelection(.enabled)
            }
            if !route.hasRoute || route.verifiedGrant != job.metadata.grantID {
                HStack(spacing: 8) {
                    Text(t("Control channel disconnected or grant unverified.",
                           "控制通道已断开或待重新核验授权，可一键重连刷新任务状态。"))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.amber)
                    Spacer()
                    Button(t("Reconnect & Refresh", "重连并刷新")) {
                        Task { await model.reconnectAndRefreshJob(job.id, deviceID: route.deviceID) }
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                    .disabled(route.busy || model.busy)
                }
            }
            HStack(spacing: 6) {
                Button(t("Refresh", "查询状态")) {
                    Task {
                        if can(job, "job.get") {
                            await model.refreshJob(job.id, deviceID: route.deviceID)
                            await model.drainJobOutput(job.id, deviceID: route.deviceID)
                        } else {
                            await model.reconnectAndRefreshJob(job.id, deviceID: route.deviceID)
                        }
                    }
                }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    .disabled(route.busy || model.busy)
                Button(t("Cancel", "请求取消")) { Task { await model.cancelJob(job.id, deviceID: route.deviceID) } }
                    .buttonStyle(ObsidianButtonStyle(tone: .danger, compact: true))
                    .disabled(!can(job, "job.cancel") || job.isTerminal)
                Button(t("Read Output", "读取输出")) { Task { await model.readJobOutput(job.id, deviceID: route.deviceID) } }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    .disabled(!can(job, "job.output") || job.receipt?.dataExpired == true || job.output.count >= 1_048_576)
                if !job.output.isEmpty {
                    Button(t("Clear", "清除")) { job.output = Data() }
                        .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                }
                if job.canRemoveLocalRecord {
                    Spacer()
                    Button(t("Remove Record", "移除记录")) {
                        Task { await model.forgetFinishedJob(job.id, deviceID: route.deviceID) }
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    .disabled(route.busy)
                    .help(t("Removes only the local task record on this Mac; does not send a cancellation to Windows.",
                            "仅移除本机保存的历史任务记录，不会向 Windows 发送取消指令。"))
                    .accessibilityIdentifier("companion-job-remove-record")
                }
            }
            if !job.output.isEmpty {
                ObsidianInsetWell(paddingHorizontal: 10, paddingVertical: 8) {
                    ScrollView([.horizontal, .vertical]) {
                        Text(String(decoding: job.output, as: UTF8.self))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.primaryText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 72, maxHeight: 200)
                }
            }
        }
    }

    private func jobErrorHint(_ code: String) -> String? {
        switch code {
        case "JOB_NOT_FOUND":
            return t("Windows no longer has a record of this task (it may have expired or the service restarted). You can safely remove the local record.",
                     "Windows 端已无此任务记录（可能已过期或服务已重启），可直接移除本地记录。")
        case "JOB_DATA_EXPIRED":
            return t("Captured output on Windows has expired.", "Windows 端缓存的任务输出已过期。")
        default:
            return nil
        }
    }

    private func can(_ job: CompanionDeviceJob, _ capability: String) -> Bool {
        route.hasRoute && !route.busy && route.verifiedGrant == job.metadata.grantID && route.capabilities.contains(capability)
    }

    private func stateTone(_ job: CompanionDeviceJob) -> ObsidianBadgeTone {
        switch job.receipt?.state {
        case .succeeded: return .emerald
        case .running, .queued: return .human
        case .cancelling, .expired, .interrupted: return .amber
        case .failed, .cancelled: return .rose
        case .none: return .neutral
        }
    }

    private func stateLabel(_ job: CompanionDeviceJob) -> String {
        guard let state = job.receipt?.state else { return t("Unconfirmed", "未确认") }
        switch state {
        case .queued: return t("Queued", "排队中")
        case .running: return t("Running", "运行中")
        case .cancelling: return t("Cancelling", "取消中")
        case .succeeded: return t("Succeeded", "成功")
        case .failed: return t("Failed", "失败")
        case .cancelled: return t("Cancelled", "已取消")
        case .expired: return t("Expired", "已过期")
        case .interrupted: return t("Interrupted", "已中断")
        }
    }
}
#endif
