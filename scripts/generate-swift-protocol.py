#!/usr/bin/env python3
"""Generate Swift Codable types from Beutl's remote control protocol schema.

Usage: generate-swift-protocol.py <protocol.schema.json> <output.swift> <beutl-commit>

The schema (docs/remote-control/protocol.schema.json in b-editor/beutl) is a JSON
Schema 2020-12 document whose types all live under `$defs`. It uses three shapes:

- an object, usually with a `type` property fixed by `const` (a frame or message kind);
- a `oneOf` of `$ref`s to such objects, which becomes a Swift enum that picks its
  case by the `type` property;
- an `enum` of strings, which becomes a String-backed Swift enum.

A property whose schema is `true` (or has no `type`) can hold any JSON value and
becomes `JSONValue`. An inline object that repeats a definition (descriptions aside)
takes that definition's type; any other inline object with properties becomes a struct
of its own, named after the definition and the property (`AgentPlanUpdatedStep` for the
items of `AgentPlanUpdated.steps`), shared by every inline object of the same shape.
`["string", "integer"]` is how .NET writes a 64-bit integer that may arrive as a string;
it becomes `ProtocolInteger`, which reads both; `["string", "number"]` likewise becomes
`ProtocolNumber`. Only the standard library is used, so
the script runs on any machine with Python 3.9 or later. The output is deterministic: running it twice on
the same schema gives the same bytes.
"""

from __future__ import annotations

import json
import re
import sys

SWIFT_KEYWORDS = {
    "associatedtype", "class", "deinit", "enum", "extension", "fileprivate", "func",
    "import", "init", "inout", "internal", "let", "open", "operator", "private",
    "protocol", "public", "rethrows", "static", "struct", "subscript", "typealias",
    "var", "break", "case", "continue", "default", "defer", "do", "else",
    "fallthrough", "for", "guard", "if", "in", "repeat", "return", "switch", "where",
    "while", "as", "catch", "false", "is", "nil", "self", "Self", "super", "throw",
    "throws", "true", "try", "Any", "Type",
}

DISCRIMINATOR = "type"


class SchemaError(Exception):
    pass


def identifier(name: str) -> str:
    return f"`{name}`" if name in SWIFT_KEYWORDS else name


def camel_case(value: str) -> str:
    parts = [p for p in re.split(r"[^A-Za-z0-9]+", value) if p]
    if not parts:
        raise SchemaError(f"cannot make a Swift name from {value!r}")
    name = parts[0][0].lower() + parts[0][1:] + "".join(p[0].upper() + p[1:] for p in parts[1:])
    if name[0].isdigit():
        name = "_" + name
    return identifier(name)


def pascal_case(value: str) -> str:
    name = camel_case(value).strip("`")
    return name[0].upper() + name[1:]


def singular(name: str) -> str:
    """The name for one item of a list property: `Steps` -> `Step`, `Changes` -> `Change`."""
    if name.endswith("ies"):
        return name[:-3] + "y"
    if name.endswith("s") and not name.endswith("ss"):
        return name[:-1]
    return name + "Item"


def doc_comment(description: str | None, indent: str) -> list[str]:
    if not description:
        return []
    return [f"{indent}/// {line}".rstrip() for line in description.splitlines()]


def ref_name(ref: str) -> str:
    prefix = "#/$defs/"
    if not ref.startswith(prefix):
        raise SchemaError(f"unsupported $ref {ref!r}")
    return ref[len(prefix):]


def const_type(schema: dict) -> str | None:
    prop = schema.get("properties", {}).get(DISCRIMINATOR)
    if isinstance(prop, dict) and "const" in prop:
        return prop["const"]
    return None


def strip_descriptions(schema):
    if isinstance(schema, dict):
        return {k: strip_descriptions(v) for k, v in schema.items() if k != "description"}
    if isinstance(schema, list):
        return [strip_descriptions(v) for v in schema]
    return schema


