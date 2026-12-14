//
//  BackgroundAudioManager.swift
//  Ksign
//
//  Created by Nagata Asami on 10/10/25.
//
//  Keeps Ofuq running in the background (Settings > App Features > Keep app running in background) by
//  playing silence, mixed with the sound of other apps, while something needs it: a download, an install.
//
//  Ofuq: each user holds its own reason (`hold` / `release`), so one that ends (an install screen closing)
//  no longer stops the silence while another still needs it (a download). The silence starts again after an
//  interruption (a phone call...) and when Ofuq comes back on screen, and the engine is set up only once.
//

import AVFoundation
import UIKit

final class BackgroundAudioManager {
    static let shared = BackgroundAudioManager()

    private var _engine = AVAudioEngine()
	private var _isConnected = false
	/// Why Ofuq must stay awake right now ("downloads", an install screen...).
	private var _reasons = Set<String>()
	/// Another sound (a call...) took the audio: start again when it ends.
	private var _isInterrupted = false
	private var _observers: [NSObjectProtocol] = []

    private init() {
		let center = NotificationCenter.default
		_observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
			self?._interruption(notification)
		})
		_observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
			guard let self else { return }
			// The audio engine is gone with the media services: make a new one.
			self._engine = AVAudioEngine()
			self._isConnected = false
			self._isInterrupted = false
			self._apply()
		})
		_observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
			// The engine stops when the audio route changes (headphones...): start it again.
			self?._apply()
		})
		_observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
			self?._isInterrupted = false
			self?._apply()
		})
	}

	/// True while the silence plays, so Ofuq stays awake in the background.
	var isKeepingAwake: Bool {
		_engine.isRunning
	}

	/// Keeps Ofuq awake for `reason` until `release(reason)`. Main queue.
	func hold(_ reason: String) {
		_reasons.insert(reason)
		_apply()
	}

	/// `reason` no longer needs Ofuq awake. Main queue.
	func release(_ reason: String) {
		guard _reasons.remove(reason) != nil else { return }
		_apply()
	}

	/// The setting changed: starts or stops the silence. Main queue.
	func refresh() {
		_apply()
	}

	private func _apply() {
		if !_reasons.isEmpty && OptionsManager.shared.options.backgroundAudio {
			if !_isInterrupted {
				_start()
			}
		} else {
			_stop()
		}
	}

    private func _start() {
		guard !_engine.isRunning else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)

			if !_isConnected {
				let silence = AVAudioSourceNode { _, _, _, audioBufferList -> OSStatus in
					let ablPointer = UnsafeMutableAudioBufferListPointer(audioBufferList)
					for buffer in ablPointer {
						memset(buffer.mData, 0, Int(buffer.mDataByteSize))
					}
					return noErr
				}
				_engine.attach(silence)
				_engine.connect(silence, to: _engine.mainMixerNode, format: nil)
				_isConnected = true
			}

			_engine.prepare()
            try _engine.start()
        } catch {
            print("failed to start engine:", error)
        }
    }

    private func _stop() {
		guard _engine.isRunning else { return }
        _engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

	private func _interruption(_ notification: Notification) {
		guard
			let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
			let type = AVAudioSession.InterruptionType(rawValue: raw)
		else {
			return
		}

		switch type {
		case .began:
			_isInterrupted = true
		case .ended:
			_isInterrupted = false
			_apply()
		@unknown default:
			break
		}
	}
}
