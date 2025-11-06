const std = @import("std");
const wms = @import("wms");
const vectorize = @import("vectorize");
const feature_info = @import("feature_info");

/// Complete end-to-end workflow demonstrating:
/// GetMap → PNG Decode → Vectorize → GetFeatureInfo → Annotate Polygons → WKT Output
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const stdout = std.io.getStdOut().writer();

    try stdout.print("=== BGS WMS End-to-End Workflow ===\n\n", .{});

    // Step 1: Initialize BGS WMS client
    try stdout.print("Step 1: Initializing BGS WMS client...\n", .{});
    var client = try wms.createBGSClient(allocator);
    defer client.deinit();
    try stdout.print("  ✓ Connected to: {s}\n\n", .{client.base_url});

    // Step 2: Request geology map
    try stdout.print("Step 2: Requesting bedrock geology map...\n", .{});
    const bbox = wms.BoundingBox{
        .min_x = 400000,
        .min_y = 400000,
        .max_x = 405200,
        .max_y = 405200,
        .crs = .EPSG27700,
    };

    const map_request = wms.GetMapRequest{
        .layers = wms.BGSLayers.BEDROCK_50K,
        .bbox = bbox,
        .width = 256,
        .height = 256,
        .format = .PNG,
    };

    const map_image = client.getMap(map_request) catch |err| {
        try stdout.print("  ✗ Cannot fetch map without network: {}\n", .{err});
        try stdout.print("\nRunning offline demonstration instead...\n\n", .{});
        return demonstrateOfflineWorkflow(allocator, stdout);
    };
    defer allocator.free(map_image);
    try stdout.print("  ✓ Received map: {} bytes\n\n", .{map_image.len});

    // Step 3: Parse PNG and vectorize
    try stdout.print("Step 3: Parsing PNG and vectorizing raster to polygons...\n", .{});
    var vec = vectorize.parsePNG(allocator, map_image) catch |err| {
        try stdout.print("  ✗ PNG parsing failed: {}\n\n", .{err});
        return;
    };
    defer vec.deinit();
    try stdout.print("  ✓ Parsed {}x{} image\n", .{vec.width, vec.height});

    // Extract polygons with minimum area threshold
    const min_area = 50; // Minimum 50 pixels
    var polygons = try vec.extractPolygons(min_area);
    defer {
        for (polygons) |*poly| {
            poly.deinit(allocator);
        }
        allocator.free(polygons);
    }
    try stdout.print("  ✓ Extracted {} polygons (min area: {} pixels)\n\n", .{polygons.len, min_area});

    // Step 4: Enrich polygons with geological attributes
    try stdout.print("Step 4: Enriching polygons with geological attributes...\n", .{});
    const max_polygons_to_query = @min(polygons.len, 5); // Query up to 5 polygons
    
    for (polygons[0..max_polygons_to_query], 0..) |*polygon, i| {
        // Use centroid of first point as query location
        if (polygon.points.len == 0) continue;
        
        const pixel = polygon.points[0];
        
        const feature_request = wms.GetFeatureInfoRequest{
            .layers = wms.BGSLayers.BEDROCK_50K,
            .query_layers = wms.BGSLayers.BEDROCK_50K,
            .bbox = bbox,
            .width = map_request.width,
            .height = map_request.height,
            .x = pixel.x,
            .y = pixel.y,
            .i = pixel.x,
            .j = pixel.y,
            .info_format = .HTML,
        };

        const feature_response = client.getFeatureInfo(feature_request) catch |err| {
            try stdout.print("  ⚠ Failed to get feature info for polygon {}: {}\n", .{i, err});
            continue;
        };
        defer allocator.free(feature_response);

        // Parse attributes
        var attrs = feature_info.parse(allocator, feature_response) catch |err| {
            try stdout.print("  ⚠ Failed to parse feature info for polygon {}: {}\n", .{i, err});
            continue;
        };
        
        // Transfer ownership of attributes to polygon
        polygon.attributes.deinit(); // Clear default empty map
        polygon.attributes = attrs;

        try stdout.print("  ✓ Polygon {} enriched with {} attributes\n", .{i, attrs.count()});
    }
    try stdout.print("\n", .{});

    // Step 5: Generate WKT output with attributes
    try stdout.print("Step 5: Generating WKT output...\n", .{});
    const output_count = @min(polygons.len, 3); // Output first 3 polygons
    
    for (polygons[0..output_count], 0..) |polygon, i| {
        const wkt = try polygon.toWKT(allocator, bbox, map_request.width, map_request.height);
        defer allocator.free(wkt);

        try stdout.print("\nPolygon {}:\n", .{i});
        try stdout.print("  Color: RGB({}, {}, {})\n", .{polygon.color.r, polygon.color.g, polygon.color.b});
        try stdout.print("  Boundary points: {}\n", .{polygon.points.len});
        
        if (polygon.attributes.count() > 0) {
            try stdout.print("  Attributes:\n", .{});
            var attr_it = polygon.attributes.iterator();
            while (attr_it.next()) |entry| {
                try stdout.print("    {s} = {s}\n", .{entry.key_ptr.*, entry.value_ptr.*});
            }
        }
        
        try stdout.print("  WKT: {s}\n", .{wkt[0..@min(150, wkt.len)]});
        if (wkt.len > 150) {
            try stdout.print("       ... ({} more chars)\n", .{wkt.len - 150});
        }
    }

    try stdout.print("\n=== Workflow Complete ===\n", .{});
    try stdout.print("\nSummary:\n", .{});
    try stdout.print("  • Fetched {}x{} geology map\n", .{map_request.width, map_request.height});
    try stdout.print("  • Vectorized into {} polygons\n", .{polygons.len});
    try stdout.print("  • Queried attributes for {} polygons\n", .{max_polygons_to_query});
    try stdout.print("  • Generated WKT output with geological attributes\n", .{});
}

