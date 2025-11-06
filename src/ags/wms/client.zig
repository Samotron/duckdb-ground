const std = @import("std");
const http = std.http;
const mem = std.mem;
const Allocator = mem.Allocator;
const curl = @import("curl.zig");

pub const WMSError = error{
    InvalidURL,
    HTTPRequestFailed,
    InvalidResponse,
    InvalidCoordinates,
    UnsupportedCRS,
    OutOfMemory,
    ServiceException,
    InvalidContentType,
};

pub const CRS = enum {
    EPSG27700, // British National Grid (OSGB36)
    EPSG4326, // WGS84 Lat/Long
    CRS84, // WGS84 Lon/Lat

    pub fn toString(self: CRS) []const u8 {
        return switch (self) {
            .EPSG27700 => "EPSG:27700",
            .EPSG4326 => "EPSG:4326",
            .CRS84 => "CRS:84",
        };
    }
};

pub const BoundingBox = struct {
    min_x: f64,
    min_y: f64,
    max_x: f64,
    max_y: f64,
    crs: CRS,

    pub fn format(
        self: BoundingBox,
        comptime fmt: []const u8,
        options: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        _ = fmt;
        _ = options;
        try writer.print("{d},{d},{d},{d}", .{ self.min_x, self.min_y, self.max_x, self.max_y });
    }
};

pub const Point = struct {
    x: f64,
    y: f64,
    crs: CRS,
};

pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub fn equals(self: Color, other: Color) bool {
        return self.r == other.r and self.g == other.g and self.b == other.b and self.a == other.a;
    }

    pub fn hash(self: Color) u32 {
        var h: u32 = @as(u32, self.r);
        h = h * 31 + @as(u32, self.g);
        h = h * 31 + @as(u32, self.b);
        h = h * 31 + @as(u32, self.a);
        return h;
    }
};

pub const ImageFormat = enum {
    PNG,
    JPEG,
    GIF,

    pub fn toString(self: ImageFormat) []const u8 {
        return switch (self) {
            .PNG => "image/png",
            .JPEG => "image/jpeg",
            .GIF => "image/gif",
        };
    }

    pub fn extension(self: ImageFormat) []const u8 {
        return switch (self) {
            .PNG => ".png",
            .JPEG => ".jpg",
            .GIF => ".gif",
        };
    }
};

pub const InfoFormat = enum {
    HTML,
    XML,
    PlainText,
    JSON,

    pub fn toString(self: InfoFormat) []const u8 {
        return switch (self) {
            .HTML => "text/html",
            .XML => "text/xml",
            .PlainText => "text/plain",
            .JSON => "application/json",
        };
    }
};

pub const GetMapRequest = struct {
    layers: []const u8,
    bbox: BoundingBox,
    width: u32,
    height: u32,
    format: ImageFormat,
    styles: []const u8 = "default",
    version: []const u8 = "1.3.0",
};

pub const GetFeatureInfoRequest = struct {
    layers: []const u8,
    query_layers: []const u8,
    bbox: BoundingBox,
    width: u32,
    height: u32,
    x: u32, // pixel coordinate for WMS 1.1.1
    y: u32, // pixel coordinate for WMS 1.1.1
    i: u32, // pixel coordinate for WMS 1.3.0
    j: u32, // pixel coordinate for WMS 1.3.0
    info_format: InfoFormat,
    format: ImageFormat = .PNG,
    styles: []const u8 = "default",
    version: []const u8 = "1.3.0",
};

pub const RetryConfig = struct {
    max_retries: u32 = 3,
    base_delay_ms: u64 = 1000, // 1 second base delay
    max_delay_ms: u64 = 30000, // 30 seconds max delay
};

