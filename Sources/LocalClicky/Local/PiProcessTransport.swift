//
//  PiProcessTransport.swift
//  LocalClicky
//
//  App-layer lifecycle manager around LocalBrainKit's `FoundationPiRPCTransport` and
//  `PiHarnessClient` instances for T3 Pi (`pi-t3`) and T3 Maple (`pi-maple`).
//  Resolves `pi-maple`'s working directory from `ModelPreferences` and hooks
//  `NSApplication.willTerminateNotification` so zero orphan `srt` / `node`
//  workers survive app quit.
//

import AppKit
import Foundation
import LocalBrainKit

@MainActor
final class PiHarnessRuntime {
    let transport: PiRPCTransport
    private(set) var piT3Client: PiHarnessClient
    private(set) var piMapleClient: PiHarnessClient
    private var currentMapleWorkingDirectory: String
    private var willTerminateObserver: NSObjectProtocol?
    private var didTerminateShutdown = false

    init(transport: PiRPCTransport = FoundationPiRPCTransport()) {
        self.transport = transport
        let mapleDir = Self.resolvedMapleDirectory(ModelPreferences.mapleWorkingDirectory)
        self.currentMapleWorkingDirectory = mapleDir
        self.piT3Client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: NSHomeDirectory()
        )
        self.piMapleClient = PiHarnessClient(
            backend: .piMaple,
            transport: transport,
            workingDirectory: mapleDir
        )

        willTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleApplicationWillTerminate()
            }
        }
    }

    deinit {
        if let observer = willTerminateObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func client(for backend: InferenceBackend) -> PiHarnessClient? {
        switch backend {
        case .piT3:
            return piT3Client
        case .piMaple:
            syncMapleWorkingDirectoryIfNeeded()
            return piMapleClient
        case .studioBroker:
            return nil
        }
    }

    /// Recreates `piMapleClient` if the user changed `ModelPreferences.mapleWorkingDirectory`,
    /// terminating the previous warm worker cleanly in the background.
    func syncMapleWorkingDirectoryIfNeeded() {
        let desired = Self.resolvedMapleDirectory(ModelPreferences.mapleWorkingDirectory)
        guard desired != currentMapleWorkingDirectory else { return }
        let oldClient = piMapleClient
        currentMapleWorkingDirectory = desired
        piMapleClient = PiHarnessClient(
            backend: .piMaple,
            transport: transport,
            workingDirectory: desired
        )
        Task.detached(priority: .utility) {
            await oldClient.shutdown()
        }
    }

    func workerStates() async -> (piT3: PiWorkerState, piMaple: PiWorkerState) {
        async let t3State = piT3Client.state
        async let mapleState = piMapleClient.state
        return await (t3State, mapleState)
    }

    func restartWorker(for backend: InferenceBackend) async {
        guard let client = client(for: backend) else { return }
        await client.shutdown()
        _ = await client.probe()
    }

    func shutdownAll() async {
        async let t3Done: Void = piT3Client.shutdown()
        async let mapleDone: Void = piMapleClient.shutdown()
        _ = await (t3Done, mapleDone)
    }

    /// Bounded synchronous drain during `NSApplication.willTerminateNotification` so
    /// child `pi-t3` / `pi-maple` (`srt` / `node`) workers receive SIGTERM/SIGKILL
    /// before the app exits.
    private func handleApplicationWillTerminate() {
        guard !didTerminateShutdown else { return }
        didTerminateShutdown = true
        let t3 = piT3Client
        let maple = piMapleClient
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            async let t3Done: Void = t3.shutdown()
            async let mapleDone: Void = maple.shutdown()
            _ = await (t3Done, mapleDone)
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 1.2)
    }

    private static func resolvedMapleDirectory(_ raw: String) -> String {
        let fileManager = FileManager.default
        let home = NSHomeDirectory()

        func isExistingDirectory(_ path: String) -> Bool {
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           isExistingDirectory(trimmed),
           PiSecurityPolicy.isAllowedMapleWorkingDirectory(trimmed, homeDirectory: home) {
            return trimmed
        }

        let defaultDir = ModelPreferences.defaultMapleWorkingDirectory
        if isExistingDirectory(defaultDir),
           PiSecurityPolicy.isAllowedMapleWorkingDirectory(defaultDir, homeDirectory: home) {
            return defaultDir
        }

        for rootName in ["code", "maple-projects", "wiki", "mirat"] {
            let rootURL = URL(fileURLWithPath: home, isDirectory: true)
                .appendingPathComponent(rootName, isDirectory: true)
            guard let children = try? fileManager.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let path = child.path
                if isExistingDirectory(path),
                   PiSecurityPolicy.isAllowedMapleWorkingDirectory(path, homeDirectory: home) {
                    return path
                }
            }
        }

        return defaultDir
    }
}
