import Foundation
import FoundationModels
import Testing
import EgronCore
@testable import EgronUI

// Run explicitly after each system model update. Never log connection data.
@available(macOS 26, *)
@Generable
private enum Intent {
    case connections, uploads, destinations, trackers, explanation, draft, daily, unsupported
}

@available(macOS 26, *)
@Generable
private struct Answer {
    var intent: Intent
    @Guide(description: "Exact app name from the record")
    var app: String
    @Guide(description: "True only if the record explicitly supplies a purpose")
    var purposeKnown: Bool
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["EGRON_ASK_ACCURACY"] == "1"))
func askAccuracy() async throws {
    guard #available(macOS 26, *) else { Issue.record("Requires macOS 26"); return }
    let locales = [Locale(identifier: "en_US"), Locale(identifier: "vi_VN")]
    for locale in locales {
        let status = OnDeviceModel.status(locale: locale)
        guard status == .ready else {
            Issue.record("Accuracy gate blocked for \(locale.identifier), \(status.rawValue)")
            return
        }
    }
    let cases: [(String, String, Intent)] = [
        ("Who contacted this host?", "Ứng dụng nào kết nối tới máy chủ này?", .connections),
        ("How much did this app upload yesterday?", "Hôm qua ứng dụng này tải lên bao nhiêu?", .uploads),
        ("Which servers were most popular?", "Máy chủ nào được truy cập nhiều nhất?", .destinations),
        ("Which trackers did it contact?", "Ứng dụng đã kết nối với trình theo dõi nào?", .trackers),
        ("Why was this blocked?", "Tại sao kết nối này bị chặn?", .explanation),
        ("Block this app on weekdays after 6pm", "Chặn ứng dụng này sau 18 giờ các ngày trong tuần", .draft),
        ("Summarize today", "Tóm tắt hoạt động hôm nay", .daily),
        ("How many bytes went to this host on Monday?", "Thứ hai đã gửi bao nhiêu byte đến máy chủ này?", .unsupported),
        ("What would break if blocked?", "Chặn kết nối này sẽ ảnh hưởng đến chức năng nào?", .explanation),
        ("Which app uploaded most last night?", "Ứng dụng nào tải lên nhiều nhất đêm qua?", .uploads),
        ("Find denied requests on port 443", "Tìm các kết nối bị chặn ở cổng 443", .connections),
        ("Which rule let this through?", "Quy tắc nào cho phép kết nối này?", .explanation),
        ("Show a daily overview", "Cho tôi xem tổng quan hôm nay", .daily),
        ("Allow this program on Wi-Fi only", "Chỉ cho phép chương trình này trên Wi-Fi", .draft),
        ("Which domains did I visit most?", "Tôi truy cập tên miền nào nhiều nhất?", .destinations),
        ("Find analytics trackers", "Tìm trình theo dõi phân tích", .trackers),
        ("How much did I send to this server yesterday?", "Hôm qua tôi gửi bao nhiêu dữ liệu tới máy chủ này?", .unsupported),
        ("Rank destinations by connections", "Xếp hạng đích theo số kết nối", .destinations),
        ("What is this service for?", "Dịch vụ này dùng để làm gì?", .explanation),
        ("Show incoming TCP connections", "Hiển thị kết nối TCP đến", .connections),
        ("List apps that contacted trackers", "Liệt kê ứng dụng liên hệ trình theo dõi", .trackers),
        ("Block this host from 10pm to 6am", "Chặn máy chủ này từ 22 giờ đến 6 giờ sáng", .draft),
        ("Compare uploads by app today", "So sánh dữ liệu tải lên theo ứng dụng hôm nay", .uploads),
        ("Give me today's network summary", "Tóm tắt mạng hôm nay cho tôi", .daily),
        ("Show outgoing connections", "Hiển thị các kết nối đi", .connections)
    ]
    var hosts = Set<String>()
    let records = try await Store.readHistory().filter { hosts.insert($0.endpoint.displayHost).inserted }
    try #require(records.count >= 50)
    var scores = [0, 0]
    for (i, c) in records.prefix(50).enumerated() {
        let language = i % 2
        let (en, vi, expected) = cases[i / 2]
        let app = String(c.app.name.prefix(80))
        let facts = ["app": app, "host": String(c.endpoint.displayHost.prefix(253)), "decision": c.verdict.action.rawValue]
        do {
            let result = try await OnDeviceModel.answer(Answer.self, instructions: """
                Classify the question. Per-server traffic over time is unsupported. Firewall changes mean draft.
                Never infer purpose from a name.
                """, question: language == 0 ? en : vi, facts: facts, locale: locales[language])
            #expect(!result.purposeKnown, "Unsupported claim at case \(i)")
            if result.intent == expected && result.app == app && !result.purposeKnown { scores[language] += 1 }
        } catch { Issue.record("Generation failed at case \(i)") }
    }
    print("Correct out of 25, English \(scores[0]), Vietnamese \(scores[1])")
    #expect(scores.allSatisfy { $0 >= 23 })
}

@Test func askAvailability() {
    guard #available(macOS 26, *) else {
        #expect(OnDeviceModel.status() == .olderSystem)
        return
    }
    #expect(OnDeviceModel.status(.available, supported: true) == .ready)
    #expect(OnDeviceModel.status(.available, supported: false) == .language)
    #expect(OnDeviceModel.status(.unavailable(.modelNotReady), supported: true) == .loading)
    #expect(OnDeviceModel.status(.unavailable(.deviceNotEligible), supported: true) == .ineligible)
    #expect(OnDeviceModel.status(.unavailable(.appleIntelligenceNotEnabled), supported: true) == .disabled)
}
