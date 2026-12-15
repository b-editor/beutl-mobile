import Foundation
import SwiftUI

/// A Generative UI card from the desktop agent's `present_ui` tool, as the phone renders it natively.
///
/// Mirrors `AgentUiSurface` in b-editor/beutl `src/Beutl.Agents/AgentUiSurface.cs`: the same node kinds, actions and
/// form fields. The desktop validates surfaces before sending them; this decoder still refuses a newer schema version,
/// an unknown node kind or malformed fields, so the timeline can show the desktop's "Card unavailable" placeholder.
struct AgentUiSurface: Equatable, Sendable {
    var surfaceId: String
    var title: String
    var body: AgentUiNode
    var subtitle: String?
    var badge: String?
    var actions: [AgentUiAction] = []
    var version = 1

    static let unavailable = AgentUiSurface(
        surfaceId: "agent-ui-unavailable",
        title: String(localized: "Card unavailable"),
        body: .text(
            text: String(localized: "This card was created by a newer or unavailable version of Beutl."),
            tone: .secondary))
}

enum AgentUiOrientation: Equatable, Sendable {
    case vertical
    case horizontal
}

enum AgentUiTextTone: Equatable, Sendable {
    case standard
    case secondary
    case caption
    case heading
}

enum AgentUiSeverity: Equatable, Sendable {
    case info
    case success
    case warning
    case error
}

enum AgentUiCompareMode: Equatable, Sendable {
    case split
    case sideBySide
}

enum AgentUiAction: Equatable, Sendable {
    case navigate(label: String, uri: String, primary: Bool)
    case sendPrompt(label: String, prompt: String, primary: Bool)
    case copy(label: String, text: String, primary: Bool)

    var label: String {
        switch self {
        case .navigate(let label, _, _), .sendPrompt(let label, _, _), .copy(let label, _, _): label
        }
    }

    var primary: Bool {
        switch self {
        case .navigate(_, _, let primary), .sendPrompt(_, _, let primary), .copy(_, _, let primary):
            primary
        }
    }
}

struct AgentUiMetricItem: Equatable, Sendable {
    var label: String
    var value: String
    var detail: String?
}

struct AgentUiActionListItem: Equatable, Sendable {
    var title: String
    var detail: String?
    var badge: String?
    var action: AgentUiAction?
}

struct AgentUiPropertyTarget: Equatable, Sendable {
    var objectId: String
    var propertyName: String
    var elementId: String?
    var sceneId: String?
    var label: String?
}

struct AgentUiChoiceOption: Equatable, Sendable {
    var id: String
    var label: String
    var detail: String?
    var image: String?
    var color: String?
    var aspect: String?
}

struct AgentUiOption: Equatable, Sendable {
    var id: String
    var title: String
    var image: String
    var detail: String?
    var badge: String?
    var action: AgentUiAction?
}

struct AgentUiCompareImage: Equatable, Sendable {
    var image: String
    var label: String?
}

struct AgentUiEasingTarget: Equatable, Sendable {
    var objectId: String
    var propertyName: String
    var elementId: String?
    var sceneId: String?
    var keyFrameIndex: Int?
    var keyTimeSeconds: Double?
}

struct AgentUiToolTarget: Equatable, Sendable {
    var objectId: String
    var elementId: String?
    var sceneId: String?
}

struct AgentUiFormNode: Equatable, Sendable {
    var fields: [AgentUiFormField]
    var submitLabel: String?
    var skipLabel: String?
}

struct AgentUiFormField: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case choice(options: [AgentUiChoiceOption], multiple: Bool, defaultValues: [String])
        case number(min: Double, max: Double, step: Double?, unit: String?, defaultValue: Double?)
        case color(defaultValue: String?)
        case palette(defaultValues: [String], maxColors: Int)
        case duration(defaultValue: Double?, min: Double?, max: Double?)
        case font(options: [String], defaultValue: String?)
        case toggle(defaultValue: Bool)
        case text(defaultValue: String?, placeholder: String?, maxLength: Int)
    }

    var id: String
    var label: String
    var help: String?
    var required: Bool
    var kind: Kind
}

struct AgentUiFormResult: Equatable, Sendable {
    var isSkipped: Bool
    var values: JSONValue?
}

