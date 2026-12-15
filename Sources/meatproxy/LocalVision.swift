import Foundation
import Vision

/// Exact text commands only. Ambiguous results never become a guessed click.
struct LabelRequest: Equatable {
    let kind: Action.Kind
    let label: String

    init?(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes: [(String, Action.Kind)] = [
            ("highlight ", .mark), ("click on ", .click), ("click ", .click),
            ("evidenzia ", .mark), ("mostrami dove si trova ", .mark),
            ("clicca su ", .click), ("fai clic su ", .click), ("clicca ", .click),
        ]
        guard let (prefix, op) = prefixes.first(where: { prompt.lowercased().hasPrefix($0.0) }) else {
            return nil
        }
        let value = String(prompt.dropFirst(prefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "“”«»\"")))
        guard !value.isEmpty, value.count <= 65 else { return nil }
        label = value
        kind = op
    }

    func find(in image: CGImage) async throws -> Action? {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US", "it-IT"]
            request.minimumTextHeight = 0.006
            try VNImageRequestHandler(cgImage: image).perform([request])
            let matches =
                request.results?.filter { item in
                    guard let text = item.topCandidates(1).first, text.confidence >= 0.5 else { return false }
                    let normalized = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    return normalized.compare(label, options: [.caseInsensitive, .widthInsensitive])
                        == .orderedSame
                } ?? []
            guard matches.count < 2 else { return nil }
            guard let box = matches.first?.boundingBox else { return nil }
            return Action(
                op: kind, x: Int(box.midX * CGFloat(image.width)),
                y: Int((1 - box.midY) * CGFloat(image.height)), value: label)
        }.value
    }
}
