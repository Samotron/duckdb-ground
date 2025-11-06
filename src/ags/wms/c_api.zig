const std = @import("std");
const client = @import("client.zig");
const vectorize = @import("vectorize.zig");
const png = @import("png.zig");
const feature_info = @import("feature_info.zig");

// C-compatible structure for geology polygon
pub const CGeologyPolygon = extern struct {
    wkt: [*:0]const u8,
    color_r: u8,
    color_g: u8,
    color_b: u8,
    color_a: u8,
    point_count: usize,
    simplified_point_count: usize,
    // BGS metadata fields
    lex_d: [*:0]const u8,           // Lexicon description (e.g., "Lower Kinderscout Grit")
    rcs_d: [*:0]const u8,           // Rock classification (e.g., "Sandstone")
    max_period: [*:0]const u8,      // Maximum geological period (e.g., "Carboniferous")
    min_period: [*:0]const u8,      // Minimum geological period
    max_age: [*:0]const u8,         // Maximum age (e.g., "Namurian")
    max_epoch: [*:0]const u8,       // Maximum epoch
    max_era: [*:0]const u8,         // Maximum era (e.g., "Palaeozoic")
    setting_d: [*:0]const u8,       // Geological setting (e.g., "rivers")
    environm_d: [*:0]const u8,      // Environment description
};

// C-compatible structure for geology result
pub const CGeologyResult = extern struct {
    polygon_count: usize,
    polygons: [*]CGeologyPolygon,
    error_message: [*:0]const u8, // Empty string if no error
    arena: *std.heap.ArenaAllocator,
};

// Base allocator for creating arenas
var gpa = std.heap.GeneralPurposeAllocator(.{}){};
const base_allocator = gpa.allocator();

// Helper to convert Zig string to C string
fn toCString(allocator: std.mem.Allocator, str: []const u8) ![*:0]const u8 {
    const c_str = try allocator.allocSentinel(u8, str.len, 0);
    @memcpy(c_str[0..str.len], str);
    return c_str;
}

/// Get bedrock geology polygons within a bounding box
/// Parameters: xmin, ymin, xmax, ymax (British National Grid - EPSG:27700)
/// Optional: width, height (image dimensions in pixels, default 512x512)
/// Optional: simplify_epsilon (Douglas-Peucker epsilon, default 2.0)
export fn wms_get_bedrock_geology(
    xmin: f64,
    ymin: f64,
    xmax: f64,
    ymax: f64,
    width: u32,
    height: u32,
    simplify_epsilon: f64,
) ?*CGeologyResult {
    return wms_get_geology_with_layer(
        xmin, ymin, xmax, ymax, width, height, simplify_epsilon,
        client.BGSLayers.BEDROCK_50K,
    );
}

/// Get superficial geology polygons within a bounding box
/// Parameters: xmin, ymin, xmax, ymax (British National Grid - EPSG:27700)
/// Optional: width, height (image dimensions in pixels, default 512x512)
/// Optional: simplify_epsilon (Douglas-Peucker epsilon, default 2.0)
export fn wms_get_superficial_geology(
    xmin: f64,
    ymin: f64,
    xmax: f64,
    ymax: f64,
    width: u32,
    height: u32,
    simplify_epsilon: f64,
) ?*CGeologyResult {
    return wms_get_geology_with_layer(
        xmin, ymin, xmax, ymax, width, height, simplify_epsilon,
        client.BGSLayers.SUPERFICIAL_50K,
    );
}

/// Get artificial ground polygons within a bounding box
/// Parameters: xmin, ymin, xmax, ymax (British National Grid - EPSG:27700)
/// Optional: width, height (image dimensions in pixels, default 512x512)
/// Optional: simplify_epsilon (Douglas-Peucker epsilon, default 2.0)
export fn wms_get_artificial_ground(
    xmin: f64,
    ymin: f64,
    xmax: f64,
    ymax: f64,
    width: u32,
    height: u32,
    simplify_epsilon: f64,
) ?*CGeologyResult {
    return wms_get_geology_with_layer(
        xmin, ymin, xmax, ymax, width, height, simplify_epsilon,
        client.BGSLayers.ARTIFICIAL_GROUND_50K,
    );
}

