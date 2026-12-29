//! What a program puts around a request: the one form a server's middleware
//! and a client's have.
const std = @import("std");

const Io = std.Io;
const Allocator = std.mem.Allocator;

/// Steps around what takes a `Given` and returns a `Returned` (an error
/// union, or a plain value). A step does what it will before and after
/// `next.run`, changes what it hands on or what comes back, or answers
/// without going on at all.
pub fn Around(comptime Given: type, comptime Returned: type) type {
    return struct {
        /// One step. Its owner embeds it and recovers itself with
        /// `@fieldParentPtr`; it is called by every request under way at
        /// once, and keeps what it must of one request on its own stack or
        /// on `arena`, the request's.
        pub const Step = struct {
            stepFn: *const fn (step: *Step, io: Io, arena: Allocator, given: Given, next: Next) Returned,
        };

        /// What the last step goes on to: the request itself.
        pub const Last = struct {
            runFn: *const fn (last: *Last, io: Io, arena: Allocator, given: Given) Returned,
        };

        /// All that comes after a step. It may be run more than once, a
        /// retry, and is good until the step returns.
        pub const Next = struct {
            /// Private: the steps not yet entered, and what they surround.
            rest: []const *Step,
            last: *Last,

            pub fn run(next: Next, io: Io, arena: Allocator, given: Given) Returned {
                if (next.rest.len == 0) return next.last.runFn(next.last, io, arena, given);
                const step = next.rest[0];
                return step.stepFn(step, io, arena, given, .{ .rest = next.rest[1..], .last = next.last });
            }
        };
    };
}

const testing = std.testing;
const Marks = Around([]const u8, error{Stopped}![]const u8);

/// Writes its mark around what it is given and what comes back, or stops.
const Mark = struct {
    step: Marks.Step = .{ .stepFn = around },
    mark: []const u8,
    stops: bool = false,

    fn around(step: *Marks.Step, io: Io, arena: Allocator, given: []const u8, next: Marks.Next) error{Stopped}![]const u8 {
        const m: *Mark = @alignCast(@fieldParentPtr("step", step));
        if (m.stops) return error.Stopped;
        const back = try next.run(io, arena, arena.print("{s}{s}", .{ given, m.mark }) catch return error.Stopped);
        return arena.print("{s}{s}", .{ back, m.mark }) catch error.Stopped;
    }
};

const Echo = struct {
    last: Marks.Last = .{ .runFn = run },

    fn run(_: *Marks.Last, _: Io, arena: Allocator, given: []const u8) error{Stopped}![]const u8 {
        return arena.print("{s}|", .{given}) catch error.Stopped;
    }
};

test "each step surrounds the ones after it, and may stop the request" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var outer: Mark = .{ .mark = "a" };
    var inner: Mark = .{ .mark = "b" };
    var echo: Echo = .{};
    const all: Marks.Next = .{ .rest = &.{ &outer.step, &inner.step }, .last = &echo.last };
    try testing.expectEqualStrings("xab|ba", try all.run(testing.io, a, "x"));
    const none: Marks.Next = .{ .rest = &.{}, .last = &echo.last };
    try testing.expectEqualStrings("x|", try none.run(testing.io, a, "x"));
    inner.stops = true;
    try testing.expectError(error.Stopped, all.run(testing.io, a, "x"));
}
