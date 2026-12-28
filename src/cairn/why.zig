//! Why a condition does not hold: its parts that keep it from it, each as
//! the story writes it and with what its two sides hold now. A stage with
//!
//!     = named   when { the_letter and (asked >= 3 or not alone) }
//!
//! that has its letter waits for any of `asked >= 3`, where `asked` is 1, and
//! `not alone`. What holds already is left out, and a condition the story
//! reads by its name is said in the words it is made of, for the compiled
//! story keeps no name of it.
//!
//! The compiled condition is postfix terms. What each `and`, `or` and `not`
//! joins is found from where each value's terms begin, and each part is worked
//! out once, by riverrun's own evaluation, so the answer is the one a step
//! would get. Nothing here recurses: a condition is as deep as it was written.

const std = @import("std");
const expect = @import("shakedown").expect;
const aegis = @import("aegis");
const riverrun = @import("riverrun");
const block = @import("block.zig");

const facts = riverrun.facts;
const story_ = riverrun.story;
const eval = riverrun.run.eval;
const Range = story_.Range;
const Op = story_.Term.Op;
const Value = facts.Value;

/// One thing a condition that does not hold waits for, or a group of those after it.
pub const Need = struct {
    /// How deep it stands: what a group holds follows it, one deeper.
    depth: u32,
    what: union(enum) {
        /// Every one of the needs one deeper that follow.
        all,
        /// Any one of them.
        any,
        term: Missing,
    },
};

/// A part of a condition that is not as it has to be.
pub const Missing = struct {
    /// Its terms in the story.
    terms: Range,
    /// What it has to be: false where the condition asks that it not hold.
    wanted: bool,
    /// What has to hold, as a story writes it: `asked >= 3`, `not alone`.
    words: []const u8,
    /// What its two sides hold now, where it compares two values.
    sides: ?Sides = null,
};

pub const Sides = struct { left: Side, right: Side };

/// One side of a comparison: its terms, which say what it is (`run.eval.enumeration` names a `one of`'s value by them),
/// and what they come to.
pub const Side = struct {
    terms: Range,
    value: Value,

    /// Whether the story writes the value out: it is what it says, now and later.
    pub fn written(side: Side, s: *const story_.Story) bool {
        if (side.terms.len != 1) return false;
        return switch (s.term(side.terms.start).op) {
            .int, .item, .text, .true, .false, .thing => true,
            else => false,
        };
    }
};

/// What a condition's words are of: the quest whose stage it is, whose own names it is written with.
pub const Names = struct { plan: block.Plan, quest: u32 };

/// What `when` waits for, evaluated in `cx`, in the order it is written; null where it holds. Lists, words and texts
/// are in `a`.
pub fn needs(a: std.mem.Allocator, cx: eval.Context, names: Names, when: Range) eval.Error!?[]const Need {
    if (when.len == 0) return null;
    var c: Condition = .{ .a = a, .cx = cx, .names = names, .when = when, .starts = try beginnings(a, cx.story, when), .holds = try a.alloc(bool, when.len) };
    try c.evaluate();
    if (c.holds[when.len - 1]) return null;
    return try c.missing();
}

// Where the terms of the value each term leaves begin, both counted from the condition's first.
fn beginnings(a: std.mem.Allocator, s: *const story_.Story, when: Range) error{OutOfMemory}![]const u32 {
    const out = try a.alloc(u32, when.len);
    var stack: [story_.max_stack]u32 = undefined;
    var n: usize = 0;
    for (out, 0..) |*o, k| {
        const took = takes(s, s.term(when.start + @as(u32, @intCast(k)))); // safe: below a u32 length
        n -= took;
        if (took == 0) stack[n] = @intCast(k); // safe: below a u32 length
        o.* = stack[n];
        n += 1;
    }
    aegis.assert.invariant(n == 1, "a condition's terms leave one value, as the story's reader checked");
    return out;
}

// How many values a term takes to leave its one.
fn takes(s: *const story_.Story, t: story_.Term) usize {
    return switch (t.op) {
        .fact, .int, .item, .text, .true, .false, .thing, .builtin, .since_changed, .happened, .this, .role => 0,
        .not, .keyed, .how_many => 1,
        .eq, .ne, .lt, .le, .gt, .ge, .has, .hasnt, .@"and", .@"or", .add, .sub => 2,
        .query => s.externFn(.fromRaw(@intCast(t.arg))).params.len, // safe: validated to an extern id
    };
}