indirect enum AgentUiNode: Equatable, Sendable {
    case stack(children: [AgentUiNode], orientation: AgentUiOrientation, spacing: Double)
    case text(text: String, tone: AgentUiTextTone)
    case metrics(items: [AgentUiMetricItem])
    case callout(message: String, severity: AgentUiSeverity, title: String?)
    case actionList(items: [AgentUiActionListItem])
    case divider
    case propertyEditor(targets: [AgentUiPropertyTarget])
    case optionGallery(options: [AgentUiOption])
    case compare(before: AgentUiCompareImage, after: AgentUiCompareImage, mode: AgentUiCompareMode)
    case easing(preset: String?, spline: [Double]?, target: AgentUiEasingTarget?, label: String?)
    case form(AgentUiFormNode)
    case tool(toolId: String, label: String?, followSelection: Bool)
}

extension AgentUiSurface {
    /// Reads a `present_ui` tool output. Returns `(surface, hasPayload)`: a newer or invalid surface gives no surface
    /// but `hasPayload == true`, so the timeline shows the unavailable card.
    static func decodeToolOutput(_ text: String) -> (surface: AgentUiSurface?, hasPayload: Bool) {
        guard let data = text.data(using: .utf8),
              let root = try? JSONDecoder().decode(JSONValue.self, from: data),
              var object = root.jsonObject
        else { return (nil, false) }
        if object["isSuccess"]?.jsonBool == false { return (nil, false) }
        if let value = object["value"]?.jsonObject { object = value }

        let hasEnvelope = object["uiVersion"] != nil || object["surface"] != nil
        if !hasEnvelope {
            // A direct payload: the persisted surface itself. A surface whose version or content this build cannot
            // read still keeps its unavailable row instead of vanishing; unrelated output has no payload.
            if let surface = try? decodeSurface(.object(object)) { return (surface, true) }
            let looksLikeSurface = object["surfaceId"] != nil && object["version"] != nil
            return (nil, looksLikeSurface)
        }
        if let version = object["uiVersion"], version.jsonInt != 1 { return (nil, true) }
        guard let surfaceValue = object["surface"], let surface = try? decodeSurface(surfaceValue)
        else { return (nil, true) }
        return (surface, true)
    }

    static func decodeToolOutput(parts: [RemoteToolOutputPart]) -> (surface: AgentUiSurface?, hasPayload: Bool) {
        let text = parts.compactMap(\.text).first { !$0.isEmpty }
        guard let text else { return (nil, false) }
        return decodeToolOutput(text)
    }

    static func decodeToolOutput(_ output: RemoteToolOutput) -> (surface: AgentUiSurface?, hasPayload: Bool) {
        decodeToolOutput(parts: output.outputs)
    }

    private static func decodeSurface(_ value: JSONValue) throws -> AgentUiSurface {
        guard let object = value.jsonObject,
              let surfaceId = object["surfaceId"]?.jsonString,
              let title = object["title"]?.jsonString,
              let body = object["body"],
              let version = object["version"]?.jsonInt
        else { throw AgentUiSurfaceError.invalid }
        guard version == 1 else { throw AgentUiSurfaceError.invalid }
        var state = ParseState()
        let node = try decodeNode(body, state: &state, depth: 1)
        let actions = try (object["actions"]?.jsonArray ?? []).map(decodeAction)
        return AgentUiSurface(
            surfaceId: surfaceId, title: title, body: node, subtitle: object["subtitle"]?.jsonString,
            badge: object["badge"]?.jsonString, actions: actions, version: version)
    }

