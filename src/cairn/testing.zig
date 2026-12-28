//! Stories built by hand for the runtime's tests, as cairn's compile pass
//! would write them, each with the block that says so. The compiler side's
//! tests compile quests from their text; these need riverrun's runtime
//! alone.

const std = @import("std");
const riverrun = @import("riverrun");
const block = @import("block.zig");

const story = riverrun.story;
const Builder = story.Builder;

pub const Built = struct {
    graph: []u8,

    pub fn deinit(b: *Built, gpa: std.mem.Allocator) void {
        gpa.free(b.graph);
    }
};

const statuses = [_][]const u8{ "idle", "active", "done", "failed", "given_up", "bound" };

/// One quest that starts itself, `noticed when { met }` and `named when { noticed and told }`, its outcome. Its
/// block is as `edit` leaves the plan: a test that damages it says how.
pub fn build(gpa: std.mem.Allocator, edit: ?*const fn (*block.Plan) void) !Built {
    var b: Builder = try .init(gpa);
    defer b.deinit();
    const world = try b.scope("world");
    const met = try b.fact(.{ .name = "met", .scope = world, .kind = .boolean, .role = .game });
    const told = try b.fact(.{ .name = "told", .scope = world, .kind = .boolean, .role = .game });
    const gold = try b.fact(.{ .name = "gold", .scope = world, .kind = .int });
    const noticed = try b.fact(.{ .name = "q.noticed", .scope = world, .kind = .boolean, .role = .game });
    const named = try b.fact(.{ .name = "q.named", .scope = world, .kind = .boolean, .role = .game });
    const status = try b.fact(.{ .name = "q.@status", .scope = world, .kind = .one_of, .enumeration = try b.enumeration(&statuses), .role = .game });
    const current = try b.fact(.{ .name = "q.@current", .scope = world, .kind = .one_of, .enumeration = try b.enumeration(&.{ "noticed", "named" }), .role = .game });
    const q = try b.section(.{ .name = "q", .kind = .other, .kind_name = "quest", .visits = null });
    b.enter(q, try b.node(.{ .step = .ret }));
    const a = try b.section(.{ .name = "q.noticed", .kind = .other, .kind_name = "quest", .visits = null });
    b.enter(a, try b.node(.{ .step = .ret }));
    // reaching `named` gives ten gold
    const z = try b.section(.{ .name = "q.named", .kind = .other, .kind_name = "quest", .visits = null });
    const pay = try b.effectList(&.{.{ .change = .{ .fact = gold, .by = try b.expr(&.{.of(.int, try b.int(10))}) } }});
    b.enter(z, try b.node(.{ .step = .{ .effects = .{ .effects = pay } } }));
    const when_a = try b.expr(&.{.of(.fact, met.raw())});
    const when_z = try b.expr(&.{ .of(.fact, noticed.raw()), .of(.fact, told.raw()), .of(.@"and", 0) });
    const stages = [_]block.Stage{
        .{ .section = a.raw(), .fact = noticed.raw(), .when = .{ .start = when_a.start, .len = when_a.len }, .kind = .stage },
        .{ .section = z.raw(), .fact = named.raw(), .when = .{ .start = when_z.start, .len = when_z.len }, .kind = .outcome, .after = &.{0} },
    };
    var plan: block.Plan = .{
        .quests = &.{.{ .section = q.raw(), .repeat = false, .starts_itself = true, .status = status.raw(), .current = current.raw(), .roles = &.{}, .stages = &stages }},
        .calls = &.{},
        .readers = .{ .starts = &.{}, .stages = &.{} },
    };
    return finish(gpa, &b, &plan, edit);
}

