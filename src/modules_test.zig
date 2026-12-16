//! The tests of `parley.http`, `parley.oauth` and `parley.process`, which meet
//! each module as a program does, by its name. They are one program: each in
//! one of its own compiled parley, uplink and the rest again.
test {
    _ = @import("http/tests.zig");
    _ = @import("http/property_test.zig");
    _ = @import("oauth/tests.zig");
    _ = @import("process_test.zig");
}
