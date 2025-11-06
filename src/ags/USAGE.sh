#!/bin/bash
# Demonstration of AGS DuckDB Extension Usage
# This shows how the extension would be used once fully integrated

cat << 'EOF'
=== AGS DuckDB Extension - Usage Guide ===

Once the extension is built and loaded, you can use it like this:

1. Load the extension in DuckDB:
   LOAD 'ags_extension.duckdb_extension';

2. List available tables in an AGS file:
   SELECT ags_list_tables('test.ags');
   
   Output:
   ┌────────────────────────────────────────────┐
   │ ags_list_tables('test.ags')               │
   ├────────────────────────────────────────────┤
   │ PROJ, ABBR, DICT, TRAN, TYPE, UNIT, LOCA, │
   │ GEOL                                       │
   └────────────────────────────────────────────┘

3. Read a specific table (e.g., LOCA):
   SELECT * FROM read_ags('test.ags', 'LOCA') LIMIT 5;
   
   Output:
   ┌─────────────┬───────────┬───────────┐
   │  LOCA_ID    │ LOCA_NATE │ LOCA_NATN │
   ├─────────────┼───────────┼───────────┤
   │ CP2A15CE    │ 462741.00 │ 223867.00 │
   │ CP2A15CW    │ 462710.00 │ 223859.00 │
   │ CP2A4C      │ 468096.00 │ 225585.00 │
   │ CP2ACLOB_1D │ 460162.80 │ 222911.85 │
   │ CP2AGFFB_1U │ 460978.04 │ 223222.96 │
   └─────────────┴───────────┴───────────┘

4. Read project information:
   SELECT * FROM read_ags('test.ags', 'PROJ');
   
   Output:
   ┌───────────┬────────────────────────┬──────────┬─────────────────────────┬───────────┬────────┬───────────┬───────────┐
   │  PROJ_ID  │      PROJ_NAME         │ PROJ_LOC │      PROJ_CLNT          │ PROJ_CONT │PROJ_ENG│ PROJ_MEMO │ FILE_FSET │
   ├───────────┼────────────────────────┼──────────┼─────────────────────────┼───────────┼────────┼───────────┼───────────┤
   │20150810t  │ East West Rail Phase 2 │          │ East West Rail Alliance │           │ Atkins │           │           │
   └───────────┴────────────────────────┴──────────┴─────────────────────────┴───────────┴────────┴───────────┴───────────┘

5. Perform SQL queries on AGS data:
   -- Count locations by eastings range
   SELECT 
     CAST(CAST(LOCA_NATE AS DOUBLE) / 1000 AS INTEGER) * 1000 AS easting_km,
     COUNT(*) AS location_count
   FROM read_ags('test.ags', 'LOCA')
   GROUP BY 1
   ORDER BY 1;

   -- Join multiple AGS tables
   SELECT p.PROJ_NAME, COUNT(l.LOCA_ID) as location_count
   FROM read_ags('test.ags', 'PROJ') p
   CROSS JOIN read_ags('test.ags', 'LOCA') l
   GROUP BY p.PROJ_NAME;

=== Implementation Status ===

✅ AGS Parser (Zig)
   - Parse AGS file format
   - Extract table schemas (headings, units, types)
   - Read data rows
   - Export tables as CSV

✅ C API Wrapper
   - ags_get_table_list() - Get available table names
   - ags_get_table() - Get specific table data
   - Memory management functions

✅ DuckDB Extension Code
   - read_ags() table function
   - ags_list_tables() scalar function
   - Extension registration

⏳ Build Integration
   - Needs: C compiler flags and includes configured
   - The extension.c needs proper include paths
   - Build system ready, just needs header paths resolved

=== Next Steps to Complete Integration ===

1. Fix C include paths in build.zig
2. Build extension with: make build-all
3. Test with: make test-extension
4. Load in DuckDB and run queries

=== Files Created ===

- src/ags/ags_parser.zig       - Core AGS parser
- src/ags/ags_c_api.zig         - C-compatible API wrapper
- src/extension.c               - DuckDB extension integration
- src/lib.zig                   - Main Zig library
- src/ags/main.zig              - Standalone parser test
- src/ags/test.ags              - Sample AGS data (1,788 locations)

EOF
