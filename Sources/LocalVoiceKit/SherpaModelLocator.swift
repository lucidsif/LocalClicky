//
//  SherpaModelLocator.swift
//  LocalClicky
//
//  Unified filesystem locator for bundled, user-installed (Application Support),
//  and repo-checkout (`vendor/sherpa/...`) sherpa-onnx ASR and TTS models.
//

import Foundation

public enum SherpaModelLocator {
    private static let repoWalkMaxParentLevels = 6

    /// Returns candidate root directories for `subpath` in priority order:
    /// 1) App bundle: `Contents/Resources/sherpa/<subpath>`
    /// 2) User Application Support: `~/Library/Application Support/LocalClicky/sherpa/<subpath>`
    /// 3) Repo checkout: upward walk (6 parent levels from executable) to `vendor/sherpa/<subpath>`
    public static func candidateRoots(subpath: String) -> [URL] {
        var roots: [URL] = []

        if let resources = Bundle.main.resourceURL {
            roots.append(resources.appendingPathComponent("sherpa/\(subpath)", isDirectory: true))
        }

        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            roots.append(appSupport.appendingPathComponent("LocalClicky/sherpa/\(subpath)", isDirectory: true))
        }

        var directory = Bundle.main.executableURL?.deletingLastPathComponent()
        for _ in 0..<repoWalkMaxParentLevels {
            guard let current = directory else { break }
            roots.append(current.appendingPathComponent("vendor/sherpa/\(subpath)", isDirectory: true))
            directory = current.deletingLastPathComponent()
        }

        return roots
    }

    /// Returns each existing candidate root directory and, when enabled, its
    /// deterministically sorted immediate subdirectories (e.g. extracted model folders).
    public static func candidateDirectories(
        subpath: String,
        includeImmediateSubdirectories: Bool = true
    ) -> [URL] {
        let fm = FileManager.default
        var directories: [URL] = []

        for root in candidateRoots(subpath: subpath) {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }

            directories.append(root)

            guard includeImmediateSubdirectories else { continue }
            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            let subdirectories = children
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

            directories.append(contentsOf: subdirectories)
        }

        return directories
    }

    /// Walks `candidateDirectories` in priority order and returns the first non-nil result from `resolve`.
    public static func findModel<Result>(
        subpath: String,
        includeImmediateSubdirectories: Bool = true,
        resolve: (URL) -> Result?
    ) -> Result? {
        for directory in candidateDirectories(
            subpath: subpath,
            includeImmediateSubdirectories: includeImmediateSubdirectories
        ) {
            if let resolved = resolve(directory) {
                return resolved
            }
        }
        return nil
    }

    /// Finds the preferred regular `.onnx` file in `directory`.
    /// - When `substring` is provided, matches only filenames containing it (case-insensitive).
    /// - When `preferInt8` is true, prefers `*.int8.onnx` over full-precision `*.onnx`.
    /// - When `substring` is nil, prefers `model.onnx` over other non-int8 `*.onnx` files.
    public static func preferredOnnxFile(
        in directory: URL,
        matching substring: String? = nil,
        preferInt8: Bool = true
    ) -> URL? {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let needle = substring?.lowercased()
        let onnxFiles = contents
            .filter { url in
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                    return false
                }
                let lowerName = url.lastPathComponent.lowercased()
                guard lowerName.hasSuffix(".onnx") else { return false }
                if let needle, !needle.isEmpty {
                    return lowerName.contains(needle)
                }
                return true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        guard !onnxFiles.isEmpty else { return nil }

        if preferInt8, let int8 = onnxFiles.first(where: { $0.lastPathComponent.lowercased().hasSuffix(".int8.onnx") }) {
            return int8
        }

        if needle == nil, let standardModel = onnxFiles.first(where: { $0.lastPathComponent.lowercased() == "model.onnx" }) {
            return standardModel
        }

        return onnxFiles.first
    }
}
