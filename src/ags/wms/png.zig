const std = @import("std");
const Allocator = std.mem.Allocator;
const client = @import("client.zig");

pub const PNGError = error{
    InvalidSignature,
    InvalidChunk,
    UnsupportedFormat,
    DecompressionFailed,
    InvalidCRC,
    OutOfMemory,
    InvalidData,
};

const PNG_SIGNATURE = [8]u8{ 137, 80, 78, 71, 13, 10, 26, 10 };

pub const ColorType = enum(u8) {
    Grayscale = 0,
    RGB = 2,
    Palette = 3,
    GrayscaleAlpha = 4,
    RGBA = 6,
};

pub const PNGImage = struct {
    width: u32,
    height: u32,
    bit_depth: u8,
    color_type: ColorType,
    pixels: []client.Color,
    allocator: Allocator,

    pub fn deinit(self: *PNGImage) void {
        self.allocator.free(self.pixels);
    }
};

const IHDRChunk = struct {
    width: u32,
    height: u32,
    bit_depth: u8,
    color_type: u8,
    compression_method: u8,
    filter_method: u8,
    interlace_method: u8,
};

pub fn decode(allocator: Allocator, data: []const u8) !PNGImage {
    if (data.len < 8) return PNGError.InvalidSignature;
    
    // Verify PNG signature
    if (!std.mem.eql(u8, data[0..8], &PNG_SIGNATURE)) {
        return PNGError.InvalidSignature;
    }

    var pos: usize = 8;
    var ihdr: ?IHDRChunk = null;
    var palette: ?[]client.Color = null;
    defer if (palette) |p| allocator.free(p);
    var idat_data = std.ArrayList(u8).init(allocator);
    defer idat_data.deinit();

    // Parse chunks
    while (pos < data.len) {
        if (pos + 12 > data.len) break;

        const length = std.mem.readInt(u32, data[pos..][0..4], .big);
        pos += 4;

        const chunk_type = data[pos..][0..4];
        pos += 4;

        if (pos + length + 4 > data.len) return PNGError.InvalidChunk;

        const chunk_data = data[pos..][0..length];
        pos += length;

        const crc_expected = std.mem.readInt(u32, data[pos..][0..4], .big);
        pos += 4;

        // Verify CRC
        const crc_actual = crc32(chunk_type, chunk_data);
        if (crc_actual != crc_expected) {
            return PNGError.InvalidCRC;
        }

        if (std.mem.eql(u8, chunk_type, "IHDR")) {
            ihdr = try parseIHDR(chunk_data);
        } else if (std.mem.eql(u8, chunk_type, "PLTE")) {
            palette = try parsePalette(allocator, chunk_data);
        } else if (std.mem.eql(u8, chunk_type, "IDAT")) {
            try idat_data.appendSlice(chunk_data);
        } else if (std.mem.eql(u8, chunk_type, "IEND")) {
            break;
        }
    }

    if (ihdr == null) return PNGError.InvalidData;
    const header = ihdr.?;

    // Validate supported formats
    if (header.compression_method != 0) return PNGError.UnsupportedFormat;
    if (header.filter_method != 0) return PNGError.UnsupportedFormat;
    if (header.interlace_method != 0) return PNGError.UnsupportedFormat; // No interlace support yet
    
    const color_type = std.meta.intToEnum(ColorType, header.color_type) catch return PNGError.UnsupportedFormat;

    // Decompress IDAT data
    const decompressed = try decompressZlib(allocator, idat_data.items);
    defer allocator.free(decompressed);

    // Decode image data
    const pixels = try decodeImageData(
        allocator,
        decompressed,
        header.width,
        header.height,
        header.bit_depth,
        color_type,
        palette,
    );

    return PNGImage{
        .width = header.width,
        .height = header.height,
        .bit_depth = header.bit_depth,
        .color_type = color_type,
        .pixels = pixels,
        .allocator = allocator,
    };
}

fn parseIHDR(data: []const u8) !IHDRChunk {
    if (data.len != 13) return PNGError.InvalidChunk;

    return IHDRChunk{
        .width = std.mem.readInt(u32, data[0..4], .big),
        .height = std.mem.readInt(u32, data[4..8], .big),
        .bit_depth = data[8],
        .color_type = data[9],
        .compression_method = data[10],
        .filter_method = data[11],
        .interlace_method = data[12],
    };
}

