import Foundation

struct MailInput {
    let subject: String
    let body: String
    var messageID: String? = nil

    func hasSameText(as other: MailInput) -> Bool {
        subject.utf8.elementsEqual(other.subject.utf8) && body.utf8.elementsEqual(other.body.utf8)
    }

    var excerpt: String {
        subject.isEmpty ? String(body.prefix(100)).split(whereSeparator: { $0.isWhitespace }).joined(separator:" ") : subject
    }
}

// Accessed on the main thread. A model request belongs to its source even while its panel is hidden.
final class MailRecord {
    let target: InlineTarget
    let input: MailInput
    var preferred: MailTask
    var answers: [MailTask:String] = [:]
    var pending: Set<MailTask> = []

    init(target: InlineTarget, input: MailInput) {
        self.target = target
        self.input = input
        preferred = target.isCompose ? .rewrite : .translate
    }

    func matches(_ other: InlineTarget, input otherInput: MailInput) -> Bool {
        guard target.anchor.pid == other.anchor.pid, target.isCompose == other.isCompose else { return false }
        let sameTarget: Bool
        if target.isCompose {
            sameTarget = CFEqual(target.anchor.window, other.anchor.window)
        } else if input.messageID != nil || otherInput.messageID != nil {
            sameTarget = input.messageID == otherInput.messageID
        } else if let card = target.card, let otherCard = other.card {
            sameTarget = card.matchesDocument(otherCard)
        } else {
            sameTarget = target.matches(other)
        }
        return sameTarget && input.hasSameText(as:otherInput)
    }
}

final class ResultHistory {
    private var records: [MailRecord] = []
    private let capacity = 8

    func record(for target: InlineTarget, input: MailInput) -> MailRecord {
        let record: MailRecord
        if let index = records.firstIndex(where: { $0.matches(target, input:input) }) {
            record = records.remove(at:index)
        } else {
            record = MailRecord(target:target, input:input)
        }
        records.insert(record, at:0)
        trim()
        return record
    }

    func latestDraft(in target: InlineTarget) -> MailRecord? {
        records.first {
            $0.target.isCompose && $0.target.anchor.pid == target.anchor.pid &&
                CFEqual($0.target.anchor.window, target.anchor.window) &&
                ($0.answers[.rewrite] != nil || $0.pending.contains(.rewrite))
        }
    }

    func trim() {
        // Keep active jobs discoverable until completion even if the user opens many messages.
        while records.count > capacity,
              let index = records.indices.last(where: { $0 != 0 && records[$0].pending.isEmpty }) {
            records.remove(at:index)
        }
    }
}
