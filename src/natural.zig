//! Ordering names the way people do, by the value of the numbers in them.
const std = @import("std");

/// For sorting.
pub fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return less(a, b);
}

/// Orders "f5.6" before "f16".
pub fn less(a: []const u8, b: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.len and j < b.len) {
        if (std.ascii.isDigit(a[i]) and std.ascii.isDigit(b[j])) {
            const x = digits(a, &i);
            const y = digits(b, &j);
            if (x != y) return x < y;
            continue;
        }
        const x = std.ascii.toLower(a[i]);
        const y = std.ascii.toLower(b[j]);
        if (x != y) return x < y;
        i += 1;
        j += 1;
    }
    return a.len - i < b.len - j;
}
fn digits(s: []const u8, i: *usize) u64 {
    var v: u64 = 0;
    while (i.* < s.len and std.ascii.isDigit(s[i.*])) : (i.* += 1) v = v *% 10 +% (s[i.*] - '0');
    return v;
}

test "names sort by number" {
    try std.testing.expect(less("CF 80 f5.6", "CF 80 f16"));
    try std.testing.expect(!less("CF 80 f16", "CF 80 f5.6"));
}
