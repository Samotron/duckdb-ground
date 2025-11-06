# AGS DuckDB Extension

A high-performance DuckDB extension for querying AGS (Association of Geotechnical and Geoenvironmental Specialists) format files using SQL. Built with Zig for the core parser and integrated with DuckDB's C API.

## Overview

This extension enables direct SQL queries on AGS geotechnical survey data files without requiring data import or conversion. AGS is a standard format for exchanging geotechnical and geoenvironmental data.

### Key Features

- **Zero-copy parsing**: Efficient AGS file parsing written in Zig
- **SQL interface**: Query AGS tables directly with DuckDB SQL
- **Table discovery**: List available tables in AGS files
- **Type preservation**: Maintains AGS schema (headings, units, types)
- **Description parsing**: Parse geological soil/rock descriptions with BS5930 terminology
- **Standard DuckDB**: Works as a loadable extension with any DuckDB installation

## Architecture

```
┌─────────────────────────────────────────────────────┐
│                  DuckDB SQL Engine                   │
└──────────────────────┬──────────────────────────────┘
                       │
┌──────────────────────┴──────────────────────────────┐
│          Extension C API (extension.c)              │
│  - read_ags(file, table) → Table Function           │
│  - ags_list_tables(file) → Scalar Function          │
│  - parse_description(desc) → Scalar Function        │
└──────────────────────┬──────────────────────────────┘
                       │
┌──────────────────────┴──────────────────────────────┐
│          Zig C API Wrappers                         │
│  - ags_c_api.zig: AGS parser wrapper                │
│  - desc_c_api.zig: Description parser wrapper       │
└──────────────────────┬──────────────────────────────┘
                       │
┌──────────────────────┴──────────────────────────────┐
│          Core Parsers (Zig)                         │
│  - ags_parser.zig: AGS format parser                │
│  - bs5930.zig: BS5930 description parser            │
└─────────────────────────────────────────────────────┘
```

## Quick Start

### Building

```bash
# Build the extension with metadata
zig build build-all

# Extension will be at: zig-out/lib/extension.duckdb_extension
```

### Usage

```sql
-- Load the extension (use absolute path)
LOAD 'zig-out/lib/extension.duckdb_extension';

-- List available tables in an AGS file
SELECT ags_list_tables('path/to/file.ags') as tables;
-- Returns: PROJ, ABBR, DICT, TRAN, TYPE, UNIT, LOCA, GEOL

-- Query a specific table
SELECT * FROM read_ags('path/to/file.ags', 'LOCA') LIMIT 10;

-- Join multiple tables
SELECT l.LOCA_ID, l.LOCA_NATE, COUNT(*) as layers
FROM read_ags('file.ags', 'LOCA') l
JOIN read_ags('file.ags', 'GEOL') g ON l.LOCA_ID = g.LOCA_ID
GROUP BY l.LOCA_ID, l.LOCA_NATE
ORDER BY layers DESC;

-- Parse geological descriptions
SELECT 
  GEOL_DESC,
  parse_description(GEOL_DESC)::JSON->>'material_type' as material,
  parse_description(GEOL_DESC)::JSON->>'consistency' as consistency
FROM read_ags('file.ags', 'GEOL')
LIMIT 10;
```

## Example Queries

### Geographic Distribution Analysis
```sql
SELECT 
  CAST(CAST(TRY_CAST(LOCA_NATE AS DOUBLE)/1000 AS INTEGER) AS VARCHAR) || 'km' AS easting,
  COUNT(*) AS location_count
FROM read_ags('test.ags', 'LOCA')
WHERE TRY_CAST(LOCA_NATE AS DOUBLE) IS NOT NULL
GROUP BY 1
ORDER BY location_count DESC
LIMIT 10;
```

### Geology Layer Analysis
```sql
SELECT 
  LOCA_ID,
  COUNT(*) as total_layers,
  MIN(TRY_CAST(GEOL_TOP AS DOUBLE)) as top_depth,
  MAX(TRY_CAST(GEOL_BASE AS DOUBLE)) as bottom_depth
FROM read_ags('test.ags', 'GEOL')
GROUP BY LOCA_ID
HAVING COUNT(*) > 10
ORDER BY total_layers DESC;
```

### Material Search
```sql
SELECT LOCA_ID, GEOL_TOP, GEOL_BASE, GEOL_DESC
FROM read_ags('test.ags', 'GEOL')
WHERE GEOL_DESC LIKE '%CLAY%'
  AND TRY_CAST(GEOL_TOP AS DOUBLE) < 5.0
LIMIT 20;
```

