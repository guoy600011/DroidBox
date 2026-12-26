import Foundation
import AppKit
import CoreGraphics

/// 自动追踪正在运行的 Android Emulator 窗口坐标与尺寸，供透明键鼠映射悬浮层精准吸附
final class EmulatorWindowTracker {
    struct TrackedWindow: Equatable {
        let windowNumber: Int
        let ownerPID: pid_t
        let title: String
        let appKitFrame: CGRect // macOS 左下角坐标系，可直接赋给 NSWindow.setFrame
        let isEmulatorFrontmost: Bool
    }

    /// 查找指定模拟器（或任意运行中的 Android Emulator）窗口位置
    func findEmulatorWindow(matchingName avdHint: String? = nil) -> TrackedWindow? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let primaryScreenHeight = NSScreen.screens.first?.frame.height ?? 1080

        var bestMatch: TrackedWindow?
        for info in list {
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else { continue }

            let title = (info[kCGWindowName as String] as? String) ?? ""
            let ownerLower = owner.lowercased()
            let isTarget = ownerLower.contains("scrcpy") ||
                           ownerLower.contains("droidbox phone") ||
                           ownerLower.contains("droidboxdisplay") ||
                           ownerLower.contains("qemu") ||
                           ownerLower.contains("emulator") ||
                           title.lowercased().contains("android emulator") ||
                           title.contains("- DroidBox")

            // 排除过小的侧边栏工具条窗口，锁定主手机画面窗口
            guard isTarget && cgRect.width >= 260 && cgRect.height >= 260 else { continue }

            // CGWindow 坐标系原点在左上角，转换为 AppKit 左下角坐标系，并扣除 macOS 标题栏高度（约 28pt）
            let titleBarInset: CGFloat = 28
            let contentHeight = max(100, cgRect.height - titleBarInset)
            let appKitY = primaryScreenHeight - (cgRect.origin.y + cgRect.height)
            let appKitFrame = CGRect(
                x: cgRect.origin.x,
                y: appKitY,
                width: cgRect.width,
                height: contentHeight
            )

            let winNum = (info[kCGWindowNumber as String] as? Int) ?? 0
            let tracked = TrackedWindow(
                windowNumber: winNum,
                ownerPID: pid,
                title: title,
                appKitFrame: appKitFrame,
                isEmulatorFrontmost: (frontPID == pid)
            )

            if let hint = avdHint, !hint.isEmpty, title.localizedCaseInsensitiveContains(hint) {
                return tracked
            }
            if bestMatch == nil || tracked.appKitFrame.width * tracked.appKitFrame.height > (bestMatch!.appKitFrame.width * bestMatch!.appKitFrame.height) {
                bestMatch = tracked
            }
        }
        return bestMatch
    }

    /// 列出所有当前屏幕上运行中的 Android Emulator 主窗口（用于多开自动平铺排列）
    func findAllEmulatorWindows() -> [TrackedWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let primaryScreenHeight = NSScreen.screens.first?.frame.height ?? 1080
        var results: [TrackedWindow] = []
        var seenPIDs: Set<pid_t> = []

        for info in list {
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else { continue }

            let title = (info[kCGWindowName as String] as? String) ?? ""
            let ownerLower = owner.lowercased()
            let isTarget = ownerLower.contains("scrcpy") ||
                           ownerLower.contains("droidbox phone") ||
                           ownerLower.contains("droidboxdisplay") ||
                           ownerLower.contains("qemu") ||
                           ownerLower.contains("emulator") ||
                           title.lowercased().contains("android emulator") ||
                           title.contains("- DroidBox")
            guard isTarget && cgRect.width >= 260 && cgRect.height >= 260 else { continue }
            guard !seenPIDs.contains(pid) else { continue }
            seenPIDs.insert(pid)

            let titleBarInset: CGFloat = 28
            let contentHeight = max(100, cgRect.height - titleBarInset)
            let appKitY = primaryScreenHeight - (cgRect.origin.y + cgRect.height)
            let appKitFrame = CGRect(x: cgRect.origin.x, y: appKitY, width: cgRect.width, height: contentHeight)
            let winNum = (info[kCGWindowNumber as String] as? Int) ?? 0
            results.append(TrackedWindow(
                windowNumber: winNum,
                ownerPID: pid,
                title: title,
                appKitFrame: appKitFrame,
                isEmulatorFrontmost: (frontPID == pid)
            ))
        }
        return results
    }

    /// 一键平铺排列所有运行中的多开虚拟机窗口（需要 macOS 辅助功能权限）
    @discardableResult
    func tileAllEmulatorWindows() -> Int {
        let windows = findAllEmulatorWindows()
        guard !windows.isEmpty, let screen = NSScreen.main ?? NSScreen.screens.first else { return 0 }
        let visible = screen.visibleFrame
        let screenHeight = screen.frame.height
        let count = windows.count
        let cols = min(count, count <= 2 ? count : (count <= 4 ? 2 : 3))
        let rows = Int(ceil(Double(count) / Double(cols)))
        let gap: CGFloat = 14

        let cellW = (visible.width - gap * CGFloat(cols + 1)) / CGFloat(cols)
        let cellH = (visible.height - gap * CGFloat(rows + 1)) / CGFloat(rows)

        var arranged = 0
        for (idx, win) in windows.enumerated() {
            let col = idx % cols
            let row = idx / cols
            // 保持优雅手机竖屏比例（不超过格子宽度）
            let targetH = min(cellH, 760)
            let targetW = min(cellW, targetH * 0.48)
            let cgX = visible.origin.x + gap + CGFloat(col) * (cellW + gap) + (cellW - targetW) * 0.5
            let topMenuBarOffset = screenHeight - (visible.origin.y + visible.height)
            let cgY = topMenuBarOffset + gap + CGFloat(row) * (cellH + gap) + (cellH - targetH) * 0.5

            let appElement = AXUIElementCreateApplication(win.ownerPID)
            var axWindowsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &axWindowsRef) == .success,
               let axWindows = axWindowsRef as? [AXUIElement] {
                for axWin in axWindows {
                    var sizeRef: CFTypeRef?
                    var curSize = CGSize.zero
                    if AXUIElementCopyAttributeValue(axWin, kAXSizeAttribute as CFString, &sizeRef) == .success,
                       let szVal = sizeRef {
                        AXValueGetValue(szVal as! AXValue, .cgSize, &curSize)
                    }
                    // 跳过模拟器狭窄侧边工具栏，只排列主手机画面窗
                    if curSize.width < 220 { continue }

                    var pos = CGPoint(x: cgX, y: cgY)
                    var sz = CGSize(width: targetW, height: targetH)
                    if let posVal = AXValueCreate(.cgPoint, &pos) {
                        AXUIElementSetAttributeValue(axWin, kAXPositionAttribute as CFString, posVal)
                    }
                    if let szVal = AXValueCreate(.cgSize, &sz) {
                        AXUIElementSetAttributeValue(axWin, kAXSizeAttribute as CFString, szVal)
                    }
                    arranged += 1
                    break
                }
            }
        }
        return arranged
    }

    /// 采集当前所有运行中 qemu 虚拟机的真实 Mac CPU% 与物理内存占用（MB）
    struct VMResourceUsage: Equatable, Sendable {
        let cpuPercent: Double
        let memoryMB: Int
    }

    func fetchResourceUsageByAVD() async -> [String: VMResourceUsage] {
        let res = await ShellRunner.run(executable: "/bin/ps", arguments: ["-axo", "pcpu,rss,command"])
        var map: [String: VMResourceUsage] = [:]
        for line in res.stdout.components(separatedBy: .newlines) {
            guard line.contains("qemu-system-"), let avdRange = line.range(of: #"-avd\s+([^\s]+)"#, options: .regularExpression) else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 3,
                  let cpu = Double(parts[0]),
                  let rssKB = Int(parts[1]) else { continue }
            let avdToken = String(line[avdRange])
                .replacingOccurrences(of: "-avd", with: "")
                .trimmingCharacters(in: .whitespaces)
            if !avdToken.isEmpty {
                map[avdToken] = VMResourceUsage(cpuPercent: cpu, memoryMB: rssKB / 1024)
            }
        }
        return map
    }
}
