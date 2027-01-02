import Foundation
@preconcurrency import Dispatch
import Combine
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

extension RelayProcessManager {
    // MARK: - Blossom Backup
    
    // MARK: - Blossom Extensions Logic
    
    func runBlossomExportWithExtensions(config: HavenConfig, outputPath: String, completion: @escaping @Sendable (Bool) -> Void) {
        guard isRunning else {
            logStore.append(LogEntry(timestamp: Date(), level: "WARN", message: "Cannot export: relay must be running to detect file types."))
            completion(false)
            return
        }

        let blossomDir = ConfigService.shared.relayDataDir.appendingPathComponent(config.blossomPath)

        guard FileManager.default.fileExists(atPath: blossomDir.path) else {
            logStore.append(LogEntry(timestamp: Date(), level: "WARN", message: "Blossom directory not found: \(blossomDir.path)"))
            completion(false)
            return
        }
        
        logStore.append(LogEntry(timestamp: Date(), level: "INFO", message: "Starting Blossom export with extensions..."))
        
        // Create temp dir for staging files with extensions
        let tempDir = FileManager.default.temporaryDirectory
        let stagingDir = tempDir.appendingPathComponent("BlossomExport_\(UUID().uuidString)")
        let tempZipURL = tempDir.appendingPathComponent("blossom_export_temp_\(UUID().uuidString).zip")
        
        Task.detached {
            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                
                // Iterate files in blossomDir
                let fileURLs = try FileManager.default.contentsOfDirectory(at: blossomDir, includingPropertiesForKeys: nil)
                
                for fileURL in fileURLs {
                    // Ignore hidden files
                    if fileURL.lastPathComponent.hasPrefix(".") { continue }

                    let sha256 = fileURL.lastPathComponent
                    let proof = self.detectMimeFromBytes(for: fileURL)
                    
                    let claim: String?
                    // Only perform the network check if magic bytes are inconclusive
                    if proof == "application/octet-stream" {
                        claim = await self.fetchMimeFromRelay(config: config, sha256: sha256)
                    } else {
                        claim = nil
                    }
                    
                    let resolvedMime = self.resolveMime(claim: claim, proof: proof)
                    let ext = self.mimeToExtension(resolvedMime)

                    let newFilename = sha256 + (ext == "bin" ? "" : ".\(ext)")
                    let destURL = stagingDir.appendingPathComponent(newFilename)

                    try FileManager.default.copyItem(at: fileURL, to: destURL)
                }
                
                // Zip the staging directory content using Go ZipDirectoryC
                guard let cSrc = strdup(stagingDir.path), let cDst = strdup(tempZipURL.path) else {
                    await MainActor.run {
                        try? FileManager.default.removeItem(at: stagingDir)
                        self.logStore.append(LogEntry(timestamp: Date(), level: "ERROR", message: "Memory allocation failed for Blossom export"))
                        completion(false)
                    }
                    return
                }
                let result = ZipDirectoryC(cSrc, cDst)
                free(cSrc)
                free(cDst)
                
                await MainActor.run {
                    // Cleanup staging
                    try? FileManager.default.removeItem(at: stagingDir)
                    
                    if result == 0 {
                        // Move zip to final destination
                        do {
                            let destURL = URL(fileURLWithPath: outputPath)
                            if FileManager.default.fileExists(atPath: destURL.path) {
                                try FileManager.default.removeItem(at: destURL)
                            }
                            try FileManager.default.moveItem(at: tempZipURL, to: destURL)
                            self.logStore.append(LogEntry(timestamp: Date(), level: "INFO", message: "Blossom export saved to \(outputPath)"))
                            completion(true)
                        } catch {
                            self.logStore.append(LogEntry(timestamp: Date(), level: "ERROR", message: "Failed to move export to destination: \(error.localizedDescription)"))
                            try? FileManager.default.removeItem(at: tempZipURL)
                            completion(false)
                        }
                    } else {
                        self.logStore.append(LogEntry(timestamp: Date(), level: "ERROR", message: "Blossom export failed in Go process"))
                        try? FileManager.default.removeItem(at: tempZipURL)
                        completion(false)
                    }
                }
            } catch {
                await MainActor.run {
                    self.logStore.append(LogEntry(timestamp: Date(), level: "ERROR", message: "Failed to prepare Blossom export: \(error.localizedDescription)"))
                    try? FileManager.default.removeItem(at: stagingDir)
                    completion(false)
                }
            }
        }
    }
    
    func runBlossomImportStrippingExtensions(config: HavenConfig, inputPath: String, completion: @escaping @Sendable (Bool) -> Void) {
        let relayDataDir = ConfigService.shared.relayDataDir
        let blossomDir = relayDataDir.appendingPathComponent(config.blossomPath)
        
        // Ensure blossom directory exists
        try? FileManager.default.createDirectory(at: blossomDir, withIntermediateDirectories: true)
        
        logStore.append(LogEntry(timestamp: Date(), level: "INFO", message: "Starting Blossom import (stripping extensions)..."))
        
        // 1. Copy input zip to temp
        let tempDir = FileManager.default.temporaryDirectory
        let tempZipURL = tempDir.appendingPathComponent("blossom_import_source_\(UUID().uuidString).zip")
        let stagingDir = tempDir.appendingPathComponent("BlossomImport_\(UUID().uuidString)")
        
        // Off the main thread: a media zip can take a long time to copy.
        DispatchQueue.global().async { [weak self] in
            do {
                try FileManager.default.copyItem(atPath: inputPath, toPath: tempZipURL.path)
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            } catch {
                try? FileManager.default.removeItem(at: tempZipURL)
                Task { @MainActor in
                    self?.logStore.append(LogEntry(timestamp: Date(), level: "ERROR", message: "Failed to setup temp dirs: \(error)"))
                    completion(false)
                }
                return
            }

            // 2. Unzip to staging using Go UnzipDirectoryC
            guard let cSrc = strdup(tempZipURL.path), let cDst = strdup(stagingDir.path) else {
                Task { @MainActor in
                    self?.logStore.append(LogEntry(timestamp: Date(), level: "ERROR", message: "Memory allocation failed for Blossom import"))
                    try? FileManager.default.removeItem(at: tempZipURL)
                    completion(false)
                }
                return
            }
            let result = UnzipDirectoryC(cSrc, cDst)
            free(cSrc)
            free(cDst)
            // 3. Move the files in, off the main actor: each one is hashed
            // against its name first (BlossomArchiveRestore).
            let restored: BlossomArchiveRestore.Result? = result == 0
                ? BlossomArchiveRestore.restore(from: stagingDir, into: blossomDir)
                : nil
            try? FileManager.default.removeItem(at: tempZipURL)
            try? FileManager.default.removeItem(at: stagingDir)
            #if os(iOS)
            // Restored on purpose: never offered when Auto-Mirror is turned off.
            if let restored {
                AutoMirrorSavedStore.shared.savedByHand(restored.hashes, relayDataDir: relayDataDir)
            }
            #endif

            Task { @MainActor in
                if let restored {
                    if restored.mismatched > 0 {
                        self?.logStore.append(LogEntry(timestamp: Date(), level: "WARN", message: "Skipped \(restored.mismatched) media files whose contents don't match their names"))
                    }
                    if restored.skipped > 0 {
                        self?.logStore.append(LogEntry(timestamp: Date(), level: "WARN", message: "Skipped \(restored.skipped) files that aren't vault media"))
                    }
                    if restored.imported == 0 {
                        // Nothing restored is a failure, not "restored".
                        self?.logStore.append(LogEntry(timestamp: Date(), level: "ERROR", message: "Blossom import found no media files in the backup"))
                        completion(false)
                        return
                    }
                    self?.logStore.append(LogEntry(timestamp: Date(), level: "INFO", message: "Blossom import complete. Imported \(restored.imported) files."))
                    completion(true)
                } else {
                    self?.logStore.append(LogEntry(timestamp: Date(), level: "ERROR", message: "Unzip failed in Go process (bad archive, or too big for the free space)"))
                    completion(false)
                }
            }
        }
    }
}