fn demonstrateOfflineWorkflow(allocator: std.mem.Allocator, stdout: anytype) !void {
    try stdout.print("=== Offline Workflow Demonstration ===\n\n", .{});

    // Create synthetic test data
    try stdout.print("Creating synthetic 20x20 geological map...\n", .{});
    var vec = try vectorize.Vectorizer.init(allocator, 20, 20);
    defer vec.deinit();

    // Simulate three geological units with different colors
    const chalk = vectorize.Color{ .r = 255, .g = 250, .b = 240 }; // Light cream
    const sandstone = vectorize.Color{ .r = 220, .g = 180, .b = 140 }; // Sandy brown
    const clay = vectorize.Color{ .r = 160, .g = 140, .b = 120 }; // Gray-brown

    var y: u32 = 0;
    while (y < 20) : (y += 1) {
        var x: u32 = 0;
        while (x < 20) : (x += 1) {
            if (y < 7) {
                vec.setPixel(x, y, chalk);
            } else if (y < 14) {
                vec.setPixel(x, y, sandstone);
            } else {
                vec.setPixel(x, y, clay);
            }
        }
    }

    try stdout.print("  ✓ Created 20x20 map with 3 geological units\n\n", .{});

    // Vectorize
    try stdout.print("Vectorizing...\n", .{});
    const polygons = try vec.extractPolygons(10);
    defer {
        for (polygons) |*poly| {
            poly.deinit(allocator);
        }
        allocator.free(polygons);
    }
    try stdout.print("  ✓ Extracted {} polygons\n\n", .{polygons.len});

    // Manually add attributes to demonstrate the full workflow
    try stdout.print("Simulating geological attributes...\n", .{});
    const geological_units = [_]struct {
        color: vectorize.Color,
        rcs: []const u8,
        lex_rcs: []const u8,
        age: []const u8,
    }{
        .{ .color = chalk, .rcs = "CHALK", .lex_rcs = "CHALK-WHITE", .age = "Late Cretaceous" },
        .{ .color = sandstone, .rcs = "SANDSTONE", .lex_rcs = "SANDSTONE-YELLOW", .age = "Jurassic" },
        .{ .color = clay, .rcs = "CLAY", .lex_rcs = "CLAY-BROWN", .age = "Triassic" },
    };

    for (polygons) |*polygon| {
        for (geological_units) |unit| {
            if (polygon.color.equals(unit.color)) {
                try polygon.attributes.put(
                    try allocator.dupe(u8, "RCS"),
                    try allocator.dupe(u8, unit.rcs)
                );
                try polygon.attributes.put(
                    try allocator.dupe(u8, "LEX_RCS"),
                    try allocator.dupe(u8, unit.lex_rcs)
                );
                try polygon.attributes.put(
                    try allocator.dupe(u8, "Age"),
                    try allocator.dupe(u8, unit.age)
                );
                break;
            }
        }
    }
    try stdout.print("  ✓ Added attributes to {} polygons\n\n", .{polygons.len});

    // Generate WKT
    try stdout.print("Generating WKT output...\n\n", .{});
    const bbox = wms.BoundingBox{
        .min_x = 400000,
        .min_y = 100000,
        .max_x = 402000,
        .max_y = 102000,
        .crs = .EPSG27700,
    };

    for (polygons, 0..) |polygon, i| {
        const wkt = try polygon.toWKT(allocator, bbox, 20, 20);
        defer allocator.free(wkt);

        try stdout.print("Polygon {}:\n", .{i});
        try stdout.print("  Color: RGB({}, {}, {})\n", .{polygon.color.r, polygon.color.g, polygon.color.b});
        try stdout.print("  Attributes:\n", .{});
        
        var attr_it = polygon.attributes.iterator();
        while (attr_it.next()) |entry| {
            try stdout.print("    {s} = {s}\n", .{entry.key_ptr.*, entry.value_ptr.*});
        }
        
        try stdout.print("  WKT: {s}\n\n", .{wkt[0..@min(100, wkt.len)]});
    }

    try stdout.print("=== Offline Demonstration Complete ===\n", .{});
}