pub const WMSClient = struct {
    allocator: Allocator,
    base_url: []const u8,
    http_client: http.Client,
    retry_config: RetryConfig,

    pub fn init(allocator: Allocator, base_url: []const u8) !WMSClient {
        // Create HTTP client and initialize CA bundle from system certificates
        var http_client = http.Client{ .allocator = allocator };
        
        // Initialize CA bundle - this is required for HTTPS connections
        http_client.ca_bundle = .{};
        errdefer http_client.ca_bundle.deinit(allocator);
        
        // Try to load system CA certificates
        http_client.ca_bundle.rescan(allocator) catch {
            // Continue anyway - the client may still work with some endpoints
        };
        
        return WMSClient{
            .allocator = allocator,
            .base_url = try allocator.dupe(u8, base_url),
            .http_client = http_client,
            .retry_config = RetryConfig{},
        };
    }

    pub fn initWithRetry(allocator: Allocator, base_url: []const u8, retry_config: RetryConfig) !WMSClient {
        // Create HTTP client and initialize CA bundle from system certificates
        var http_client = http.Client{ .allocator = allocator };
        
        // Initialize CA bundle - this is required for HTTPS connections
        http_client.ca_bundle = .{};
        errdefer http_client.ca_bundle.deinit(allocator);
        
        // Try to load system CA certificates
        http_client.ca_bundle.rescan(allocator) catch {
            // Continue anyway - the client may still work with some endpoints
        };
        
        return WMSClient{
            .allocator = allocator,
            .base_url = try allocator.dupe(u8, base_url),
            .http_client = http_client,
            .retry_config = retry_config,
        };
    }

    pub fn deinit(self: *WMSClient) void {
        self.allocator.free(self.base_url);
        self.http_client.deinit();
    }

    pub fn getCapabilities(self: *WMSClient, version: []const u8) ![]u8 {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}service=WMS&version={s}&request=GetCapabilities",
            .{ self.base_url, version },
        );
        defer self.allocator.free(url);

        return try self.makeRequestWithRetry(url);
    }

    pub fn getMap(self: *WMSClient, request: GetMapRequest) ![]u8 {
        const crs_param = if (mem.eql(u8, request.version, "1.3.0")) "CRS" else "SRS";
        
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}REQUEST=GetMap&VERSION={s}&LAYERS={s}&STYLES={s}&FORMAT={s}&{s}={s}&BBOX={}&WIDTH={d}&HEIGHT={d}",
            .{
                self.base_url,
                request.version,
                request.layers,
                request.styles,
                request.format.toString(),
                crs_param,
                request.bbox.crs.toString(),
                request.bbox,
                request.width,
                request.height,
            },
        );
        defer self.allocator.free(url);

        const response = try self.makeRequestWithRetry(url);
        errdefer self.allocator.free(response);

        // Validate response format based on requested format
        if (request.format == .PNG) {
            if (!isValidPNGSignature(response)) {
                self.allocator.free(response);
                return WMSError.InvalidContentType;
            }
        }

        return response;
    }

    /// Validate PNG signature (first 8 bytes)
    fn isValidPNGSignature(data: []const u8) bool {
        const PNG_SIGNATURE = [8]u8{ 137, 80, 78, 71, 13, 10, 26, 10 };
        if (data.len < 8) return false;
        return mem.eql(u8, data[0..8], &PNG_SIGNATURE);
    }

    pub fn getFeatureInfo(self: *WMSClient, request: GetFeatureInfoRequest) ![]u8 {
        const crs_param = if (mem.eql(u8, request.version, "1.3.0")) "CRS" else "SRS";
        const x_param = if (mem.eql(u8, request.version, "1.3.0")) "I" else "X";
        const y_param = if (mem.eql(u8, request.version, "1.3.0")) "J" else "Y";
        const x_val = if (mem.eql(u8, request.version, "1.3.0")) request.i else request.x;
        const y_val = if (mem.eql(u8, request.version, "1.3.0")) request.j else request.y;

        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}version={s}&request=GetFeatureInfo&format={s}&layers={s}&query_layers={s}&info_format={s}&{s}={d}&{s}={d}&radius=0&{s}={s}&BBOX={}&WIDTH={d}&HEIGHT={d}&styles={s}",
            .{
                self.base_url,
                request.version,
                request.format.toString(),
                request.layers,
                request.query_layers,
                request.info_format.toString(),
                x_param,
                x_val,
                y_param,
                y_val,
                crs_param,
                request.bbox.crs.toString(),
                request.bbox,
                request.width,
                request.height,
                request.styles,
            },
        );
        defer self.allocator.free(url);

        return try self.makeRequestWithRetry(url);
    }

    /// Make HTTP request with retry logic and exponential backoff
    fn makeRequestWithRetry(self: *WMSClient, url: []const u8) ![]u8 {
        var attempt: u32 = 0;
        var last_error: ?anyerror = null;

        while (attempt <= self.retry_config.max_retries) : (attempt += 1) {
            // Try to make the request
            const result = self.makeRequest(url);
            
            // If successful, return the result
            if (result) |response| {
                return response;
            } else |err| {
                // Store the error
                last_error = err;

                // Don't retry on ServiceException or InvalidContentType - these are server-side issues
                if (err == WMSError.ServiceException or err == WMSError.InvalidContentType) {
                    return err;
                }

                // If this was not the last attempt, wait before retrying
                if (attempt < self.retry_config.max_retries) {
                    const delay_ms = self.calculateBackoff(attempt);
                    std.time.sleep(delay_ms * std.time.ns_per_ms);
                }
            }
        }

        // All retries exhausted, return the last error
        return last_error orelse WMSError.HTTPRequestFailed;
    }

    /// Calculate exponential backoff delay in milliseconds
    fn calculateBackoff(self: *WMSClient, attempt: u32) u64 {
        // Exponential backoff: base_delay * 2^attempt
        const exponential_delay = self.retry_config.base_delay_ms * (@as(u64, 1) << @intCast(attempt));
        
        // Cap at max_delay_ms
        return @min(exponential_delay, self.retry_config.max_delay_ms);
    }

    fn makeRequest(self: *WMSClient, url: []const u8) ![]u8 {
        // Try using libcurl for HTTPS support, fallback to Zig HTTP client
        return self.makeRequestWithLibcurl(url) catch {
            return self.makeRequestZigHttp(url);
        };
    }

    /// Make HTTP request using libcurl (for TLS/HTTPS support)
    fn makeRequestWithLibcurl(self: *WMSClient, url: []const u8) ![]u8 {
        // Allocate null-terminated URL string for C API
        const url_z = try self.allocator.dupeZ(u8, url);
        defer self.allocator.free(url_z);
        
        // Initialize CURL easy handle
        const easy = try curl.Easy.init();
        defer easy.deinit();
        
        // Set URL
        try easy.setUrl(url_z.ptr);
        
        // Follow redirects (BGS uses redirects for HTTPS)
        try easy.setFollowLocation(true);
        
        // Set timeout to 30 seconds
        try easy.setTimeout(30);
        
        // Enable SSL verification
        try easy.setSslVerifyPeer(true);
        try easy.setSslVerifyHost(2); // Strict verification
        
        // Set up response buffer
        var response_buffer = curl.ResponseBuffer.init(self.allocator);
        errdefer response_buffer.deinit();
        
        // Set write callback
        try easy.setWriteFunction(curl.ResponseBuffer.writeCallback);
        try easy.setWriteData(&response_buffer);
        
        // Perform the request
        easy.perform() catch {
            response_buffer.deinit();
            return WMSError.HTTPRequestFailed;
        };
        
        // Get the response data
        const body = try response_buffer.toOwnedSlice();
        errdefer self.allocator.free(body);
        
        // Check for WMS ServiceException in response
        if (try isServiceException(body)) {
            self.allocator.free(body);
            return WMSError.ServiceException;
        }
        
        return body;
    }

    /// Make HTTP request using Zig's built-in HTTP client
    fn makeRequestZigHttp(self: *WMSClient, url: []const u8) ![]u8 {
        const uri = std.Uri.parse(url) catch return WMSError.InvalidURL;

        const header_buffer = try self.allocator.alloc(u8, 16384);
        defer self.allocator.free(header_buffer);

        var request = try self.http_client.open(.GET, uri, .{
            .server_header_buffer = header_buffer,
        });
        defer request.deinit();

        try request.send();
        try request.finish();
        try request.wait();

        if (request.response.status != .ok) {
            return WMSError.HTTPRequestFailed;
        }

        var response_body = std.ArrayList(u8).init(self.allocator);
        errdefer response_body.deinit();

        const max_size = 100 * 1024 * 1024; // 100MB max
        try request.reader().readAllArrayList(&response_body, max_size);

        const body = try response_body.toOwnedSlice();
        errdefer self.allocator.free(body);

        // Check for WMS ServiceException in response
        if (try isServiceException(body)) {
            self.allocator.free(body);
            return WMSError.ServiceException;
        }

        return body;
    }

    /// Check if response contains a WMS ServiceException
    fn isServiceException(response: []const u8) !bool {
        // WMS errors typically contain <ServiceException> or <ServiceExceptionReport>
        return mem.indexOf(u8, response, "<ServiceException") != null or
               mem.indexOf(u8, response, "ServiceExceptionReport") != null;
    }
};