### Parse Geological Descriptions
```sql
-- Extract structured data from free-text descriptions
SELECT 
  GEOL_DESC,
  parse_description(GEOL_DESC)::JSON->>'material_type' as material,
  parse_description(GEOL_DESC)::JSON->>'primary_soil_type' as soil,
  parse_description(GEOL_DESC)::JSON->>'consistency' as consistency,
  CAST(parse_description(GEOL_DESC)::JSON->>'strength_typical_value' AS DOUBLE) as strength_kpa
FROM read_ags('test.ags', 'GEOL')
WHERE GEOL_DESC LIKE '%CLAY%'
LIMIT 10;
```

### Extract Strength Parameters
```sql
-- Get engineering parameters from descriptions
SELECT 
  LOCA_ID,
  GEOL_DESC,
  parse_description(GEOL_DESC)::JSON->>'strength_parameter_type' as param_type,
  CAST(parse_description(GEOL_DESC)::JSON->>'strength_lower_bound' AS DOUBLE) as min_strength,
  CAST(parse_description(GEOL_DESC)::JSON->>'strength_upper_bound' AS DOUBLE) as max_strength,
  parse_description(GEOL_DESC)::JSON->>'strength_parameter_units' as units
FROM read_ags('test.ags', 'GEOL')
WHERE parse_description(GEOL_DESC)::JSON->>'strength_parameter_type' IS NOT NULL;
```

## API Reference

### Functions

#### `ags_list_tables(file_path: VARCHAR) → VARCHAR`

Returns a comma-separated list of table names available in the AGS file.

**Parameters:**
- `file_path`: Absolute path to AGS file

**Returns:** String like `"PROJ, ABBR, DICT, TRAN, TYPE, UNIT, LOCA, GEOL"`

**Example:**
```sql
SELECT ags_list_tables('/path/to/survey.ags');
```

#### `read_ags(file_path: VARCHAR, table_name: VARCHAR) → TABLE`

Reads a specific table from an AGS file and returns it as a DuckDB table.

**Parameters:**
- `file_path`: Absolute path to AGS file
- `table_name`: Name of the table to read (e.g., 'LOCA', 'GEOL')

**Returns:** Table with columns matching the AGS table schema (all VARCHAR currently)

**Example:**
```sql
SELECT * FROM read_ags('/path/to/survey.ags', 'LOCA');
```

#### `parse_description(description: VARCHAR) → VARCHAR`

Parses geological soil/rock descriptions according to BS5930 terminology and returns structured JSON data with extracted properties.

**Parameters:**
- `description`: Free-text geological description (e.g., "Firm CLAY", "Strong LIMESTONE")

**Returns:** JSON string with parsed properties

**Example:**
```sql
-- Parse a simple description
SELECT parse_description('Firm CLAY');

-- Extract specific fields
SELECT 
  parse_description('Dense sandy GRAVEL')::JSON->>'material_type' as material,
  parse_description('Dense sandy GRAVEL')::JSON->>'density' as density,
  parse_description('Dense sandy GRAVEL')::JSON->>'primary_soil_type' as soil_type;
```

**Output JSON Schema:**
```json
{
  "raw_description": "Firm CLAY",
  "material_type": "soil",              // "soil" or "rock"
  "consistency": "firm",                 // for cohesive soils
  "density": null,                       // for granular soils
  "rock_strength": null,                 // for rock
  "primary_soil_type": "CLAY",
  "primary_rock_type": null,
  "strength_parameter_type": "cu",       // undrained shear strength
  "strength_parameter_units": "kPa",
  "strength_lower_bound": 25.0,
  "strength_upper_bound": 50.0,
  "strength_typical_value": 37.0,
  "strength_confidence": 0.80,
  "constituent_proportions": [...],      // soil composition percentages
  "secondary_constituents": [...],       // secondary materials
  "warnings": [],                        // validation warnings
  "confidence": 1.0,                     // overall confidence score
  "is_valid": true
}
```

**Supported Descriptors:**

*Cohesive Soils (CLAY, SILT):*
- Consistency: very soft, soft, firm, stiff, very stiff, hard
- Strength: cu (undrained shear strength) in kPa

*Granular Soils (SAND, GRAVEL):*
- Density: very loose, loose, medium dense, dense, very dense
- Strength: SPT-N (Standard Penetration Test) in blows/300mm

*Rock:*
- Strength: extremely weak, very weak, weak, moderately weak, moderately strong, strong, very strong, extremely strong
- Parameter: UCS (Unconfined Compressive Strength) in MPa

## AGS Format Support

