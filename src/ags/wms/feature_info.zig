const std = @import("std");
const Allocator = std.mem.Allocator;

pub const ParseError = error{
    InvalidFormat,
    UnsupportedFormat,
    OutOfMemory,
};

/// Parse GetFeatureInfo HTML response into a key-value map
/// BGS returns HTML tables like:
/// <table>
///   <tr><td>RCS</td><td>CHALK</td></tr>
///   <tr><td>LEX_RCS</td><td>CHALK-ROCK</td></tr>
/// </table>
pub fn parseHTML(allocator: Allocator, html: []const u8) !std.StringHashMap([]const u8) {
    var attributes = std.StringHashMap([]const u8).init(allocator);
    errdefer {
        var it = attributes.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        attributes.deinit();
    }

    // Simple HTML table parser - looks for <tr><td>key</td><td>value</td></tr> patterns
    var i: usize = 0;
    while (i < html.len) {
        // Find opening <tr>
        const tr_start = std.mem.indexOfPos(u8, html, i, "<tr>") orelse 
                        std.mem.indexOfPos(u8, html, i, "<tr ") orelse break;
        i = tr_start + 3;

        // Find first <td>
        const td1_start = std.mem.indexOfPos(u8, html, i, "<td") orelse continue;
        const td1_content_start = std.mem.indexOfScalarPos(u8, html, td1_start, '>') orelse continue;
        const td1_end = std.mem.indexOfPos(u8, html, td1_content_start, "</td>") orelse continue;
        
        const key_raw = html[td1_content_start + 1 .. td1_end];
        const key = std.mem.trim(u8, key_raw, " \t\r\n");
        
        if (key.len == 0) {
            i = td1_end + 5;
            continue;
        }

        // Find second <td>
        const td2_start = std.mem.indexOfPos(u8, html, td1_end, "<td") orelse continue;
        const td2_content_start = std.mem.indexOfScalarPos(u8, html, td2_start, '>') orelse continue;
        const td2_end = std.mem.indexOfPos(u8, html, td2_content_start, "</td>") orelse continue;
        
        const value_raw = html[td2_content_start + 1 .. td2_end];
        const value = std.mem.trim(u8, value_raw, " \t\r\n");

        // Store key-value pair
        const key_copy = try allocator.dupe(u8, key);
        errdefer allocator.free(key_copy);
        const value_copy = try allocator.dupe(u8, value);
        errdefer allocator.free(value_copy);

        try attributes.put(key_copy, value_copy);
        
        i = td2_end + 5;
    }

    return attributes;
}

/// Parse GetFeatureInfo XML response into a key-value map
/// WMS XML responses typically look like:
/// <FeatureInfo>
///   <FIELDS RCS="CHALK" LEX_RCS="CHALK-ROCK" ... />
/// </FeatureInfo>
pub fn parseXML(allocator: Allocator, xml: []const u8) !std.StringHashMap([]const u8) {
    var attributes = std.StringHashMap([]const u8).init(allocator);
    errdefer {
        var it = attributes.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        attributes.deinit();
    }

    // Find FIELDS tag
    const fields_start = std.mem.indexOf(u8, xml, "<FIELDS ") orelse 
                         std.mem.indexOf(u8, xml, "<FIELDS>") orelse
                         return attributes; // No fields found, return empty map

    // Find end of FIELDS tag
    const fields_end = std.mem.indexOfPos(u8, xml, fields_start, "/>") orelse
                       std.mem.indexOfPos(u8, xml, fields_start, ">") orelse
                       return ParseError.InvalidFormat;

    const fields_content = xml[fields_start + 7 .. fields_end]; // Skip "<FIELDS"

    // Parse attributes in the FIELDS tag
    var i: usize = 0;
    while (i < fields_content.len) {
        // Skip whitespace
        while (i < fields_content.len and std.ascii.isWhitespace(fields_content[i])) : (i += 1) {}
        if (i >= fields_content.len) break;

        // Find attribute name
        const name_start = i;
        while (i < fields_content.len and fields_content[i] != '=') : (i += 1) {}
        if (i >= fields_content.len) break;

        const name = std.mem.trim(u8, fields_content[name_start..i], " \t\r\n");
        if (name.len == 0) break;

        i += 1; // Skip '='

        // Skip whitespace
        while (i < fields_content.len and std.ascii.isWhitespace(fields_content[i])) : (i += 1) {}
        if (i >= fields_content.len) break;

        // Parse quoted value
        if (fields_content[i] != '"' and fields_content[i] != '\'') {
            return ParseError.InvalidFormat;
        }
        const quote = fields_content[i];
        i += 1;

        const value_start = i;
        while (i < fields_content.len and fields_content[i] != quote) : (i += 1) {}
        if (i >= fields_content.len) break;

        const value = fields_content[value_start..i];
        i += 1; // Skip closing quote

        // Store key-value pair
        const key_copy = try allocator.dupe(u8, name);
        errdefer allocator.free(key_copy);
        const value_copy = try allocator.dupe(u8, value);
        errdefer allocator.free(value_copy);

        try attributes.put(key_copy, value_copy);
    }

    return attributes;
}

