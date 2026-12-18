import FoundationModels

/// One tool from tools.json, with its argument schema converted for FoundationModels.
nonisolated struct ToolSpec: Sendable {
    let name: String
    let description: String
    let parameters: GenerationSchema
}

/// Converts the Ollama/OpenAI function format in tools.json into DynamicGenerationSchema, keeping
/// names, descriptions, property order, required/optional, enums and integer bounds.
/// Supports exactly the JSON Schema subset tools.json uses; anything else throws.
nonisolated enum ToolSchemas {
    struct Unsupported: Error, CustomStringConvertible {
        let description: String
    }

    static func load(from tools: JSON) throws -> [ToolSpec] {
        guard let list = tools.arrayValue else { throw Unsupported(description: "tools.json is not an array") }
        return try list.map { item in
            guard let fn = item["function"], let name = fn["name"]?.stringValue else {
                throw Unsupported(description: "tool entry without function.name")
            }
            let root = try schema(for: fn["parameters"] ?? .object([]), name: "\(name)_arguments", tool: name)
            return ToolSpec(
                name: name,
                description: fn["description"]?.stringValue ?? "",
                parameters: try GenerationSchema(root: root, dependencies: [])
            )
        }
    }

    private static func schema(for json: JSON, name: String, tool: String) throws -> DynamicGenerationSchema {
        let type = json["type"]?.stringValue
        if let options = json["enum"]?.arrayValue {
            let values = options.compactMap(\.stringValue)
            guard values.count == options.count, type == nil || type == "string" else {
                throw Unsupported(description: "\(name): only string enums are supported")
            }
            return DynamicGenerationSchema(name: name, anyOf: values)
        }
        switch type {
        case "object":
            let required = Set((json["required"]?.arrayValue ?? []).compactMap(\.stringValue))
            let properties = try (json["properties"]?.objectValue ?? []).map { key, sub in
                DynamicGenerationSchema.Property(
                    name: key,
                    description: sub["description"]?.stringValue,
                    schema: try schema(for: sub, name: "\(tool)_\(key)", tool: tool),
                    isOptional: !required.contains(key)
                )
            }
            return DynamicGenerationSchema(name: name, description: json["description"]?.stringValue, properties: properties)
        case "string":
            return DynamicGenerationSchema(type: String.self)
        case "integer":
            let lo = json["minimum"]?.intValue
            let hi = json["maximum"]?.intValue
            var guides: [GenerationGuide<Int>] = []
            if let lo, let hi {
                guides.append(.range(lo...hi))
            } else if let lo {
                guides.append(.minimum(lo))
            } else if let hi {
                guides.append(.maximum(hi))
            }
            return DynamicGenerationSchema(type: Int.self, guides: guides)
        case "number":
            return DynamicGenerationSchema(type: Double.self)
        case "boolean":
            return DynamicGenerationSchema(type: Bool.self)
        case "array":
            guard let items = json["items"] else { throw Unsupported(description: "\(name): array without items") }
            return DynamicGenerationSchema(arrayOf: try schema(for: items, name: "\(name)_item", tool: tool))
        default:
            throw Unsupported(description: "\(name): unsupported type \(type ?? "nil")")
        }
    }
}