class Generator:
    def __init__(self, schema: dict, commit: str):
        self.defs: dict = schema.get("$defs", {})
        self.title = schema.get("title", "")
        self.description = schema.get("description", "")
        self.commit = commit
        self.lines: list[str] = []
        # Inline object types: (name, schema) waiting to be emitted, and the name each
        # shape (descriptions aside) was given.
        self.pending: list[tuple[str, dict]] = []
        self.inline_names: dict[str, str] = {}

    def emit(self, line: str = "") -> None:
        self.lines.append(line)

    # Maps a property schema to a Swift type; `nullable` tells whether null is allowed.
    def swift_type(self, schema, hint: str) -> tuple[str, bool]:
        if schema is True or (isinstance(schema, dict) and not schema.get("type") and "$ref" not in schema
                               and "enum" not in schema and "const" not in schema):
            return "JSONValue", False
        if not isinstance(schema, dict):
            raise SchemaError(f"unsupported schema {schema!r}")
        if "$ref" in schema:
            return ref_name(schema["$ref"]), False
        kind = schema["type"]
        nullable = False
        if isinstance(kind, list):
            nullable = "null" in kind
            rest = [k for k in kind if k != "null"]
            if sorted(rest) == ["integer", "string"]:
                return "ProtocolInteger", nullable
            if sorted(rest) == ["number", "string"]:
                return "ProtocolNumber", nullable
            if len(rest) != 1:
                raise SchemaError(f"unsupported type union {kind!r}")
            kind = rest[0]
        if kind == "string":
            return "String", nullable
        if kind == "integer":
            return "Int", nullable
        if kind == "number":
            return "Double", nullable
        if kind == "boolean":
            return "Bool", nullable
        if kind == "array":
            item, item_nullable = self.swift_type(schema.get("items", True), singular(hint))
            return f"[{item}{'?' if item_nullable else ''}]", nullable
        if kind == "object":
            # The schema writer inlines some definitions where they are used (an array
            # of RemoteProject, say); reuse the definition's type when the shape matches.
            match = self.matching_def(schema)
            if match:
                return match, nullable
            if "properties" in schema:
                return self.inline_type(schema, hint), nullable
            return "[String: JSONValue]", nullable
        raise SchemaError(f"unsupported type {kind!r}")

    # The struct for an inline object, emitted after the definition that uses it.
    def inline_type(self, schema: dict, name: str) -> str:
        shape = json.dumps(strip_descriptions({k: v for k, v in schema.items() if k != "default"}), sort_keys=True)
        if shape in self.inline_names:
            return self.inline_names[shape]
        if name in self.defs or name in self.inline_names.values():
            raise SchemaError(f"inline type name {name} is taken")
        self.inline_names[shape] = name
        self.pending.append((name, schema))
        return name

    # The name of the object definition that an inline object schema repeats, ignoring
    # descriptions, or None.
    def matching_def(self, schema: dict) -> str | None:
        if "properties" not in schema:
            return None
        shape = strip_descriptions(schema)
        for name, definition in self.defs.items():
            if isinstance(definition, dict) and strip_descriptions(definition) == shape:
                return name
        return None

    def generate(self) -> str:
        self.emit("// <auto-generated>")
        self.emit("// Generated by scripts/generate-swift-protocol.py. Do not edit by hand;")
        self.emit("// run scripts/update-protocol.sh instead.")
        self.emit(f"// Source: b-editor/beutl@{self.commit} docs/remote-control/protocol.schema.json")
        self.emit("// </auto-generated>")
        self.emit()
        self.emit("import Foundation")
        self.emit()
        if self.title:
            self.emit(f"// {self.title}")
        for line in self.description.splitlines():
            self.emit(f"// {line}".rstrip())
        self.emit()
        self.emit_support()
        for name, schema in self.defs.items():
            self.emit()
            if "oneOf" in schema:
                self.emit_union(name, schema)
            elif "enum" in schema:
                self.emit_string_enum(name, schema)
            elif schema.get("type") == "object":
                self.emit_struct(name, schema)
            else:
                raise SchemaError(f"unsupported definition {name}")
            while self.pending:
                inline_name, inline_schema = self.pending.pop(0)
                self.emit()
                self.emit_struct(inline_name, inline_schema)
        return "\n".join(self.lines) + "\n"

    def emit_support(self) -> None:
        self.emit("""\
/// Any JSON value, for the parts of the protocol the schema leaves open
/// (JSON-RPC bodies, request IDs and error data).
enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a JSON value.")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// Thrown when a message's `type` is not the one its Swift type stands for.
struct ProtocolTypeMismatch: Error, Hashable, Sendable {
    let expected: [String]
    let actual: String
}

/// A 64-bit integer that .NET may write as a JSON number or as a string of digits.
struct ProtocolInteger: Codable, Hashable, Sendable, ExpressibleByIntegerLiteral {
    var value: Int64

    init(_ value: Int64) {
        self.value = value
    }

    init(integerLiteral value: Int64) {
        self.value = value
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int64.self) {
            self.value = value
        } else if let text = try? container.decode(String.self), let value = Int64(text) {
            self.value = value
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an integer.")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// A number that .NET may write as a JSON number or as a string (a `double` or `decimal`).
struct ProtocolNumber: Codable, Hashable, Sendable {
    var value: Double

    init(_ value: Double) {
        self.value = value
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Double.self) {
            self.value = value
        } else if let text = try? container.decode(String.self), let value = Double(text) {
            self.value = value
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a number.")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

private enum ProtocolDiscriminatorKey: String, CodingKey {
    case type
}""")

    def emit_struct(self, name: str, schema: dict) -> None:
        props: dict = schema.get("properties", {})
        required = set(schema.get("required", []))
        wire_type = const_type(schema)
        fields = []
        for prop_name, prop in props.items():
            if prop_name == DISCRIMINATOR and wire_type is not None:
                continue
            swift, nullable = self.swift_type(prop, name + pascal_case(prop_name))
            optional = nullable or prop_name not in required
            fields.append((prop_name, identifier(prop_name), swift, optional,
                           prop.get("description") if isinstance(prop, dict) else None))

        for line in doc_comment(schema.get("description"), ""):
            self.emit(line)
        self.emit(f"struct {name}: Codable, Hashable, Sendable {{")
        if wire_type is not None:
            self.emit(f"    /// The value of `type` on the wire.")
            self.emit(f"    static let wireType = {json.dumps(wire_type)}")
            self.emit()
        for _, ident, swift, optional, description in fields:
            for line in doc_comment(description, "    "):
                self.emit(line)
            self.emit(f"    var {ident}: {swift}{'?' if optional else ''}")
        if fields:
            self.emit()

        params = ", ".join(f"{ident}: {swift}{'? = nil' if optional else ''}"
                           for _, ident, swift, optional, _ in fields)
        self.emit(f"    init({params}) {{")
        for _, ident, _, _, _ in fields:
            self.emit(f"        self.{ident} = {ident}")
        self.emit("    }")
        self.emit()

        keys = ([DISCRIMINATOR] if wire_type is not None else []) + [f[0] for f in fields]
        self.emit("    private enum CodingKeys: String, CodingKey {")
        for key in keys:
            self.emit(f"        case {identifier(key)}")
        self.emit("    }")
        self.emit()

        self.emit("    init(from decoder: any Decoder) throws {")
        self.emit("        let container = try decoder.container(keyedBy: CodingKeys.self)")
        if wire_type is not None:
            self.emit("        let type = try container.decode(String.self, forKey: .type)")
            self.emit("        guard type == Self.wireType else {")
            self.emit("            throw ProtocolTypeMismatch(expected: [Self.wireType], actual: type)")
            self.emit("        }")
        for _, ident, swift, optional, _ in fields:
            method = "decodeIfPresent" if optional else "decode"
            self.emit(f"        self.{ident} = try container.{method}({swift}.self, forKey: .{ident})")
        self.emit("    }")
        self.emit()

        self.emit("    func encode(to encoder: any Encoder) throws {")
        self.emit("        var container = encoder.container(keyedBy: CodingKeys.self)")
        if wire_type is not None:
            self.emit("        try container.encode(Self.wireType, forKey: .type)")
        for _, ident, _, optional, _ in fields:
            method = "encodeIfPresent" if optional else "encode"
            self.emit(f"        try container.{method}(self.{ident}, forKey: .{ident})")
        self.emit("    }")
        self.emit("}")

    def emit_union(self, name: str, schema: dict) -> None:
        cases = []
        for option in schema["oneOf"]:
            if not isinstance(option, dict) or "$ref" not in option:
                raise SchemaError(f"{name}: oneOf options must be $refs")
            target = ref_name(option["$ref"])
            wire_type = const_type(self.defs.get(target, {}))
            if wire_type is None:
                raise SchemaError(f"{name}: {target} has no const `type` to tell it apart")
            cases.append((camel_case(wire_type), target))

        for line in doc_comment(schema.get("description"), ""):
            self.emit(line)
        self.emit(f"enum {name}: Codable, Hashable, Sendable {{")
        for case, target in cases:
            self.emit(f"    case {case}({target})")
        self.emit()
        self.emit("    init(from decoder: any Decoder) throws {")
        self.emit("        let container = try decoder.container(keyedBy: ProtocolDiscriminatorKey.self)")
        self.emit("        let type = try container.decode(String.self, forKey: .type)")
        self.emit("        switch type {")
        for case, target in cases:
            self.emit(f"        case {target}.wireType: self = .{case}(try {target}(from: decoder))")
        expected = ", ".join(f"{target}.wireType" for _, target in cases)
        self.emit(f"        default: throw ProtocolTypeMismatch(expected: [{expected}], actual: type)")
        self.emit("        }")
        self.emit("    }")
        self.emit()
        self.emit("    func encode(to encoder: any Encoder) throws {")
        self.emit("        switch self {")
        for case, _ in cases:
            self.emit(f"        case .{case}(let value): try value.encode(to: encoder)")
        self.emit("        }")
        self.emit("    }")
        # A member every option has, with the same type, reads straight off the union.
        for prop_name, swift, optional, description in self.shared_members(name, [t for _, t in cases]):
            ident = identifier(prop_name)
            self.emit()
            for line in doc_comment(description, "    "):
                self.emit(line)
            self.emit(f"    var {ident}: {swift}{'?' if optional else ''} {{")
            self.emit("        switch self {")
            for case, _ in cases:
                self.emit(f"        case .{case}(let value): value.{ident}")
            self.emit("        }")
            self.emit("    }")
        self.emit("}")

    # The members (other than the discriminator) that every target object has with the same Swift type.
    def shared_members(self, name: str, targets: list[str]) -> list[tuple[str, str, bool, str | None]]:
        def members(target: str) -> dict:
            schema = self.defs[target]
            required = set(schema.get("required", []))
            result = {}
            for prop_name, prop in schema.get("properties", {}).items():
                if prop_name == DISCRIMINATOR:
                    continue
                swift, nullable = self.swift_type(prop, target + pascal_case(prop_name))
                description = prop.get("description") if isinstance(prop, dict) else None
                result[prop_name] = (swift, nullable or prop_name not in required, description)
            return result

        all_members = [members(t) for t in targets]
        shared = []
        for prop_name, (swift, optional, description) in all_members[0].items():
            if all(m.get(prop_name, (None, None, None))[:2] == (swift, optional) for m in all_members[1:]):
                shared.append((prop_name, swift, optional, description))
        return shared

    def emit_string_enum(self, name: str, schema: dict) -> None:
        values = schema["enum"]
        if not all(isinstance(v, str) for v in values):
            raise SchemaError(f"{name}: only string enums are supported")
        for line in doc_comment(schema.get("description"), ""):
            self.emit(line)
        self.emit(f"enum {name}: String, Codable, Hashable, Sendable, CaseIterable {{")
        for value in values:
            self.emit(f"    case {camel_case(value)} = {json.dumps(value)}")
        self.emit("}")


def main(argv: list[str]) -> int:
    if len(argv) != 4:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    schema_path, output_path, commit = argv[1:]
    with open(schema_path, encoding="utf-8") as f:
        schema = json.load(f)
    try:
        output = Generator(schema, commit).generate()
    except SchemaError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    with open(output_path, "w", encoding="utf-8", newline="\n") as f:
        f.write(output)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
