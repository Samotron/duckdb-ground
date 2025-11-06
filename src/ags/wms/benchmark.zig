const std = @import("std");
const wms = @import("wms");
const vectorize = @import("vectorize");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const stdout = std.io.getStdOut().writer();

    try stdout.print("=== WMS Vectorization Performance Benchmark ===\n\n", .{});

    // Test different image sizes
    const sizes = [_]u32{ 100, 200, 450, 800, 1000 };

    for (sizes) |size| {
        try stdout.print("Testing {d}x{d} image...\n", .{ size, size });

        // Create test image with random geological-like patterns
        var vectorizer = try vectorize.Vectorizer.init(allocator, size, size);
        defer vectorizer.deinit();

        // Create 5 different geological units with distinct colors
        const colors = [_]vectorize.Color{
            .{ .r = 255, .g = 200, .b = 180, .a = 255 }, // Chalk
            .{ .r = 220, .g = 180, .b = 100, .a = 255 }, // Sandstone
            .{ .r = 150, .g = 150, .b = 150, .a = 255 }, // Clay
            .{ .r = 180, .g = 220, .b = 200, .a = 255 }, // Limestone
            .{ .r = 200, .g = 100, .b = 100, .a = 255 }, // Mudstone
        };

        // Fill with random geological patterns
        var prng = std.Random.DefaultPrng.init(42);
        const random = prng.random();

        var y: u32 = 0;
        while (y < size) : (y += 1) {
            var x: u32 = 0;
            while (x < size) : (x += 1) {
                // Create geological zones based on position
                const zone = @as(usize, @intCast((y / (size / 5)))) % colors.len;
                // Add some noise
                const noise_offset = random.intRangeAtMost(i32, -1, 1);
                const color_idx = @as(usize, @intCast(@max(0, @min(@as(i32, @intCast(zone)) + noise_offset, @as(i32, @intCast(colors.len - 1))))));
                vectorizer.setPixel(x, y, colors[color_idx]);
            }
        }

        // Benchmark polygon extraction
        const start_time = std.time.nanoTimestamp();
        const polygons = try vectorizer.extractPolygons(10);
        const extract_time = std.time.nanoTimestamp() - start_time;

        try stdout.print("  Extraction time: {d:.2}ms\n", .{@as(f64, @floatFromInt(extract_time)) / 1_000_000.0});
        try stdout.print("  Polygons found: {d}\n", .{polygons.len});

        if (polygons.len > 0) {
            // Calculate average boundary points
            var total_points: usize = 0;
            for (polygons) |poly| {
                total_points += poly.points.len;
            }
            const avg_points = @as(f64, @floatFromInt(total_points)) / @as(f64, @floatFromInt(polygons.len));
            try stdout.print("  Average points per polygon: {d:.1}\n", .{avg_points});

            // Benchmark polygon simplification
            var simplified_count: usize = 0;
            const simplify_start = std.time.nanoTimestamp();
            for (polygons) |*poly| {
                const before = poly.points.len;
                try poly.simplify(allocator, 2.0); // epsilon = 2 pixels
                simplified_count += before - poly.points.len;
            }
            const simplify_time = std.time.nanoTimestamp() - simplify_start;

            try stdout.print("  Simplification time: {d:.2}ms\n", .{@as(f64, @floatFromInt(simplify_time)) / 1_000_000.0});
            try stdout.print("  Points removed: {d}\n", .{simplified_count});

            // Calculate new average
            total_points = 0;
            for (polygons) |poly| {
                total_points += poly.points.len;
            }
            const avg_simplified = @as(f64, @floatFromInt(total_points)) / @as(f64, @floatFromInt(polygons.len));
            try stdout.print("  Average points after simplification: {d:.1}\n", .{avg_simplified});
        }

        // Clean up
        for (polygons) |*poly| {
            poly.deinit(allocator);
        }
        allocator.free(polygons);

        try stdout.print("\n", .{});
    }

    try stdout.print("=== Benchmark Complete ===\n", .{});
}
