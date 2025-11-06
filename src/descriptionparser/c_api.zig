const std = @import("std");
const bs5930 = @import("bs5930.zig");
const types = @import("types.zig");

const Parser = bs5930.Parser;
const SoilDescription = types.SoilDescription;

// Base allocator for creating arenas
var gpa = std.heap.GeneralPurposeAllocator(.{}){};
const base_allocator = gpa.allocator();

// Helper to convert Zig string to C string using a specific allocator
fn toCString(allocator: std.mem.Allocator, str: []const u8) ![*:0]const u8 {
    const c_str = try allocator.allocSentinel(u8, str.len, 0);
    @memcpy(c_str[0..str.len], str);
    return c_str;
}

// Parse a soil/rock description and return JSON
// Caller must free the returned string with desc_parser_free_result
export fn desc_parser_parse(description: [*:0]const u8) ?[*:0]const u8 {
    const desc = std.mem.span(description);
    
    // Create arena for this parse operation
    var arena = std.heap.ArenaAllocator.init(base_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    
    var parser = Parser.init(allocator);
    const result = parser.parse(desc) catch return null;
    defer result.deinit(allocator);
    
    // Generate JSON output
    const json = result.toJson(allocator) catch return null;
    
    // We need to copy the JSON to a non-arena allocator so it survives
    const persistent_json = base_allocator.dupeZ(u8, json) catch return null;
    
    return persistent_json.ptr;
}

// Free a result string returned by desc_parser_parse
export fn desc_parser_free_result(result: ?[*:0]const u8) void {
    if (result) |r| {
        const slice = std.mem.span(r);
        base_allocator.free(slice);
    }
}
