const std = @import("std");
const ags = @import("ags_parser.zig");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();
    
    const stdout = std.io.getStdOut().writer();
    
    try stdout.writeAll("=== AGS Parser Test ===\n\n");
    
    const file_path = "test.ags";
    
    // Test 1: Get all available tables
    try stdout.writeAll("1. Getting all available tables...\n");
    var table_names = try ags.getAvailableTables(allocator, file_path);
    defer {
        for (table_names.items) |name| {
            allocator.free(name);
        }
        table_names.deinit();
    }
    
    try stdout.print("Found {d} tables:\n", .{table_names.items.len});
    for (table_names.items) |name| {
        try stdout.print("  - {s}\n", .{name});
    }
    try stdout.writeAll("\n");
    
    // Test 2: Get LOCA table
    try stdout.writeAll("2. Getting LOCA table...\n");
    var loca_table = try ags.getLocaTable(allocator, file_path);
    defer loca_table.deinit();
    
    try ags.printTable(&loca_table, stdout);
    try stdout.writeAll("\n");
    
    // Test 3: Get a specific table (PROJ)
    try stdout.writeAll("3. Getting PROJ table...\n");
    var proj_table = try ags.getTable(allocator, file_path, "PROJ");
    defer proj_table.deinit();
    
    try ags.printTable(&proj_table, stdout);
    try stdout.writeAll("\n");
    
    // Test 4: Try to get a non-existent table
    try stdout.writeAll("4. Testing error handling (non-existent table)...\n");
    if (ags.getTable(allocator, file_path, "NONEXISTENT")) |table| {
        var mutable_table = table;
        defer mutable_table.deinit();
        try stdout.writeAll("ERROR: Should have failed!\n");
    } else |err| {
        try stdout.print("Correctly caught error: {}\n", .{err});
    }
    try stdout.writeAll("\n");
    
    // Test 5: Test column access helpers
    try stdout.writeAll("5. Testing column access helpers...\n");
    if (ags.getColumnIndex(&loca_table, "LOCA_ID")) |idx| {
        try stdout.print("Column 'LOCA_ID' is at index: {d}\n", .{idx});
    }
    
    if (ags.getCellByName(&loca_table, 0, "LOCA_ID")) |value| {
        try stdout.print("First LOCA_ID value: {s}\n", .{value});
    }
    try stdout.writeAll("\n");
    
    // Test 6: Export PROJ table as CSV
    try stdout.writeAll("6. Exporting PROJ table as CSV...\n");
    const csv_file = try std.fs.cwd().createFile("proj_export.csv", .{});
    defer csv_file.close();
    try ags.exportTableAsCsv(&proj_table, csv_file.writer());
    try stdout.writeAll("Exported to: proj_export.csv\n");
    try stdout.writeAll("\n");
    
    try stdout.writeAll("\nAll tests completed!\n");
}
