const std = @import("std");
const ArrayList = std.ArrayList;
const Allocator = std.mem.Allocator;

/// Represents an AGS table with its schema and data
pub const AgsTable = struct {
    name: []const u8,
    headings: ArrayList([]const u8),
    units: ArrayList([]const u8),
    types: ArrayList([]const u8),
    data_rows: ArrayList(ArrayList([]const u8)),
    allocator: Allocator,

    pub fn init(allocator: Allocator, name: []const u8) !AgsTable {
        return AgsTable{
            .name = try allocator.dupe(u8, name),
            .headings = ArrayList([]const u8).init(allocator),
            .units = ArrayList([]const u8).init(allocator),
            .types = ArrayList([]const u8).init(allocator),
            .data_rows = ArrayList(ArrayList([]const u8)).init(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *AgsTable) void {
        self.allocator.free(self.name);
        for (self.headings.items) |heading| {
            self.allocator.free(heading);
        }
        self.headings.deinit();
        for (self.units.items) |unit| {
            self.allocator.free(unit);
        }
        self.units.deinit();
        for (self.types.items) |type_str| {
            self.allocator.free(type_str);
        }
        self.types.deinit();
        for (self.data_rows.items) |row| {
            for (row.items) |cell| {
                self.allocator.free(cell);
            }
            var mutable_row = row;
            mutable_row.deinit();
        }
        self.data_rows.deinit();
    }
};

/// Error types for AGS parsing
pub const AgsError = error{
    InvalidFormat,
    FileNotFound,
    OutOfMemory,
    TableNotFound,
};

/// Parse a CSV-style quoted field
fn parseQuotedField(line: []const u8, start_pos: *usize) ?[]const u8 {
    if (start_pos.* >= line.len) return null;
    
    // Skip whitespace
    while (start_pos.* < line.len and line[start_pos.*] == ' ') {
        start_pos.* += 1;
    }
    
    if (start_pos.* >= line.len) return null;
    
    // Expect opening quote
    if (line[start_pos.*] != '"') return null;
    start_pos.* += 1;
    
    const field_start = start_pos.*;
    
    // Find closing quote
    while (start_pos.* < line.len and line[start_pos.*] != '"') {
        start_pos.* += 1;
    }
    
    const field_end = start_pos.*;
    
    if (start_pos.* < line.len) {
        start_pos.* += 1; // Skip closing quote
    }
    
    // Skip comma
    if (start_pos.* < line.len and line[start_pos.*] == ',') {
        start_pos.* += 1;
    }
    
    return line[field_start..field_end];
}

/// Parse a line into quoted fields
fn parseAgsLine(allocator: Allocator, line: []const u8) !ArrayList([]const u8) {
    var fields = ArrayList([]const u8).init(allocator);
    errdefer {
        for (fields.items) |field| {
            allocator.free(field);
        }
        fields.deinit();
    }
    
    var pos: usize = 0;
    while (pos < line.len) {
        if (parseQuotedField(line, &pos)) |field| {
            try fields.append(try allocator.dupe(u8, field));
        } else {
            break;
        }
    }
    
    return fields;
}

/// Get a list of all available table names from an AGS file
pub fn getAvailableTables(allocator: Allocator, file_path: []const u8) !ArrayList([]const u8) {
    const file = try std.fs.cwd().openFile(file_path, .{});
    defer file.close();
    
    var table_names = ArrayList([]const u8).init(allocator);
    errdefer {
        for (table_names.items) |name| {
            allocator.free(name);
        }
        table_names.deinit();
    }
    
    var buf_reader = std.io.bufferedReader(file.reader());
    var in_stream = buf_reader.reader();
    
    var line_buffer: [4096]u8 = undefined;
    
    while (try in_stream.readUntilDelimiterOrEof(&line_buffer, '\n')) |line| {
        // Trim whitespace
        const trimmed = std.mem.trim(u8, line, &std.ascii.whitespace);
        
        if (trimmed.len == 0) continue;
        
        // Check if line starts with "GROUP"
        if (std.mem.startsWith(u8, trimmed, "\"GROUP\"")) {
            var fields = try parseAgsLine(allocator, trimmed);
            defer {
                for (fields.items) |field| {
                    allocator.free(field);
                }
                fields.deinit();
            }
            
            if (fields.items.len >= 2) {
                const table_name = fields.items[1];
                try table_names.append(try allocator.dupe(u8, table_name));
            }
        }
    }
    
    return table_names;
}

/// Get a specific table by name from an AGS file
pub fn getTable(allocator: Allocator, file_path: []const u8, table_name: []const u8) !AgsTable {
    const file = try std.fs.cwd().openFile(file_path, .{});
    defer file.close();
    
    var table = try AgsTable.init(allocator, table_name);
    errdefer table.deinit();
    
    var buf_reader = std.io.bufferedReader(file.reader());
    var in_stream = buf_reader.reader();
    
    var line_buffer: [4096]u8 = undefined;
    var in_target_table = false;
    
    while (try in_stream.readUntilDelimiterOrEof(&line_buffer, '\n')) |line| {
        const trimmed = std.mem.trim(u8, line, &std.ascii.whitespace);
        
        if (trimmed.len == 0) {
            // Empty line indicates end of table
            if (in_target_table) break;
            continue;
        }
        
        var fields = try parseAgsLine(allocator, trimmed);
        defer {
            for (fields.items) |field| {
                allocator.free(field);
            }
            fields.deinit();
        }
        
        if (fields.items.len == 0) continue;
        
        const row_type = fields.items[0];
        
        // Check if this is the GROUP line for our target table
        if (std.mem.eql(u8, row_type, "GROUP")) {
            if (fields.items.len >= 2 and std.mem.eql(u8, fields.items[1], table_name)) {
                in_target_table = true;
            } else if (in_target_table) {
                // We've reached a different group, stop parsing
                break;
            }
            continue;
        }
        
        if (!in_target_table) continue;
        
        // Parse table schema and data
        if (std.mem.eql(u8, row_type, "HEADING")) {
            for (fields.items[1..]) |heading| {
                try table.headings.append(try allocator.dupe(u8, heading));
            }
        } else if (std.mem.eql(u8, row_type, "UNIT")) {
            for (fields.items[1..]) |unit| {
                try table.units.append(try allocator.dupe(u8, unit));
            }
        } else if (std.mem.eql(u8, row_type, "TYPE")) {
            for (fields.items[1..]) |type_str| {
                try table.types.append(try allocator.dupe(u8, type_str));
            }
        } else if (std.mem.eql(u8, row_type, "DATA")) {
            var data_row = ArrayList([]const u8).init(allocator);
            errdefer {
                for (data_row.items) |cell| {
                    allocator.free(cell);
                }
                data_row.deinit();
            }
            
            for (fields.items[1..]) |cell| {
                try data_row.append(try allocator.dupe(u8, cell));
            }
            
            try table.data_rows.append(data_row);
        }
    }
    
    if (!in_target_table) {
        return AgsError.TableNotFound;
    }
    
    return table;
}

/// Get the LOCA table specifically (convenience function)
pub fn getLocaTable(allocator: Allocator, file_path: []const u8) !AgsTable {
    return getTable(allocator, file_path, "LOCA");
}

/// Print table information (useful for debugging)
pub fn printTable(table: *const AgsTable, writer: anytype) !void {
    try writer.print("Table: {s}\n", .{table.name});
    try writer.print("Columns: {d}\n", .{table.headings.items.len});
    try writer.print("Rows: {d}\n\n", .{table.data_rows.items.len});
    
    // Print headings
    try writer.writeAll("Headings: ");
    for (table.headings.items, 0..) |heading, i| {
        if (i > 0) try writer.writeAll(", ");
        try writer.print("{s}", .{heading});
    }
    try writer.writeAll("\n");
    
    // Print first few rows
    const max_rows = @min(5, table.data_rows.items.len);
    try writer.print("\nFirst {d} rows:\n", .{max_rows});
    for (table.data_rows.items[0..max_rows]) |row| {
        for (row.items, 0..) |cell, i| {
            if (i > 0) try writer.writeAll(" | ");
            try writer.print("{s}", .{cell});
        }
        try writer.writeAll("\n");
    }
}

/// Export table as CSV (useful for importing to other systems)
pub fn exportTableAsCsv(table: *const AgsTable, writer: anytype) !void {
    // Write header
    for (table.headings.items, 0..) |heading, i| {
        if (i > 0) try writer.writeAll(",");
        try writer.print("\"{s}\"", .{heading});
    }
    try writer.writeAll("\n");
    
    // Write data rows
    for (table.data_rows.items) |row| {
        for (row.items, 0..) |cell, i| {
            if (i > 0) try writer.writeAll(",");
            try writer.print("\"{s}\"", .{cell});
        }
        try writer.writeAll("\n");
    }
}

/// Get column index by name (returns null if not found)
pub fn getColumnIndex(table: *const AgsTable, column_name: []const u8) ?usize {
    for (table.headings.items, 0..) |heading, i| {
        if (std.mem.eql(u8, heading, column_name)) {
            return i;
        }
    }
    return null;
}

/// Get a specific cell value by row and column name
pub fn getCellByName(table: *const AgsTable, row_index: usize, column_name: []const u8) ?[]const u8 {
    if (row_index >= table.data_rows.items.len) return null;
    const col_index = getColumnIndex(table, column_name) orelse return null;
    const row = table.data_rows.items[row_index];
    if (col_index >= row.items.len) return null;
    return row.items[col_index];
}
