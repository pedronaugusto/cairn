//! A compiled story's quests, loaded: cairn's block read and checked against
//! the story it came with, every fact, section, thing and condition it names
//! held to what the story has, and what each stage's builtins read worked out
//! once, so a step never asks.

const std = @import("std");
const expect = @import("shakedown").expect;
const riverrun = @import("riverrun");
const block = @import("block.zig");

const story = riverrun.story;
const facts = riverrun.facts;

pub const Error = block.Error || error{
    /// The block is of another version than this cairn reads.
    WrongVersion,
    /// The block names a fact, a section, a thing or a condition the story does not have, a fact of the wrong
    /// kind, or a stage or a role that is not the quest's that reads it.
    NotThisStory,
};

/// What one stage reads besides its terms: its builtins' facts, each for the instance where it is kept per one.
pub const Also = struct { fact: facts.FactId, own: bool };

pub const Loaded = struct {
    plan: block.Plan,
    /// By quest and stage, in the plan's order: what each stage's condition's builtins read.
    also: []const []const []const Also,
    /// By quest and stage: whether the stage latches on what happened, a `(moment)` its condition reads.
    moments: []const []const bool,
    /// The story's `(moment)` facts.
    happenings: []const facts.FactId,
    /// By quest: the calls of cairn's builtins it makes, by their index in the story.
    calls: []const []const u32,
};

/// The quests `s` holds, on `arena`; none where the story has no cairn block.
pub fn load(arena: std.mem.Allocator, s: *const story.Story) Error!Loaded {
    const found = s.block(block.name) orelse return .{ .plan = .{ .quests = &.{}, .calls = &.{}, .readers = .{ .starts = &.{}, .stages = &.{} } }, .also = &.{}, .moments = &.{}, .happenings = &.{}, .calls = &.{} };
    if (found.version != block.version) return error.WrongVersion;
    const plan = try block.read(arena, found.bytes);
    if (plan.calls.len != s.len(.builtins)) return error.NotThisStory;
    if (plan.readers.starts.len != 0 and plan.readers.starts.len != s.len(.facts) + 1) return error.NotThisStory;
    var conditions: Conditions = .{ .arena = arena, .story = s.conditions() };
    for (plan.quests) |q| {
        try quest(s, &conditions, q);
        try fresh(s, q);
    }
    for (plan.calls) |c| try call(s, plan, c);
    const calls = try arena.alloc(std.ArrayList(u32), plan.quests.len);
    @memset(calls, .empty);
    for (plan.calls, 0..) |c, i| switch (c) {
        .none, .reached => {}, // they keep no record
        inline .since, .before => |x| try calls[x.quest].append(arena, @intCast(i)), // safe: below max_calls
    };
    const by_quest = try arena.alloc([]const u32, plan.quests.len);
    for (by_quest, calls) |*out, l| out.* = l.items;
    const also = try arena.alloc([]const []const Also, plan.quests.len);
    for (also, plan.quests, 0..) |*out, q, i| {
        const stages = try arena.alloc([]const Also, q.stages.len);
        for (stages, q.stages) |*o, st| o.* = try alsoOf(arena, s, plan, @intCast(i), st); // safe: at most max_quests
        out.* = stages;
    }
    const moments = try arena.alloc([]const bool, plan.quests.len);
    for (moments, plan.quests) |*out, q| {
        const stages = try arena.alloc(bool, q.stages.len);
        for (stages, q.stages) |*o, st| o.* = !st.live and readsMoment(s, st);
        out.* = stages;
    }
    var happenings: std.ArrayList(facts.FactId) = .empty;
    for (0..s.len(.facts)) |i| {
        const f: facts.FactId = .fromRaw(@intCast(i)); // safe: below max_facts
        if (s.fact(f).role == .moment) try happenings.append(arena, f);
    }
    return .{ .plan = plan, .also = also, .moments = moments, .happenings = happenings.items, .calls = by_quest };
}

fn fact(s: *const story.Story, raw: u16, kind: ?facts.Kind, keyed: ?bool) Error!facts.FactId {
    if (raw >= s.len(.facts)) return error.NotThisStory;
    const d = s.fact(.fromRaw(raw));
    if (kind) |k| if (d.kind != k) return error.NotThisStory;
    if (keyed) |k| if ((d.key != .none) != k) return error.NotThisStory;
    return .fromRaw(raw);
}