/// Two quests that start themselves: `short`, with the roles `who`, a person, and `armed`, a bool, and the stages
/// `ready when { armed }` and `over when { ready and since(ready, day) >= 1 }`; and `long`, three stages on `met`.
pub fn pair(gpa: std.mem.Allocator, edit: ?*const fn (*block.Plan) void) !Built {
    var b: Builder = try .init(gpa);
    defer b.deinit();
    const world = try b.scope("world");
    const status_of = try b.enumeration(&statuses);
    const met = try b.fact(.{ .name = "met", .scope = world, .kind = .boolean, .role = .game });
    const day = try b.fact(.{ .name = "day", .scope = world, .kind = .int, .role = .game });
    const who = try b.fact(.{ .name = "short.who", .scope = world, .kind = .ref, .ref_kind = try b.refKind("person"), .role = .game });
    const armed = try b.fact(.{ .name = "short.armed", .scope = world, .kind = .boolean, .role = .game });
    const ready = try b.fact(.{ .name = "short.ready", .scope = world, .kind = .boolean, .role = .game });
    const over = try b.fact(.{ .name = "short.over", .scope = world, .kind = .boolean, .role = .game });
    const record = try b.fact(.{ .name = "short.@since.ready.day", .scope = world, .kind = .int, .role = .game });
    const short_status = try b.fact(.{ .name = "short.@status", .scope = world, .kind = .one_of, .enumeration = status_of, .role = .game });
    const long_status = try b.fact(.{ .name = "long.@status", .scope = world, .kind = .one_of, .enumeration = status_of, .role = .game });
    const short = try part(&b, "short");
    const short_ready = try part(&b, "short.ready");
    const short_over = try part(&b, "short.over");
    const long = try part(&b, "long");
    const since = try b.builtinCall("quest", "since", &.{ short_ready, day.raw() }, .int, null);
    const when_ready = try b.expr(&.{.of(.role, armed.raw())});
    const when_over = try b.expr(&.{ .of(.fact, ready.raw()), .of(.builtin, since), .of(.int, try b.int(1)), .of(.ge, 0), .of(.@"and", 0) });
    const short_stages = [_]block.Stage{
        .{ .section = short_ready, .fact = ready.raw(), .when = .{ .start = when_ready.start, .len = when_ready.len }, .kind = .stage, .roles = &.{.{ .fact = armed.raw(), .role = 1 }} },
        .{ .section = short_over, .fact = over.raw(), .when = .{ .start = when_over.start, .len = when_over.len }, .kind = .outcome },
    };
    var long_stages: [3]block.Stage = undefined;
    for (&long_stages, [_][]const u8{ "long.a", "long.b", "long.c" }) |*st, name| {
        const section = try part(&b, name);
        const reached = try b.fact(.{ .name = name, .scope = world, .kind = .boolean, .role = .game });
        const when = try b.expr(&.{.of(.fact, met.raw())});
        st.* = .{ .section = section, .fact = reached.raw(), .when = .{ .start = when.start, .len = when.len }, .kind = .stage };
    }
    var plan: block.Plan = .{
        .quests = &.{
            .{ .section = short, .repeat = false, .starts_itself = true, .status = short_status.raw(), .current = block.none16, .roles = &.{ who.raw(), armed.raw() }, .stages = &short_stages },
            .{ .section = long, .repeat = false, .starts_itself = true, .status = long_status.raw(), .current = block.none16, .roles = &.{}, .stages = &long_stages },
        },
        .calls = &.{.{ .since = .{ .quest = 0, .stage = 0, .fact = day.raw(), .record = record.raw() } }},
        .readers = .{ .starts = &.{}, .stages = &.{} },
    };
    return finish(gpa, &b, &plan, edit);
}

// A quest's section or a stage's, with nothing in it.
fn part(b: *Builder, name: []const u8) !u32 {
    const s = try b.section(.{ .name = name, .kind = .other, .kind_name = "quest", .visits = null });
    b.enter(s, try b.node(.{ .step = .ret }));
    return s.raw();
}

fn finish(gpa: std.mem.Allocator, b: *Builder, plan: *block.Plan, edit: ?*const fn (*block.Plan) void) !Built {
    if (edit) |e| e(plan);
    const bytes = try block.write(gpa, plan.*);
    defer gpa.free(bytes);
    try b.block(block.name, block.version, bytes);
    return .{ .graph = try b.bytes(gpa) };
}
