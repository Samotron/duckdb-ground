const std = @import("std");
const wms = @import("wms");
const vectorize = @import("vectorize");
const feature_info = @import("feature_info");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const stdout = std.io.getStdOut().writer();

    try stdout.print("=== BGS WMS Client Example ===\n\n", .{});

    // Initialize BGS WMS client
    var client = try wms.createBGSClient(allocator);
    defer client.deinit();

    try stdout.print("Connected to: {s}\n\n", .{client.base_url});

    // Example 1: Get capabilities
    try stdout.print("1. Getting WMS capabilities...\n", .{});
    const capabilities = client.getCapabilities("1.3.0") catch |err| {
        try stdout.print("   Note: Cannot fetch capabilities without network: {}\n\n", .{err});
        return demonstrateOfflineFeatures(allocator, stdout);
    };
    defer allocator.free(capabilities);
    try stdout.print("   Capabilities XML length: {} bytes\n\n", .{capabilities.len});

    // Example 2: GetMap request for bedrock geology
    try stdout.print("2. Requesting bedrock geology map...\n", .{});
    const map_request = wms.GetMapRequest{
        .layers = wms.BGSLayers.BEDROCK_50K,
        .bbox = wms.BoundingBox{
            .min_x = 400000,
            .min_y = 400000,
            .max_x = 405200,
            .max_y = 405200,
            .crs = .EPSG27700,
        },
        .width = 450,
        .height = 450,
        .format = .PNG,
    };

    const map_image = client.getMap(map_request) catch |err| {
        try stdout.print("   Note: Cannot fetch map without network: {}\n\n", .{err});
        return;
    };
    defer allocator.free(map_image);
    try stdout.print("   Map image size: {} bytes\n\n", .{map_image.len});

    // Example 3: GetFeatureInfo request
    try stdout.print("3. Querying feature info at point...\n", .{});
    const feature_request = wms.GetFeatureInfoRequest{
        .layers = wms.BGSLayers.BEDROCK_50K,
        .query_layers = wms.BGSLayers.BEDROCK_50K,
        .bbox = map_request.bbox,
        .width = 450,
        .height = 450,
        .x = 225,
        .y = 225,
        .i = 225,
        .j = 225,
        .info_format = .HTML,
    };

    const feature_response = try client.getFeatureInfo(feature_request);
    defer allocator.free(feature_response);
    try stdout.print("   Feature info length: {} bytes\n", .{feature_response.len});
    
    // Parse the feature info response
    var attributes = try feature_info.parse(allocator, feature_response);
    defer {
        var it = attributes.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        attributes.deinit();
    }
    
    try stdout.print("   Parsed {} attributes:\n", .{attributes.count()});
    var attr_it = attributes.iterator();
    while (attr_it.next()) |entry| {
        try stdout.print("     {s} = {s}\n", .{entry.key_ptr.*, entry.value_ptr.*});
    }
    try stdout.print("\n", .{});

    // Example 4: Coordinate transformation
    try stdout.print("4. Coordinate transformation examples:\n", .{});
    const osgb_point = wms.Point{ .x = 651409.903, .y = 313177.270, .crs = .EPSG27700 };
    const wgs84_point = wms.osgbToWGS84(osgb_point.x, osgb_point.y);
    try stdout.print("   OSGB: E={d:.2}, N={d:.2}\n", .{ osgb_point.x, osgb_point.y });
    try stdout.print("   WGS84: Lon={d:.6}, Lat={d:.6}\n\n", .{ wgs84_point.x, wgs84_point.y });

    const back_to_osgb = wms.wgs84ToOSGB(wgs84_point.x, wgs84_point.y);
    try stdout.print("   Round-trip back to OSGB: E={d:.2}, N={d:.2}\n\n", .{ back_to_osgb.x, back_to_osgb.y });
}

fn demonstrateOfflineFeatures(allocator: std.mem.Allocator, stdout: anytype) !void {
    try stdout.print("\n=== Offline Feature Demonstration ===\n\n", .{});

    // Demonstrate coordinate transformations
    try stdout.print("1. OSGB to WGS84 coordinate transformation:\n", .{});
    
    const test_coords = [_]struct { e: f64, n: f64 }{
        .{ .e = 651409.903, .n = 313177.270 }, // Cambridge
        .{ .e = 530000, .n = 180000 },         // London area
        .{ .e = 400000, .n = 400000 },         // Midlands
    };

    for (test_coords) |coord| {
        const wgs84 = wms.osgbToWGS84(coord.e, coord.n);
        try stdout.print("   OSGB({d:.0}, {d:.0}) -> WGS84({d:.6}, {d:.6})\n", 
            .{ coord.e, coord.n, wgs84.x, wgs84.y });
    }

    try stdout.print("\n2. Vectorization demonstration:\n", .{});
    
    // Create a simple test image
    var vectorizer = try vectorize.Vectorizer.init(allocator, 10, 10);
    defer vectorizer.deinit();

    const red = vectorize.Color{ .r = 255, .g = 0, .b = 0 };
    const blue = vectorize.Color{ .r = 0, .g = 0, .b = 255 };
    const green = vectorize.Color{ .r = 0, .g = 255, .b = 0 };

    // Create three distinct regions
    var y: u32 = 0;
    while (y < 10) : (y += 1) {
        var x: u32 = 0;
        while (x < 10) : (x += 1) {
            if (x < 3) {
                vectorizer.setPixel(x, y, red);
            } else if (x < 6) {
                vectorizer.setPixel(x, y, blue);
            } else {
                vectorizer.setPixel(x, y, green);
            }
        }
    }

    try stdout.print("   Created 10x10 test image with 3 color regions\n", .{});

    const polygons = try vectorizer.extractPolygons(5);
    defer {
        for (polygons) |*poly| {
            poly.deinit(allocator);
        }
        allocator.free(polygons);
    }

    try stdout.print("   Extracted {} polygons\n", .{polygons.len});

    // Generate WKT for the first polygon
    if (polygons.len > 0) {
        const bbox = wms.BoundingBox{
            .min_x = 400000,
            .min_y = 100000,
            .max_x = 401000,
            .max_y = 101000,
            .crs = .EPSG27700,
        };

        const wkt = try polygons[0].toWKT(allocator, bbox, 10, 10);
        defer allocator.free(wkt);

        try stdout.print("   First polygon WKT: {s}\n", .{wkt[0..@min(100, wkt.len)]});
    }

    try stdout.print("\n3. Available BGS WMS Layers:\n", .{});
    try stdout.print("   - Bedrock: {s}\n", .{wms.BGSLayers.BEDROCK_50K});
    try stdout.print("   - Superficial: {s}\n", .{wms.BGSLayers.SUPERFICIAL_50K});
    try stdout.print("   - Artificial Ground: {s}\n", .{wms.BGSLayers.ARTIFICIAL_GROUND_50K});
    try stdout.print("   - Mass Movement: {s}\n", .{wms.BGSLayers.MASS_MOVEMENT_50K});
    try stdout.print("   - Linear Features: {s}\n", .{wms.BGSLayers.LINEAR_FEATURES_50K});

    try stdout.print("\n=== Example Complete ===\n", .{});
}