    private static func decodeNode(_ value: JSONValue, state: inout ParseState, depth: Int) throws -> AgentUiNode {
        guard depth <= 8, let object = value.jsonObject, let kind = object["kind"]?.jsonString
        else { throw AgentUiSurfaceError.invalid }
        state.count += 1
        guard state.count <= 64 else { throw AgentUiSurfaceError.invalid }
        switch kind {
        case "stack":
            let children = try (object["children"]?.jsonArray ?? []).map {
                try decodeNode($0, state: &state, depth: depth + 1)
            }
            let orientation = parseOrientation(object["orientation"]?.jsonString)
            let spacing = object["spacing"]?.jsonDouble ?? 8
            return .stack(children: children, orientation: orientation, spacing: spacing)
        case "text":
            guard let text = object["text"]?.jsonString else { throw AgentUiSurfaceError.invalid }
            return .text(text: text, tone: parseTone(object["tone"]?.jsonString))
        case "metrics":
            let items = try (object["items"]?.jsonArray ?? []).map { item -> AgentUiMetricItem in
                guard let fields = item.jsonObject, let label = fields["label"]?.jsonString,
                      let value = fields["value"]?.jsonString
                else { throw AgentUiSurfaceError.invalid }
                return AgentUiMetricItem(label: label, value: value, detail: fields["detail"]?.jsonString)
            }
            guard !items.isEmpty else { throw AgentUiSurfaceError.invalid }
            return .metrics(items: items)
        case "callout":
            guard let message = object["message"]?.jsonString else { throw AgentUiSurfaceError.invalid }
            return .callout(
                message: message, severity: parseSeverity(object["severity"]?.jsonString),
                title: object["title"]?.jsonString)
        case "actionList":
            let items = try (object["items"]?.jsonArray ?? []).map { item -> AgentUiActionListItem in
                guard let fields = item.jsonObject, let title = fields["title"]?.jsonString
                else { throw AgentUiSurfaceError.invalid }
                return AgentUiActionListItem(
                    title: title, detail: fields["detail"]?.jsonString, badge: fields["badge"]?.jsonString,
                    action: try fields["action"].flatMap { try decodeAction($0) })
            }
            guard !items.isEmpty else { throw AgentUiSurfaceError.invalid }
            return .actionList(items: items)
        case "divider":
            return .divider
        case "propertyEditor":
            let targets = try (object["targets"]?.jsonArray ?? []).map { item -> AgentUiPropertyTarget in
                guard let fields = item.jsonObject, let objectId = fields["objectId"]?.jsonString,
                      let propertyName = fields["propertyName"]?.jsonString
                else { throw AgentUiSurfaceError.invalid }
                return AgentUiPropertyTarget(
                    objectId: objectId, propertyName: propertyName, elementId: fields["elementId"]?.jsonString,
                    sceneId: fields["sceneId"]?.jsonString, label: fields["label"]?.jsonString)
            }
            guard !targets.isEmpty, targets.count <= 8 else { throw AgentUiSurfaceError.invalid }
            return .propertyEditor(targets: targets)
        case "optionGallery":
            let options = try (object["options"]?.jsonArray ?? []).map { item -> AgentUiOption in
                guard let fields = item.jsonObject, let id = fields["id"]?.jsonString,
                      let title = fields["title"]?.jsonString, let image = fields["image"]?.jsonString
                else { throw AgentUiSurfaceError.invalid }
                return AgentUiOption(
                    id: id, title: title, image: image, detail: fields["detail"]?.jsonString,
                    badge: fields["badge"]?.jsonString, action: try fields["action"].flatMap { try decodeAction($0) })
            }
            guard options.count >= 2, options.count <= 8, Set(options.map(\.id)).count == options.count
            else { throw AgentUiSurfaceError.invalid }
            return .optionGallery(options: options)
        case "compare":
            guard let before = object["before"]?.jsonObject, let after = object["after"]?.jsonObject,
                  let beforeImage = before["image"]?.jsonString, let afterImage = after["image"]?.jsonString
            else { throw AgentUiSurfaceError.invalid }
            return .compare(
                before: AgentUiCompareImage(image: beforeImage, label: before["label"]?.jsonString),
                after: AgentUiCompareImage(image: afterImage, label: after["label"]?.jsonString),
                mode: parseCompareMode(object["mode"]?.jsonString))
        case "easing":
            let spline = object["spline"]?.jsonArray?.compactMap(\.jsonDouble)
            let target = try object["target"].flatMap { value -> AgentUiEasingTarget? in
                guard let fields = value.jsonObject, let objectId = fields["objectId"]?.jsonString,
                      let propertyName = fields["propertyName"]?.jsonString
                else { throw AgentUiSurfaceError.invalid }
                return AgentUiEasingTarget(
                    objectId: objectId, propertyName: propertyName, elementId: fields["elementId"]?.jsonString,
                    sceneId: fields["sceneId"]?.jsonString, keyFrameIndex: fields["keyFrameIndex"]?.jsonInt,
                    keyTimeSeconds: fields["keyTimeSeconds"]?.jsonDouble)
            }
            guard object["preset"]?.jsonString != nil || spline?.count == 4 || target != nil
            else { throw AgentUiSurfaceError.invalid }
            return .easing(
                preset: object["preset"]?.jsonString, spline: spline, target: target,
                label: object["label"]?.jsonString)
        case "form":
            let fields = try (object["fields"]?.jsonArray ?? []).map(decodeField)
            guard !fields.isEmpty, fields.count <= 8, Set(fields.map(\.id)).count == fields.count
            else { throw AgentUiSurfaceError.invalid }
            return .form(AgentUiFormNode(
                fields: fields, submitLabel: object["submitLabel"]?.jsonString,
                skipLabel: object["skipLabel"]?.jsonString))
        case "tool":
            guard let toolId = object["toolId"]?.jsonString,
                  ["color_scopes", "audio_visualizer", "color_grading"].contains(toolId)
            else { throw AgentUiSurfaceError.invalid }
            return .tool(
                toolId: toolId, label: object["label"]?.jsonString,
                followSelection: object["followSelection"]?.jsonBool ?? false)
        default:
            throw AgentUiSurfaceError.invalid
        }
    }

