//! What a condition reads, walked over the checked tree: the facts it names,
//! the stages its builtins count from, the queries it asks, and a condition
//! it reads by its name as the words that is made of. What decides a quest
//! and what draws one both start here, so they see the same.
//!
//!     = named   when { the_letter and since(noticed, day) < 3 and count(coin) > 1 }
//!
//! reads the stage `the_letter`, the stage `noticed` and the fact `day`
//! through `since`, and the query `count`.

const std = @import("std");
const riverrun = @import("riverrun-compiler");

const check = riverrun.check;
const sym = check.symbols;
const ast = riverrun.syntax.ast;

/// What is read.
pub const What = union(enum) {
    fact: sym.FactId,
    query: sym.ExternId,
    /// How often a scene, a part or a label was come to.
    visits: sym.VisitId,

    fn eql(a: What, b: What) bool {
        return switch (a) {
            .fact => |f| b == .fact and b.fact.eql(f),
            .query => |q| b == .query and b.query.eql(q),
            .visits => |v| b == .visits and b.visits.eql(v),
        };
    }
};

/// How it is read: as it is, or by one of cairn's builtins, `reached(a)`, `since(a, day)` or `before(a, b)`.
pub const Through = enum { itself, reached, since, before };

pub const Read = struct { what: What, through: Through };

/// What `e` reads, each once in each way it is read, in the order written.
pub fn of(arena: std.mem.Allocator, checked: *const check.Checked, e: *const ast.Expr) error{OutOfMemory}![]const Read {
    var out: std.ArrayList(Read) = .empty;
    try into(arena, checked, e, &out);
    return out.items;
}

// The reader bounds how deep an expression nests, and the checker how deep conditions are made of one another.
fn into(arena: std.mem.Allocator, checked: *const check.Checked, e: *const ast.Expr, out: *std.ArrayList(Read)) error{OutOfMemory}!void {
    if (named(checked, e)) |when| return into(arena, checked, when, out);
    if (builtinOf(checked, e)) |b| {
        const through = std.meta.stringToEnum(Through, b.name) orelse return;
        for (b.args) |arg| {
            const f = switch (arg) {
                .part => |p| try partFact(arena, checked, p) orelse continue,
                .fact => |f| f,
                .section => continue,
            };
            try add(arena, out, .{ .what = .{ .fact = f }, .through = through });
        }
        return;
    }
    const ref: ?sym.Ref = if (checked.exprs.get(e)) |t| t.ref else null;
    if (ref) |r| switch (r) {
        .fact, .own, .role, .keyed, .happened => |f| try add(arena, out, .{ .what = .{ .fact = f }, .through = .itself }),
        .query => |q| try add(arena, out, .{ .what = .{ .query = q }, .through = .itself }),
        // what its argument names is said here
        .visits => |v| return add(arena, out, .{ .what = .{ .visits = v }, .through = .itself }),
        .since_changed => |x| {
            try add(arena, out, .{ .what = .{ .fact = x.fact }, .through = .itself });
            return add(arena, out, .{ .what = .{ .fact = x.clock }, .through = .itself });
        },
        .speaker, .constant, .condition, .action, .value, .target, .thing, .how_many, .builtin => {},
    };
    switch (e.kind) {
        .call => |c| for (c.args) |*arg| try into(arena, checked, arg, out),
        .not => |inner| try into(arena, checked, inner, out),
        .binary => |b| {
            try into(arena, checked, b.lhs, out);
            try into(arena, checked, b.rhs, out);
        },
        .broken => |before| if (before) |b| try into(arena, checked, b, out),
        .name, .int, .string, .boolean => {},
    }
}

fn add(arena: std.mem.Allocator, out: *std.ArrayList(Read), r: Read) error{OutOfMemory}!void {
    for (out.items) |had| if (had.through == r.through and had.what.eql(r.what)) return;
    try out.append(arena, r);
}

/// What the condition `e` names is made of, where it names one. riverrun refuses a condition that comes back to itself,
/// and one made of others too deep.
pub fn named(checked: *const check.Checked, e: *const ast.Expr) ?*const ast.Expr {
    const t = checked.exprs.get(e) orelse return null;
    const ref = t.ref orelse return null;
    return if (ref == .condition) checked.conditions[ref.condition.raw()].when else null;
}

/// A builtin of a registered kind as an expression calls it: its name, and what its arguments name.
pub const Called = struct { name: []const u8, args: []const sym.BuiltinArg };

/// The builtin `e` calls, where it calls one.
pub fn builtinOf(checked: *const check.Checked, e: *const ast.Expr) ?Called {
    const t = checked.exprs.get(e) orelse return null;
    const ref = t.ref orelse return null;
    if (ref != .builtin) return null;
    return .{ .name = checked.registered[ref.builtin.kind].builtins[ref.builtin.builtin].name, .args = ref.builtin.args };
}

/// The fact that is true once the part `p`, a quest's stage, is reached; null where the quest could not declare it.
pub fn partFact(arena: std.mem.Allocator, checked: *const check.Checked, p: sym.PartRef) error{OutOfMemory}!?sym.FactId {
    const s = checked.sections[p.section.raw()];
    const name = try arena.print("{s}.{s}", .{ s.name, s.parts[p.index].name });
    const found = checked.value_names.map.get(.{ .module = s.module, .name = name }) orelse return null;
    return if (found == .fact) found.fact else null;
}
