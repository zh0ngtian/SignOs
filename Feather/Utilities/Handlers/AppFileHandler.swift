//
//  IPAHandler.swift
//  Feather
//
//  Created by samara on 11.04.2025.
//

import Foundation
import Zip
import SwiftUI
import CoreData

final class AppFileHandler: NSObject, @unchecked Sendable {
	private let _fileManager = FileManager.default
	private let _uuid: String
	private let _uniqueWorkDir: URL
	var uniqueWorkDirPayload: URL?

	private var _ipa: URL
	private let _install: Bool
	private let _download: Download?
	private let _sourceProvenance: SourceAppProvenance?
	
	init(
		file ipa: URL,
		install: Bool = false,
		download: Download? = nil,
		sourceProvenance: SourceAppProvenance? = nil
	) {
		self._uuid = download?.importUUID ?? UUID().uuidString
		self._ipa = ipa
		self._install = install
		self._download = download
		self._sourceProvenance = sourceProvenance ?? download?.sourceProvenance
		self._uniqueWorkDir = _fileManager.temporaryDirectory
			.appendingPathComponent("FeatherImport_\(_uuid)", isDirectory: true)
		
		super.init()
	}
	
	func copy() async throws {
		try _fileManager.createDirectoryIfNeeded(at: _uniqueWorkDir)
		
		let destinationURL = _uniqueWorkDir.appendingPathComponent(_ipa.lastPathComponent)

		try _fileManager.removeFileIfNeeded(at: destinationURL)
		
		try _fileManager.copyItem(at: _ipa, to: destinationURL)
		_ipa = destinationURL
	}
	
	func extract() async throws {
		if _ipa.pathExtension == "ipa" {
			Zip.addCustomFileExtension("ipa")
		}
		if _ipa.pathExtension == "tipa" {
			Zip.addCustomFileExtension("tipa")
		}
		
		let download = self._download
		
		try await withCheckedThrowingContinuation { continuation in
			DispatchQueue.global(qos: .userInitiated).async {
				do {
					try Zip.unzipFile(
						self._ipa,
						destination: self._uniqueWorkDir,
						overwrite: true,
						password: nil,
						progress: { progress in
							if let download = download {
								DispatchQueue.main.async {
									download.unpackageProgress = progress
									
									#if !targetEnvironment(macCatalyst)
									if #available(iOS 26.0, *) {
										BackgroundTaskManager.shared.updateProgress(for: download.id, progress: download.overallProgress)
									}
									#endif
								}
							}
						}
					)
					
					self.uniqueWorkDirPayload = self._uniqueWorkDir.appendingPathComponent("Payload")
					continuation.resume()
				} catch {
					continuation.resume(throwing: error)
				}
			}
		}
	}
	
	func move() async throws {
		guard let payloadURL = uniqueWorkDirPayload else {
			throw ImportedFileHandlerError.payloadNotFound
		}
		
		let destinationURL = try await _directory()
		
		guard _fileManager.fileExists(atPath: payloadURL.path) else {
			throw ImportedFileHandlerError.payloadNotFound
		}

		// A resumed, completed download reuses its own import identity. A previous
		// attempt may already have moved the full Payload before the app stopped.
		if _fileManager.fileExists(atPath: destinationURL.path) {
			guard _fileManager.getPath(in: destinationURL, for: "app") != nil else { throw ImportedFileHandlerError.payloadNotFound }
			return
		}
		
		try _fileManager.moveItem(at: payloadURL, to: destinationURL)
		
		try? _fileManager.removeItem(at: _uniqueWorkDir)
	}
	
	@MainActor
	func addToDatabase() async throws {
		let app = try await _directory()
		
		guard let appUrl = _fileManager.getPath(in: app, for: "app") else {
			throw ImportedFileHandlerError.payloadNotFound
		}
		
		let bundle = Bundle(url: appUrl)
		
		let existing: NSFetchRequest<Imported> = Imported.fetchRequest()
		existing.predicate = NSPredicate(format: "uuid == %@", _uuid)
		existing.fetchLimit = 1
		if try Storage.shared.context.count(for: existing) == 0 {
			Storage.shared.addImported(
				uuid: _uuid,
				source: _sourceProvenance?.sourceRepositoryURL,
				appName: bundle?.name,
				appIdentifier: bundle?.bundleIdentifier,
				appVersion: bundle?.version,
				appIcon: bundle?.iconFileName
			) { _ in }
		}
		
		if let sourceProvenance = _sourceProvenance {
			Storage.shared.addSourceMetadata(
				for: _uuid,
				kind: .imported,
				provenance: sourceProvenance
			)
		}
		// Storage's legacy helpers defer saving. Commit before declaring this
		// persistent download imported, and propagate any database failure.
		if Storage.shared.context.hasChanges { try Storage.shared.context.save() }
		if let directory = _download?.transferDirectory {
			try Data(_uuid.utf8).write(to: directory.appendingPathComponent("imported"), options: .atomic)
		}

		// SignOs: route fresh imports into the background signing queue.
		let isAutoUpdateDownload = _download?.id.hasPrefix(SignOsAuto.downloadPrefix) ?? false
		let isDirectImport = _sourceProvenance == nil && _download?.targetAppUUID == nil && _download?.signingChoice == nil && !isAutoUpdateDownload
		await MainActor.run {
			if isAutoUpdateDownload {
				AutoSignManager.shared.enqueueImported(uuid: _uuid, targetAppUUID: _download?.targetAppUUID,
                                                         signingChoice: _download?.signingChoice)
			} else {
				AutoSignManager.shared.enqueueImported(
					uuid: _uuid,
					targetAppUUID: _download?.targetAppUUID,
					force: _download?.targetAppUUID != nil,
					signingChoice: _download?.signingChoice,
					installIdentifier: _download?.installIdentifier,
					allowSigningChoicePrompt: isDirectImport
				)
			}
		}
		// Subscription removal can race with an import that has already started.
		SourceAccessManager.shared.cleanupDeletedSubscriptions()
	}
	
	private func _directory() async throws -> URL {
		// Documents/Feather/Unsigned/\(UUID)
		_fileManager.unsigned(_uuid)
	}
	
	func clean() async throws {
		try _fileManager.removeFileIfNeeded(at: _uniqueWorkDir)
	}
}

private enum ImportedFileHandlerError: Error, LocalizedError {
	case payloadNotFound

	var errorDescription: String? {
		switch self {
		case .payloadNotFound: .localized("The IPA does not contain a valid Payload application.")
		}
	}
}
