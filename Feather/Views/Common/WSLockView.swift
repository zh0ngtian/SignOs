//
//  WSLockView.swift
//  Feather
//
//  Biometric lock screen.
//

import SwiftUI
import LocalAuthentication

struct WSLockView: View {
	let onUnlock: () -> Void

	@State private var _isAuthenticating = false
	@State private var _authUnavailableMessage: String?
	@State private var _lastFailureMessage: String?

	var body: some View {
		ZStack {
			Color(uiColor: .systemBackground)
				.ignoresSafeArea()

			VStack(spacing: 18) {
				Image(systemName: "lock.shield.fill")
					.font(.system(size: 56, weight: .light))
					.foregroundStyle(.tint)

				Text("SignOs 已锁定")
					.font(.title2.weight(.bold))

				Text(_authUnavailableMessage ?? _lastFailureMessage ?? "请验证身份以继续使用。")
					.font(.subheadline)
					.foregroundStyle(_authUnavailableMessage != nil ? .orange : .secondary)
					.multilineTextAlignment(.center)

				if _authUnavailableMessage != nil {
					Button {
						UserDefaults.standard.set(false, forKey: "SignOs.biometricLock")
						onUnlock()
					} label: {
						Text("关闭应用锁并进入")
							.font(.headline)
							.foregroundStyle(.white)
							.padding(.horizontal, 28)
							.frame(minHeight: 50)
							.background(
								RoundedRectangle(cornerRadius: 16, style: .continuous)
									.fill(.tint)
							)
					}
					.buttonStyle(.plain)
					.padding(.top, 8)
				} else {
					Button {
						_authenticate()
					} label: {
						HStack(spacing: 8) {
							Image(systemName: "faceid")
							Text("解锁")
								.font(.headline)
						}
						.foregroundStyle(.white)
						.padding(.horizontal, 32)
						.frame(minHeight: 50)
						.background(
							RoundedRectangle(cornerRadius: 16, style: .continuous)
								.fill(.tint)
						)
					}
					.buttonStyle(.plain)
					.padding(.top, 8)
					.disabled(_isAuthenticating)
				}
			}
			.padding(32)
		}
		.onAppear { _authenticate() }
	}

	private func _authenticate() {
		guard !_isAuthenticating else { return }

		let context = LAContext()
		var error: NSError?
		guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
			_authUnavailableMessage = "当前设备未启用面容 ID、触控 ID 或锁屏密码，无法进行身份验证。"
			return
		}

		_authUnavailableMessage = nil
		_lastFailureMessage = nil
		_isAuthenticating = true
		context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: .localized("Unlock SignOs")) { success, evalError in
			DispatchQueue.main.async {
				_isAuthenticating = false
				if success {
					onUnlock()
				} else if let evalError {
					let code = (evalError as NSError).code
					if code == LAError.passcodeNotSet.rawValue || code == LAError.biometryNotAvailable.rawValue {
						_authUnavailableMessage = "当前设备未启用面容 ID、触控 ID 或锁屏密码，无法进行身份验证。"
					} else {
						_lastFailureMessage = evalError.localizedDescription
					}
				}
			}
		}
	}
}
