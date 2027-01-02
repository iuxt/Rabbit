#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
derived="${RABBIT_DERIVED_DATA:-}"
if [[ -z "$derived" ]]; then
    for candidate in "$HOME"/Library/Developer/Xcode/DerivedData/Rabbit-*; do
        if [[ -f "$candidate/Build/Products/Debug/GRDB.o" ]]; then derived="$candidate"; break; fi
    done
fi
products="$derived/Build/Products/Debug"
sqlite_module="$derived/SourcePackages/checkouts/GRDB.swift/Sources/GRDBSQLite"
if [[ ! -f "$products/GRDB.o" ]]; then echo 'Build the Debug app first.' >&2; exit 1; fi
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT

# Production duration conversion and literal matching against a real SQLite table.
{
    echo 'import Foundation'
    echo 'import GRDB'
    sed -n '/^struct SmartPlaylistCriteria:/,/^}/p' Models/Core/Playlist.swift
    sed -n '/^enum SmartPlaylistDuration {/,/^}/p' Models/Core/SmartPlaylistField.swift
    echo 'struct Query {'
    sed -n '/^    private func buildLikePattern(/,/^    }/p; /^    private func buildStringExpression(/,/^    }/p' \
        Managers/Database/DMSmartPlaylistQueries.swift | sed 's/private func buildStringExpression/func buildStringExpression/'
    echo '}'
} > "$test_dir/Rules.swift"
cat >> "$test_dir/Rules.swift" <<'SWIFT'
@main struct Test {
    static func main() throws {
        for bad in ["", "9::2", "-1", "999999999999999999:00", "9223372036854775807", "1:2:3:4"] {
            precondition(SmartPlaylistDuration.seconds(from: bad) == nil)
        }
        for value in [Double.nan, .infinity, Double(Int.max), -1] {
            precondition(SmartPlaylistDuration.text(fromSeconds: value).isEmpty)
        }
        precondition(SmartPlaylistDuration.seconds(from: "1:02:03") == 3723)
        precondition(SmartPlaylistDuration.seconds(from: "90:00") == 5400)
        for value in [0, 59, 3600, (1 << 53) - 1] {
            let text = SmartPlaylistDuration.text(fromSeconds: Double(value))
            precondition(SmartPlaylistDuration.seconds(from: text) == value)
        }

        let dbQueue = try DatabaseQueue()
        try dbQueue.write { db in
            try db.execute(sql: "CREATE TABLE fixtures (title TEXT)")
            for title in ["100%", "Normal", "A_B", "A-B", "wow!_50%", "wow!x50%"] {
                try db.execute(sql: "INSERT INTO fixtures VALUES (?)", arguments: [title])
            }
            func matches(_ condition: SmartPlaylistCriteria.Condition, _ input: String, _ expected: [String]) throws {
                let rule = SmartPlaylistCriteria.Rule(field: "title", condition: condition, value: input)
                let expression = Query().buildStringExpression(column: Column("title"), rule: rule)!
                let query: SQLRequest<String> = "SELECT title FROM fixtures WHERE \(expression) ORDER BY rowid"
                let values = try query.fetchAll(db)
                precondition(values == expected, "\(input) matched \(values)")
            }
            try matches(.contains, "%", ["100%", "wow!_50%", "wow!x50%"])
            try matches(.startsWith, "a_", ["A_B"])
            try matches(.endsWith, "!_50%", ["wow!_50%"])
            try matches(.contains, "!", ["wow!_50%", "wow!x50%"])
        }
        print("Duration bounds and literal smart playlist rules passed")
    }
}
SWIFT
swiftc -parse-as-library -I "$products" -I "$sqlite_module" "$test_dir/Rules.swift" \
    "$products/GRDB.o" -lsqlite3 -o "$test_dir/rules"
"$test_dir/rules"
