const std = @import("std");
const Allocator = std.mem.Allocator;
const client = @import("client.zig");
const png_decoder = @import("png.zig");

pub const Color = client.Color;

pub const Pixel = struct {
    x: u32,
    y: u32,
};

pub const Polygon = struct {
    points: []Pixel,
    color: Color,
    bbox: client.BoundingBox,
    crs: client.CRS,
    attributes: std.StringHashMap([]const u8),

    pub fn deinit(self: *Polygon, allocator: Allocator) void {
        allocator.free(self.points);
        var it = self.attributes.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        self.attributes.deinit();
    }

    /// Convert polygon to WKT (Well-Known Text) format
    pub fn toWKT(self: Polygon, allocator: Allocator, img_bbox: client.BoundingBox, img_width: u32, img_height: u32) ![]u8 {
        if (self.points.len == 0) return try allocator.dupe(u8, "POLYGON EMPTY");

        var wkt = std.ArrayList(u8).init(allocator);
        errdefer wkt.deinit();

        try wkt.appendSlice("POLYGON((");

        // Calculate pixel to coordinate transformation
        const x_scale = (img_bbox.max_x - img_bbox.min_x) / @as(f64, @floatFromInt(img_width));
        const y_scale = (img_bbox.max_y - img_bbox.min_y) / @as(f64, @floatFromInt(img_height));

        for (self.points, 0..) |pixel, i| {
            const x = img_bbox.min_x + @as(f64, @floatFromInt(pixel.x)) * x_scale;
            const y = img_bbox.max_y - @as(f64, @floatFromInt(pixel.y)) * y_scale; // Flip Y axis

            try std.fmt.format(wkt.writer(), "{d} {d}", .{ x, y });
            if (i < self.points.len - 1) {
                try wkt.appendSlice(", ");
            }
        }

        // Close the polygon
        if (self.points.len > 0) {
            const first = self.points[0];
            const x = img_bbox.min_x + @as(f64, @floatFromInt(first.x)) * x_scale;
            const y = img_bbox.max_y - @as(f64, @floatFromInt(first.y)) * y_scale;
            try std.fmt.format(wkt.writer(), ", {d} {d}", .{ x, y });
        }

        try wkt.appendSlice("))");

        return wkt.toOwnedSlice();
    }

    /// Simplify polygon using Douglas-Peucker algorithm
    /// epsilon: maximum distance threshold (in pixel units)
    pub fn simplify(self: *Polygon, allocator: Allocator, epsilon: f64) !void {
        if (self.points.len <= 2) return; // Nothing to simplify

        var simplified = std.ArrayList(Pixel).init(allocator);
        defer simplified.deinit();

        try douglasPeucker(self.points, &simplified, epsilon);

        // Replace points with simplified version
        const new_points = try simplified.toOwnedSlice();
        allocator.free(self.points);
        self.points = new_points;
    }

    /// Get formatted attributes string
    pub fn formatAttributes(self: Polygon, allocator: Allocator) ![]u8 {
        var result = std.ArrayList(u8).init(allocator);
        errdefer result.deinit();

        var it = self.attributes.iterator();
        var first = true;
        while (it.next()) |entry| {
            if (!first) try result.appendSlice("; ");
            try std.fmt.format(result.writer(), "{s}={s}", .{ entry.key_ptr.*, entry.value_ptr.* });
            first = false;
        }

        return result.toOwnedSlice();
    }
};

/// Douglas-Peucker line simplification algorithm
fn douglasPeucker(points: []const Pixel, result: *std.ArrayList(Pixel), epsilon: f64) !void {
    if (points.len <= 2) {
        // Add all points if too few to simplify
        for (points) |pt| {
            try result.append(pt);
        }
        return;
    }

    // Find the point with maximum distance from the line between first and last
    var max_dist: f64 = 0.0;
    var max_index: usize = 0;

    const first = points[0];
    const last = points[points.len - 1];

    for (points[1 .. points.len - 1], 1..) |point, i| {
        const dist = perpendicularDistance(point, first, last);
        if (dist > max_dist) {
            max_dist = dist;
            max_index = i;
        }
    }

    // If max distance is greater than epsilon, recursively simplify
    if (max_dist > epsilon) {
        // Recursively simplify left and right segments
        var left_result = std.ArrayList(Pixel).init(result.allocator);
        defer left_result.deinit();
        try douglasPeucker(points[0 .. max_index + 1], &left_result, epsilon);

        var right_result = std.ArrayList(Pixel).init(result.allocator);
        defer right_result.deinit();
        try douglasPeucker(points[max_index..], &right_result, epsilon);

        // Combine results (skip last point of left to avoid duplication)
        for (left_result.items[0 .. left_result.items.len - 1]) |pt| {
            try result.append(pt);
        }
        for (right_result.items) |pt| {
            try result.append(pt);
        }
    } else {
        // Just keep first and last points
        try result.append(first);
        try result.append(last);
    }
}

