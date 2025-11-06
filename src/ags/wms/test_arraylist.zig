const std = @import("std");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();
    
    var list = std.ArrayList(u32).init(allocator);
    defer list.deinit();
    
    try list.append(1);
    try list.append(2);
    
    // Use slice and manually manage the stack
    while (list.items.len > 0) {
        const val = list.items[list.items.len - 1];
        _ = list.orderedRemove(list.items.len - 1);
        std.debug.print("{}\n", .{val});
    }
}
