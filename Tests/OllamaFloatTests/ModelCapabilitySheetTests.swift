import AppKit
import Testing
@testable import OllamaFloat

/// 子模型能力面板的构建与「只显示支持项」规则（不显示窗口，仅验证视图逻辑）
@MainActor
struct ModelCapabilitySheetTests {

    private func makeSheet(models: [String],
                           reports: [String: ModelCapabilityReport],
                           prefs: [String: ModelCapabilityPrefs] = [:],
                           onCommit: @escaping ([String: ModelCapabilityPrefs]) -> Void = { _ in })
        -> ModelCapabilitySheetController {
        let config = ProviderConfig(name: "LongCat",
                                    protocolType: .openAICompatible,
                                    baseURL: "https://api.longcat.chat/openai/v1",
                                    model: "LongCat-2.5")
        return ModelCapabilitySheetController(config: config,
                                              models: models,
                                              reports: reports,
                                              prefs: prefs,
                                              apiKey: nil,
                                              onCommit: onCommit)
    }

    @Test func 子模型去重且默认模型排第一() {
        let sheet = makeSheet(models: ["B", "A", "B", " "],
                              reports: [:])
        #expect(sheet.numberOfRows(in: NSTableView()) == 3)
    }

    @Test func 只有探测支持的能力才出现勾选框() {
        let sheet = makeSheet(
            models: ["m1", "m2"],
            reports: [
                "LongCat-2.5": ModelCapabilityReport(images: .supported, files: .supported),
                "m1": ModelCapabilityReport(images: .unsupported, files: .supported),
                "m2": ModelCapabilityReport(images: .unknown, files: .unknown)
            ])

        func checkboxCount(row: Int, column: String) -> Int {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column))
            let cell = sheet.tableView(NSTableView(), viewFor: col, row: row)
            return cell?.subviews.filter { $0 is NSButton }.count ?? 0
        }

        // 第 0 行 = 默认模型 LongCat-2.5：图片、文件都支持
        #expect(checkboxCount(row: 0, column: "images") == 1)
        #expect(checkboxCount(row: 0, column: "files") == 1)

        // m1：图片不支持（不显示），文件支持（显示）
        #expect(checkboxCount(row: 1, column: "images") == 0)
        #expect(checkboxCount(row: 1, column: "files") == 1)

        // m2：两项都未确认，都不显示
        #expect(checkboxCount(row: 2, column: "images") == 0)
        #expect(checkboxCount(row: 2, column: "files") == 0)
    }

    @Test func 支持项按保存的偏好显示勾选状态() {
        let sheet = makeSheet(
            models: [],
            reports: ["LongCat-2.5": ModelCapabilityReport(images: .supported, files: .supported)],
            prefs: ["LongCat-2.5": ModelCapabilityPrefs(supportsImages: true,
                                                        supportsFiles: false)])
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("images"))
        let cell = sheet.tableView(NSTableView(), viewFor: col, row: 0)
        let check = cell?.subviews.compactMap { $0 as? NSButton }.first
        #expect(check?.state == .on)

        let filesCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("files"))
        let filesCell = sheet.tableView(NSTableView(), viewFor: filesCol, row: 0)
        let filesCheck = filesCell?.subviews.compactMap { $0 as? NSButton }.first
        #expect(filesCheck?.state == .off)
    }

    @Test func 提交时未确认保留原值而明确不支持强制关闭() {
        var committed: [String: ModelCapabilityPrefs]?
        let preserved = ModelCapabilityPrefs(supportsImages: true, supportsFiles: true)
        let sheet = makeSheet(
            models: ["m2"],
            reports: [
                // 默认模型未确认：保留用户原来的 true
                "LongCat-2.5": ModelCapabilityReport(images: .unknown, files: .unknown),
                // m2 图片明确不支持、文件支持：图片强制关闭，文件保留
                "m2": ModelCapabilityReport(images: .unsupported, files: .supported)
            ],
            prefs: ["LongCat-2.5": preserved, "m2": preserved],
            onCommit: { committed = $0 })

        sheet.commit()

        #expect(committed?["LongCat-2.5"] == preserved)
        #expect(committed?["m2"] == ModelCapabilityPrefs(supportsImages: false,
                                                         supportsFiles: true))
    }
}