/// Get linear geological features within a bounding box
/// Parameters: xmin, ymin, xmax, ymax (British National Grid - EPSG:27700)
/// Optional: width, height (image dimensions in pixels, default 512x512)
/// Optional: simplify_epsilon (Douglas-Peucker epsilon, default 2.0)
export fn wms_get_linear_features(
    xmin: f64,
    ymin: f64,
    xmax: f64,
    ymax: f64,
    width: u32,
    height: u32,
    simplify_epsilon: f64,
) ?*CGeologyResult {
    return wms_get_geology_with_layer(
        xmin, ymin, xmax, ymax, width, height, simplify_epsilon,
        client.BGSLayers.LINEAR_FEATURES_50K,
    );
}

/// Generic function to get geology polygons with a specific layer
fn wms_get_geology_with_layer(
    xmin: f64,
    ymin: f64,
    xmax: f64,
    ymax: f64,
    width: u32,
    height: u32,
    simplify_epsilon: f64,
    layer: []const u8,
) ?*CGeologyResult {
    // Create arena for this request's allocations
    const arena = base_allocator.create(std.heap.ArenaAllocator) catch {
        return null;
    };
    arena.* = std.heap.ArenaAllocator.init(base_allocator);
    const allocator = arena.allocator();
    
    // Create the result struct
    const result = allocator.create(CGeologyResult) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    // Call the internal implementation
    getGeologyImpl(allocator, arena, xmin, ymin, xmax, ymax, width, height, simplify_epsilon, layer, result) catch |err| {
        // On error, populate error message
        const err_msg = std.fmt.allocPrintZ(allocator, "Error fetching geology: {}", .{err}) catch {
            arena.deinit();
            base_allocator.destroy(arena);
            return null;
        };
        
        result.* = .{
            .polygon_count = 0,
            .polygons = undefined,
            .error_message = err_msg,
            .arena = arena,
        };
        return result;
    };

    return result;
}

