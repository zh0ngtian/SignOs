//
//  BackgroundAudioManager.swift
//  Feather
//
//  Created by Nagata Asami on 12/10/25.
//

#if !targetEnvironment(macCatalyst)

import AVFoundation

class BackgroundAudioManager {
	static let shared = BackgroundAudioManager()
	private let _engine = AVAudioEngine()
	private let _lock = NSLock()
	private var _activeReasons: Set<String> = []
	private var _silenceNode: AVAudioSourceNode?

	private init() {
		NotificationCenter.default.addObserver(
			self,
			selector: #selector(handleAudioInterruption(_:)),
			name: AVAudioSession.interruptionNotification,
			object: nil
		)
		NotificationCenter.default.addObserver(
			self,
			selector: #selector(handleMediaServicesReset),
			name: AVAudioSession.mediaServicesWereResetNotification,
			object: nil
		)
	}

	func start(reason: String = "default") {
		_lock.lock()
		defer { _lock.unlock() }
		let wasEmpty = _activeReasons.isEmpty
		_activeReasons.insert(reason)
		guard wasEmpty || !_engine.isRunning else { return }
		startEngineLocked()
	}

	func stop(reason: String = "default") {
		_lock.lock()
		defer { _lock.unlock() }
		_activeReasons.remove(reason)
		guard _activeReasons.isEmpty else { return }
		if _engine.isRunning {
			_engine.stop()
		}
		try? AVAudioSession.sharedInstance().setActive(false)
	}

	private func startEngineLocked() {
		do {
			let session = AVAudioSession.sharedInstance()
			try session.setCategory(.playback, options: [.mixWithOthers])
			try session.setActive(true)
			if _silenceNode == nil {
				let silence = AVAudioSourceNode { _, _, _, audioBufferList -> OSStatus in
					let ablPointer = UnsafeMutableAudioBufferListPointer(audioBufferList)
					for buffer in ablPointer {
						memset(buffer.mData, 0, Int(buffer.mDataByteSize))
					}
					return noErr
				}
				_engine.attach(silence)
				_engine.connect(silence, to: _engine.mainMixerNode, format: nil)
				_silenceNode = silence
			}
			if !_engine.isRunning {
				try _engine.start()
			}
		} catch {
			print("failed to start engine:", error)
		}
	}

	@objc private func handleAudioInterruption(_ notification: Notification) {
		guard
			let info = notification.userInfo,
			let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
			let type = AVAudioSession.InterruptionType(rawValue: rawType),
			type == .ended
		else { return }
		_lock.lock()
		defer { _lock.unlock() }
		guard !_activeReasons.isEmpty else { return }
		startEngineLocked()
	}

	@objc private func handleMediaServicesReset() {
		_lock.lock()
		defer { _lock.unlock() }
		_silenceNode = nil
		guard !_activeReasons.isEmpty else { return }
		startEngineLocked()
	}
}

#endif