/// Calculate perpendicular distance from a point to a line segment
fn perpendicularDistance(point: Pixel, line_start: Pixel, line_end: Pixel) f64 {
    const px = @as(f64, @floatFromInt(point.x));
    const py = @as(f64, @floatFromInt(point.y));
    const x1 = @as(f64, @floatFromInt(line_start.x));
    const y1 = @as(f64, @floatFromInt(line_start.y));
    const x2 = @as(f64, @floatFromInt(line_end.x));
    const y2 = @as(f64, @floatFromInt(line_end.y));

    const dx = x2 - x1;
    const dy = y2 - y1;

    // Handle case where line segment is a point
    if (dx == 0 and dy == 0) {
        const dist_x = px - x1;
        const dist_y = py - y1;
        return @sqrt(dist_x * dist_x + dist_y * dist_y);
    }

    // Calculate perpendicular distance using cross product
    const numerator = @abs(dy * px - dx * py + x2 * y1 - y2 * x1);
    const denominator = @sqrt(dx * dx + dy * dy);

    return numerator / denominator;
}

/// Simple flood-fill based vectorization of raster images
pub const Vectorizer = struct {
    allocator: Allocator,
    width: u32,
    height: u32,
    pixels: []Color,
    visited: []bool,

    pub fn init(allocator: Allocator, width: u32, height: u32) !Vectorizer {
        const pixel_count = width * height;
        const pixels = try allocator.alloc(Color, pixel_count);
        const visited = try allocator.alloc(bool, pixel_count);
        @memset(visited, false);

        return Vectorizer{
            .allocator = allocator,
            .width = width,
            .height = height,
            .pixels = pixels,
            .visited = visited,
        };
    }

    pub fn deinit(self: *Vectorizer) void {
        self.allocator.free(self.pixels);
        self.allocator.free(self.visited);
    }

    pub fn setPixel(self: *Vectorizer, x: u32, y: u32, color: Color) void {
        if (x >= self.width or y >= self.height) return;
        const idx = y * self.width + x;
        self.pixels[idx] = color;
    }

    pub fn getPixel(self: Vectorizer, x: u32, y: u32) ?Color {
        if (x >= self.width or y >= self.height) return null;
        const idx = y * self.width + x;
        return self.pixels[idx];
    }

    /// Extract polygons using flood-fill algorithm
    pub fn extractPolygons(self: *Vectorizer, min_area: u32) ![]Polygon {
        var polygons = std.ArrayList(Polygon).init(self.allocator);
        errdefer {
            for (polygons.items) |*poly| {
                poly.deinit(self.allocator);
            }
            polygons.deinit();
        }

        @memset(self.visited, false);

        var y: u32 = 0;
        while (y < self.height) : (y += 1) {
            var x: u32 = 0;
            while (x < self.width) : (x += 1) {
                const idx = y * self.width + x;
                if (!self.visited[idx]) {
                    const color = self.pixels[idx];
                    var boundary = std.ArrayList(Pixel).init(self.allocator);
                    defer boundary.deinit();

                    const area = try self.floodFill(x, y, color, &boundary);
                    
                    if (area >= min_area and boundary.items.len > 0) {
                        const polygon = Polygon{
                            .points = try boundary.toOwnedSlice(),
                            .color = color,
                            .bbox = undefined, // Will be set by caller
                            .crs = .EPSG27700, // Default to OSGB
                            .attributes = std.StringHashMap([]const u8).init(self.allocator),
                        };
                        try polygons.append(polygon);
                    } else {
                        boundary.clearRetainingCapacity();
                    }
                }
            }
        }

        return polygons.toOwnedSlice();
    }

    fn floodFill(self: *Vectorizer, start_x: u32, start_y: u32, target_color: Color, boundary: *std.ArrayList(Pixel)) !u32 {
        var area: u32 = 0;
        var stack = std.ArrayList(Pixel).init(self.allocator);
        defer stack.deinit();

        try stack.append(Pixel{ .x = start_x, .y = start_y });

        while (stack.items.len > 0) {
            const pixel = stack.pop() orelse break;
            
            if (pixel.x >= self.width or pixel.y >= self.height) continue;
            const idx = pixel.y * self.width + pixel.x;

            if (self.visited[idx]) continue;
            if (!self.pixels[idx].equals(target_color)) continue;

            self.visited[idx] = true;
            area += 1;

            // Check if this is a boundary pixel
            if (self.isBoundaryPixel(pixel.x, pixel.y, target_color)) {
                try boundary.append(pixel);
            }

            // Add neighbors (using ensureUnusedCapacity for better performance)
            try stack.ensureUnusedCapacity(4);
            if (pixel.x > 0) stack.appendAssumeCapacity(Pixel{ .x = pixel.x - 1, .y = pixel.y });
            if (pixel.x < self.width - 1) stack.appendAssumeCapacity(Pixel{ .x = pixel.x + 1, .y = pixel.y });
            if (pixel.y > 0) stack.appendAssumeCapacity(Pixel{ .x = pixel.x, .y = pixel.y - 1 });
            if (pixel.y < self.height - 1) stack.appendAssumeCapacity(Pixel{ .x = pixel.x, .y = pixel.y + 1 });
        }

        return area;
    }

    fn isBoundaryPixel(self: Vectorizer, x: u32, y: u32, color: Color) bool {
        // A pixel is on the boundary if any of its neighbors has a different color
        const neighbors = [_]struct { dx: i32, dy: i32 }{
            .{ .dx = -1, .dy = 0 },
            .{ .dx = 1, .dy = 0 },
            .{ .dx = 0, .dy = -1 },
            .{ .dx = 0, .dy = 1 },
        };

        for (neighbors) |n| {
            const nx = @as(i32, @intCast(x)) + n.dx;
            const ny = @as(i32, @intCast(y)) + n.dy;
            
            if (nx < 0 or ny < 0 or nx >= @as(i32, @intCast(self.width)) or ny >= @as(i32, @intCast(self.height))) {
                return true; // Edge of image
            }

            const neighbor_color = self.getPixel(@intCast(nx), @intCast(ny)).?;
            if (!neighbor_color.equals(color)) {
                return true;
            }
        }

        return false;
    }
};