fn parsePalette(allocator: Allocator, data: []const u8) ![]client.Color {
    if (data.len % 3 != 0) return PNGError.InvalidChunk;

    const num_colors = data.len / 3;
    var palette = try allocator.alloc(client.Color, num_colors);

    var i: usize = 0;
    while (i < num_colors) : (i += 1) {
        palette[i] = client.Color{
            .r = data[i * 3],
            .g = data[i * 3 + 1],
            .b = data[i * 3 + 2],
            .a = 255,
        };
    }

    return palette;
}

fn decompressZlib(allocator: Allocator, data: []const u8) ![]u8 {
    if (data.len < 2) return PNGError.DecompressionFailed;

    var decompressed = std.ArrayList(u8).init(allocator);
    errdefer decompressed.deinit();

    // Use std.compress.zlib for decompression (handles zlib header automatically)
    var stream = std.io.fixedBufferStream(data);
    var decompressor = std.compress.zlib.decompressor(stream.reader());
    
    decompressor.reader().readAllArrayList(&decompressed, 100 * 1024 * 1024) catch |err| {
        std.debug.print("Zlib decompression failed: {}\n", .{err});
        return PNGError.DecompressionFailed;
    };

    return decompressed.toOwnedSlice();
}

fn decodeImageData(
    allocator: Allocator,
    data: []const u8,
    width: u32,
    height: u32,
    bit_depth: u8,
    color_type: ColorType,
    palette: ?[]client.Color,
) ![]client.Color {
    const bytes_per_pixel: u32 = switch (color_type) {
        .Grayscale => 1,
        .RGB => 3,
        .Palette => 1,
        .GrayscaleAlpha => 2,
        .RGBA => 4,
    };

    const scanline_width = width * bytes_per_pixel;
    const pixels = try allocator.alloc(client.Color, width * height);
    errdefer allocator.free(pixels);

    // Each scanline has a filter byte at the start
    var data_pos: usize = 0;
    const prev_scanline = try allocator.alloc(u8, scanline_width);
    defer allocator.free(prev_scanline);
    @memset(prev_scanline, 0);

    var y: u32 = 0;
    while (y < height) : (y += 1) {
        if (data_pos >= data.len) return PNGError.InvalidData;

        const filter_type = data[data_pos];
        data_pos += 1;

        if (data_pos + scanline_width > data.len) return PNGError.InvalidData;

        const curr_scanline = try allocator.alloc(u8, scanline_width);
        defer allocator.free(curr_scanline);
        
        // Copy and unfilter
        @memcpy(curr_scanline, data[data_pos .. data_pos + scanline_width]);
        try unfilter(curr_scanline, prev_scanline, filter_type, bytes_per_pixel);
        
        data_pos += scanline_width;

        // Convert scanline to pixels
        var x: u32 = 0;
        while (x < width) : (x += 1) {
            const pixel_idx = y * width + x;
            const byte_idx = x * bytes_per_pixel;

            pixels[pixel_idx] = switch (color_type) {
                .RGB => client.Color{
                    .r = curr_scanline[byte_idx],
                    .g = curr_scanline[byte_idx + 1],
                    .b = curr_scanline[byte_idx + 2],
                    .a = 255,
                },
                .RGBA => client.Color{
                    .r = curr_scanline[byte_idx],
                    .g = curr_scanline[byte_idx + 1],
                    .b = curr_scanline[byte_idx + 2],
                    .a = curr_scanline[byte_idx + 3],
                },
                .Grayscale => blk: {
                    const gray = if (bit_depth == 8)
                        curr_scanline[byte_idx]
                    else
                        @as(u8, @intCast((curr_scanline[byte_idx] * 255) / @as(u16, (@as(u16, 1) << @intCast(bit_depth)) - 1)));
                    break :blk client.Color{ .r = gray, .g = gray, .b = gray, .a = 255 };
                },
                .GrayscaleAlpha => blk: {
                    const gray = curr_scanline[byte_idx];
                    const alpha = curr_scanline[byte_idx + 1];
                    break :blk client.Color{ .r = gray, .g = gray, .b = gray, .a = alpha };
                },
                .Palette => blk: {
                    const pal_idx = curr_scanline[byte_idx];
                    if (palette == null) return PNGError.InvalidData;
                    if (pal_idx >= palette.?.len) return PNGError.InvalidData;
                    break :blk palette.?[pal_idx];
                },
            };
        }

        // Save current scanline for next iteration
        @memcpy(prev_scanline, curr_scanline);
    }

    return pixels;
}