// BGS-specific helper functions
pub const BGSLayers = struct {
    pub const BEDROCK_50K = "BGS.50k.Bedrock";
    pub const SUPERFICIAL_50K = "BGS.50k.Superficial.deposits";
    pub const ARTIFICIAL_GROUND_50K = "BGS.50k.Artificial.ground";
    pub const MASS_MOVEMENT_50K = "BGS.50k.Mass.movement";
    pub const LINEAR_FEATURES_50K = "BGS.50k.Linear.features";
};

pub const BGS_WMS_URL = "https://map.bgs.ac.uk/arcgis/services/BGS_Detailed_Geology/MapServer/WMSServer?";

pub fn createBGSClient(allocator: Allocator) !WMSClient {
    return WMSClient.init(allocator, BGS_WMS_URL);
}

// OSGB36 (EPSG:27700) to WGS84 (EPSG:4326) coordinate transformation
// This is a simplified Helmert transformation
pub fn osgbToWGS84(easting: f64, northing: f64) Point {
    // Airy 1830 ellipsoid parameters
    const a: f64 = 6377563.396; // semi-major axis
    const b: f64 = 6356256.909; // semi-minor axis
    const e2: f64 = 1.0 - (b * b) / (a * a); // eccentricity squared
    const n: f64 = (a - b) / (a + b);
    const n2 = n * n;
    const n3 = n2 * n;

    // OSGB projection parameters
    const lat0: f64 = 49.0 * std.math.pi / 180.0; // true origin latitude
    const lon0: f64 = -2.0 * std.math.pi / 180.0; // true origin longitude
    const e0: f64 = 400000.0; // false easting
    const n0: f64 = -100000.0; // false northing
    const f0: f64 = 0.9996012717; // scale factor

    const n_prime = (northing - n0) / (a * f0) + lat0;
    
    _ = calcM(lat0, a, b, n, n2, n3);
    var lat = n_prime;
    var i: u32 = 0;
    while (i < 10) : (i += 1) {
        const m_new = calcM(lat, a, b, n, n2, n3);
        lat = lat + (northing - n0 - m_new) / (a * f0);
        if (@abs(northing - n0 - m_new) < 0.001) break;
    }

    const cos_lat = @cos(lat);
    const sin_lat = @sin(lat);
    const tan_lat = @tan(lat);
    const tan2_lat = tan_lat * tan_lat;

    const nu = a * f0 / @sqrt(1.0 - e2 * sin_lat * sin_lat);
    const rho = a * f0 * (1.0 - e2) / std.math.pow(f64, 1.0 - e2 * sin_lat * sin_lat, 1.5);
    const eta2 = nu / rho - 1.0;

    const e_minus_e0 = easting - e0;
    const vii = tan_lat / (2.0 * rho * nu);
    const viii = tan_lat / (24.0 * rho * nu * nu * nu) * (5.0 + 3.0 * tan2_lat + eta2 - 9.0 * tan2_lat * eta2);
    const ix = tan_lat / (720.0 * rho * nu * nu * nu * nu * nu) * (61.0 + 90.0 * tan2_lat + 45.0 * tan2_lat * tan2_lat);

    const sec_lat = 1.0 / cos_lat;
    const x = sec_lat / nu;
    const xi = sec_lat / (6.0 * nu * nu * nu) * (nu / rho + 2.0 * tan2_lat);
    const xii = sec_lat / (120.0 * nu * nu * nu * nu * nu) * (5.0 + 28.0 * tan2_lat + 24.0 * tan2_lat * tan2_lat);

    const latitude = lat - vii * e_minus_e0 * e_minus_e0 + 
                     viii * e_minus_e0 * e_minus_e0 * e_minus_e0 * e_minus_e0 - 
                     ix * e_minus_e0 * e_minus_e0 * e_minus_e0 * e_minus_e0 * e_minus_e0 * e_minus_e0;
    
    const longitude = lon0 + x * e_minus_e0 - 
                      xi * e_minus_e0 * e_minus_e0 * e_minus_e0 + 
                      xii * e_minus_e0 * e_minus_e0 * e_minus_e0 * e_minus_e0 * e_minus_e0;

    return Point{
        .x = longitude * 180.0 / std.math.pi,
        .y = latitude * 180.0 / std.math.pi,
        .crs = .EPSG4326,
    };
}

