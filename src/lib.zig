const std = @import("std");

// Import the AGS C API module to make its exports available
const ags_c_api = @import("ags/ags_c_api.zig");

// Import the Description Parser C API module to make its exports available
const desc_parser_c_api = @import("descriptionparser/c_api.zig");

// Import the WMS C API module to make its exports available
const wms_c_api = @import("ags/wms/c_api.zig");

// Force the AGS C API, Description Parser C API, and WMS C API to be compiled and linked by referencing them
comptime {
    // This ensures all exports from ags_c_api, desc_parser_c_api, and wms_c_api are included in the final library
    _ = ags_c_api;
    _ = desc_parser_c_api;
    _ = wms_c_api;
}

// Zig implementation of add_numbers that will be called from C
// This is exported with C calling convention so the C code can call it
pub export fn zig_add_numbers(a: i64, b: i64) callconv(.c) i64 {
    return a + b;
}

// Note: The extension registration and DuckDB C API interaction is handled
// in src/extension.c which uses the DUCKDB_EXTENSION_EXTERN macro.
// This provides access to all DuckDB C API functions at runtime.
// The AGS parser functions are exported from ags_c_api.zig,
// the description parser functions are exported from descriptionparser/c_api.zig,
// and the WMS geology functions are exported from ags/wms/c_api.zig.
// All can be called from the C extension code.
