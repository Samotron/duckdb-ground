-- AGS DuckDB Extension Demo
-- This demonstrates querying geotechnical AGS format files with SQL

-- Load the extension
LOAD 'zig-out/lib/extension.duckdb_extension';

-- List all tables in the AGS file
.print '\n=== Available Tables ==='
SELECT ags_list_tables('src/ags/test.ags') as available_tables;

-- Count locations
.print '\n=== Location Statistics ==='
SELECT COUNT(*) as total_locations 
FROM read_ags('src/ags/test.ags', 'LOCA');

-- Sample location data
.print '\n=== Sample Locations (first 5) ==='
SELECT LOCA_ID, LOCA_NATE, LOCA_NATN 
FROM read_ags('src/ags/test.ags', 'LOCA') 
LIMIT 5;

-- Geographic distribution by easting
.print '\n=== Geographic Distribution (by easting km) ==='
SELECT 
  CAST(CAST(TRY_CAST(LOCA_NATE AS DOUBLE)/1000 AS INTEGER) AS VARCHAR) || 'km' AS easting,
  COUNT(*) AS count
FROM read_ags('src/ags/test.ags', 'LOCA')
WHERE TRY_CAST(LOCA_NATE AS DOUBLE) IS NOT NULL
GROUP BY 1
ORDER BY count DESC
LIMIT 5;

-- Geology descriptions
.print '\n=== Geology Samples ==='
SELECT LOCA_ID, GEOL_TOP, GEOL_BASE, 
       SUBSTR(GEOL_DESC, 1, 80) || '...' as description_preview
FROM read_ags('src/ags/test.ags', 'GEOL')
WHERE GEOL_DESC LIKE '%CLAY%'
LIMIT 5;

-- Join locations with geology
.print '\n=== Joined Data: Locations with Geology ==='
SELECT 
  l.LOCA_ID,
  l.LOCA_NATE,
  l.LOCA_NATN,
  COUNT(*) as geology_layers
FROM read_ags('src/ags/test.ags', 'LOCA') l
JOIN read_ags('src/ags/test.ags', 'GEOL') g ON l.LOCA_ID = g.LOCA_ID
GROUP BY l.LOCA_ID, l.LOCA_NATE, l.LOCA_NATN
ORDER BY geology_layers DESC
LIMIT 5;

-- Parse geological descriptions
.print '\n=== Parsed Geological Descriptions ==='
SELECT 
  LOCA_ID,
  SUBSTR(GEOL_DESC, 1, 50) || '...' as description,
  parse_description(GEOL_DESC)::JSON->>'material_type' as material,
  parse_description(GEOL_DESC)::JSON->>'primary_soil_type' as soil_type,
  parse_description(GEOL_DESC)::JSON->>'consistency' as consistency,
  parse_description(GEOL_DESC)::JSON->>'density' as density
FROM read_ags('src/ags/test.ags', 'GEOL')
WHERE GEOL_DESC LIKE '%CLAY%' OR GEOL_DESC LIKE '%SAND%'
LIMIT 10;

-- Strength parameters from parsed descriptions
.print '\n=== Extracted Strength Parameters ==='
SELECT 
  LOCA_ID,
  SUBSTR(GEOL_DESC, 1, 40) || '...' as description,
  parse_description(GEOL_DESC)::JSON->>'strength_parameter_type' as parameter,
  CAST(parse_description(GEOL_DESC)::JSON->>'strength_typical_value' AS DOUBLE) as typical_value,
  parse_description(GEOL_DESC)::JSON->>'strength_parameter_units' as units
FROM read_ags('src/ags/test.ags', 'GEOL')
WHERE parse_description(GEOL_DESC)::JSON->>'strength_parameter_type' IS NOT NULL
LIMIT 10;