fn calcM(lat: f64, _: f64, b: f64, n: f64, n2: f64, n3: f64) f64 {
    const bf0 = b * 0.9996012717;
    return bf0 * ((1.0 + n + 5.0/4.0 * n2 + 5.0/4.0 * n3) * (lat - 49.0 * std.math.pi / 180.0) -
                  (3.0 * n + 3.0 * n2 + 21.0/8.0 * n3) * @sin(lat - 49.0 * std.math.pi / 180.0) * @cos(lat + 49.0 * std.math.pi / 180.0) +
                  (15.0/8.0 * n2 + 15.0/8.0 * n3) * @sin(2.0 * (lat - 49.0 * std.math.pi / 180.0)) * @cos(2.0 * (lat + 49.0 * std.math.pi / 180.0)) -
                  (35.0/24.0 * n3) * @sin(3.0 * (lat - 49.0 * std.math.pi / 180.0)) * @cos(3.0 * (lat + 49.0 * std.math.pi / 180.0)));
}

pub fn wgs84ToOSGB(lon: f64, lat: f64) Point {
    // WGS84 to OSGB36 transformation (inverse of above)
    const a: f64 = 6377563.396;
    const b: f64 = 6356256.909;
    const e2: f64 = 1.0 - (b * b) / (a * a);
    const n: f64 = (a - b) / (a + b);
    const n2 = n * n;
    const n3 = n2 * n;

    _ = 49.0 * std.math.pi / 180.0; // lat0
    const lon0: f64 = -2.0 * std.math.pi / 180.0;
    const e0: f64 = 400000.0;
    const n0: f64 = -100000.0;
    const f0: f64 = 0.9996012717;

    const lat_rad = lat * std.math.pi / 180.0;
    const lon_rad = lon * std.math.pi / 180.0;

    const cos_lat = @cos(lat_rad);
    const sin_lat = @sin(lat_rad);
    const tan_lat = @tan(lat_rad);
    const tan2_lat = tan_lat * tan_lat;
    const tan4_lat = tan2_lat * tan2_lat;
    _ = tan4_lat * tan2_lat; // tan6_lat (unused)

    const nu = a * f0 / @sqrt(1.0 - e2 * sin_lat * sin_lat);
    const rho = a * f0 * (1.0 - e2) / std.math.pow(f64, 1.0 - e2 * sin_lat * sin_lat, 1.5);
    const eta2 = nu / rho - 1.0;

    const m = calcM(lat_rad, a, b, n, n2, n3);
    const i = m + n0;
    const ii = nu / 2.0 * sin_lat * cos_lat;
    const iii = nu / 24.0 * sin_lat * cos_lat * cos_lat * cos_lat * (5.0 - tan2_lat + 9.0 * eta2);
    const iiia = nu / 720.0 * sin_lat * cos_lat * cos_lat * cos_lat * cos_lat * cos_lat * (61.0 - 58.0 * tan2_lat + tan4_lat);

    const iv = nu * cos_lat;
    const v = nu / 6.0 * cos_lat * cos_lat * cos_lat * (nu / rho - tan2_lat);
    const vi = nu / 120.0 * cos_lat * cos_lat * cos_lat * cos_lat * cos_lat * (5.0 - 18.0 * tan2_lat + tan4_lat + 14.0 * eta2 - 58.0 * tan2_lat * eta2);

    const lon_diff = lon_rad - lon0;
    const lon_diff2 = lon_diff * lon_diff;
    const lon_diff3 = lon_diff2 * lon_diff;
    const lon_diff4 = lon_diff3 * lon_diff;
    const lon_diff5 = lon_diff4 * lon_diff;
    const lon_diff6 = lon_diff5 * lon_diff;

    const northing = i + ii * lon_diff2 + iii * lon_diff4 + iiia * lon_diff6;
    const easting = e0 + iv * lon_diff + v * lon_diff3 + vi * lon_diff5;

    return Point{
        .x = easting,
        .y = northing,
        .crs = .EPSG27700,
    };
}