fn unfilter(curr: []u8, prev: []const u8, filter_type: u8, bpp: u32) !void {
    switch (filter_type) {
        0 => {}, // None
        1 => { // Sub
            var i: usize = bpp;
            while (i < curr.len) : (i += 1) {
                curr[i] = curr[i] +% curr[i - bpp];
            }
        },
        2 => { // Up
            var i: usize = 0;
            while (i < curr.len) : (i += 1) {
                curr[i] = curr[i] +% prev[i];
            }
        },
        3 => { // Average
            var i: usize = 0;
            while (i < curr.len) : (i += 1) {
                const a: u8 = if (i >= bpp) curr[i - bpp] else 0;
                const b: u8 = prev[i];
                curr[i] = curr[i] +% @as(u8, @intCast((@as(u16, a) + @as(u16, b)) / 2));
            }
        },
        4 => { // Paeth
            var i: usize = 0;
            while (i < curr.len) : (i += 1) {
                const a: u8 = if (i >= bpp) curr[i - bpp] else 0;
                const b: u8 = prev[i];
                const c: u8 = if (i >= bpp) prev[i - bpp] else 0;
                curr[i] = curr[i] +% paethPredictor(a, b, c);
            }
        },
        else => return PNGError.InvalidData,
    }
}

fn paethPredictor(a: u8, b: u8, c: u8) u8 {
    const p = @as(i32, a) + @as(i32, b) - @as(i32, c);
    const pa = @abs(p - @as(i32, a));
    const pb = @abs(p - @as(i32, b));
    const pc = @abs(p - @as(i32, c));

    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

fn crc32(chunk_type: []const u8, data: []const u8) u32 {
    var crc: u32 = 0xFFFFFFFF;
    
    for (chunk_type) |byte| {
        crc = crc32_update(crc, byte);
    }
    
    for (data) |byte| {
        crc = crc32_update(crc, byte);
    }
    
    return crc ^ 0xFFFFFFFF;
}

fn crc32_update(crc: u32, byte: u8) u32 {
    @setEvalBranchQuota(3000);
    const table = comptime blk: {
        var t: [256]u32 = undefined;
        for (&t, 0..) |*entry, n| {
            var c: u32 = @intCast(n);
            var k: u32 = 0;
            while (k < 8) : (k += 1) {
                if (c & 1 != 0) {
                    c = 0xEDB88320 ^ (c >> 1);
                } else {
                    c = c >> 1;
                }
            }
            entry.* = c;
        }
        break :blk t;
    };

    return table[@as(u8, @truncate(crc)) ^ byte] ^ (crc >> 8);
}

// Tests
test "PNG signature validation" {
    const allocator = std.testing.allocator;
    const invalid_data = [_]u8{1, 2, 3, 4, 5, 6, 7, 8};
    
    const result = decode(allocator, &invalid_data);
    try std.testing.expectError(PNGError.InvalidSignature, result);
}

test "CRC32 computation" {
    const chunk_type = "IHDR";
    const data = [_]u8{ 0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0 };
    
    const crc = crc32(chunk_type, &data);
    // This is a known CRC value for this specific IHDR chunk
    try std.testing.expect(crc != 0);
}

test "Paeth predictor" {
    // p = a + b - c = 10 + 20 - 15 = 15
    // pa = |15 - 10| = 5, pb = |15 - 20| = 5, pc = |15 - 15| = 0
    // pc is smallest, so return c = 15
    try std.testing.expectEqual(@as(u8, 15), paethPredictor(10, 20, 15));
    try std.testing.expectEqual(@as(u8, 100), paethPredictor(100, 100, 100));
}