/// Parse PNG image data and create vectorizer
pub fn parsePNG(allocator: Allocator, data: []const u8) !Vectorizer {
    var png_image = try png_decoder.decode(allocator, data);
    defer png_image.deinit();
    
    var vectorizer = try Vectorizer.init(allocator, png_image.width, png_image.height);
    errdefer vectorizer.deinit();
    
    // Copy pixels from PNG image to vectorizer
    @memcpy(vectorizer.pixels, png_image.pixels);
    
    return vectorizer;
}

/// Parse simple PPM (P3) format for testing
pub fn parsePPM(allocator: Allocator, data: []const u8) !Vectorizer {
    var lines = std.mem.splitScalar(u8, data, '\n');
    
    // Parse header
    const magic = lines.next() orelse return error.InvalidFormat;
    if (!std.mem.eql(u8, std.mem.trim(u8, magic, " \r\n\t"), "P3")) {
        return error.InvalidFormat;
    }

    // Skip comments
    var line = lines.next() orelse return error.InvalidFormat;
    while (line.len > 0 and line[0] == '#') {
        line = lines.next() orelse return error.InvalidFormat;
    }

    // Parse dimensions
    var dims = std.mem.tokenizeScalar(u8, line, ' ');
    const width_str = dims.next() orelse return error.InvalidFormat;
    const height_str = dims.next() orelse return error.InvalidFormat;
    const width = try std.fmt.parseInt(u32, width_str, 10);
    const height = try std.fmt.parseInt(u32, height_str, 10);

    // Parse max value
    const max_val_line = lines.next() orelse return error.InvalidFormat;
    const max_val = try std.fmt.parseInt(u32, std.mem.trim(u8, max_val_line, " \r\n\t"), 10);
    _ = max_val;

    var vectorizer = try Vectorizer.init(allocator, width, height);
    errdefer vectorizer.deinit();

    // Parse pixel data
    var y: u32 = 0;
    while (y < height) : (y += 1) {
        var x: u32 = 0;
        while (x < width) : (x += 1) {
            const r_line = lines.next() orelse return error.InvalidFormat;
            const g_line = lines.next() orelse return error.InvalidFormat;
            const b_line = lines.next() orelse return error.InvalidFormat;

            const r = try std.fmt.parseInt(u8, std.mem.trim(u8, r_line, " \r\n\t"), 10);
            const g = try std.fmt.parseInt(u8, std.mem.trim(u8, g_line, " \r\n\t"), 10);
            const b = try std.fmt.parseInt(u8, std.mem.trim(u8, b_line, " \r\n\t"), 10);

            vectorizer.setPixel(x, y, Color{ .r = r, .g = g, .b = b });
        }
    }

    return vectorizer;
}