    private static func decodeField(_ value: JSONValue) throws -> AgentUiFormField {
        guard let object = value.jsonObject, let type = object["type"]?.jsonString,
              let id = object["id"]?.jsonString, let label = object["label"]?.jsonString
        else { throw AgentUiSurfaceError.invalid }
        let help = object["help"]?.jsonString
        let required = object["required"]?.jsonBool ?? false
        let kind: AgentUiFormField.Kind
        switch type {
        case "choice":
            let options = try (object["options"]?.jsonArray ?? []).map { item -> AgentUiChoiceOption in
                guard let fields = item.jsonObject, let optionId = fields["id"]?.jsonString,
                      let optionLabel = fields["label"]?.jsonString
                else { throw AgentUiSurfaceError.invalid }
                return AgentUiChoiceOption(
                    id: optionId, label: optionLabel, detail: fields["detail"]?.jsonString,
                    image: fields["image"]?.jsonString, color: fields["color"]?.jsonString,
                    aspect: fields["aspect"]?.jsonString)
            }
            guard options.count >= 2, options.count <= 12, Set(options.map(\.id)).count == options.count
            else { throw AgentUiSurfaceError.invalid }
            let defaults: [String]
            switch object["default"] {
            case .string(let id)?: defaults = [id]
            case .array(let values)?: defaults = values.compactMap(\.jsonString)
            default: defaults = []
            }
            kind = .choice(options: options, multiple: object["multiple"]?.jsonBool ?? false, defaultValues: defaults)
        case "number":
            let limit = 1_000_000_000.0
            guard let min = object["min"]?.jsonDouble, let max = object["max"]?.jsonDouble,
                  min.isFinite, max.isFinite, abs(min) <= limit, abs(max) <= limit, min < max
            else { throw AgentUiSurfaceError.invalid }
            let step = object["step"]?.jsonDouble
            if let step {
                guard step.isFinite, step > 0, step <= max - min, ((max - min) / step).isFinite else {
                    throw AgentUiSurfaceError.invalid
                }
            }
            let defaultValue = object["default"]?.jsonDouble
            if let defaultValue {
                guard defaultValue.isFinite, defaultValue >= min, defaultValue <= max
                else { throw AgentUiSurfaceError.invalid }
            }
            let unit = object["unit"]?.jsonString
            if let unit {
                guard !unit.trimmingCharacters(in: .whitespaces).isEmpty, unit.count <= 16
                else { throw AgentUiSurfaceError.invalid }
            }
            kind = .number(min: min, max: max, step: step, unit: unit, defaultValue: defaultValue)
        case "color":
            kind = .color(defaultValue: object["default"]?.jsonString)
        case "palette":
            kind = .palette(
                defaultValues: object["default"]?.jsonArray?.compactMap(\.jsonString) ?? [],
                maxColors: min(max(object["maxColors"]?.jsonInt ?? 5, 1), 12))
        case "duration":
            let defaultValue = object["default"]?.jsonDouble
            let min = object["min"]?.jsonDouble
            let max = object["max"]?.jsonDouble
            func isSeconds(_ value: Double?) -> Bool {
                guard let value else { return true }
                return value.isFinite && value >= 0 && value <= 86400
            }
            guard isSeconds(min), isSeconds(max), isSeconds(defaultValue) else {
                throw AgentUiSurfaceError.invalid
            }
            if let min, let max, min >= max { throw AgentUiSurfaceError.invalid }
            if let defaultValue, defaultValue < (min ?? 0) || defaultValue > (max ?? .greatestFiniteMagnitude) {
                throw AgentUiSurfaceError.invalid
            }
            kind = .duration(defaultValue: defaultValue, min: min, max: max)
        case "font":
            let options = object["options"]?.jsonArray?.compactMap(\.jsonString) ?? []
            guard options.count >= 2, options.count <= 12 else { throw AgentUiSurfaceError.invalid }
            kind = .font(options: options, defaultValue: object["default"]?.jsonString)
        case "toggle":
            kind = .toggle(defaultValue: object["default"]?.jsonBool ?? false)
        case "text":
            kind = .text(
                defaultValue: object["default"]?.jsonString, placeholder: object["placeholder"]?.jsonString,
                maxLength: min(max(object["maxLength"]?.jsonInt ?? 200, 1), 1000))
        default:
            throw AgentUiSurfaceError.invalid
        }
        return AgentUiFormField(id: id, label: label, help: help, required: required, kind: kind)
    }