// The conditions the block names, each checked once: every quest that inherits a stage from shared rules names its
// condition again, and riverrun counts the terms of those it is asked of.
const Conditions = struct {
    arena: std.mem.Allocator,
    story: story.Conditions,
    shared: std.AutoHashMapUnmanaged(block.Range, void) = .empty,

    fn check(c: *Conditions, st: block.Stage) Error!void {
        if (st.inherited and (try c.shared.getOrPut(c.arena, st.when)).found_existing) return;
        c.story.check(.{ .start = st.when.start, .len = st.when.len }) catch return error.NotThisStory;
    }
};

// What `@status` holds: each of `Quests.Status`, then that a quest was given its roles before it started.
const status_values = 6;

fn quest(s: *const story.Story, conditions: *Conditions, q: block.Quest) Error!void {
    if (q.section >= s.len(.sections) or s.section(.fromRaw(q.section)).kind != .other) return error.NotThisStory;
    const per: ?bool = q.repeat;
    const status = s.fact(try fact(s, q.status, .one_of, per));
    if (status.enumeration == null or s.items(status.enumeration.?).len < status_values) return error.NotThisStory;
    if (q.current != block.none16) {
        const current = s.fact(try fact(s, q.current, .one_of, per));
        if (current.enumeration == null or s.items(current.enumeration.?).len < q.stages.len) return error.NotThisStory;
    }
    if (q.repeat != (q.count != block.none16)) return error.NotThisStory;
    if (q.repeat) _ = try fact(s, q.count, .int, false);
    for (q.roles) |r| _ = try fact(s, r, null, per);
    for (q.stages) |st| {
        if (st.section >= s.len(.sections)) return error.NotThisStory;
        _ = try fact(s, st.fact, .boolean, per);
        // what giving up reaches is asked of no condition, and any other stage is
        if (st.kind == .given_up) {
            if (st.when.len != 0 or st.live) return error.NotThisStory;
        } else try conditions.check(st);
        for (st.active) |t| if (t >= s.len(.things)) return error.NotThisStory;
        for (st.keeps) |t| if (t >= s.len(.things)) return error.NotThisStory;
        // what a stage reads a role as takes the value the quest was given for it
        for (st.roles) |r| {
            const as = s.fact(try fact(s, r.fact, null, null));
            const given = s.fact(.fromRaw(q.roles[r.role]));
            if (as.kind != given.kind or !sameOrNone(as.enumeration, given.enumeration) or !sameOrNone(as.ref_kind, given.ref_kind)) return error.NotThisStory;
        }
    }
}

// A fact put back to its start is one with a value of its own that may go back: no clock, no moment, none per thing.
fn fresh(s: *const story.Story, q: block.Quest) Error!void {
    for (q.fresh) |f| switch (s.fact(try fact(s, f, null, false)).role) {
        .clock, .moment => return error.NotThisStory,
        .story, .game, .visits, .state => {},
    };
}

// Whether two ids are one, or neither is there.
fn sameOrNone(a: anytype, b: @TypeOf(a)) bool {
    const id = a orelse return b == null;
    return id.eql(b orelse return false);
}

fn call(s: *const story.Story, plan: block.Plan, c: block.Call) Error!void {
    switch (c) {
        .none => {},
        .since => |x| {
            const per: ?bool = plan.quests[x.quest].repeat;
            _ = try fact(s, x.fact, .int, null);
            _ = try fact(s, x.record, .int, per);
        },
        .before => |x| _ = try fact(s, x.latch, .boolean, plan.quests[x.quest].repeat),
        .reached => {}, // it reads the stage's own fact, which its quest is held to
    }
}

fn readsMoment(s: *const story.Story, st: block.Stage) bool {
    for (0..st.when.len) |k| {
        const t = s.term(st.when.start + @as(u32, @intCast(k))); // safe: below a u32 length
        switch (t.op) {
            .fact, .happened => if (s.fact(.fromRaw(@intCast(t.arg))).role == .moment) return true, // safe: validated to a fact id
            else => {},
        }
    }
    return false;
}

