//! The facts as what cairn is about to write will leave them: a store over
//! the host's that keeps each write and answers reads with it, until `commit`
//! hands them all down. So what a quest does is worked out whole, its
//! stages' effects with it, before any of it is written, and what cannot be
//! worked out leaves the host's facts as they were.

const std = @import("std");
const expect = @import("shakedown").expect;
const facts = @import("riverrun").facts;

const Ahead = @This();
const FactId = facts.FactId;
const Key = facts.Key;
const Value = facts.Value;
const Store = facts.Store;

gpa: std.mem.Allocator,
/// The host's store, read where nothing here was written.
under: Store,
/// By fact and key, in the order first written.
written: std.array_hash_map.Auto(Place, Value) = .empty,

const Place = struct { fact: FactId, key: ?Key };

pub fn init(gpa: std.mem.Allocator, under: Store) Ahead {
    return .{ .gpa = gpa, .under = under };
}

pub fn deinit(a: *Ahead) void {
    a.written.deinit(a.gpa);
    a.* = undefined;
}

/// The facts as they will be, while `a` stays where it is. Its stamps are the host's: nothing has changed there yet.
pub fn store(a: *Ahead) Store {
    return .{ .ptr = a, .vtable = &vtable };
}

/// Forgets what was written and not handed down.
pub fn clear(a: *Ahead) void {
    a.written.clearRetainingCapacity();
}

/// Writes what was written here to the host's store, in the order first written.
pub fn commit(a: *Ahead) facts.SetError!void {
    for (a.written.keys(), a.written.values()) |at, v| {
        if (at.key) |key| try a.under.setKey(at.fact, key, v) else try a.under.set(at.fact, v);
    }
    a.clear();
}

const vtable: Store.VTable = .{
    .get = struct {
        fn f(ptr: *anyopaque, fact: FactId) Value {
            const a = from(ptr);
            return a.written.get(.{ .fact = fact, .key = null }) orelse a.under.get(fact);
        }
    }.f,
    .set = struct {
        fn f(ptr: *anyopaque, fact: FactId, v: Value) facts.SetError!void {
            const a = from(ptr);
            try a.written.put(a.gpa, .{ .fact = fact, .key = null }, v);
        }
    }.f,
    .changes = struct {
        fn f(ptr: *anyopaque) *const facts.Changes {
            return from(ptr).under.changes();
        }
    }.f,
    .getKey = struct {
        fn f(ptr: *anyopaque, fact: FactId, key: Key) Value {
            const a = from(ptr);
            return a.written.get(.{ .fact = fact, .key = key }) orelse a.under.getKey(fact, key);
        }
    }.f,
    .setKey = struct {
        fn f(ptr: *anyopaque, fact: FactId, key: Key, v: Value) facts.SetError!void {
            const a = from(ptr);
            try a.written.put(a.gpa, .{ .fact = fact, .key = key }, v);
        }
    }.f,
    .keyStamp = struct {
        fn f(ptr: *anyopaque, fact: FactId, key: Key) u64 {
            return from(ptr).under.keyStamp(fact, key);
        }
    }.f,
    .bounds = struct {
        fn f(ptr: *anyopaque, fact: FactId) ?facts.Bounds {
            return from(ptr).under.bounds(fact);
        }
    }.f,
};

fn from(ptr: *anyopaque) *Ahead {
    return @ptrCast(@alignCast(ptr)); // safe: made by `store` from an *Ahead
}

test "what is written ahead is read there, and reaches the store under it at once or not at all" {
    const gpa = std.testing.allocator;
    const scope: facts.ScopeId = .fromRaw(0);
    const schema: facts.Schema = .{ .scopes = &.{"world"}, .facts = &.{
        .{ .name = "met", .scope = scope, .kind = .boolean },
        .{ .name = "dead", .scope = scope, .kind = .boolean, .key = .{ .ref = "person" } },
    } };
    const met: FactId = .fromRaw(0);
    const dead: FactId = .fromRaw(1);
    var m: facts.Memory = try .init(gpa, schema);
    defer m.deinit();
    var a: Ahead = .init(gpa, m.store());
    defer a.deinit();
    const s = a.store();
    try s.set(met, .{ .boolean = true });
    try s.setKey(dead, 41, .{ .boolean = true });
    try std.testing.expect(s.get(met).boolean and s.getKey(dead, 41).boolean and !s.getKey(dead, 42).boolean);
    try expect.equal(@as(u64, 0), m.changes.now());
    a.clear();
    try std.testing.expect(!s.get(met).boolean);
    try s.setKey(dead, 41, .{ .boolean = true });
    try a.commit();
    try std.testing.expect(!m.get(met).boolean and m.getKey(dead, 41).boolean);
}