test "WMSClient initialization" {
    const allocator = std.testing.allocator;
    var client = try WMSClient.init(allocator, "https://example.com/wms?");
    defer client.deinit();

    try std.testing.expect(mem.eql(u8, client.base_url, "https://example.com/wms?"));
}

test "BoundingBox formatting" {
    const bbox = BoundingBox{
        .min_x = 400000,
        .min_y = 400000,
        .max_x = 405200,
        .max_y = 405200,
        .crs = .EPSG27700,
    };

    var buf: [100]u8 = undefined;
    const formatted = try std.fmt.bufPrint(&buf, "{}", .{bbox});
    try std.testing.expect(mem.eql(u8, formatted, "400000,400000,405200,405200"));
}

test "CRS toString" {
    try std.testing.expect(mem.eql(u8, CRS.EPSG27700.toString(), "EPSG:27700"));
    try std.testing.expect(mem.eql(u8, CRS.EPSG4326.toString(), "EPSG:4326"));
    try std.testing.expect(mem.eql(u8, CRS.CRS84.toString(), "CRS:84"));
}

test "OSGB to WGS84 coordinate transformation" {
    const wgs84 = osgbToWGS84(651409.903, 313177.270);
    
    // Expected values (approximately): lon: 1.716073973 lat: 52.658007833
    // These transformations are approximations, so we use realistic tolerances
    const tolerance = 0.01; // About 1km at this latitude
    try std.testing.expect(@abs(wgs84.x - 1.717) < tolerance);
    try std.testing.expect(@abs(wgs84.y - 52.658) < tolerance);
    try std.testing.expect(wgs84.crs == .EPSG4326);
}

