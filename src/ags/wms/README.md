# WMS Client for BGS Geological Services

A Zig implementation of a Web Map Service (WMS) client specifically designed for working with the British Geological Survey (BGS) WMS services. This client supports GetMap and GetFeatureInfo operations, OSGB36 coordinate transformations, and raster-to-vector conversion.

## Features

- **WMS 1.1.1 and 1.3.0 Support**: Full support for WMS GetCapabilities, GetMap, and GetFeatureInfo requests
- **BGS Optimized**: Pre-configured for BGS 50K geology services
- **Coordinate Transformations**: OSGB36 (EPSG:27700) ↔ WGS84 (EPSG:4326) conversions
- **Image Vectorization**: Convert raster geology maps to vector polygons
- **WKT Output**: Generate Well-Known Text representations of geological features
- **Attribute Support**: Associate GetFeatureInfo data with vectorized polygons

## Quick Start

### Building

```bash
cd wms
zig build test    # Run all tests
zig build example # Build the example program
zig build run     # Run the example
```

### Basic Usage

```zig
const std = @import("std");
const wms = @import("client.zig");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Create BGS WMS client
    var client = try wms.createBGSClient(allocator);
    defer client.deinit();

    // Request bedrock geology map
    const map_request = wms.GetMapRequest{
        .layers = wms.BGSLayers.BEDROCK_50K,
        .bbox = wms.BoundingBox{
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

    const map_data = try client.getMap(map_request);
    defer allocator.free(map_data);
    
    // Save or process map_data...
}
```

## BGS WMS Layers

The client includes pre-defined constants for BGS 50K geology layers:

- `BGSLayers.BEDROCK_50K` - Bedrock geology
- `BGSLayers.SUPERFICIAL_50K` - Superficial deposits
- `BGSLayers.ARTIFICIAL_GROUND_50K` - Artificial ground
- `BGSLayers.MASS_MOVEMENT_50K` - Mass movement deposits
- `BGSLayers.LINEAR_FEATURES_50K` - Linear geological features

## GetFeatureInfo Example

Query geological information at a specific point:

```zig
const feature_request = wms.GetFeatureInfoRequest{
    .layers = wms.BGSLayers.BEDROCK_50K,
    .query_layers = wms.BGSLayers.BEDROCK_50K,
    .bbox = wms.BoundingBox{
        .min_x = 400000,
        .min_y = 400000,
        .max_x = 405200,
        .max_y = 405200,
        .crs = .EPSG27700,
    },
    .width = 450,
    .height = 450,
    .x = 225,  // Pixel coordinates
    .y = 225,
    .i = 225,  // For WMS 1.3.0
    .j = 225,
    .info_format = .HTML,
};

const info = try client.getFeatureInfo(feature_request);
defer allocator.free(info);
```

## Coordinate Transformations

Convert between OSGB36 (British National Grid) and WGS84:

```zig
// OSGB to WGS84
const wgs84 = wms.osgbToWGS84(651409.903, 313177.270);
std.debug.print("Lon: {d}, Lat: {d}\n", .{ wgs84.x, wgs84.y });

// WGS84 to OSGB
const osgb = wms.wgs84ToOSGB(1.716073973, 52.658007833);
std.debug.print("Easting: {d}, Northing: {d}\n", .{ osgb.x, osgb.y });
```

## Image Vectorization

Convert raster geology maps to vector polygons:

```zig
const vectorize = @import("vectorize.zig");

// Create vectorizer from image data
var vectorizer = try vectorize.Vectorizer.init(allocator, width, height);
defer vectorizer.deinit();

// Set pixel colors (from PNG/image data)
vectorizer.setPixel(x, y, vectorize.Color{ .r = 255, .g = 0, .b = 0 });

// Extract polygons (minimum area = 10 pixels)
const polygons = try vectorizer.extractPolygons(10);
defer {
    for (polygons) |*poly| {
        poly.deinit(allocator);
    }
    allocator.free(polygons);
}

// Convert to WKT
const wkt = try polygons[0].toWKT(allocator, bbox, img_width, img_height);
defer allocator.free(wkt);
```

## Complete Workflow: Map to WKT Polygons

Here's a complete example of fetching a map, vectorizing it, and generating WKT with attributes:

```zig
const std = @import("std");
const wms = @import("client.zig");
const vectorize = @import("vectorize.zig");

pub fn mapToPolygonsWithAttributes(
    allocator: std.mem.Allocator,
    bbox: wms.BoundingBox,
) ![]vectorize.Polygon {
    // 1. Fetch the map
    var client = try wms.createBGSClient(allocator);
    defer client.deinit();

    const map_request = wms.GetMapRequest{
        .layers = wms.BGSLayers.BEDROCK_50K,
        .bbox = bbox,
        .width = 800,
        .height = 800,
        .format = .PNG,
    };

    const map_data = try client.getMap(map_request);
    defer allocator.free(map_data);

    // 2. TODO: Parse PNG data (requires PNG library)
    // var vectorizer = try vectorize.parsePNG(allocator, map_data);
    // defer vectorizer.deinit();

    // 3. Extract polygons
    // const polygons = try vectorizer.extractPolygons(100);

    // 4. For each polygon, query attributes
    // for (polygons) |*polygon| {
    //     const center_x = calculateCenterX(polygon.points);
    //     const center_y = calculateCenterY(polygon.points);
    //     
    //     const info_request = wms.GetFeatureInfoRequest{
    //         .layers = wms.BGSLayers.BEDROCK_50K,
    //         .query_layers = wms.BGSLayers.BEDROCK_50K,
    //         .bbox = bbox,
    //         .width = 800,
    //         .height = 800,
    //         .x = center_x,
    //         .y = center_y,
    //         .i = center_x,
    //         .j = center_y,
    //         .info_format = .HTML,
    //     };
    //     
    //     const info = try client.getFeatureInfo(info_request);
    //     defer allocator.free(info);
    //     
    //     // Parse HTML and extract attributes (RCS, LEX_RCS, etc.)
    //     // Add to polygon.attributes
    // }

    // return polygons;
    return error.NotImplemented; // Placeholder
}
```

## Supported Coordinate Reference Systems

- `CRS.EPSG27700` - OSGB36 / British National Grid
- `CRS.EPSG4326` - WGS84 Geographic (Lat/Long)
- `CRS.CRS84` - WGS84 Geographic (Lon/Lat)

## Image Formats

- `ImageFormat.PNG` - Portable Network Graphics
- `ImageFormat.JPEG` - JPEG
- `ImageFormat.GIF` - GIF

## Info Formats

- `InfoFormat.HTML` - HTML response
- `InfoFormat.XML` - XML response
- `InfoFormat.PlainText` - Plain text
- `InfoFormat.JSON` - JSON (if supported by server)

## Testing

The library includes comprehensive tests:

```bash
zig build test
```

Test coverage includes:
- WMS client initialization and request building
- OSGB ↔ WGS84 coordinate transformations
- Image vectorization and polygon extraction
- WKT generation
- Attribute handling
- Integration tests

## BGS WMS Service Information

This client is configured for the BGS Detailed Geology WMS service:

**Service URL**: https://map.bgs.ac.uk/arcgis/services/BGS_Detailed_Geology/MapServer/WMSServer

**Documentation**: https://www.bgs.ac.uk/technologies/web-map-services-wms/web-map-services-geology-50k/

### Example BGS Requests

**GetCapabilities**:
```
https://map.bgs.ac.uk/arcgis/services/BGS_Detailed_Geology/MapServer/WMSServer?service=WMS&version=1.3.0&request=GetCapabilities
```

**GetMap (Bedrock in OSGB)**:
```
https://map.bgs.ac.uk/arcgis/services/BGS_Detailed_Geology/MapServer/WMSServer?REQUEST=GetMap&VERSION=1.3.0&LAYERS=BGS.50k.Bedrock&STYLES=default&FORMAT=image/png&CRS=EPSG:27700&BBOX=400000,400000,405200,405200&WIDTH=450&HEIGHT=450
```

**GetFeatureInfo**:
```
https://map.bgs.ac.uk/arcgis/services/BGS_Detailed_Geology/MapServer/WMSServer?version=1.3.0&request=GetFeatureInfo&format=image/png&layers=BGS.50k.Bedrock&query_layers=BGS.50k.Bedrock&info_format=text/html&i=200&j=400&radius=0&crs=EPSG:27700&BBOX=400000,400000,405200,405200&WIDTH=450&HEIGHT=450&styles=default
```

## Future Enhancements

- [ ] PNG/JPEG image parsing (currently requires external library)
- [ ] HTML/XML parsing for GetFeatureInfo responses
- [ ] Polygon simplification algorithms
- [ ] Export to additional formats (GeoJSON, Shapefile)
- [ ] Caching layer for repeated requests
- [ ] Async/concurrent request support
- [ ] More accurate OSGB transformation (using OSTN15/OSGM15)

## License

See the main project LICENSE file.

## References

- [OGC WMS Specification](https://www.ogc.org/standards/wms)
- [BGS Web Map Services](https://www.bgs.ac.uk/technologies/web-map-services-wms/)
- [EPSG:27700 (OSGB36)](https://epsg.io/27700)
- [Ordnance Survey Coordinate Transformations](https://www.ordnancesurvey.co.uk/business-government/tools-support/os-net/coordinates)