const Condition = struct {
    a: std.mem.Allocator,
    cx: eval.Context,
    names: Names,
    when: Range,
    starts: []const u32,
    /// By term: whether the part that ends there holds, for each part `and`, `or` and `not` join.
    holds: []bool,

    fn op(c: *const Condition, k: u32) Op {
        return c.cx.story.term(c.when.start + k).op;
    }

    // The terms of the value that ends at term `k`.
    fn range(c: *const Condition, k: u32) Range {
        return .{ .start = c.when.start + c.starts[k], .len = k + 1 - c.starts[k] };
    }

    // The last term of the first of the two values the term at `k` takes.
    fn first(c: *const Condition, k: u32) u32 {
        return c.starts[k - 1] - 1;
    }

    // Works out each part once: the ones that are joined by no more, then what they are joined to.
    fn evaluate(c: *Condition) eval.Error!void {
        const joined = try c.a.alloc(bool, c.when.len);
        @memset(joined, false);
        var open: std.ArrayList(u32) = .empty;
        try open.append(c.a, c.when.len - 1);
        while (open.pop()) |k| {
            joined[k] = true;
            switch (c.op(k)) {
                .not => try open.append(c.a, k - 1),
                .@"and", .@"or" => try open.appendSlice(c.a, &.{ k - 1, c.first(k) }),
                else => {},
            }
        }
        for (joined, 0..) |is, i| {
            if (!is) continue;
            const k: u32 = @intCast(i); // safe: below a u32 length
            c.holds[k] = switch (c.op(k)) {
                .not => !c.holds[k - 1],
                .@"and" => c.holds[c.first(k)] and c.holds[k - 1],
                .@"or" => c.holds[c.first(k)] or c.holds[k - 1],
                else => (try eval.value(c.cx, c.range(k))).boolean,
            };
        }
    }

    // The parts not as they have to be, from the whole down.
    fn missing(c: *const Condition) eval.Error![]const Need {
        const Join = enum { none, all, any };
        const Part = struct { end: u32, wanted: bool, depth: u32, under: Join };
        var out: std.ArrayList(Need) = .empty;
        var open: std.ArrayList(Part) = .empty;
        try open.append(c.a, .{ .end = c.when.len - 1, .wanted = true, .depth = 0, .under = .none });
        while (open.pop()) |x| {
            // what is as it has to be is not waited for
            if (c.holds[x.end] == x.wanted) continue;
            switch (c.op(x.end)) {
                .not => try open.append(c.a, .{ .end = x.end - 1, .wanted = !x.wanted, .depth = x.depth, .under = x.under }),
                .@"and", .@"or" => |o| {
                    // `a or b` that must not hold asks that neither does
                    const join: Join = if ((o == .@"and") == x.wanted) .all else .any;
                    const a = c.first(x.end);
                    const b = x.end - 1;
                    const both = c.holds[a] != x.wanted and c.holds[b] != x.wanted;
                    const opens = both and join != x.under;
                    if (opens) try out.append(c.a, .{ .depth = x.depth, .what = if (join == .all) .all else .any });
                    const depth = x.depth + @intFromBool(opens);
                    const under = if (both) join else x.under;
                    try open.append(c.a, .{ .end = b, .wanted = x.wanted, .depth = depth, .under = under });
                    try open.append(c.a, .{ .end = a, .wanted = x.wanted, .depth = depth, .under = under });
                },
                else => try out.append(c.a, .{ .depth = x.depth, .what = .{ .term = try c.term(x.end, x.wanted) } }),
            }
        }
        return out.items;
    }

    fn term(c: *const Condition, k: u32, wanted: bool) eval.Error!Missing {
        const compares = opposite(c.op(k)) != null;
        return .{
            .terms = c.range(k),
            .wanted = wanted,
            .words = try c.words(k, wanted),
            .sides = if (compares) .{ .left = try c.side(c.first(k)), .right = try c.side(k - 1) } else null,
        };
    }

    fn side(c: *const Condition, k: u32) eval.Error!Side {
        const terms = c.range(k);
        return .{ .terms = terms, .value = try eval.own(c.a, try eval.value(c.cx, terms)) };
    }

    // ------------------------------------------------------------ as a story writes it

    // What the part that ends at term `k` has to be, in the story's words.
    fn words(c: *const Condition, k: u32, wanted: bool) error{OutOfMemory}![]const u8 {
        // each value so far, and what it needs around it where more is written beside it
        const Written = struct { text: []const u8, is: enum { name, sum, condition, this } };
        var stack: [story_.max_stack]Written = undefined;
        var n: usize = 0;
        const s = c.cx.story;
        const all = c.range(k);
        for (0..all.len) |i| {
            const t = s.term(all.start + @as(u32, @intCast(i))); // safe: below a u32 length
            const took = takes(s, t);
            const of = stack[n - took .. n];
            n -= took;
            const made: Written = switch (t.op) {
                .keyed => .{
                    .text = if (of[0].is == .this) c.fact(t.arg) else try c.a.print("{s}({s})", .{ c.fact(t.arg), of[0].text }),
                    .is = .name,
                },
                .how_many => .{ .text = try c.a.print("how_many({s})", .{of[0].text}), .is = .name },
                .not => .{
                    .text = if (of[0].is == .condition) try c.a.print("not ({s})", .{of[0].text}) else try c.a.print("not {s}", .{of[0].text}),
                    .is = .condition,
                },
                .query => blk: {
                    var out: std.ArrayList(u8) = .empty;
                    try out.print(c.a, "{s}(", .{s.externFn(.fromRaw(@intCast(t.arg))).name}); // safe: validated to an extern id
                    for (of, 0..) |arg, j| try out.print(c.a, "{s}{s}", .{ if (j > 0) ", " else "", arg.text });
                    try out.append(c.a, ')');
                    break :blk .{ .text = out.items, .is = .name };
                },
                .add, .sub => .{
                    // `a - (b + c)`: what stands to the right was written in parentheses
                    .text = try c.a.print("{s} {s} {s}{s}{s}", .{ of[0].text, sign(t.op), if (of[1].is == .sum) "(" else "", of[1].text, if (of[1].is == .sum) ")" else "" }),
                    .is = .sum,
                },
                .eq, .ne, .lt, .le, .gt, .ge, .has, .hasnt, .@"and", .@"or" => .{
                    .text = try c.a.print("{s}{s}{s} {s} {s}{s}{s}", .{
                        if (of[0].is == .condition) "(" else "",
                        of[0].text,
                        if (of[0].is == .condition) ")" else "",
                        // what must not hold is written as what then does
                        sign(if (!wanted and i + 1 == all.len) opposite(t.op) orelse t.op else t.op),
                        if (of[1].is == .condition) "(" else "",
                        of[1].text,
                        if (of[1].is == .condition) ")" else "",
                    }),
                    .is = .condition,
                },
                .this => .{ .text = "this", .is = .this },
                .fact, .int, .item, .text, .true, .false, .thing, .builtin, .since_changed, .happened, .role => .{ .text = try c.name(t), .is = .name },
            };
            stack[n] = made;
            n += 1;
        }
        aegis.assert.invariant(n == 1, "a value's terms leave one value, as the story's reader checked");
        return if (wanted or opposite(c.op(k)) != null) stack[0].text else try c.a.print("not {s}", .{stack[0].text});
    }

    // A term that takes no value, as it is written.
    fn name(c: *const Condition, t: story_.Term) error{OutOfMemory}![]const u8 {
        const s = c.cx.story;
        return switch (t.op) {
            .fact => c.fact(t.arg),
            // the shared rules' role is the quest's, by the same name
            .role => last(c.fact(t.arg)),
            .int => c.a.print("{d}", .{s.int(t.arg)}),
            .item => s.item(s.items(.fromRaw(t.itemEnum())).start + t.itemIndex()),
            .text => c.a.print("\"{s}\"", .{s.literal(t.arg)}),
            .thing => s.thing(t.arg).id,
            .true => "true",
            .false => "false",
            .happened => c.a.print("happened({s})", .{c.fact(t.arg)}),
            .since_changed => c.a.print("since_changed({s}, {s})", .{ c.fact(s.change(t.arg).fact.raw()), c.fact(s.change(t.arg).clock.raw()) }),
            .builtin => switch (c.names.plan.calls[t.arg]) {
                .since => |x| c.a.print("since({s}, {s})", .{ c.stage(x.stage), c.fact(x.fact) }),
                .before => |x| c.a.print("before({s}, {s})", .{ c.stage(x.a), c.stage(x.b) }),
                .reached => |x| c.a.print("reached({s})", .{c.stage(x.stage)}),
                .none => s.builtin(t.arg).name,
            },
            else => aegis.assert.never("a term that takes a value is written with it"),
        };
    }

    fn stage(c: *const Condition, k: u8) []const u8 {
        return last(c.cx.story.section(.fromRaw(c.names.plan.quests[c.names.quest].stages[k].section)).name);
    }

    // A fact by the name a condition of the quest reads it by: its own without the quest's before it.
    fn fact(c: *const Condition, raw: u32) []const u8 {
        const full = c.cx.story.fact(.fromRaw(@intCast(raw))).name; // safe: validated to a fact id
        const quest = c.cx.story.section(.fromRaw(c.names.plan.quests[c.names.quest].section)).name;
        const own = full.len > quest.len + 1 and std.mem.startsWith(u8, full, quest) and full[quest.len] == '.';
        return if (own) full[quest.len + 1 ..] else full;
    }
};

fn last(name: []const u8) []const u8 {
    return if (std.mem.findScalarLast(u8, name, '.')) |dot| name[dot + 1 ..] else name;
}

// The comparison that holds where `op` does not; null for what is no comparison.
fn opposite(op: Op) ?Op {
    return switch (op) {
        .eq => .ne,
        .ne => .eq,
        .lt => .ge,
        .ge => .lt,
        .gt => .le,
        .le => .gt,
        .has => .hasnt,
        .hasnt => .has,
        else => null,
    };
}

fn sign(op: Op) []const u8 {
    return switch (op) {
        .eq => "=",
        .ne => "!=",
        .lt => "<",
        .le => "<=",
        .gt => ">",
        .ge => ">=",
        .has => "has",
        .hasnt => "hasnt",
        .@"and" => "and",
        .@"or" => "or",
        .add => "+",
        .sub => "-",
        else => aegis.assert.never("only what stands between two values has a sign"),
    };
}

test "a comparison and the one that holds where it does not are each other's" {
    for (std.enums.values(Op)) |op| if (opposite(op)) |o| {
        try expect.equal(@as(?Op, op), opposite(o));
        try std.testing.expect(!std.mem.eql(u8, sign(op), sign(o)));
    };
}