// What a stage's condition's builtins read, each once: since's stage, record and fact (a clock waits in its heap
// instead), before's latch, the stage reached asks after. A stage's builtins are of its own quest's stages.
fn alsoOf(arena: std.mem.Allocator, s: *const story.Story, plan: block.Plan, of: u32, st: block.Stage) Error![]const Also {
    const q = plan.quests[of];
    var out: std.ArrayList(Also) = .empty;
    for (0..st.when.len) |k| {
        const t = s.term(st.when.start + @as(u32, @intCast(k))); // safe: below a u32 length
        if (t.op != .builtin) continue;
        switch (plan.calls[t.arg]) {
            .none => {},
            .since => |x| {
                if (x.quest != of) return error.NotThisStory;
                try add(arena, &out, .{ .fact = .fromRaw(q.stages[x.stage].fact), .own = q.repeat });
                try add(arena, &out, .{ .fact = .fromRaw(x.record), .own = q.repeat });
                const f = s.fact(.fromRaw(x.fact));
                if (f.role != .clock) try add(arena, &out, .{ .fact = .fromRaw(x.fact), .own = f.key != .none });
            },
            .before => |x| {
                if (x.quest != of) return error.NotThisStory;
                try add(arena, &out, .{ .fact = .fromRaw(x.latch), .own = q.repeat });
            },
            .reached => |x| {
                if (x.quest != of) return error.NotThisStory;
                try add(arena, &out, .{ .fact = .fromRaw(q.stages[x.stage].fact), .own = q.repeat });
            },
        }
    }
    return out.items;
}

fn add(arena: std.mem.Allocator, out: *std.ArrayList(Also), also: Also) error{OutOfMemory}!void {
    for (out.items) |had| if (had.fact.eql(also.fact)) return;
    try out.append(arena, also);
}

const testing = @import("testing.zig");

test "a block that names what its story does not have is refused by name" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fine = try testing.build(gpa, null);
    defer fine.deinit(gpa);
    const s: story.Story = try .init(fine.graph, .{});
    const loaded = try load(arena.allocator(), &s);
    try expect.equal(@as(usize, 2), loaded.plan.quests[0].stages.len);
    const Damage = struct {
        var stages: [2]block.Stage = undefined;
        var quests: [1]block.Quest = undefined;
        // the second stage's condition is two terms of an `and` that has three
        fn condition(p: *block.Plan) void {
            quests[0] = p.quests[0];
            @memcpy(&stages, p.quests[0].stages);
            stages[1].when.len = 2;
            quests[0].stages = &stages;
            p.quests = &quests;
        }
        fn status(p: *block.Plan) void {
            quests[0] = p.quests[0];
            quests[0].status = quests[0].stages[0].fact;
            p.quests = &quests;
        }
        // giving up is asked of a condition
        fn asked(p: *block.Plan) void {
            quests[0] = p.quests[0];
            @memcpy(&stages, p.quests[0].stages);
            stages[1].kind = .given_up;
            quests[0].stages = &stages;
            p.quests = &quests;
        }
        // and what is taken again starts a fact anew the story does not have
        fn anew(p: *block.Plan) void {
            quests[0] = p.quests[0];
            quests[0].fresh = &.{std.math.maxInt(u16)};
            p.quests = &quests;
        }
    };
    for ([_]*const fn (*block.Plan) void{ Damage.condition, Damage.status, Damage.asked, Damage.anew }) |damage| {
        var bad = try testing.build(gpa, damage);
        defer bad.deinit(gpa);
        const b: story.Story = try .init(bad.graph, .{});
        try expect.failure(error.NotThisStory, load(arena.allocator(), &b));
    }
}

test "a stage reads its own quest's stages and roles, and a block that says otherwise is refused by name" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fine = try testing.pair(gpa, null);
    defer fine.deinit(gpa);
    const s: story.Story = try .init(fine.graph, .{});
    const loaded = try load(arena.allocator(), &s);
    try expect.equal(@as(usize, 3), loaded.also[0][1].len);
    const Damage = struct {
        var calls: [1]block.Call = undefined;
        var roles: [1]block.RoleRead = undefined;
        var stages: [2]block.Stage = undefined;
        var quests: [2]block.Quest = undefined;
        // the first quest's `since` counts from the third stage of the second
        fn since(p: *block.Plan) void {
            calls[0] = p.calls[0];
            calls[0].since.quest = 1;
            calls[0].since.stage = 2;
            p.calls = &calls;
        }
        // a bool is read as the role that holds a person
        fn role(p: *block.Plan) void {
            @memcpy(&quests, p.quests);
            @memcpy(&stages, p.quests[0].stages);
            roles[0] = stages[0].roles[0];
            roles[0].role = 0;
            stages[0].roles = &roles;
            quests[0].stages = &stages;
            p.quests = &quests;
        }
    };
    for ([_]*const fn (*block.Plan) void{ Damage.since, Damage.role }) |damage| {
        var bad = try testing.pair(gpa, damage);
        defer bad.deinit(gpa);
        const b: story.Story = try .init(bad.graph, .{});
        try expect.failure(error.NotThisStory, load(arena.allocator(), &b));
    }
}
