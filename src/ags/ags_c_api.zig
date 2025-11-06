const std = @import("std");
const ags = @import("ags_parser.zig");

// C-compatible structure for passing table data
pub const CAgsTable = extern struct {
    name: [*:0]const u8,
    column_count: usize,
    row_count: usize,
    headings: [*][*:0]const u8,
    units: [*][*:0]const u8,
    types: [*][*:0]const u8,
    data: [*][*][*:0]const u8, // Array of rows, each row is array of cells
    arena: *std.heap.ArenaAllocator, // Arena that owns all allocations for this table
};

// C-compatible structure for table names list
pub const CAgsTableList = extern struct {
    count: usize,
    names: [*][*:0]const u8,
    arena: *std.heap.ArenaAllocator, // Arena that owns all allocations for this list
};

// Base allocator for creating arenas
var gpa = std.heap.GeneralPurposeAllocator(.{}){};
const base_allocator = gpa.allocator();

// Helper to convert Zig string to C string using a specific allocator
fn toCString(allocator: std.mem.Allocator, str: []const u8) ![*:0]const u8 {
    const c_str = try allocator.allocSentinel(u8, str.len, 0);
    @memcpy(c_str[0..str.len], str);
    return c_str;
}

// Get list of available tables from an AGS file
export fn ags_get_table_list(file_path: [*:0]const u8) ?*CAgsTableList {
    const path = std.mem.span(file_path);
    
    // Create arena for this list's allocations
    const arena = base_allocator.create(std.heap.ArenaAllocator) catch return null;
    arena.* = std.heap.ArenaAllocator.init(base_allocator);
    const allocator = arena.allocator();
    
    const table_names = ags.getAvailableTables(allocator, path) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    // No need to defer free table_names - arena owns everything
    
    const list = allocator.create(CAgsTableList) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    const c_names = allocator.alloc([*:0]const u8, table_names.items.len) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    for (table_names.items, 0..) |name, i| {
        c_names[i] = toCString(allocator, name) catch {
            arena.deinit();
            base_allocator.destroy(arena);
            return null;
        };
    }
    
    list.* = .{
        .count = c_names.len,
        .names = c_names.ptr,
        .arena = arena,
    };
    
    return list;
}

// Get a specific table from an AGS file
export fn ags_get_table(file_path: [*:0]const u8, table_name: [*:0]const u8) ?*CAgsTable {
    const path = std.mem.span(file_path);
    const name = std.mem.span(table_name);
    
    // Create arena for this table's allocations
    const arena = base_allocator.create(std.heap.ArenaAllocator) catch return null;
    arena.* = std.heap.ArenaAllocator.init(base_allocator);
    const allocator = arena.allocator();
    
    var table = ags.getTable(allocator, path, name) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    defer table.deinit(); // Clean up the intermediate AgsTable structure
    
    const c_table = allocator.create(CAgsTable) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    const c_name = toCString(allocator, table.name) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    // Convert headings
    const c_headings = allocator.alloc([*:0]const u8, table.headings.items.len) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    for (table.headings.items, 0..) |heading, i| {
        c_headings[i] = toCString(allocator, heading) catch {
            arena.deinit();
            base_allocator.destroy(arena);
            return null;
        };
    }
    
    // Convert units
    const c_units = allocator.alloc([*:0]const u8, table.units.items.len) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    for (table.units.items, 0..) |unit, i| {
        c_units[i] = toCString(allocator, unit) catch {
            arena.deinit();
            base_allocator.destroy(arena);
            return null;
        };
    }
    
    // Convert types
    const c_types = allocator.alloc([*:0]const u8, table.types.items.len) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    for (table.types.items, 0..) |type_str, i| {
        c_types[i] = toCString(allocator, type_str) catch {
            arena.deinit();
            base_allocator.destroy(arena);
            return null;
        };
    }
    
    // Convert data rows
    const c_data = allocator.alloc([*][*:0]const u8, table.data_rows.items.len) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    for (table.data_rows.items, 0..) |row, row_idx| {
        const c_row = allocator.alloc([*:0]const u8, row.items.len) catch {
            arena.deinit();
            base_allocator.destroy(arena);
            return null;
        };
        for (row.items, 0..) |cell, col_idx| {
            c_row[col_idx] = toCString(allocator, cell) catch {
                arena.deinit();
                base_allocator.destroy(arena);
                return null;
            };
        }
        c_data[row_idx] = c_row.ptr;
    }
    
    c_table.* = .{
        .name = c_name,
        .column_count = c_headings.len,
        .row_count = c_data.len,
        .headings = c_headings.ptr,
        .units = c_units.ptr,
        .types = c_types.ptr,
        .data = c_data.ptr,
        .arena = arena,
    };
    
    return c_table;
}

// Free a table list - simply deinit the arena
export fn ags_free_table_list(list: ?*CAgsTableList) void {
    if (list) |l| {
        const arena_ptr: *std.heap.ArenaAllocator = @ptrCast(@alignCast(l.arena));
        arena_ptr.deinit();
        base_allocator.destroy(arena_ptr);
    }
}

// Free a table - simply deinit the arena
export fn ags_free_table(table: ?*CAgsTable) void {
    if (table) |t| {
        const arena_ptr: *std.heap.ArenaAllocator = @ptrCast(@alignCast(t.arena));
        arena_ptr.deinit();
        base_allocator.destroy(arena_ptr);
    }
}