    private static func decodeAction(_ value: JSONValue) throws -> AgentUiAction {
        guard let object = value.jsonObject, let type = object["type"]?.jsonString,
              let label = object["label"]?.jsonString
        else { throw AgentUiSurfaceError.invalid }
        let primary = object["primary"]?.jsonBool ?? false
        switch type {
        case "navigate":
            guard let uri = object["uri"]?.jsonString else { throw AgentUiSurfaceError.invalid }
            return .navigate(label: label, uri: uri, primary: primary)
        case "sendPrompt":
            guard let prompt = object["prompt"]?.jsonString else { throw AgentUiSurfaceError.invalid }
            return .sendPrompt(label: label, prompt: prompt, primary: primary)
        case "copy":
            guard let text = object["text"]?.jsonString else { throw AgentUiSurfaceError.invalid }
            return .copy(label: label, text: text, primary: primary)
        default:
            throw AgentUiSurfaceError.invalid
        }
    }

    private static func parseOrientation(_ value: String?) -> AgentUiOrientation {
        value == "horizontal" ? .horizontal : .vertical
    }

    private static func parseTone(_ value: String?) -> AgentUiTextTone {
        switch value {
        case "secondary": .secondary
        case "caption": .caption
        case "heading": .heading
        default: .standard
        }
    }

    private static func parseSeverity(_ value: String?) -> AgentUiSeverity {
        switch value {
        case "success": .success
        case "warning": .warning
        case "error": .error
        default: .info
        }
    }

    private static func parseCompareMode(_ value: String?) -> AgentUiCompareMode {
        value == "sideBySide" ? .sideBySide : .split
    }

    private struct ParseState {
        var count = 0
    }
}

private enum AgentUiSurfaceError: Error {
    case invalid
}

extension JSONValue {
    var jsonObject: [String: JSONValue]? {
        if case .object(let value) = self { return value } else { return nil }
    }

    var jsonArray: [JSONValue]? {
        if case .array(let value) = self { return value } else { return nil }
    }

    var jsonString: String? {
        if case .string(let value) = self { return value } else { return nil }
    }

    var jsonBool: Bool? {
        if case .bool(let value) = self { return value } else { return nil }
    }

    var jsonInt: Int? {
        switch self {
        case .integer(let value): Int(exactly: value)
        case .number(let value) where value.isFinite && value.rounded() == value: Int(exactly: value)
        default: nil
        }
    }

    var jsonDouble: Double? {
        switch self {
        case .integer(let value): Double(value)
        case .number(let value): value
        default: nil
        }
    }

    var jsonStringArray: [String]? {
        jsonArray?.compactMap(\.jsonString)
    }