/// Internal implementation of geology fetching
fn getGeologyImpl(
    allocator: std.mem.Allocator,
    arena: *std.heap.ArenaAllocator,
    xmin: f64,
    ymin: f64,
    xmax: f64,
    ymax: f64,
    width: u32,
    height: u32,
    simplify_epsilon: f64,
    layer: []const u8,
    result: *CGeologyResult,
) !void {
    // Create WMS client (BGS Geology)
    var wms_client = try client.createBGSClient(allocator);
    defer wms_client.deinit();
    
    // Create bounding box
    const bbox = client.BoundingBox{
        .min_x = xmin,
        .min_y = ymin,
        .max_x = xmax,
        .max_y = ymax,
        .crs = .EPSG27700,
    };

    // Create GetMap request with specified layer
    const request = client.GetMapRequest{
        .layers = layer,
        .bbox = bbox,
        .width = width,
        .height = height,
        .format = .PNG,
        .styles = "default",
        .version = "1.3.0",
    };
    
    // Fetch the map image
    const image_data = try wms_client.getMap(request);
    defer allocator.free(image_data);
    
    // Parse PNG and create vectorizer
    var vec = try vectorize.parsePNG(allocator, image_data);
    defer vec.deinit();
    
    // Extract polygons (minimum area: 10 pixels)
    const polygons = try vec.extractPolygons(10);
    defer {
        for (polygons) |*poly| {
            poly.deinit(allocator);
        }
        allocator.free(polygons);
    }
    
    // Fetch BGS metadata for each polygon using GetFeatureInfo
    for (polygons) |*poly| {
        // Calculate centroid in pixel coordinates
        var centroid_x: f64 = 0;
        var centroid_y: f64 = 0;
        for (poly.points) |point| {
            centroid_x += @as(f64, @floatFromInt(point.x));
            centroid_y += @as(f64, @floatFromInt(point.y));
        }
        if (poly.points.len > 0) {
            centroid_x /= @as(f64, @floatFromInt(poly.points.len));
            centroid_y /= @as(f64, @floatFromInt(poly.points.len));
        }
        
        const i_coord: u32 = @intFromFloat(centroid_x);
        const j_coord: u32 = @intFromFloat(centroid_y);
        
        // Create GetFeatureInfo request at centroid using the same layer
        const info_request = client.GetFeatureInfoRequest{
            .layers = layer,
            .query_layers = layer,
            .bbox = bbox,
            .width = width,
            .height = height,
            .x = i_coord,
            .y = j_coord,
            .i = i_coord,
            .j = j_coord,
            .info_format = .XML,
            .version = "1.3.0",
        };
        
        // Try to get feature info, but continue if it fails
        const info_data = wms_client.getFeatureInfo(info_request) catch |err| {
            // Log error but continue - polygon will have empty metadata
            std.debug.print("GetFeatureInfo failed for polygon: {}\n", .{err});
            continue;
        };
        defer allocator.free(info_data);
        
        // Parse the response
        const attributes = feature_info.parse(allocator, info_data) catch |err| {
            std.debug.print("Failed to parse feature info: {}\n", .{err});
            continue;
        };
        
        // Transfer ownership of attributes to polygon
        poly.attributes.deinit(); // Clear existing empty map
        poly.attributes = attributes;
    }
    
    // Simplify polygons if epsilon > 0
    if (simplify_epsilon > 0.0) {
        for (polygons) |*poly| {
            try poly.simplify(allocator, simplify_epsilon);
        }
    }
    
    // Convert to C-compatible structures
    const c_polygons = try allocator.alloc(CGeologyPolygon, polygons.len);
    
    for (polygons, 0..) |*poly, i| {
        const original_count = poly.points.len;
        
        // Update polygon metadata
        poly.bbox = bbox;
        poly.crs = .EPSG27700;
        
        // Convert to WKT
        const wkt = try poly.toWKT(allocator, bbox, width, height);
        const wkt_c = try toCString(allocator, wkt);
        allocator.free(wkt); // We've made a C copy
        
        // Helper to get attribute value or return empty string
        const getAttribute = struct {
            fn get(alloc: std.mem.Allocator, attrs: *const std.StringHashMap([]const u8), key: []const u8) ![*:0]const u8 {
                if (attrs.get(key)) |value| {
                    return try toCString(alloc, value);
                }
                return try toCString(alloc, "");
            }
        }.get;
        
        c_polygons[i] = .{
            .wkt = wkt_c,
            .color_r = poly.color.r,
            .color_g = poly.color.g,
            .color_b = poly.color.b,
            .color_a = poly.color.a,
            .point_count = original_count,
            .simplified_point_count = poly.points.len,
            // BGS metadata fields - extract from attributes
            .lex_d = try getAttribute(allocator, &poly.attributes, "LEX_D"),
            .rcs_d = try getAttribute(allocator, &poly.attributes, "RCS_D"),
            .max_period = try getAttribute(allocator, &poly.attributes, "MAX_PERIOD"),
            .min_period = try getAttribute(allocator, &poly.attributes, "MIN_PERIOD"),
            .max_age = try getAttribute(allocator, &poly.attributes, "MAX_AGE"),
            .max_epoch = try getAttribute(allocator, &poly.attributes, "MAX_EPOCH"),
            .max_era = try getAttribute(allocator, &poly.attributes, "MAX_ERA"),
            .setting_d = try getAttribute(allocator, &poly.attributes, "SETTING_D"),
            .environm_d = try getAttribute(allocator, &poly.attributes, "ENVIRONM_D"),
        };
    }
    
    result.* = .{
        .polygon_count = c_polygons.len,
        .polygons = c_polygons.ptr,
        .error_message = try toCString(allocator, ""),
        .arena = arena,
    };
}

/// Free a geology result
export fn wms_free_geology(result: ?*CGeologyResult) void {
    if (result) |r| {
        const arena_ptr: *std.heap.ArenaAllocator = @ptrCast(@alignCast(r.arena));
        arena_ptr.deinit();
        base_allocator.destroy(arena_ptr);
    }
}
