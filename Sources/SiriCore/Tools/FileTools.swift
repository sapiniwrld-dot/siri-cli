import FoundationModels

struct ListFiles: Tool {
    let toolbox: Toolbox
    let name = "list_files"
    let description = "List the project's files."
    @Generable struct Arguments {
        @Guide(description: "Folder; omit for the whole project") var path: String?
    }
    func call(arguments: Arguments) async -> String { await toolbox.listFiles(arguments.path) }
}

struct ReadFile: Tool {
    let toolbox: Toolbox
    let name = "read_file"
    let description = "Read a text file."
    @Generable struct Arguments {
        var path: String
        @Guide(description: "First line to read; omit to start at the top") var startLine: Int?
    }
    func call(arguments: Arguments) async -> String {
        await toolbox.readFile(arguments.path, startLine: arguments.startLine)
    }
}

struct Search: Tool {
    let toolbox: Toolbox
    let name = "search"
    let description = "Find text in the project's files."
    @Generable struct Arguments { var text: String }
    func call(arguments: Arguments) async -> String { await toolbox.search(arguments.text) }
}

struct QueryData: Tool {
    let toolbox: Toolbox
    let name = "query_data"
    let description = "Ask a CSV, JSON or SQLite file a question with SQL. Use it for every count, sum, average or filter over data."
    @Generable struct Arguments {
        var path: String
        @Guide(description: "One SQLite SELECT. A CSV or JSON file is the table data. Omit to see the tables and columns first") var sql: String?
    }
    func call(arguments: Arguments) async -> String { await toolbox.queryData(arguments.path, sql: arguments.sql) }
}

struct EditFile: Tool {
    let toolbox: Toolbox
    let name = "edit_file"
    let description = "Change an existing file by replacing exact text."
    @Generable struct Arguments {
        var path: String
        @Guide(description: "Exact existing text, including indentation") var oldText: String
        @Guide(description: "Replacement text") var newText: String
    }
    func call(arguments: Arguments) async -> String {
        await toolbox.editFile(arguments.path, oldText: arguments.oldText, newText: arguments.newText)
    }
}

struct WriteFile: Tool {
    let toolbox: Toolbox
    let name = "write_file"
    let description = "Create a new file."
    @Generable struct Arguments {
        var path: String
        @Guide(description: "The complete file") var content: String
    }
    func call(arguments: Arguments) async -> String {
        await toolbox.writeFile(arguments.path, content: arguments.content)
    }
}

extension Toolbox {
    nonisolated public var tools: [any Tool] {
        [ListFiles(toolbox: self), ReadFile(toolbox: self), Search(toolbox: self), QueryData(toolbox: self), EditFile(toolbox: self), WriteFile(toolbox: self), RunCommand(toolbox: self), OpenApp(toolbox: self)]
    }
}