/// Auto-detect format and parse GetFeatureInfo response
pub fn parse(allocator: Allocator, data: []const u8) !std.StringHashMap([]const u8) {
    // Trim whitespace
    const trimmed = std.mem.trim(u8, data, " \t\r\n");
    
    if (trimmed.len == 0) {
        return std.StringHashMap([]const u8).init(allocator);
    }

    // Detect format by looking at first non-whitespace character
    if (std.mem.startsWith(u8, trimmed, "<?xml") or std.mem.startsWith(u8, trimmed, "<FeatureInfo")) {
        return parseXML(allocator, trimmed);
    } else if (std.mem.indexOf(u8, trimmed, "<table") != null or std.mem.indexOf(u8, trimmed, "<tr>") != null) {
        return parseHTML(allocator, trimmed);
    }

    // Default to HTML parser as fallback
    return parseHTML(allocator, trimmed);
}

test "parseHTML basic table" {
    const allocator = std.testing.allocator;
    
    const html =
        \\<table>
        \\  <tr><td>RCS</td><td>CHALK</td></tr>
        \\  <tr><td>LEX_RCS</td><td>CHALK-ROCK</td></tr>
        \\  <tr><td>Age</td><td>Cretaceous</td></tr>
        \\</table>
    ;

    var attrs = try parseHTML(allocator, html);
    defer {
        var it = attrs.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        attrs.deinit();
    }

    try std.testing.expectEqual(@as(usize, 3), attrs.count());
    try std.testing.expectEqualStrings("CHALK", attrs.get("RCS").?);
    try std.testing.expectEqualStrings("CHALK-ROCK", attrs.get("LEX_RCS").?);
    try std.testing.expectEqualStrings("Cretaceous", attrs.get("Age").?);
}

test "parseHTML with nested HTML" {
    const allocator = std.testing.allocator;
    
    const html =
        \\<!DOCTYPE html>
        \\<html>
        \\<body>
        \\<table border="1">
        \\  <tr><td>RCS</td><td>SAND</td></tr>
        \\  <tr><td>LEX_RCS</td><td>SAND-GRAVEL</td></tr>
        \\</table>
        \\</body>
        \\</html>
    ;

    var attrs = try parseHTML(allocator, html);
    defer {
        var it = attrs.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        attrs.deinit();
    }

    try std.testing.expectEqual(@as(usize, 2), attrs.count());
    try std.testing.expectEqualStrings("SAND", attrs.get("RCS").?);
    try std.testing.expectEqualStrings("SAND-GRAVEL", attrs.get("LEX_RCS").?);
}

test "parseXML basic FIELDS tag" {
    const allocator = std.testing.allocator;
    
    const xml =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<FeatureInfo>
        \\  <FIELDS RCS="CHALK" LEX_RCS="CHALK-ROCK" Age="Cretaceous" />
        \\</FeatureInfo>
    ;

    var attrs = try parseXML(allocator, xml);
    defer {
        var it = attrs.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        attrs.deinit();
    }

    try std.testing.expectEqual(@as(usize, 3), attrs.count());
    try std.testing.expectEqualStrings("CHALK", attrs.get("RCS").?);
    try std.testing.expectEqualStrings("CHALK-ROCK", attrs.get("LEX_RCS").?);
    try std.testing.expectEqualStrings("Cretaceous", attrs.get("Age").?);
}

test "parseXML with single quotes" {
    const allocator = std.testing.allocator;
    
    const xml =
        \\<FeatureInfo>
        \\  <FIELDS RCS='LIMESTONE' LEX_RCS='LIMESTONE-CLAY' />
        \\</FeatureInfo>
    ;

    var attrs = try parseXML(allocator, xml);
    defer {
        var it = attrs.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        attrs.deinit();
    }

    try std.testing.expectEqual(@as(usize, 2), attrs.count());
    try std.testing.expectEqualStrings("LIMESTONE", attrs.get("RCS").?);
    try std.testing.expectEqualStrings("LIMESTONE-CLAY", attrs.get("LEX_RCS").?);
}

test "parse auto-detect HTML" {
    const allocator = std.testing.allocator;
    
    const html =
        \\<table>
        \\  <tr><td>RCS</td><td>CHALK</td></tr>
        \\</table>
    ;

    var attrs = try parse(allocator, html);
    defer {
        var it = attrs.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        attrs.deinit();
    }

    try std.testing.expectEqual(@as(usize, 1), attrs.count());
    try std.testing.expectEqualStrings("CHALK", attrs.get("RCS").?);
}

test "parse auto-detect XML" {
    const allocator = std.testing.allocator;
    
    const xml =
        \\<?xml version="1.0"?>
        \\<FeatureInfo>
        \\  <FIELDS RCS="CHALK" />
        \\</FeatureInfo>
    ;

    var attrs = try parse(allocator, xml);
    defer {
        var it = attrs.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        attrs.deinit();
    }

    try std.testing.expectEqual(@as(usize, 1), attrs.count());
    try std.testing.expectEqualStrings("CHALK", attrs.get("RCS").?);
}

test "parse empty response" {
    const allocator = std.testing.allocator;
    
    var attrs = try parse(allocator, "");
    defer attrs.deinit();

    try std.testing.expectEqual(@as(usize, 0), attrs.count());
}

test "parseHTML with empty cells" {
    const allocator = std.testing.allocator;
    
    const html =
        \\<table>
        \\  <tr><td></td><td>value</td></tr>
        \\  <tr><td>key</td><td>value2</td></tr>
        \\</table>
    ;

    var attrs = try parseHTML(allocator, html);
    defer {
        var it = attrs.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        attrs.deinit();
    }

    // Should skip the row with empty key
    try std.testing.expectEqual(@as(usize, 1), attrs.count());
    try std.testing.expectEqualStrings("value2", attrs.get("key").?);
}
