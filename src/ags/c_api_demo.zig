const std = @import("std");
const ags = @import("ags_parser.zig");
const c_api = @import("ags_c_api.zig");

// Demo program showing the C API in action
pub fn main() !void {
    const stdout = std.io.getStdOut().writer();
    
    try stdout.writeAll("=== AGS C API Demo ===\n\n");
    
    const file_path = "test.ags";
    
    // Test 1: Get table list via C API
    try stdout.writeAll("1. Testing C API: ags_get_table_list()\n");
    const table_list_ptr = c_api.ags_get_table_list(file_path.ptr);
    if (table_list_ptr) |list| {
        defer c_api.ags_free_table_list(list);
        
        const names = list.names[0..list.count];
        try stdout.print("Found {} tables:\n", .{list.count});
        for (names) |name_ptr| {
            const name = std.mem.span(name_ptr);
            try stdout.print("  - {s}\n", .{name});
        }
    }
    try stdout.writeAll("\n");
    
    // Test 2: Get specific table via C API
    try stdout.writeAll("2. Testing C API: ags_get_table()\n");
    const proj_table_ptr = c_api.ags_get_table(file_path.ptr, "PROJ");
    if (proj_table_ptr) |table| {
        defer c_api.ags_free_table(table);
        
        const name = std.mem.span(table.name);
        try stdout.print("Table: {s}\n", .{name});
        try stdout.print("Columns: {}\n", .{table.column_count});
        try stdout.print("Rows: {}\n\n", .{table.row_count});
        
        // Print headings
        try stdout.writeAll("Headings:\n");
        const headings = table.headings[0..table.column_count];
        for (headings) |heading_ptr| {
            const heading = std.mem.span(heading_ptr);
            try stdout.print("  {s}\n", .{heading});
        }
        try stdout.writeAll("\n");
        
        // Print first row of data
        if (table.row_count > 0) {
            try stdout.writeAll("First row:\n");
            const first_row = table.data[0][0..table.column_count];
            for (first_row, 0..) |cell_ptr, i| {
                const cell = std.mem.span(cell_ptr);
                const heading = std.mem.span(headings[i]);
                try stdout.print("  {s}: {s}\n", .{ heading, cell });
            }
        }
    }
    try stdout.writeAll("\n");
    
    // Test 3: Get LOCA table
    try stdout.writeAll("3. Testing LOCA table (first 3 rows)\n");
    const loca_table_ptr = c_api.ags_get_table(file_path.ptr, "LOCA");
    if (loca_table_ptr) |table| {
        defer c_api.ags_free_table(table);
        
        try stdout.print("LOCA table has {} rows\n\n", .{table.row_count});
        
        const headings = table.headings[0..table.column_count];
        
        // Print first 3 rows
        const rows_to_show = @min(3, table.row_count);
        for (0..rows_to_show) |row_idx| {
            const row = table.data[row_idx][0..table.column_count];
            try stdout.print("Row {}:\n", .{row_idx + 1});
            for (row, 0..) |cell_ptr, col_idx| {
                const cell = std.mem.span(cell_ptr);
                const heading = std.mem.span(headings[col_idx]);
                try stdout.print("  {s}: {s}\n", .{ heading, cell });
            }
            try stdout.writeAll("\n");
        }
    }
    
    try stdout.writeAll("\n=== C API Demo Complete ===\n");
    try stdout.writeAll("\nThis demonstrates the C-compatible API that DuckDB will use.\n");
    try stdout.writeAll("The same functions are called from src/extension.c to provide\n");
    try stdout.writeAll("DuckDB table functions for querying AGS files with SQL.\n");
}