### Currently Supported
- ✅ GROUP headers
- ✅ HEADING rows (column names)
- ✅ UNIT rows (column units)
- ✅ TYPE rows (data types)
- ✅ DATA rows
- ✅ Quoted field values
- ✅ Multiple tables per file

### Limitations
- All columns currently returned as VARCHAR (type conversion TODO)
- Memory leaks in free functions (proof-of-concept, TODO for production)
- No support for AGS v3 binary attachments

## Test Results

Tested with a real-world AGS file containing:
- **8 tables**: PROJ, ABBR, DICT, TRAN, TYPE, UNIT, LOCA, GEOL
- **1,788 location records** (LOCA table)
- **Geographic data**: British National Grid coordinates
- **Geological descriptions**: Multiple soil/rock layers per location

### Performance
- Extension loads successfully in DuckDB
- Table listing: instantaneous
- 1,788 row table scan: < 100ms
- Joins between tables: standard DuckDB performance

## Project Structure

```
src/
├── ags/
│   ├── ags_parser.zig       # Core AGS format parser
│   ├── ags_c_api.zig        # C API wrapper for parser
│   ├── main.zig             # Standalone parser test
│   ├── test.ags             # Sample geotechnical data
│   └── README.md            # Parser documentation
├── descriptionparser/
│   ├── bs5930.zig           # BS5930 description parser
│   ├── c_api.zig            # C API wrapper for parser
│   ├── lexer.zig            # Tokenizer for descriptions
│   ├── terminology.zig      # BS5930 terminology database
│   ├── strength_db.zig      # Strength parameter lookups
│   ├── constituent_db.zig   # Soil composition database
│   ├── types.zig            # Data structures
│   └── validation.zig       # Description validation
├── extension.c              # DuckDB extension entry point
├── lib.zig                  # Main library file
└── duckdb.zig              # DuckDB C API bindings

build.zig                    # Build configuration
demo.sql                     # SQL examples
```

## Development

### Build System

```bash
# Build extension only
zig build

# Build with metadata (required for DuckDB loading)
zig build build-all

# Run tests (AGS parser tests)
cd src/ags && zig build test

# Interactive DuckDB with extension loaded
zig build duckdb
```

### Testing the Extension

```bash
# Test extension loads
duckdb -unsigned -c "LOAD 'zig-out/lib/extension.duckdb_extension'; SELECT 'OK' as status;"

# Run demo queries
duckdb -unsigned -init demo.sql
```

### Debugging

The extension builds with debug symbols by default. Use `--verbose` for detailed build output:

```bash
zig build build-all --verbose
```

## Technical Details

### Memory Management

The extension uses:
- Zig's GeneralPurposeAllocator for parser allocations
- C malloc/free for DuckDB string data
- Note: Current implementation has known memory leaks in cleanup paths (acceptable for POC)

### Thread Safety

- Parser uses per-call allocations (thread-safe)
- No global mutable state (beyond GPA instance)
- Safe for concurrent queries

### Extension Loading

The extension uses DuckDB's loadable extension mechanism:
- Metadata includes DuckDB version (v1.2.0), platform (linux_amd64)
- Extension exports standard entry point: `extension_load`
- Uses `DUCKDB_EXTENSION_EXTERN` for C API access at runtime

## Future Enhancements

### High Priority
1. **Type conversion**: Map AGS TYPE field to DuckDB types (INTEGER, DOUBLE, DATE, etc.)
2. **Memory cleanup**: Fix leaks in error paths and free functions
3. **Error handling**: Better error messages for malformed AGS files

### Nice to Have
4. **Streaming parser**: Handle very large files without loading into memory
5. **AGS v3 support**: Binary attachments and additional metadata
6. **Write support**: `write_ags()` function to export query results as AGS
7. **Schema inference**: Auto-detect numeric vs text columns
8. **Validation**: Check AGS file compliance with specification

## License

Same as parent project.

## Contributing

Contributions welcome! Areas needing work:
- Type conversion implementation
- Memory leak fixes
- AGS v4 specification compliance
- Performance optimization for large files
- Additional test coverage

## Acknowledgments

- Built with [Zig](https://ziglang.org) programming language
- Integrates with [DuckDB](https://duckdb.org) analytical database
- AGS format spec from [AGS Data Format](https://www.ags.org.uk/data-format/)

## Status

**Version**: 0.1.0 (Proof of Concept)  
**Status**: ✅ Working - can query real AGS files  
**Production Ready**: ❌ No (memory leaks, limited type support)  
**Demo Ready**: ✅ Yes
