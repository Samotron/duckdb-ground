const std = @import("std");
const testing = std.testing;
const client = @import("wms");
const vectorize = @import("vectorize");

// Integration tests for the WMS client

test "BGS Client initialization" {
    const allocator = testing.allocator;
    var wms_client = try client.createBGSClient(allocator);
    defer wms_client.deinit();

    try testing.expect(std.mem.eql(u8, wms_client.base_url, client.BGS_WMS_URL));
}

test "GetMap request URL construction" {
    const allocator = testing.allocator;
    var wms_client = try client.WMSClient.init(allocator, "https://test.com/wms?");
    defer wms_client.deinit();

    const request = client.GetMapRequest{
        .layers = "test.layer",
        .bbox = client.BoundingBox{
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

    // We can't actually make the request without a real server,
    // but we can verify the request structure is created correctly
    try testing.expectEqual(client.ImageFormat.PNG, request.format);
    try testing.expectEqual(client.CRS.EPSG27700, request.bbox.crs);
}

test "GetFeatureInfo request URL construction" {
    const allocator = testing.allocator;
    var wms_client = try client.WMSClient.init(allocator, "https://test.com/wms?");
    defer wms_client.deinit();

    const request = client.GetFeatureInfoRequest{
        .layers = "test.layer",
        .query_layers = "test.layer",
        .bbox = client.BoundingBox{
            .min_x = 400000,
            .min_y = 400000,
            .max_x = 405200,
            .max_y = 405200,
            .crs = .EPSG27700,
        },
        .width = 450,
        .height = 450,
        .x = 200,
        .y = 400,
        .i = 200,
        .j = 400,
        .info_format = .HTML,
    };

    try testing.expectEqual(client.InfoFormat.HTML, request.info_format);
}

test "Polygon vectorization workflow" {
    const allocator = testing.allocator;

    // Create a simple test image (5x5 with two colors)
    var vectorizer = try vectorize.Vectorizer.init(allocator, 5, 5);
    defer vectorizer.deinit();

    const red = vectorize.Color{ .r = 255, .g = 0, .b = 0 };
    const blue = vectorize.Color{ .r = 0, .g = 0, .b = 255 };

    // Create a red square in top-left and blue in bottom-right
    var y: u32 = 0;
    while (y < 5) : (y += 1) {
        var x: u32 = 0;
        while (x < 5) : (x += 1) {
            if (x < 2 and y < 2) {
                vectorizer.setPixel(x, y, red);
            } else {
                vectorizer.setPixel(x, y, blue);
            }
        }
    }

    const polygons = try vectorizer.extractPolygons(1);
    defer {
        for (polygons) |*poly| {
            poly.deinit(allocator);
        }
        allocator.free(polygons);
    }

    try testing.expect(polygons.len >= 1);
}

test "Polygon to WKT with OSGB coordinates" {
    const allocator = testing.allocator;

    const points = try allocator.alloc(vectorize.Pixel, 4);
    points[0] = vectorize.Pixel{ .x = 0, .y = 0 };
    points[1] = vectorize.Pixel{ .x = 100, .y = 0 };
    points[2] = vectorize.Pixel{ .x = 100, .y = 100 };
    points[3] = vectorize.Pixel{ .x = 0, .y = 100 };

    var polygon = vectorize.Polygon{
        .points = points,
        .color = vectorize.Color{ .r = 180, .g = 180, .b = 180 },
        .bbox = client.BoundingBox{
            .min_x = 400000,
            .min_y = 100000,
            .max_x = 410000,
            .max_y = 110000,
            .crs = .EPSG27700,
        },
        .crs = .EPSG27700,
        .attributes = std.StringHashMap([]const u8).init(allocator),
    };
    defer polygon.deinit(allocator);

    const img_bbox = client.BoundingBox{
        .min_x = 400000,
        .min_y = 100000,
        .max_x = 410000,
        .max_y = 110000,
        .crs = .EPSG27700,
    };

    const wkt = try polygon.toWKT(allocator, img_bbox, 100, 100);
    defer allocator.free(wkt);

    // Verify WKT format
    try testing.expect(std.mem.startsWith(u8, wkt, "POLYGON(("));
    try testing.expect(std.mem.endsWith(u8, wkt, "))"));
    try testing.expect(std.mem.indexOf(u8, wkt, "400000") != null);
}

test "Coordinate transformation roundtrip" {
    // Test that transforming coordinates back and forth gives similar results
    const original_lon: f64 = -2.0;
    const original_lat: f64 = 51.0;

    const osgb = client.wgs84ToOSGB(original_lon, original_lat);
    const wgs84 = client.osgbToWGS84(osgb.x, osgb.y);

    const tolerance = 0.01; // ~1km tolerance
    try testing.expect(@abs(wgs84.x - original_lon) < tolerance);
    try testing.expect(@abs(wgs84.y - original_lat) < tolerance);
}

test "Multiple polygon extraction" {
    const allocator = testing.allocator;

    var vectorizer = try vectorize.Vectorizer.init(allocator, 10, 10);
    defer vectorizer.deinit();

    const red = vectorize.Color{ .r = 255, .g = 0, .b = 0 };
    const green = vectorize.Color{ .r = 0, .g = 255, .b = 0 };
    const blue = vectorize.Color{ .r = 0, .g = 0, .b = 255 };

    // Create three distinct regions
    var y: u32 = 0;
    while (y < 10) : (y += 1) {
        var x: u32 = 0;
        while (x < 10) : (x += 1) {
            if (x < 3) {
                vectorizer.setPixel(x, y, red);
            } else if (x < 6) {
                vectorizer.setPixel(x, y, green);
            } else {
                vectorizer.setPixel(x, y, blue);
            }
        }
    }

    const polygons = try vectorizer.extractPolygons(5);
    defer {
        for (polygons) |*poly| {
            poly.deinit(allocator);
        }
        allocator.free(polygons);
    }

    try testing.expect(polygons.len == 3);
}

test "Polygon attribute handling" {
    const allocator = testing.allocator;

    const points = try allocator.alloc(vectorize.Pixel, 3);
    points[0] = vectorize.Pixel{ .x = 0, .y = 0 };
    points[1] = vectorize.Pixel{ .x = 10, .y = 0 };
    points[2] = vectorize.Pixel{ .x = 5, .y = 10 };

    var polygon = vectorize.Polygon{
        .points = points,
        .color = vectorize.Color{ .r = 200, .g = 100, .b = 50 },
        .bbox = client.BoundingBox{
            .min_x = 0,
            .min_y = 0,
            .max_x = 100,
            .max_y = 100,
            .crs = .EPSG27700,
        },
        .crs = .EPSG27700,
        .attributes = std.StringHashMap([]const u8).init(allocator),
    };
    defer polygon.deinit(allocator);

    // Add some attributes
    try polygon.attributes.put(
        try allocator.dupe(u8, "RCS"),
        try allocator.dupe(u8, "SAND"),
    );
    try polygon.attributes.put(
        try allocator.dupe(u8, "LEX_RCS"),
        try allocator.dupe(u8, "TIDAL FLAT DEPOSITS"),
    );

    const attrs = try polygon.formatAttributes(allocator);
    defer allocator.free(attrs);

    try testing.expect(std.mem.indexOf(u8, attrs, "RCS=SAND") != null);
    try testing.expect(std.mem.indexOf(u8, attrs, "LEX_RCS=TIDAL FLAT DEPOSITS") != null);
}

test "BGS layer constants" {
    try testing.expect(std.mem.eql(u8, client.BGSLayers.BEDROCK_50K, "BGS.50k.Bedrock"));
    try testing.expect(std.mem.eql(u8, client.BGSLayers.SUPERFICIAL_50K, "BGS.50k.Superficial.deposits"));
    try testing.expect(std.mem.eql(u8, client.BGSLayers.ARTIFICIAL_GROUND_50K, "BGS.50k.Artificial.ground"));
    try testing.expect(std.mem.eql(u8, client.BGSLayers.MASS_MOVEMENT_50K, "BGS.50k.Mass.movement"));
}

test "Image format extensions" {
    try testing.expect(std.mem.eql(u8, client.ImageFormat.PNG.extension(), ".png"));
    try testing.expect(std.mem.eql(u8, client.ImageFormat.JPEG.extension(), ".jpg"));
    try testing.expect(std.mem.eql(u8, client.ImageFormat.GIF.extension(), ".gif"));
}

test "CRS coordinate systems" {
    const epsg27700 = client.CRS.EPSG27700;
    const epsg4326 = client.CRS.EPSG4326;
    const crs84 = client.CRS.CRS84;

    try testing.expect(std.mem.eql(u8, epsg27700.toString(), "EPSG:27700"));
    try testing.expect(std.mem.eql(u8, epsg4326.toString(), "EPSG:4326"));
    try testing.expect(std.mem.eql(u8, crs84.toString(), "CRS:84"));
}
