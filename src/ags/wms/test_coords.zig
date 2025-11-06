const std = @import("std");
const client = @import("client.zig");

pub fn main() !void {
    const wgs84 = client.osgbToWGS84(651409.903, 313177.270);
    std.debug.print("WGS84: lon={d}, lat={d}\n", .{wgs84.x, wgs84.y});
    
    const osgb = client.wgs84ToOSGB(1.716073973, 52.658007833);
    std.debug.print("OSGB: easting={d}, northing={d}\n", .{osgb.x, osgb.y});
}