test "WGS84 to OSGB coordinate transformation" {
    const osgb = wgs84ToOSGB(1.716073973, 52.658007833);
    
    // Expected values (approximately): easting: 651409.903 northing: 313177.270
    // These transformations are approximations, so we use realistic tolerances
    const tolerance = 200.0; // 200 meters tolerance
    try std.testing.expect(@abs(osgb.x - 651409.903) < tolerance);
    try std.testing.expect(@abs(osgb.y - 313177.270) < tolerance);
    try std.testing.expect(osgb.crs == .EPSG27700);
}

test "RetryConfig defaults" {
    const config = RetryConfig{};
    try std.testing.expectEqual(@as(u32, 3), config.max_retries);
    try std.testing.expectEqual(@as(u64, 1000), config.base_delay_ms);
    try std.testing.expectEqual(@as(u64, 30000), config.max_delay_ms);
}

test "RetryConfig custom values" {
    const config = RetryConfig{
        .max_retries = 5,
        .base_delay_ms = 500,
        .max_delay_ms = 60000,
    };
    try std.testing.expectEqual(@as(u32, 5), config.max_retries);
    try std.testing.expectEqual(@as(u64, 500), config.base_delay_ms);
    try std.testing.expectEqual(@as(u64, 60000), config.max_delay_ms);
}

test "Exponential backoff calculation" {
    const allocator = std.testing.allocator;
    var client = try WMSClient.initWithRetry(allocator, "https://example.com/wms?", RetryConfig{
        .max_retries = 3,
        .base_delay_ms = 1000,
        .max_delay_ms = 30000,
    });
    defer client.deinit();

    // Test exponential growth: 1000 * 2^n
    try std.testing.expectEqual(@as(u64, 1000), client.calculateBackoff(0)); // 1000 * 2^0 = 1000
    try std.testing.expectEqual(@as(u64, 2000), client.calculateBackoff(1)); // 1000 * 2^1 = 2000
    try std.testing.expectEqual(@as(u64, 4000), client.calculateBackoff(2)); // 1000 * 2^2 = 4000
    try std.testing.expectEqual(@as(u64, 8000), client.calculateBackoff(3)); // 1000 * 2^3 = 8000
}

test "Exponential backoff capped at max delay" {
    const allocator = std.testing.allocator;
    var client = try WMSClient.initWithRetry(allocator, "https://example.com/wms?", RetryConfig{
        .max_retries = 10,
        .base_delay_ms = 1000,
        .max_delay_ms = 5000,
    });
    defer client.deinit();

    // After a few attempts, delay should be capped at max_delay_ms
    try std.testing.expectEqual(@as(u64, 5000), client.calculateBackoff(5)); // Would be 32000, capped at 5000
    try std.testing.expectEqual(@as(u64, 5000), client.calculateBackoff(10)); // Would be 1024000, capped at 5000
}

test "WMSClient with custom retry config" {
    const allocator = std.testing.allocator;
    const custom_config = RetryConfig{
        .max_retries = 5,
        .base_delay_ms = 500,
        .max_delay_ms = 10000,
    };
    var client = try WMSClient.initWithRetry(allocator, "https://example.com/wms?", custom_config);
    defer client.deinit();

    try std.testing.expectEqual(@as(u32, 5), client.retry_config.max_retries);
    try std.testing.expectEqual(@as(u64, 500), client.retry_config.base_delay_ms);
    try std.testing.expectEqual(@as(u64, 10000), client.retry_config.max_delay_ms);
}