    static func objectValue(_ pairs: [(String, JSONValue)]) -> JSONValue {
        .object(Dictionary(uniqueKeysWithValues: pairs))
    }
}

/// Answers and prompt text for card forms, matching `AgentFormAnswers` on the desktop.
enum AgentUiFormAnswers {
    static func optionPrompt(option: AgentUiOption, surfaceTitle: String) -> String {
        String(localized: "Apply option “\(option.title)” (id: \(option.id)) from “\(surfaceTitle)”.")
    }

    static func submitPrompt(title: String, form: AgentUiFormNode, values: [String: JSONValue],
                             frameRate: PreviewFrameRate) -> String
    {
        var lines = [String(localized: "My answers to “\(title)”:")]
        let object = JSONValue.object(values)
        for field in form.fields {
            if let answer = format(field: field, values: object, frameRate: frameRate) {
                lines.append("- \(field.label): \(answer)")
            }
        }
        lines.append("")
        lines.append("```json")
        lines.append(prettyJSON(object))
        lines.append("```")
        return lines.joined(separator: "\n")
    }

    static func skipPrompt(title: String) -> String {
        String(localized: "I skipped “\(title)” without answering.")
    }

    static func format(field: AgentUiFormField, values: JSONValue, frameRate: PreviewFrameRate) -> String? {
        guard let object = values.jsonObject, let value = object[field.id], value != .null else { return nil }
        switch (field.kind, value) {
        case (.choice(let options, _, _), .string(let id)):
            return options.first { $0.id == id }?.label ?? id
        case (.choice(let options, _, _), .array(let items)):
            let labels = items.compactMap { item -> String? in
                guard case .string(let id) = item else { return nil }
                return options.first { $0.id == id }?.label ?? id
            }
            return labels.isEmpty ? nil : labels.joined(separator: ", ")
        case (.number(let min, _, let step, let unit, _), let number):
            guard let number = number.jsonDouble else { return nil }
            return numberText(number, min: min, step: step, unit: unit)
        case (.color, .string(let value)), (.palette, .string(let value)):
            return value
        case (.palette, .array(let items)):
            let values = items.compactMap(\.jsonString)
            return values.isEmpty ? nil : values.joined(separator: ", ")
        case (.duration, let number):
            guard let seconds = number.jsonDouble, seconds.isFinite, seconds >= 0, seconds <= 86400
            else { return nil }
            return PreviewTimecode.format(seconds, rate: frameRate, showsHours: true)
        case (.font, .string(let value)):
            return value
        case (.text, .string(let value)):
            return value.isEmpty ? nil : value
        case (.toggle, .bool(let value)):
            return value ? String(localized: "On") : String(localized: "Off")
        default:
            return nil
        }
    }

    static func numberText(_ value: Double, min: Double, step: Double?, unit: String?) -> String {
        let places = step.map { max(decimals($0), decimals(min)) } ?? 3
        let text = String(format: "%.\(places)f", value)
        guard let unit else { return text }
        return unit == "%" || unit == "°" ? text + unit : text + " " + unit
    }

    static func decimals(_ value: Double) -> Int {
        let rounded = value.rounded()
        if abs(value - rounded) < 1e-12 { return 0 }
        let text = String(value)
        guard let point = text.firstIndex(of: ".") else { return 0 }
        return min(6, text.distance(from: text.index(after: point), to: text.endIndex))
    }