test "Color equality" {
    const c1 = Color{ .r = 255, .g = 0, .b = 0 };
    const c2 = Color{ .r = 255, .g = 0, .b = 0 };
    const c3 = Color{ .r = 0, .g = 255, .b = 0 };

    try std.testing.expect(c1.equals(c2));
    try std.testing.expect(!c1.equals(c3));
}

test "Vectorizer initialization" {
    const allocator = std.testing.allocator;
    var vectorizer = try Vectorizer.init(allocator, 10, 10);
    defer vectorizer.deinit();

    try std.testing.expectEqual(@as(u32, 10), vectorizer.width);
    try std.testing.expectEqual(@as(u32, 10), vectorizer.height);
}

test "Polygon to WKT conversion" {
    const allocator = std.testing.allocator;
    
    const points = try allocator.alloc(Pixel, 4);
    points[0] = Pixel{ .x = 0, .y = 0 };
    points[1] = Pixel{ .x = 10, .y = 0 };
    points[2] = Pixel{ .x = 10, .y = 10 };
    points[3] = Pixel{ .x = 0, .y = 10 };

    var polygon = Polygon{
        .points = points,
        .color = Color{ .r = 255, .g = 0, .b = 0 },
        .bbox = client.BoundingBox{
            .min_x = 400000,
            .min_y = 400000,
            .max_x = 401000,
            .max_y = 401000,
            .crs = .EPSG27700,
        },
        .crs = .EPSG27700,
        .attributes = std.StringHashMap([]const u8).init(allocator),
    };
    defer polygon.deinit(allocator);

    const img_bbox = client.BoundingBox{
        .min_x = 400000,
        .min_y = 400000,
        .max_x = 401000,
        .max_y = 401000,
        .crs = .EPSG27700,
    };

    const wkt = try polygon.toWKT(allocator, img_bbox, 100, 100);
    defer allocator.free(wkt);

    try std.testing.expect(std.mem.startsWith(u8, wkt, "POLYGON(("));
    try std.testing.expect(std.mem.endsWith(u8, wkt, "))"));
}

test "Douglas-Peucker polygon simplification" {
    const allocator = std.testing.allocator;
    
    // Create a polygon with collinear points that can be simplified
    const points = try allocator.alloc(Pixel, 6);
    points[0] = Pixel{ .x = 0, .y = 0 };
    points[1] = Pixel{ .x = 10, .y = 0 };
    points[2] = Pixel{ .x = 20, .y = 0 }; // Collinear, should be removed
    points[3] = Pixel{ .x = 30, .y = 0 };
    points[4] = Pixel{ .x = 30, .y = 10 };
    points[5] = Pixel{ .x = 0, .y = 10 };

    var polygon = Polygon{
        .points = points,
        .color = Color{ .r = 255, .g = 0, .b = 0 },
        .bbox = client.BoundingBox{
            .min_x = 400000,
            .min_y = 400000,
            .max_x = 401000,
            .max_y = 401000,
            .crs = .EPSG27700,
        },
        .crs = .EPSG27700,
        .attributes = std.StringHashMap([]const u8).init(allocator),
    };
    defer polygon.deinit(allocator);

    const original_count = polygon.points.len;
    
    // Simplify with epsilon = 1.0 (should remove collinear points)
    try polygon.simplify(allocator, 1.0);
    
    // Should have fewer points after simplification
    try std.testing.expect(polygon.points.len < original_count);
}

test "Perpendicular distance calculation" {
    const p = Pixel{ .x = 10, .y = 10 };
    const line_start = Pixel{ .x = 0, .y = 0 };
    const line_end = Pixel{ .x = 20, .y = 0 };
    
    const dist = perpendicularDistance(p, line_start, line_end);
    
    // Point (10, 10) is 10 units away from horizontal line at y=0
    try std.testing.expectApproxEqAbs(10.0, dist, 0.01);
}

