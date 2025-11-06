# AGS File Parser (Zig)

A Zig library for parsing AGS (Association of Geotechnical and Geoenvironmental Specialists) format files commonly used in geotechnical engineering.

## Features

- **Parse AGS files**: Read and parse the AGS CSV-like format with quoted fields
- **List all tables**: Get a list of all available table/group names in an AGS file
- **Extract specific tables**: Retrieve any table by name with full schema (headings, units, types) and data
- **LOCA table helper**: Convenience function for getting the commonly-used LOCA (locations) table
- **Memory safe**: Proper allocation and deallocation with Zig's allocator pattern
- **Error handling**: Comprehensive error types for common parsing failures

## AGS Format Overview

AGS files use a structured format:
- **GROUP** lines define table names
- **HEADING** lines define column names
- **UNIT** lines define measurement units
- **TYPE** lines define data types
- **DATA** lines contain actual records
- Empty lines separate tables

Example:
```
"GROUP","PROJ"
"HEADING","PROJ_ID","PROJ_NAME","PROJ_LOC"
"UNIT","","",""
"TYPE","X","X","X"
"DATA","20150810t","East West Rail Phase 2",""
```

## API Reference

### `getAvailableTables(allocator, file_path) -> ArrayList([]const u8)`

Returns a list of all table names found in the AGS file.

**Example:**
```zig
var tables = try ags.getAvailableTables(allocator, "test.ags");
defer {
    for (tables.items) |name| allocator.free(name);
    tables.deinit();
}
```

### `getTable(allocator, file_path, table_name) -> AgsTable`

Retrieves a specific table by name, including schema and all data rows.

**Example:**
```zig
var proj_table = try ags.getTable(allocator, "test.ags", "PROJ");
defer proj_table.deinit();
```

### `getLocaTable(allocator, file_path) -> AgsTable`

Convenience function to get the LOCA (locations) table.

**Example:**
```zig
var loca = try ags.getLocaTable(allocator, "test.ags");
defer loca.deinit();
```

### `AgsTable` Structure

```zig
pub const AgsTable = struct {
    name: []const u8,                        // Table name
    headings: ArrayList([]const u8),         // Column names
    units: ArrayList([]const u8),            // Units for each column
    types: ArrayList([]const u8),            // Data types (X, DP, etc.)
    data_rows: ArrayList(ArrayList([]const u8)), // Actual data
    allocator: Allocator,
    
    pub fn deinit(self: *AgsTable) void;
};
```

## Building

```bash
zig build run
```

This will compile and run the test program which demonstrates:
1. Getting all available tables
2. Retrieving the LOCA table
3. Retrieving the PROJ table
4. Error handling for non-existent tables

## Test Results

The test.ags file contains 8 tables:
- **PROJ** - Project information (1 row)
- **ABBR** - Abbreviations
- **DICT** - Dictionary definitions
- **TRAN** - Transmittal information
- **TYPE** - Type definitions
- **UNIT** - Unit definitions
- **LOCA** - Location data (1,788 locations with coordinates)
- **GEOL** - Geological data

## Next Steps for DuckDB Integration

To integrate with DuckDB, you'll need to:

1. Add C FFI exports to make functions callable from C
2. Create DuckDB table function bindings
3. Convert `AgsTable` data to DuckDB column format
4. Register functions as DuckDB extensions

Example C export pattern:
```zig
export fn ags_get_tables_c(file_path: [*:0]const u8) callconv(.C) ?*anyopaque {
    // Implementation
}
```

## Files

- `ags_parser.zig` - Core parsing library
- `main.zig` - Test program demonstrating usage
- `build.zig` - Build configuration
- `test.ags` - Sample AGS data file (geotechnical survey data)

## License

This is a utility library for parsing AGS format files. The AGS format is standardized by the Association of Geotechnical and Geoenvironmental Specialists.
