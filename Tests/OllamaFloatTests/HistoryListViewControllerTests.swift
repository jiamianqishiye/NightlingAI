import AppKit
import Testing
@testable import OllamaFloat

/// 历史列表的数据源行为（不依赖真实窗口显示）
@MainActor
struct HistoryListViewControllerTests {

    private func session(_ title: String, contents: [String] = []) -> ChatSession {
        let messages = contents.isEmpty
            ? [ChatMessage(role: .user, content: title)]
            : contents.map { ChatMessage(role: .user, content: $0) }
        return ChatSession(title: title, messages: messages)
    }

    @Test func 载入后行数与会话数一致() {
        let vc = HistoryListViewController()
        _ = vc.view   // 触发 loadView
        vc.reload([session("A"), session("B"), session("C")])
        #expect(vc.numberOfRows(in: NSTableView()) == 3)
    }

    @Test func 空列表行数为零() {
        let vc = HistoryListViewController()
        _ = vc.view
        vc.reload([])
        #expect(vc.numberOfRows(in: NSTableView()) == 0)
    }

    @Test func 搜索匹配标题和消息内容() {
        let a = session("Swift 学习", contents: ["今天学了 actor"])
        let b = session("购物清单", contents: ["买牛奶", "买面包"])
        let c = session("未命中", contents: ["随便写点"])

        #expect(HistoryListViewController.filter([a, b, c], query: "swift").map(\.title) == ["Swift 学习"])
        // 标题不命中，但正文命中
        #expect(HistoryListViewController.filter([a, b, c], query: "牛奶").map(\.title) == ["购物清单"])
        // 大小写不敏感、忽略首尾空白
        #expect(HistoryListViewController.filter([a, b, c], query: "  ACTOR  ").map(\.title) == ["Swift 学习"])
        // 空查询返回全部
        #expect(HistoryListViewController.filter([a, b, c], query: "   ").count == 3)
        #expect(HistoryListViewController.filter([a, b, c], query: "不存在").isEmpty)
    }
}