    static func parseDuration(_ text: String, frameRate: PreviewFrameRate) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var number = trimmed
        if number.hasSuffix("s") || number.hasSuffix("S") {
            number = String(number.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if let value = Double(number), value.isFinite, value >= 0 { return value }
        if number.hasSuffix("f") || number.hasSuffix("F") {
            let framesText = String(number.dropLast())
            if let frames = Double(framesText), frames.isFinite, frames >= 0 {
                return frames / max(frameRate.framesPerSecond, 1)
            }
        }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]) {
            return minutes >= 0 && seconds >= 0 ? minutes * 60 + seconds : nil
        }
        if parts.count == 3, let hours = Double(parts[0]), let minutes = Double(parts[1]),
           let seconds = Double(parts[2])
        {
            return hours >= 0 && minutes >= 0 && seconds >= 0 ? hours * 3600 + minutes * 60 + seconds : nil
        }
        if parts.count == 4, let hours = Double(parts[0]), let minutes = Double(parts[1]),
           let seconds = Double(parts[2]), let frames = Double(parts[3])
        {
            let fps = max(frameRate.framesPerSecond, 1)
            guard hours >= 0, minutes >= 0, minutes < 60, seconds >= 0, seconds < 60,
                  frames >= 0, frames.rounded() == frames, frames < Double(frameRate.timecodeBase)
            else { return nil }
            // Invert PreviewTimecode.format's frame field: it subtracts ceil(wholeSeconds * fps), not wholeSeconds * fps.
            let wholeSeconds = hours * 3600 + minutes * 60 + seconds
            let frameIndex = ceil(wholeSeconds * fps) + frames
            return frameIndex.isFinite ? frameIndex / fps : nil
        }
        return nil
    }

    /// Reads `#RRGGBB` or `#AARRGGBB` as ARGB.
    static func parseColor(_ text: String?) -> UInt32? {
        guard let text, text.count == 7 || text.count == 9, text.hasPrefix("#"),
              let parsed = UInt32(text.dropFirst(), radix: 16)
        else { return nil }
        return text.count == 7 ? 0xFF00_0000 | parsed : parsed
    }

    static func formatColor(_ argb: UInt32) -> String {
        String(format: "#%08X", argb)
    }

    static func prettyJSON(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

extension AgentUiAction {
    enum Kind: Equatable, Sendable {
        case navigate(String)
        case sendPrompt(String)
        case copy(String)
    }

    var kind: Kind {
        switch self {
        case .navigate(_, let uri, _): .navigate(uri)
        case .sendPrompt(_, let prompt, _): .sendPrompt(prompt)
        case .copy(_, let text, _): .copy(text)
        }
    }
}

/// A Generative UI card in the timeline: one `present_ui` call's surface and what the user did on it.
struct AgentSurfaceCard: Identifiable, Equatable, Sendable {
    var id: String
    var turnId: String?
    var toolCallId: String
    /// The surface decoded from the tool output, ``AgentUiSurface/unavailable`` for a newer or invalid card, or nil
    /// while a cut output is being fetched.
    var surface: AgentUiSurface?
    /// The surface ID from the output or a state event, used to match state events while the card loads.
    var surfaceId: String?
    /// The completion event left its outputs out (a cut event); the card fetches `threads/toolOutput` itself.
    var needsFetch = false
    var loadFailed = false
    /// Options applied on this card, oldest first; the last one in a gallery is its chosen option.
    var chosenOptions: [String] = []
    /// The form's result once submitted or skipped.
    var formResult: AgentUiFormResult?

    static func key(turnId: String?, toolCallId: String) -> String {
        "\(turnId ?? "~")/\(toolCallId)"
    }

    static func id(turnId: String?, toolCallId: String) -> String {
        "surface/\(turnId ?? "~")/\(toolCallId)"
    }

    var stateKey: String { Self.key(turnId: turnId, toolCallId: toolCallId) }

    func chosenOptionId(in options: [AgentUiOption]) -> String? {
        chosenOptions.last { chosen in options.contains { $0.id == chosen } }
    }

    mutating func choose(_ optionId: String) {
        if chosenOptions.last == optionId { return }
        chosenOptions.removeAll { $0 == optionId }
        chosenOptions.append(optionId)
    }

    /// A form finishes once; a later result, such as a second line of the same thread, leaves the first.
    mutating func completeForm(_ result: AgentUiFormResult) {
        if formResult == nil { formResult = result }
    }
}

/// What fetching a cut `present_ui` output gave: a surface, an unreadable payload that keeps the unavailable card, or
/// nothing (the output was not a card, so no card is shown).
enum AgentSurfaceFetchResult: Equatable, Sendable {
    case surface(AgentUiSurface)
    case unavailable
    case noPayload
}

/// A choice or form result the phone just sent, shown before the desktop's `uiSurfaceStateChanged` event comes back.
struct AgentSurfaceLocalState: Equatable, Sendable {
    var chosenOptions: [String] = []
    var formResult: AgentUiFormResult?

    mutating func choose(_ optionId: String) {
        chosenOptions.removeAll { $0 == optionId }
        chosenOptions.append(optionId)
    }
}
