//
//  DownloadHeaderView.swift
//  Feather
//
//  Created by samara on 16.05.2025.
//

import SwiftUI
import Combine
import NimbleExtensions

struct DownloadHeaderView: View {
	@ObservedObject var downloadManager: DownloadManager
	@ObservedObject private var signer = AutoSignManager.shared
	@State private var isExpanded = false

	private var allDownloads: [Download] { downloadManager.downloads }
	private var activeSigningCount: Int { (signer.currentJob == nil ? 0 : 1) + signer.queue.count }
	private var totalTaskCount: Int { allDownloads.count + activeSigningCount }

	var body: some View {
		ZStack {
			if totalTaskCount > 0 {
				VStack(spacing: 10) {
					if isExpanded && totalTaskCount > 1 {
						ScrollView {
							VStack(spacing: 12) {
								if let currentJob = signer.currentJob {
									SigningTaskRow(
										title: currentJob.appName ?? currentJob.appIdentifier ?? "应用",
										status: signer.currentPhase.isEmpty ? (currentJob.installOnly ? "正在准备安装…" : "正在签名…") : signer.currentPhase,
										isActive: true
									)
								}
								ForEach(signer.queue) { job in
									Divider()
									SigningTaskRow(
										title: job.appName ?? job.appIdentifier ?? "应用",
										status: job.installOnly ? "等待安装" : "等待签名",
										isActive: false
									)
								}
								ForEach(allDownloads) { download in
									if activeSigningCount > 0 || download.id != allDownloads.first?.id {
										Divider()
									}
									DownloadItemView(download: download)
								}
							}
						}
						.frame(maxHeight: 240)
					} else if let currentJob = signer.currentJob {
						SigningTaskRow(
							title: currentJob.appName ?? currentJob.appIdentifier ?? "应用",
							status: signer.currentPhase.isEmpty ? (currentJob.installOnly ? "正在准备安装…" : "正在签名…") : signer.currentPhase,
							isActive: true
						)
					} else if let firstDownload = allDownloads.first {
						DownloadItemView(download: firstDownload)
					} else if let nextJob = signer.queue.first {
						SigningTaskRow(
							title: nextJob.appName ?? nextJob.appIdentifier ?? "应用",
							status: nextJob.installOnly ? "等待安装" : "等待签名",
							isActive: false
						)
					}

					if totalTaskCount > 1 {
						Button {
							withAnimation(.spring()) { isExpanded.toggle() }
						} label: {
							HStack(spacing: 4) {
								Text(isExpanded ? "收起活动队列" : "查看全部 \(totalTaskCount) 项进行中任务")
								Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
							}
							.font(.caption.weight(.semibold))
							.foregroundStyle(.tint)
							.frame(maxWidth: .infinity, minHeight: 28, alignment: .trailing)
						}
						.buttonStyle(.plain)
					}
				}
				.padding(.horizontal, 16)
				.padding(.vertical, 8)
				.background {
					ZStack {
						RoundedRectangle(cornerRadius: 22, style: .continuous)
							.fill(.regularMaterial)
						RoundedRectangle(cornerRadius: 22, style: .continuous)
							.strokeBorder(.quaternary, lineWidth: 0.5)
					}
				}
				.padding(.horizontal, 12)
				.transition(.move(edge: .top).combined(with: .opacity))
			}
		}
		.animation(.spring(), value: totalTaskCount)
		.onChange(of: totalTaskCount) { _, count in
			if count <= 1 { isExpanded = false }
		}
	}
}

private struct SigningTaskRow: View {
	let title: String
	let status: String
	let isActive: Bool

	var body: some View {
		HStack(spacing: 10) {
			if isActive {
				ProgressView()
			} else {
				Image(systemName: "clock")
					.font(.subheadline)
					.foregroundStyle(.secondary)
			}
			VStack(alignment: .leading, spacing: 2) {
				Text(title)
					.font(.subheadline.weight(.semibold))
					.lineLimit(1)
				Text(status)
					.font(.caption)
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}
			Spacer(minLength: 0)
		}
		.padding(.vertical, 2)
	}
}

struct DownloadItemView: View {
    @ObservedObject var download: Download
    var body: some View { DownloadProgressContent(download: download, showFileName: true) }
}
