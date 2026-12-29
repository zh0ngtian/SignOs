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

	private init() {}

	func start(reason: String = "default") {
		_lock.lock()
		defer { _lock.unlock() }
		let wasEmpty = _activeReasons.isEmpty
		_activeReasons.insert(reason)
		guard wasEmpty || !_engine.isRunning else { return }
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
}

#endif
