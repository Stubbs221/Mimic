//
//  BuildXcodeRecoveryView.swift
//  Mimic
//
//  Created by Василий Маслов on 29.10.2026.
import SwiftUI
import MimicCore

/// Recovery is available in the compact card; viewing output never acknowledges the queue.
struct BuildXcodeRecoveryView: View {
    @ObservedObject var builds: BuildCoordinator
    let record: BuildActivity
    @State private var confirming = false
    @State private var failure = ""
    private var current: BuildActivity { builds.presentation(builds.activity(record.id) ?? record) }
    var body: some View {
        if current.status == .unknown, current.parameters.backend == .xcodeMCP {
            VStack(alignment: .leading, spacing: 6) {
                Text(text(current.queueReleased == true ? "build.recovery.released" : "build.recovery.held"))
                    .mimicFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if current.queueReleased != true {
                    if let observation = current.xcodeRecovery {
                        Text(text("build.recovery." + observation.state.rawValue)).mimicFont(.caption)
                        if observation.state == .unavailable, !observation.message.isEmpty {
                            Text(observation.message).mimicFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Button(text(current.xcodeCheckInProgress == true ? "build.recovery.checking" : "build.recovery.check")) {
                        failure = ""
                        Task { do { _ = try await builds.checkUnknown(record.id) } catch { failure = text("build.error." + ((error as? BuildError)?.rawValue ?? "unavailable")) } }
                    }.disabled(current.xcodeCheckInProgress == true).accessibilityIdentifier("build.recovery.check")
                    if current.xcodeRecovery?.state == .unavailable {
                        if confirming {
                            Text(text("build.recovery.release.help")).mimicFont(.caption).fixedSize(horizontal: false, vertical: true)
                            Button(text("build.recovery.release.confirm")) {
                                do { try builds.releaseUnknown(record.id, confirmed: true); confirming = false }
                                catch { failure = text("build.error.context") }
                            }.disabled(current.xcodeCheckInProgress == true).accessibilityIdentifier("build.recovery.release.confirm")
                            Button(text("build.recovery.release.cancel")) { confirming = false }
                        } else {
                            Button(text("build.recovery.release")) { confirming = true }.disabled(current.xcodeCheckInProgress == true)
                                .accessibilityIdentifier("build.recovery.release")
                        }
                    }
                    if !failure.isEmpty { Text(failure).mimicFont(.caption).mimicForeground(.warning) }
                } else {
                    Button(text("build.recovery.dismiss")) { builds.markResultViewed(record.id) }
                }
            }.buttonStyle(MimicAuxiliaryButtonStyle(height: 28, horizontalPadding: 8))
                .onChange(of: record.id) { _, _ in confirming = false; failure = "" }
        }
    }
}
