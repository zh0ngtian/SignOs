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
	@State private var isExpanded = false

	var body: some View {
		let downloads = downloadManager.manualDownloads
		ZStack {
			if !downloads.isEmpty {
				VStack(spacing: 10) {
					if isExpanded && downloads.count > 1 {
						ScrollView {
							VStack(spacing: 12) {
								ForEach(downloads) { download in
									DownloadItemView(download: download)
									if download.id != downloads.last?.id {
										Divider()
									}
								}
							}
						}
						.frame(maxHeight: 240)
					} else if let firstDownload = downloads.first {
						DownloadItemView(download: firstDownload)
					}

					if downloads.count > 1 {
						Button {
							withAnimation(.spring()) { isExpanded.toggle() }
						} label: {
							HStack(spacing: 4) {
								Text(isExpanded ? "收起下载队列" : "查看全部 \(downloads.count) 个下载任务")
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
		.animation(.spring(), value: downloads.count)
		.onChange(of: downloads.count) { _, count in
			if count <= 1 { isExpanded = false }
		}
	}
}

struct DownloadItemView: View {
    @ObservedObject var download: Download
    var body: some View { DownloadProgressContent(download: download, showFileName: true) }
}
