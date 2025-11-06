const std = @import("std");

/// libcurl FFI bindings for HTTPS requests
/// This provides a minimal subset of libcurl functionality needed for WMS requests

// CURL error codes
pub const CURLcode = enum(c_int) {
    CURLE_OK = 0,
    CURLE_UNSUPPORTED_PROTOCOL = 1,
    CURLE_FAILED_INIT = 2,
    CURLE_URL_MALFORMAT = 3,
    CURLE_COULDNT_RESOLVE_PROXY = 5,
    CURLE_COULDNT_RESOLVE_HOST = 6,
    CURLE_COULDNT_CONNECT = 7,
    CURLE_HTTP_RETURNED_ERROR = 22,
    CURLE_WRITE_ERROR = 23,
    CURLE_OPERATION_TIMEDOUT = 28,
    CURLE_SSL_CONNECT_ERROR = 35,
    CURLE_PEER_FAILED_VERIFICATION = 51,
    CURLE_GOT_NOTHING = 52,
    CURLE_RECV_ERROR = 56,
    CURLE_SSL_CERTPROBLEM = 58,
    CURLE_SSL_CIPHER = 59,
    _,
};

// CURL options
pub const CURLoption = enum(c_int) {
    CURLOPT_URL = 10002,
    CURLOPT_WRITEFUNCTION = 20011,
    CURLOPT_WRITEDATA = 10001,
    CURLOPT_FOLLOWLOCATION = 52,
    CURLOPT_TIMEOUT = 13,
    CURLOPT_SSL_VERIFYPEER = 64,
    CURLOPT_SSL_VERIFYHOST = 81,
    CURLOPT_ERRORBUFFER = 10010,
    _,
};

// Opaque CURL handle
pub const CURL = opaque {};

// Callback function type for writing received data
pub const WriteCallback = *const fn (ptr: [*]const u8, size: usize, nmemb: usize, userdata: *anyopaque) callconv(.C) usize;

// External C functions from libcurl
extern "c" fn curl_global_init(flags: c_long) CURLcode;
extern "c" fn curl_global_cleanup() void;
extern "c" fn curl_easy_init() ?*CURL;
extern "c" fn curl_easy_cleanup(handle: *CURL) void;
extern "c" fn curl_easy_setopt(handle: *CURL, option: CURLoption, ...) CURLcode;
extern "c" fn curl_easy_perform(handle: *CURL) CURLcode;
extern "c" fn curl_easy_strerror(code: CURLcode) [*:0]const u8;

// Global initialization flags
pub const CURL_GLOBAL_DEFAULT: c_long = 3; // SSL + Win32
pub const CURL_GLOBAL_ALL: c_long = 3;

/// Initialize libcurl globally (call once at startup)
pub fn globalInit() !void {
    const result = curl_global_init(CURL_GLOBAL_DEFAULT);
    if (result != .CURLE_OK) {
        return error.CurlInitFailed;
    }
}

/// Cleanup libcurl globally (call once at shutdown)
pub fn globalCleanup() void {
    curl_global_cleanup();
}

/// CURL easy interface wrapper
pub const Easy = struct {
    handle: *CURL,

    /// Create a new CURL easy handle
    pub fn init() !Easy {
        const handle = curl_easy_init() orelse return error.CurlInitFailed;
        return Easy{ .handle = handle };
    }

    /// Clean up the CURL easy handle
    pub fn deinit(self: Easy) void {
        curl_easy_cleanup(self.handle);
    }

    /// Set a string option
    pub fn setUrl(self: Easy, url: [*:0]const u8) !void {
        const result = curl_easy_setopt(self.handle, .CURLOPT_URL, url);
        if (result != .CURLE_OK) {
            return error.CurlSetoptFailed;
        }
    }

    /// Set write callback function
    pub fn setWriteFunction(self: Easy, callback: WriteCallback) !void {
        const result = curl_easy_setopt(self.handle, .CURLOPT_WRITEFUNCTION, callback);
        if (result != .CURLE_OK) {
            return error.CurlSetoptFailed;
        }
    }

    /// Set write callback userdata
    pub fn setWriteData(self: Easy, data: *anyopaque) !void {
        const result = curl_easy_setopt(self.handle, .CURLOPT_WRITEDATA, data);
        if (result != .CURLE_OK) {
            return error.CurlSetoptFailed;
        }
    }

    /// Enable following redirects
    pub fn setFollowLocation(self: Easy, follow: bool) !void {
        const value: c_long = if (follow) 1 else 0;
        const result = curl_easy_setopt(self.handle, .CURLOPT_FOLLOWLOCATION, value);
        if (result != .CURLE_OK) {
            return error.CurlSetoptFailed;
        }
    }

    /// Set timeout in seconds
    pub fn setTimeout(self: Easy, timeout_secs: c_long) !void {
        const result = curl_easy_setopt(self.handle, .CURLOPT_TIMEOUT, timeout_secs);
        if (result != .CURLE_OK) {
            return error.CurlSetoptFailed;
        }
    }

    /// Set SSL peer verification (1 = verify, 0 = don't verify)
    pub fn setSslVerifyPeer(self: Easy, verify: bool) !void {
        const value: c_long = if (verify) 1 else 0;
        const result = curl_easy_setopt(self.handle, .CURLOPT_SSL_VERIFYPEER, value);
        if (result != .CURLE_OK) {
            return error.CurlSetoptFailed;
        }
    }

    /// Set SSL host verification (2 = strict, 1 = check existence, 0 = don't verify)
    pub fn setSslVerifyHost(self: Easy, verify_level: c_long) !void {
        const result = curl_easy_setopt(self.handle, .CURLOPT_SSL_VERIFYHOST, verify_level);
        if (result != .CURLE_OK) {
            return error.CurlSetoptFailed;
        }
    }

    /// Perform the request
    pub fn perform(self: Easy) !void {
        const result = curl_easy_perform(self.handle);
        if (result != .CURLE_OK) {
            const err_str = curl_easy_strerror(result);
            _ = err_str; // Error string available for debugging
            return error.CurlPerformFailed;
        }
    }
};

/// Helper structure for collecting response data
pub const ResponseBuffer = struct {
    data: std.ArrayList(u8),

    pub fn init(allocator: std.mem.Allocator) ResponseBuffer {
        return .{
            .data = std.ArrayList(u8).init(allocator),
        };
    }

    pub fn deinit(self: *ResponseBuffer) void {
        self.data.deinit();
    }

    /// Write callback compatible with libcurl's CURLOPT_WRITEFUNCTION
    pub fn writeCallback(ptr: [*]const u8, size: usize, nmemb: usize, userdata: *anyopaque) callconv(.C) usize {
        const buffer: *ResponseBuffer = @ptrCast(@alignCast(userdata));
        const total_size = size * nmemb;
        
        buffer.data.appendSlice(ptr[0..total_size]) catch {
            return 0; // Signal error to libcurl
        };
        
        return total_size;
    }

    /// Get the accumulated response as an owned slice
    pub fn toOwnedSlice(self: *ResponseBuffer) ![]u8 {
        return self.data.toOwnedSlice();
    }
};
