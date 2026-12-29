//! Quests written in `.river`, checked and compiled with cairn registered as
//! a game's vocabulary registers it: each thing cairn refuses, in the
//! smallest story that shows it, where it is written; and quests compiled,
//! loaded and run, to what only running shows.

const std = @import("std");
const expect = @import("shakedown").expect;
const riverrun = @import("riverrun-compiler");
const runtime = @import("riverrun");
const cairn = @import("cairn");
const vocabulary = @import("vocabulary.zig");
const shakedown = @import("shakedown");
const tools = @import("riverrun-tools");
const block = cairn.block;

const gpa = std.testing.allocator;
const check = riverrun.check;
const facts = runtime.facts;
const Severity = riverrun.syntax.source.Severity;

/// A vocabulary with cairn registered, and the host's activation keys.
const Vocabulary = struct {
    pub const options: check.Options = .{ .things = &.{.{ .kind = "activation", .ids = &.{ "spawn", "pin" } }} };
    pub const packages: []const riverrun.Package = &.{vocabulary.package};
};
const joined = riverrun.join(Vocabulary);

/// The vocabulary cairn's stories are compiled with (tools/vocabulary.zig): the game's `phone` key and its
/// activation keys, with cairn registered.
const StoryVocabulary = struct {
    const schema: check.Schema = .{ .keys = &.{.{ .name = "phone", .on = .{ .section = true } }} };
    pub const options: check.Options = .{
        .schema = &schema,
        .things = &.{.{ .kind = "activation", .ids = &.{ "spawn_stranger", "pin_letter", "pin_target", "open_gate" } }},
    };
    pub const packages: []const riverrun.Package = &.{vocabulary.package};
};
const story_vocabulary = riverrun.join(StoryVocabulary);
const seeds = @import("quest-seeds");

pub const Built = struct {
    arena: std.heap.ArenaAllocator,
    diags: riverrun.syntax.Diagnostics,
    /// The story's one file, as read.
    tree: ?*const riverrun.syntax.ast.File = null,
    checked: ?check.Checked = null,
    compiled: ?riverrun.compile.Compiled = null,

    pub fn deinit(b: *Built) void {
        if (b.compiled) |*c| c.deinit(gpa);
        if (b.checked) |*c| c.deinit();
        b.diags.deinit(gpa);
        b.arena.deinit();
    }

    /// Where a diagnostic is, as a line and a column.
    pub fn at(b: *const Built, d: riverrun.syntax.source.Diagnostic) riverrun.syntax.Place {
        return b.tree.?.place(d.span);
    }

    fn print(b: *const Built) void {
        for (b.diags.list.items) |d| std.debug.print("  {t} {d}:{d}: {s}\n", .{ d.severity, b.at(d).line, b.at(d).col, d.message });
    }

    /// A diagnostic with this message, at this place.
    fn has(b: *const Built, severity: Severity, line: u32, col: u32, message: []const u8) !void {
        for (b.diags.list.items) |d| {
            if (d.severity == severity and b.at(d).line == line and b.at(d).col == col and std.mem.eql(u8, d.message, message)) return;
        }
        std.debug.print("wanted {t} {d}:{d}: {s}\n", .{ severity, line, col, message });
        b.print();
        return error.TestMissingDiagnostic;
    }

    /// The one diagnostic there is, which must be this one.
    fn only(b: *const Built, severity: Severity, line: u32, col: u32, message: []const u8) !void {
        if (b.diags.list.items.len != 1) {
            b.print();
            return error.TestExpectedOneDiagnostic;
        }
        try b.has(severity, line, col, message);
    }
};

/// Reads, checks (riverrun's checker, cairn's within it) and, when nothing is wrong, compiles `text`.
pub fn build(text: []const u8) !Built {
    return buildWith(joined, text);
}

/// `build`, with the vocabulary `with` joins.
fn buildWith(comptime with: anytype, text: []const u8) !Built {
    var b: Built = .{ .arena = .init(gpa), .diags = .{} };
    errdefer b.deinit();
    const tree = try b.arena.allocator().create(riverrun.syntax.ast.File);
    tree.* = try riverrun.syntax.parse(b.arena.allocator(), gpa, &b.diags, 0, "a.river", text);
    b.tree = tree;
    b.checked = try check.run(gpa, &b.diags, tree[0..1], with.options);
    if (b.diags.errors() == 0) b.compiled = try riverrun.compile.run(gpa, &b.diags, &b.checked.?, .{ .passes = with.passes });
    return b;
}

// ---------------------------------------------------------------- what cairn refuses

test "a stage is one kind, reached by its condition, its body its journal and its effects" {
    var b = try build(
        \\facts:
        \\  met: bool   (game)
        \\== q (quest)
        \\= a   when { met }
        \\  [stage] [objective]
        \\= b   when { met }
        \\  [outcome] [live]
        \\= c   when { met }
        \\  [stage] [optional]
        \\= d
        \\  [stage]
        \\= e   when { met }
        \\  [fails]
        \\  * Run.
        \\    -> end
    );
    defer b.deinit();
    try b.has(.err, 4, 3, "`a` is a stage, an objective, an outcome, a failure or what giving up does: mark it with one of `stage`, `objective`, `outcome`, `fails` or `given_up`");
    try b.has(.err, 6, 3, "`b` ends the quest, which stays ended: an ending is never `live`");
    try b.has(.err, 8, 3, "only an objective is `optional`: `c` is a stage");
    try b.has(.err, 10, 3, "`d` is reached when its condition holds: `= d when { … }`");
    try b.has(.err, 14, 3, "under a stage go its journal's lines and what reaching it does, `[…]`: nothing else");
}

test "`after` names stages of the quest and never goes round" {
    var b = try build(
        \\facts:
        \\  met: bool   (game)
        \\== q (quest)
        \\= a   when { met }
        \\  [stage]
        \\= b   when { met }
        \\  [stage] [after a, x]
        \\= c   when { met }
        \\  [outcome] [after b]
    );
    defer b.deinit();
    try b.only(.err, 7, 21, "`x` is not a stage of `q`");
    var round = try build(
        \\facts:
        \\  met: bool   (game)
        \\== q (quest)
        \\= a   when { met }
        \\  [stage] [after c]
        \\= b   when { met }
        \\  [stage] [after a]
        \\= c   when { met }
        \\  [outcome] [after b]
    );
    defer round.deinit();
    try round.only(.err, 4, 3, "`a`'s `after` comes round to it again: what comes after what in `q` goes one way");
}

test "any quest's `after` is refused when it comes round, and only then" {
    try shakedown.check(gpa, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const n = shakedown.gen.intRange(case.source, usize, 1, 6);
            const after = try a.alloc([]bool, n);
            var text: std.Io.Writer.Allocating = .init(a);
            try text.writer.writeAll("facts:\n  met: bool   (game)\n== q (quest)\n");
            for (after, 0..) |*row, i| {
                row.* = try a.alloc(bool, n);
                try text.writer.print("= s{d}   when {{ met }}\n  [{s}]", .{ i, if (i == n - 1) "outcome" else "stage" });
                var first = true;
                for (row.*, 0..) |*edge, k| {
                    edge.* = shakedown.gen.intRange(case.source, u8, 0, 3) == 0;
                    if (!edge.*) continue;
                    try text.writer.print("{s}s{d}", .{ if (first) " [after " else ", ", k });
                    first = false;
                }
                if (!first) try text.writer.writeByte(']');
                try text.writer.writeByte('\n');
            }
            var b = try build(text.written());
            defer b.deinit();
            var named: ?usize = null;
            for (b.diags.list.items) |d| if (std.mem.find(u8, d.message, "comes round to it again") != null) {
                try std.testing.expect(named == null);
                named = (b.at(d).line - 4) / 2; // the stages start on the fourth line, two lines each
            };
            if (named) |at| {
                // the stage it names is on a cycle: it comes after itself
                try std.testing.expect(reaches(after, at, at, try unseen(a, n)));
            } else {
                for (0..n) |k| try std.testing.expect(!reaches(after, k, k, try unseen(a, n)));
            }
        }

        // `n` stages none of which is seen yet: allocated memory is undefined, so it is cleared here.
        fn unseen(a: std.mem.Allocator, n: usize) ![]bool {
            const seen = try a.alloc(bool, n);
            @memset(seen, false);
            return seen;
        }

        // Whether `to` comes after `from` by one `after` or more, `seen` all false at first.
        fn reaches(after: []const []const bool, from: usize, to: usize, seen: []bool) bool {
            for (after[from], 0..) |edge, k| {
                if (!edge or seen[k]) continue;
                if (k == to) return true;
                seen[k] = true;
                if (reaches(after, k, to, seen)) return true;
            }
            return false;
        }
    }.one, .{ .cases = 300, .seed = 0xca3 });
}

test "any text through riverrun's reader, checker and compiler with cairn registered is a story told and its quests stepped, or diagnostics; never a crash" {
    try shakedown.check(gpa, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            const gen = shakedown.gen;
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const a = arena.allocator();
            var text: std.ArrayList(u8) = .empty;
            if (gen.intRange(case.source, u8, 0, 3) == 0) {
                // lines of quest-like pieces in any order
                for (0..gen.intRange(case.source, usize, 1, 24)) |_| {
                    try text.appendSlice(a, gen.oneOf(case.source, []const u8, &pieces));
                    try text.append(a, '\n');
                }
            } else {
                try text.appendSlice(a, gen.oneOf(case.source, []const u8, &seeds.all));
                for (0..gen.intRange(case.source, usize, 1, 6)) |_| try change(case.source, a, &text);
            }
            const Picker = struct {
                fn pick(ctx: ?*anyopaque, open: usize) usize {
                    return gen.intRange(@ptrCast(@alignCast(ctx.?)), usize, 0, open - 1);
                }
            };
            const outcome = try tools.trial.trial(gpa, &.{.{ .path = "quests.river", .text = text.items }}, story_vocabulary, .{ .package = quests }, .{ .ctx = case.source, .pick = Picker.pick });
            switch (outcome) {
                .refused => {},
                .told => |t| {
                    case.reached("compiled");
                    if (t.lines > 0) case.reached("told a line");
                },
                .fault => |f| {
                    var buffer: [256]u8 = undefined;
                    var w: std.Io.Writer = .fixed(&buffer);
                    tools.trial.describe(f, &w) catch {};
                    std.debug.print("{s}\n{s}\n", .{ w.buffered(), text.items });
                    return error.TestUnexpectedResult;
                },
            }
        }

        const pieces = [_][]const u8{
            "facts:",                               "facts (player):",                                             "  met: bool   (game)",                      "  n: int   (clock)",
            "  who: ref of person   (role)",        "  got: set of a, b",                                          "== q (quest)",                              "== r (quest)\n  [follows q]",
            "== shared (rules)",                    "= a   when { met }\n  [stage]",                               "= b   when { met }\n  [outcome] [after a]", "= c   when { n > 2 }\n  [objective] [optional]",
            "= d   when { met }\n  [fails] [live]", "= e\n  [stage] [after e, f]",                                 "  * Run.",                                  "  [met = true]",
            "    -> end",                           "[activate spawn_stranger]",                                   "= f   when { since(a) > 1 }\n  [stage]",    "= g   when { before(b) }\n  [outcome]",
            "cast:",                                "  tom  \"Tom\"",                                              "extern:",                                   "  name(who: ref of person) -> text",
            "",                                     "#",                                                           "= h   when { n + 1 > 2 }\n  [stage]",       "  [n += 2 - 1]",
            "  n2: int from 0 to 9",                "= i   when { n2 - n >= 0 and met }\n  [objective] [after h]", "  [carried += pelt] [n2 = n + 1]",          "  [stage] [after a, b]",
            "= j\n  [given_up]\n  [n2 = 0]",        "= k   when { reached(a) + reached(h) >= 1 }\n  [stage]",
        };

        // One change to `text`: a byte replaced, cut or added, a line cut, doubled or moved, or the end cut off.
        fn change(s: *shakedown.Source, a: std.mem.Allocator, text: *std.ArrayList(u8)) !void {
            if (text.items.len == 0) return text.appendSlice(a, shakedown.gen.oneOf(s, []const u8, &pieces));
            const at = shakedown.gen.intRange(s, usize, 0, text.items.len - 1);
            const alphabet = "=#·{}()[]^<>:,.+-~*\" \nabcqrsxyz019_";
            const byte = alphabet[shakedown.gen.intRange(s, usize, 0, alphabet.len - 1)];
            const start = if (std.mem.findScalarLast(u8, text.items[0..at], '\n')) |nl| nl + 1 else 0;
            const end = if (std.mem.findScalarPos(u8, text.items, at, '\n')) |nl| nl + 1 else text.items.len;
            switch (shakedown.gen.intRange(s, u8, 0, 6)) {
                0 => text.items[at] = byte,
                1 => _ = text.orderedRemove(at),
                2 => try text.insert(a, at, byte),
                3 => text.replaceRangeAssumeCapacity(start, end - start, ""),
                4 => try text.insertSlice(a, start, try a.dupe(u8, text.items[start..end])),
                5 => {
                    const line = try a.dupe(u8, text.items[start..end]);
                    text.replaceRangeAssumeCapacity(start, end - start, "");
                    const to = shakedown.gen.intRange(s, usize, 0, text.items.len);
                    const to_line = if (std.mem.findScalarLast(u8, text.items[0..to], '\n')) |nl| nl + 1 else 0;
                    try text.insertSlice(a, to_line, line);
                },
                else => text.shrinkRetainingCapacity(at),
            }
        }
    }.one, .{
        .cases = 600,
        .seed = 0xca4,
        // the property reaches the compiler and the runtime, not only the reader's refusals
        .reach = &.{ "compiled", "told a line" },
    });
}

/// cairn's runtime over a story that compiled and was told: its block loaded and its quests stepped, as a game
/// steps them. A block cairn's pass wrote that its loader refuses is a fault; what stepping names is the story's.
const quests: tools.trial.Package = .{
    .run = struct {
        fn run(_: ?*anyopaque, l: *tools.walk.Loaded) error{ OutOfMemory, Refused }!void {
            var owners: [facts.max_scopes]u64 = @splat(0);
            var q = cairn.Quests.init(gpa, &l.story, l.memory.store(), &l.host, &owners, .{}) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                if (refusedBlock(e)) return error.Refused;
                return;
            };
            defer q.deinit();
            for (0..8) |_| _ = q.step() catch return;
            // each stage says why it is not reached, and each quest is given up and taken again
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            for (q.quests(), 0..) |p, n| {
                const i: cairn.Instance = .{ .quest = .fromRaw(@intCast(n)) };
                for (0..p.stages.len) |k| {
                    if (q.why(arena.allocator(), i, .fromRaw(@intCast(k)))) |_| {} else |e| if (e == error.OutOfMemory) return error.OutOfMemory;
                }
                if (q.status(i) != .active or p.repeat) continue;
                _ = q.giveUp(i) catch continue;
                if (p.roles.len == 0) _ = q.start(i.quest, &.{}) catch continue;
            }
            _ = q.step() catch return;
        }

        // A block the loader refuses, or a host it is not bound to: what cairn's pass and riverrun's walk wrote.
        fn refusedBlock(e: cairn.Error) bool {
            if (e == error.WrongVersion or e == error.NotThisStory or e == error.HostNotBound) return true;
            inline for (@typeInfo(cairn.block.Error).error_set.error_names.?) |name| if (e == @field(cairn.Error, name)) return true;
            return false;
        }
    }.run,
};

test "activation keys are the host's, and `follows` names shared rules" {
    var b = try build(
        \\facts:
        \\  met: bool   (game)
        \\== q (quest)
        \\  [follows a, nobody]
        \\= seen   when { met }
        \\  [outcome] [active spawn, spwan]
        \\== a
        \\-> end
    );
    defer b.deinit();
    try b.has(.err, 6, 28, "the game has no activation key `spwan`");
    try b.has(.err, 4, 12, "`a` is not `(quest rules)`");
    try b.has(.err, 4, 15, "`nobody` is not a section");
}

/// A vocabulary with one more activation key than a quest may name: `k0` to `k64`.
const ManyKeys = struct {
    const ids = blk: {
        @setEvalBranchQuota(100_000);
        var out: [block.max_keys + 1][]const u8 = undefined;
        for (&out, 0..) |*o, i| o.* = std.fmt.comptimePrint("k{d}", .{i});
        const final = out;
        break :blk &final;
    };
    pub const options: check.Options = .{ .things = &.{.{ .kind = "activation", .ids = ids }} };
    pub const packages: []const riverrun.Package = &.{vocabulary.package};
};

// A quest of two stages: `a` activating keys 0 to 39, `b` keeping 30 to `last`.
fn twoStages(a: std.mem.Allocator, last: usize) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    try w.writer.writeAll("facts:\n  met: bool   (game)\n== q (quest)\n= a   when { met }\n  [stage] [active");
    for (0..40) |i| try w.writer.print("{s}k{d}", .{ if (i == 0) " " else ", ", i });
    try w.writer.writeAll("]\n= b   when { met }\n  [outcome] [after a] [keeps");
    for (30..last + 1) |i| try w.writer.print("{s}k{d}", .{ if (i == 30) " " else ", ", i });
    try w.writer.writeAll("]\n");
    return w.written();
}

test "a quest names at most max_keys keys in its stages' `active` and `keeps`, each counted once" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    // k30 to k39 are named twice: 64 keys in all, which a quest may name
    var fits = try buildWith(riverrun.join(ManyKeys), try twoStages(arena.allocator(), 63));
    defer fits.deinit();
    try expect.equal(@as(usize, 0), fits.diags.errors());
    var over = try buildWith(riverrun.join(ManyKeys), try twoStages(arena.allocator(), 64));
    defer over.deinit();
    try over.only(.err, 6, 3, std.fmt.comptimePrint("`q` names more than {d} keys in its stages' `active` and `keeps`", .{block.max_keys}));
}

test "a quest what it keeps could not be declared for is passed over, and the story refused" {
    // its name is longer than a compiled story holds, which the compiler says
    const long: [510]u8 = @splat('q');
    try expect.failure(error.StoryHasErrors, build("facts:\n  met: bool   (game)\n== " ++ long ++ " (quest)\n= done   when { met }\n  [outcome]\n"));
    // and every fact a story may declare is declared before its own, which the checker says
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try text.writer.writeAll("facts:\n");
    for (0..facts.max_facts) |i| try text.writer.print("  f{d}: bool   (game)\n", .{i});
    try text.writer.writeAll("== q (quest)\n  [repeat]\n= done   when { f0 }\n  [outcome]\n");
    var b = try build(text.written());
    defer b.deinit();
    try std.testing.expect(b.compiled == null);
    try b.has(.err, 1 + facts.max_facts + 3, 3, "the story declares more than 65535 facts");
}

test "a quest's facts are kept in the scope its stages are" {
    var b = try build(
        \\facts:
        \\  met: bool   (game)
        \\== q (quest)
        \\  [scope player]
        \\facts (life):
        \\  asked: bool
        \\= seen   when { met and asked }
        \\  [outcome]
        \\== a
        \\[q.asked = true]
        \\-> end
    );
    defer b.deinit();
    try b.only(.err, 6, 3, "`q`'s facts are saved with its stages: declare them `facts (player):`, the scope its `scope` names");
}

test "two endings that can hold at once are refused, where it can be decided" {
    var b = try build(
        \\facts:
        \\  met:  bool   (game)
        \\  told: bool   (game)
        \\  hour: int    (game)
        \\== q (quest)
        \\= named   when { met and told }
        \\  [outcome]
        \\= gone    when { met }
        \\  [fails]
        \\= late    when { hour > 3 and not met }
        \\  [fails]
    );
    defer b.deinit();
    // `late` against `named` and `gone` cannot hold: it is never said
    try b.only(.err, 8, 3, "`named` and `gone` can hold at once, and a quest ends once: make their conditions exclusive");
}

test "endings on the values of one fact never hold at once" {
    var b = try build(
        \\facts:
        \\  fate: one of unknown, saved, dead   (game)
        \\== q (quest)
        \\= won    when { fate = saved }
        \\  [outcome]
        \\= lost   when { fate = dead }
        \\  [fails]
    );
    defer b.deinit();
    try expect.equal(@as(usize, 0), b.diags.list.items.len);
}

test "a quest that can get stuck is refused, with the way there" {
    var b = try build(
        \\facts:
        \\  dead: bool
        \\  asked: bool
        \\== q (quest)
        \\= met     when { asked }
        \\  [stage]
        \\= saved   when { met and not dead }
        \\  [outcome]
        \\== a
        \\* Ask.
        \\  [asked = true]
        \\  -> end
        \\* Kill him.
        \\  [dead = true]
        \\  -> end
    );
    defer b.deinit();
    try b.only(.err, 4, 4, "`q` can get stuck once `dead` holds: no outcome or failure can be reached from there");
    // a failure written for it, and it never is
    var fixed = try build(
        \\facts:
        \\  dead: bool
        \\  asked: bool
        \\== q (quest)
        \\= met     when { asked }
        \\  [stage]
        \\= saved   when { met and not dead }
        \\  [outcome]
        \\= lost    when { dead }
        \\  [fails]
        \\== a
        \\* Ask.
        \\  [asked = true]
        \\  -> end
        \\* Kill him.
        \\  [dead = true]
        \\  -> end
    );
    defer fixed.deinit();
    try expect.equal(@as(usize, 0), fixed.diags.list.items.len);
}

test "a fact of several values starts at its first, and leaves it as the story sets another" {
    // `calm` is held from the start, so `peace` can be reached though nothing sets it
    var unset = try build(
        \\facts:
        \\  mood: one of calm, angry
        \\  talked: bool   (game)
        \\== q (quest)
        \\= peace   when { talked and mood = calm }
        \\  [outcome]
    );
    defer unset.deinit();
    try expect.equal(@as(usize, 0), unset.diags.errors());
    var left = try build(
        \\facts:
        \\  mood: one of calm, angry
        \\  talked: bool   (game)
        \\== q (quest)
        \\= peace   when { talked and mood = calm }
        \\  [outcome]
        \\== a
        \\* Shout.
        \\  [mood = angry]
        \\  -> end
    );
    defer left.deinit();
    try left.only(.err, 4, 4, "`q` can get stuck once `mood` is no longer `calm`: no outcome or failure can be reached from there");
    var both = try build(
        \\facts:
        \\  mood: one of calm, angry
        \\  talked: bool   (game)
        \\== q (quest)
        \\= peace   when { talked and mood = calm }
        \\  [outcome]
        \\= upset   when { mood = angry }
        \\  [fails]
        \\== a
        \\* Shout.
        \\  [mood = angry]
        \\  -> end
    );
    defer both.deinit();
    try expect.equal(@as(usize, 0), both.diags.list.items.len);
}

test "a sum in a condition is an atom free to be either: nothing is decided from it, and the rest still is" {
    // two endings no value of `coins` lets hold at once, and an outcome only coins reach: neither is refused
    var b = try build(
        \\facts:
        \\  coins: int
        \\  spent: int
        \\  tip: int   (game)
        \\== q (quest)
        \\= rich    when { coins + tip >= 10 }
        \\  [outcome]
        \\= poor    when { coins + tip < 10 and spent - coins > 3 }
        \\  [fails]
        \\== a
        \\* Earn.
        \\  [coins += tip + 2]
        \\  -> end
        \\* Spend.
        \\  [spent += coins - 1]
        \\  -> end
    );
    defer b.deinit();
    try expect.equal(@as(usize, 0), b.diags.errors());
    // what does not depend on the sum is still decided: once `dead` holds, the only outcome cannot be
    var stuck = try build(
        \\facts:
        \\  coins: int
        \\  dead: bool
        \\  asked: bool
        \\== q (quest)
        \\= met     when { asked }
        \\  [stage]
        \\= paid    when { met and not dead and coins - 5 >= 0 }
        \\  [outcome]
        \\== a
        \\* Ask.
        \\  [asked = true]
        \\  [coins += 5 + 1]
        \\  -> end
        \\* Kill him.
        \\  [dead = true]
        \\  -> end
    );
    defer stuck.deinit();
    try stuck.only(.err, 5, 4, "`q` can get stuck once `dead` holds: no outcome or failure can be reached from there");
}

test "a condition nested as deep as one is written is never decided past what holds its values" {
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    const w = &text.writer;
    try w.writeAll("facts:\n  m: bool   (game)\n== q (quest)\n= done   when { ");
    // two values wait at each of the 32 parentheses an expression nests, and the innermost is the 65th
    for (0..32) |_| try w.writeAll("m or m and (");
    try w.writeAll("m");
    for (0..32) |_| try w.writeAll(")");
    try w.writeAll(" }\n  [outcome]\n");
    // the checker has nothing to say of it; a compiled story holds 64 values at once, so cairn's pass refuses it
    try expect.failure(error.PassFailed, build(text.written()));
}

test "a condition with a name is decided as the words it is made of" {
    // `parted` holds once `dead` does, so `saved`, the only ending, never can from there
    var b = try build(
        \\facts:
        \\  dead: bool
        \\  asked: bool
        \\conditions:
        \\  parted   when { dead or gone_away }
        \\  gone_away   when { dead and asked }
        \\== q (quest)
        \\= met     when { asked }
        \\  [stage]
        \\= saved   when { met and not parted }
        \\  [outcome]
        \\== a
        \\* Ask.
        \\  [asked = true]
        \\  -> end
        \\* Kill him.
        \\  [dead = true]
        \\  -> end
    );
    defer b.deinit();
    try b.only(.err, 7, 4, "`q` can get stuck once `dead` holds: no outcome or failure can be reached from there");
    // two endings one condition keeps apart
    var apart = try build(
        \\facts:
        \\  met: bool   (game)
        \\  late: bool   (game)
        \\conditions:
        \\  known   when { met }
        \\== q (quest)
        \\= named   when { known }
        \\  [outcome]
        \\= gone    when { late and not known }
        \\  [fails]
    );
    defer apart.deinit();
    try expect.equal(@as(usize, 0), apart.diags.list.items.len);
}

test "what the reader refused of a quest is said once: nothing is made of what is missing" {
    // the effect that would set `asked` is refused: neither it nor the quest is said to be stuck
    var effect = try build(
        \\facts:
        \\  asked: bool
        \\  n: int   (game)
        \\== q (quest)
        \\= met   when { asked }
        \\  [outcome]
        \\== a
        \\[asked + n = true]
        \\-> end
    );
    defer effect.deinit();
    try effect.only(.err, 8, 2, "an effect writes one fact, named before `=`: a sum is written after it, `[x = a + b]`");
    // a row under a stage
    var row = try build(
        \\facts:
        \\  asked: bool
        \\== q (quest)
        \\= over   when { asked }
        \\  [outcome]
        \\  ~ asked = true
        \\== a
        \\[asked = true]
        \\-> end
    );
    defer row.deinit();
    try row.only(.err, 6, 3, "`~` is gone: an effect is written in brackets, `[asked = true]`");
}

test "a journal line's marks are given beside its words, by their places in them" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  met: bool   (game)
        \\== q (quest)
        \\= seen   when { met }
        \\  [outcome]
        \\  The [wave 2]river[/wave] moved.
    , .{});
    defer p.deinit();
    try p.set("met", .{ .boolean = true });
    _ = try p.quests.step();
    const words: runtime.story.Strings = try .init(p.built.compiled.?.words, .{});
    const i = p.quest("q");
    const seen = p.stage("q", "seen");
    var texts: [1]runtime.story.TextId = undefined;
    const said = try p.quests.say(&words, i, seen, p.quests.lines(i.quest, seen, &texts)[0], .{});
    try std.testing.expectEqualStrings("The river moved.", said.words);
    try expect.equal(@as(usize, 1), said.marks.len);
    try std.testing.expectEqualStrings("wave", said.marks[0].key);
    try expect.equal(@as(usize, 4), said.marks[0].start);
    try expect.equal(@as(usize, 9), said.marks[0].end);
}

test "a stage nothing can reach is said, and a quest that never ends" {
    var b = try build(
        \\facts:
        \\  lit: bool
        \\== q (quest)
        \\= dark    when { not lit }
        \\  [stage]
        \\= bright  when { lit }
        \\  [stage]
        \\== a
        \\[lit = false]
        \\-> end
    );
    defer b.deinit();
    try b.has(.warning, 3, 4, "`q` has no outcome and no failure, so it never ends");
    try b.has(.warning, 6, 3, "`bright` can never be reached: nothing the story does makes its condition hold");
    try expect.equal(@as(usize, 0), b.diags.errors());
}

test "live stages that read each other round are refused" {
    var b = try build(
        \\facts:
        \\  lamp: bool   (game)
        \\== q (quest)
        \\= lit      when { lamp and not shadow }
        \\  [stage] [live]
        \\= shadow   when { lit }
        \\  [stage] [live]
        \\= done     when { lamp }
        \\  [outcome]
    );
    defer b.deinit();
    try b.has(.err, 4, 3, "`lit` is live and its condition comes back to it through other stages': they could keep changing each other for ever");
}

test "a shared stage is inherited by every quest with its roles, of their kinds" {
    var b = try build(
        \\facts:
        \\  dead(person): bool   (game)
        \\  met: bool   (game)
        \\== everyone (quest rules)
        \\facts:
        \\  giver: ref of person   (role)
        \\= abandoned   when { dead(giver) }
        \\  [fails]
        \\== pelts (quest)
        \\facts:
        \\  giver: ref of place   (role)
        \\= done   when { met }
        \\  [outcome]
    );
    defer b.deinit();
    try b.only(.err, 9, 4, "`pelts` inherits `abandoned` from `everyone`, whose `giver` is not the same kind of thing as its own");
}

test "a shared stage's long condition loads however many quests inherit it" {
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    const w = &text.writer;
    try w.writeAll("facts:\n");
    for (0..33) |i| try w.print("  m{d}: bool   (game)\n", .{i});
    // 65 terms, and eight quests that name them
    try w.writeAll("== always (quest rules)\n= all   when { m0");
    for (1..33) |i| try w.print(" and m{d}", .{i});
    try w.writeAll(" }\n  [stage]\n");
    for (0..8) |i| try w.print("== q{d} (quest)\n  [follows always]\n= done   when {{ m0 }}\n  [outcome]\n", .{i});
    var p: Played = undefined;
    try p.init(text.written(), .{});
    defer p.deinit();
    try expect.equal(@as(usize, 2), p.quests.quests()[7].stages.len);
    try p.set("m0", .{ .boolean = true });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(p.quest("q7")));
}

test "a watched condition asks only queries that say what they read" {
    var b = try build(
        \\extern:
        \\  gold() -> int
        \\== q (quest)
        \\= rich   when { gold() > 100 }
        \\  [outcome]
    );
    defer b.deinit();
    try b.only(.err, 4, 17, "`gold` is asked by a watched condition, which wakes only when what it reads changes: declare what it reads, `(reads …)`");
}

// ---------------------------------------------------------------- running

/// A story compiled and its quests run over a store of its own, its things resolved.
const Played = struct {
    built: Built,
    story: runtime.story.Story,
    arena: std.heap.ArenaAllocator,
    memory: facts.Memory,
    host: runtime.run.Host,
    owners: [facts.max_scopes]u64 = @splat(0),
    quests: cairn.Quests,

    /// Of a story that declares no externs.
    fn init(p: *Played, text: []const u8, options: cairn.Options) !void {
        return p.initWith(text, options, {}, .{});
    }

    /// With each extern bound to its function in `impls`, which takes `user`.
    fn initWith(p: *Played, text: []const u8, options: cairn.Options, user: anytype, comptime impls: anytype) !void {
        p.built = try build(text);
        errdefer p.built.deinit();
        const compiled = p.built.compiled orelse {
            p.built.print();
            return error.TestStoryRefused;
        };
        p.story = try .init(compiled.graph, .{});
        p.arena = .init(gpa);
        errdefer p.arena.deinit();
        p.memory = try .init(gpa, try p.story.schema(p.arena.allocator()));
        errdefer p.memory.deinit();
        p.host = try .bind(gpa, &p.story, user, impls, null);
        errdefer p.host.deinit();
        const Things = struct {
            fn resolve(_: ?*anyopaque, _: []const u8, id: []const u8) ?u64 {
                return id.len;
            }
        };
        try p.host.resolveStory(gpa, &p.story, .{ .user = null, .resolve = Things.resolve }, null);
        p.quests = try .init(gpa, &p.story, p.memory.store(), &p.host, &p.owners, options);
    }

    fn deinit(p: *Played) void {
        p.quests.deinit();
        p.host.deinit();
        p.memory.deinit();
        p.arena.deinit();
        p.built.deinit();
    }

    fn fact(p: *const Played, name: []const u8) facts.FactId {
        return p.story.factNamed(name).?;
    }

    fn set(p: *Played, name: []const u8, v: facts.Value) !void {
        try p.memory.set(p.fact(name), v);
    }

    fn quest(p: *const Played, name: []const u8) cairn.Instance {
        return .{ .quest = p.quests.questNamed(name).? };
    }

    fn stage(p: *const Played, q: []const u8, name: []const u8) cairn.StageId {
        return p.quests.stageNamed(p.quest(q).quest, name).?;
    }
};

test "a live stage follows its condition, and the current stage falls back when it no longer holds" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  lamp: bool   (game)
        \\  out:  bool   (game)
        \\== cellar (quest)
        \\= entered   when { lamp or out }
        \\  [stage]
        \\= carrying  when { lamp }
        \\  [objective] [live] [after entered] [active pin]
        \\= left      when { out }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const i = p.quest("cellar");
    try p.set("lamp", .{ .boolean = true });
    _ = try p.quests.step();
    try expect.equal(p.stage("cellar", "carrying"), p.quests.current(i).?);
    try expect.equal(@as(usize, 1), p.quests.activeSet().len);
    try p.set("lamp", .{ .boolean = false });
    const s = try p.quests.step();
    try std.testing.expect(s.events[0].what == .left);
    try expect.equal(p.stage("cellar", "entered"), p.quests.current(i).?);
    try expect.equal(@as(usize, 0), p.quests.activeSet().len);
    try p.set("lamp", .{ .boolean = true });
    _ = try p.quests.step();
    try std.testing.expect(p.quests.reached(i, p.stage("cellar", "carrying")));
}

test "a builtin read in an int's amount is kept as one read in a condition" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  day: int   (clock)
        \\  asked: bool   (game)
        \\  n: int
        \\== q (quest)
        \\= met     when { asked }
        \\  [stage]
        \\= later   when { met and day >= 3 }
        \\  [stage]
        \\  [n += since(met, day) + 1]
        \\= done    when { n > 3 }
        \\  [outcome]
    , .{});
    defer p.deinit();
    try p.set("asked", .{ .boolean = true });
    _ = try p.quests.step();
    try p.set("day", .{ .int = 3 });
    const s = try p.quests.step();
    try expect.equal(@as(usize, 1), s.events.len);
    const effects = s.events[0].what.reached.effects;
    try expect.equal(@as(i64, 4), effects[0].change.by);
}

test "a condition joins as many of `since` as it is written with" {
    const many = 24;
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    const w = &text.writer;
    try w.writeAll("facts:\n  go: bool   (game)\n");
    for (0..many) |k| try w.print("  k{d}: int   (game)\n", .{k});
    try w.writeAll("== q (quest)\n= accepted   when { go }\n  [stage]\n= done   when { accepted");
    for (0..many) |k| try w.print(" and since(accepted, k{d}) >= 1", .{k});
    try w.writeAll(" }\n  [outcome]\n");
    var p: Played = undefined;
    try p.init(text.written(), .{});
    defer p.deinit();
    const i = p.quest("q");
    try p.set("go", .{ .boolean = true });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.active, p.quests.status(i));
    var name: [8]u8 = undefined;
    for (0..many) |k| try p.set(try std.mem.print(&name, "k{d}", .{k}), .{ .int = 1 });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(i));
}

test "a quest given its roles and then started with others watches every stage for those it was started with" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  dead(person): bool   (game)
        \\== q (quest)
        \\facts:
        \\  who: ref of person   (role)
        \\= seen   when { dead(who) }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const i = p.quest("q");
    try p.quests.bind(i.quest, &.{.{ .ref = 41 }});
    _ = try p.quests.start(i.quest, &.{.{ .ref = 42 }});
    _ = try p.quests.step();
    try p.memory.setKey(p.fact("dead"), 41, .{ .boolean = true });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.active, p.quests.status(i));
    try p.memory.setKey(p.fact("dead"), 42, .{ .boolean = true });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(i));
}

test "roles their facts cannot hold are refused, and the quest keeps those it had" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  day: int   (clock)
        \\== q (quest)
        \\facts:
        \\  due: int   (role)
        \\  level: int from 5 to 10   (role)
        \\= seen   when { day >= due }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const i = p.quest("q");
    try p.quests.bind(i.quest, &.{ .{ .int = 3 }, .{ .int = 6 } });
    try expect.failure(error.OutOfBounds, p.quests.start(i.quest, &.{ .{ .int = 9 }, .{ .int = 11 } }));
    try expect.failure(error.OutOfBounds, p.quests.bind(i.quest, &.{ .{ .int = 9 }, .{ .int = 4 } }));
    try expect.equal(@as(i64, 3), p.quests.role(i, 0).int);
    try p.set("day", .{ .int = 3 });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(i));
}

test "a role's words are the quest's own, whatever becomes of those it was given" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  said: text   (game)
        \\== q (quest)
        \\facts:
        \\  word: text   (role)
        \\= seen   when { said = word }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const i = p.quest("q");
    try expect.failure(error.NotUtf8, p.quests.start(i.quest, &.{.{ .text = "Ir\xeds" }}));
    try expect.equal(cairn.Status.idle, p.quests.status(i));
    var word = "Iris".*;
    _ = try p.quests.start(i.quest, &.{.{ .text = &word }});
    @memset(&word, 'x');
    try p.set("said", .{ .text = "Iris" });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(i));
}

test "a repeat quest's count that no play comes to is refused by name" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  day: int   (clock)
        \\== bounty (quest)
        \\  [repeat]
        \\= over   when { day > 3 }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const quest = p.quest("bounty").quest;
    try p.set("bounty.@count", .{ .int = -5 });
    try expect.failure(error.WrongCount, p.quests.start(quest, &.{}));
    try p.set("bounty.@count", .{ .int = facts.max_keys });
    try expect.failure(error.TooManyKeys, p.quests.start(quest, &.{}));
    try expect.equal(@as(i64, facts.max_keys), p.memory.get(p.fact("bounty.@count")).int);
    try p.set("bounty.@count", .{ .int = std.math.maxInt(i64) });
    try expect.failure(error.WrongCount, p.quests.start(quest, &.{}));
    try expect.failure(error.WrongCount, p.quests.restored());
}

test "two endings reached in one step, where the checker could not tell, are a named error" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  hour: int   (game)
        \\== night (quest)
        \\= dawn    when { hour > 5 }
        \\  [outcome]
        \\= lost    when { hour > 4 }
        \\  [fails]
    , .{});
    defer p.deinit();
    try p.set("hour", .{ .int = 9 });
    try expect.failure(error.TwoEndings, p.quests.step());
}

test "a step reaches stages to a fixed point, bounded by a named error" {
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try text.writer.writeAll("facts:\n  go: bool   (game)\n== long (quest)\n= s0   when { go }\n  [stage]\n");
    for (1..cairn.max_rounds + 1) |k| try text.writer.print("= s{d}   when {{ s{d} }}\n  [stage]\n", .{ k, k - 1 });
    try text.writer.print("= done   when {{ s{d} }}\n  [outcome]\n", .{cairn.max_rounds});
    var p: Played = undefined;
    try p.init(text.written(), .{});
    defer p.deinit();
    try p.set("go", .{ .boolean = true });
    try expect.failure(error.NoFixedPoint, p.quests.step());
    // the rounds go on at the next step, which says what both reached
    const s = try p.quests.step();
    var said: usize = 0;
    for (s.events) |e| said += @intFromBool(e.what == .reached);
    try expect.equal(@as(usize, cairn.max_rounds + 2), said);
    try expect.equal(cairn.Status.done, p.quests.status(p.quest("long")));
}

test "a quest that cannot move is tried again, and the others move" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  hour: int   (game)
        \\== night (quest)
        \\= dawn    when { hour > 5 }
        \\  [outcome]
        \\= lost    when { hour > 4 }
        \\  [fails]
        \\== town (quest)
        \\= awake   when { hour > 5 }
        \\  [outcome]
    , .{});
    defer p.deinit();
    try p.set("hour", .{ .int = 9 });
    try expect.failure(error.TwoEndings, p.quests.step());
    try expect.equal(cairn.Status.idle, p.quests.status(p.quest("night")));
    try expect.equal(cairn.Status.done, p.quests.status(p.quest("town")));
    const s = try p.quests.step();
    try expect.equal(@as(usize, 3), s.events.len);
    for (s.events) |e| try expect.equal(p.quest("town"), e.instance);
    // nothing is left to say of the others: the error is met again
    try expect.failure(error.TwoEndings, p.quests.step());
    try p.set("hour", .{ .int = 5 });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.failed, p.quests.status(p.quest("night")));
}

test "a stage whose effect cannot be worked out is not reached, and is once it can" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  go:   bool   (game)
        \\  heap: int    (game)
        \\  paid: int
        \\== q (quest)
        \\= done   when { go }
        \\  [outcome]
        \\  [paid = heap + 1]
    , .{});
    defer p.deinit();
    const i = p.quest("q");
    try p.set("go", .{ .boolean = true });
    try p.set("heap", .{ .int = std.math.maxInt(i64) });
    try expect.failure(error.Overflow, p.quests.step());
    try expect.equal(cairn.Status.idle, p.quests.status(i));
    try std.testing.expect(!p.quests.reached(i, p.stage("q", "done")));
    try p.set("heap", .{ .int = 4 });
    const s = try p.quests.step();
    try expect.equal(@as(usize, 3), s.events.len);
    try expect.equal(@as(i64, 5), s.events[1].what.reached.effects[0].set.value.int);
}

test "a stage a moment brought on is reached once its effect can be worked out, though the moment is over" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  rang: bool   (moment)
        \\  heap: int    (game)
        \\  paid: int
        \\== q (quest)
        \\= done   when { happened(rang) }
        \\  [outcome]
        \\  [paid = heap + 1]
    , .{});
    defer p.deinit();
    const i = p.quest("q");
    try p.set("heap", .{ .int = std.math.maxInt(i64) });
    try p.set("rang", .{ .boolean = true });
    try expect.failure(error.Overflow, p.quests.step());
    try std.testing.expect(!p.memory.get(p.fact("rang")).boolean);
    try expect.equal(cairn.Status.idle, p.quests.status(i));
    try p.set("heap", .{ .int = 4 });
    const s = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(i));
    try expect.equal(@as(i64, 5), s.events[1].what.reached.effects[0].set.value.int);
}

test "a stage a moment brought on is reached once two endings beside it come apart" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  rang:  int   (moment)
        \\  x:     int   (game)
        \\  heard: int
        \\== q (quest)
        \\= rung   when { happened(rang) }
        \\  [stage]
        \\  [heard = rang]
        \\= won    when { x > 5 }
        \\  [outcome]
        \\= lost   when { x > 4 }
        \\  [fails]
    , .{});
    defer p.deinit();
    const q = p.quest("q");
    try p.set("rang", .{ .int = 3 });
    try p.set("x", .{ .int = 9 });
    try expect.failure(error.TwoEndings, p.quests.step());
    try p.set("x", .{ .int = 5 });
    const s = try p.quests.step();
    try expect.equal(cairn.Status.failed, p.quests.status(q));
    try std.testing.expect(p.quests.reached(q, p.stage("q", "rung")));
    const rung = s.events[1].what.reached;
    try expect.equal(p.stage("q", "rung"), rung.stage);
    try expect.equal(@as(i64, 3), rung.effects[0].set.value.int);
}

test "an ending a moment brought beside another is over with the moment" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  rang:  bool   (moment)
        \\  x:     int   (game)
        \\== q (quest)
        \\= rung   when { rang }
        \\  [outcome]
        \\= lost   when { x > 4 }
        \\  [fails]
    , .{});
    defer p.deinit();
    try p.set("rang", .{ .boolean = true });
    try p.set("x", .{ .int = 9 });
    try expect.failure(error.TwoEndings, p.quests.step());
    _ = try p.quests.step();
    try expect.equal(cairn.Status.failed, p.quests.status(p.quest("q")));
}

test "what a stage does reads the moment that brought it on, at once or when it can move" {
    for ([_]bool{ false, true }) |late| {
        var p: Played = undefined;
        try p.init(
            \\facts:
            \\  noise: int    (moment)
            \\  word:  text   (moment)
            \\  heap:  int    (game)
            \\  heard: int
            \\  last:  text
            \\  paid:  int
            \\== q (quest)
            \\= done   when { noise > 5 }
            \\  [outcome]
            \\  [heard = noise] [last = word] [paid = heap + 1]
        , .{});
        defer p.deinit();
        if (late) try p.set("heap", .{ .int = std.math.maxInt(i64) });
        try p.set("noise", .{ .int = 7 });
        try p.set("word", .{ .text = "bang" });
        if (late) {
            // it fails twice, and what it heard is kept through both
            for (0..2) |_| try expect.failure(error.Overflow, p.quests.step());
            try expect.equal(@as(i64, 0), p.memory.get(p.fact("noise")).int);
            try p.set("heap", .{ .int = 4 });
        }
        const effects = (try p.quests.step()).events[1].what.reached.effects;
        try expect.equal(@as(i64, 7), effects[0].set.value.int);
        try std.testing.expectEqualStrings("bang", effects[1].set.value.text);
        // the moment is over in the facts, which the quest never writes it back to
        try expect.equal(@as(i64, 0), p.memory.get(p.fact("noise")).int);
        try std.testing.expectEqualStrings("", p.memory.get(p.fact("word")).text);
    }
}

test "a moment kept for a quest that could not move is no other's, and goes with what it was kept for" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  rang:  int    (moment)
        \\  go:    bool   (game)
        \\  heap:  int    (game)
        \\  heard: int
        \\  paid:  int
        \\== stuck (quest)
        \\= done   when { go }
        \\  [outcome]
        \\  [heard = rang] [paid = heap + 1]
        \\== door (quest)
        \\= first    when { happened(rang) }
        \\  [stage]
        \\= second   when { first and happened(rang) }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const door = p.quest("door");
    try p.set("heap", .{ .int = std.math.maxInt(i64) });
    try p.set("go", .{ .boolean = true });
    try p.set("rang", .{ .int = 3 });
    try expect.failure(error.Overflow, p.quests.step());
    _ = try p.quests.step();
    // one ring brings on one stage, whatever the other quest waits for
    try std.testing.expect(p.quests.reached(door, p.stage("door", "first")));
    try expect.equal(cairn.Status.active, p.quests.status(door));
    try p.set("go", .{ .boolean = false });
    try p.set("heap", .{ .int = 4 });
    _ = try p.quests.step();
    try p.set("go", .{ .boolean = true });
    const s = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(p.quest("stuck")));
    try expect.equal(@as(i64, 0), s.events[1].what.reached.effects[0].set.value.int);
}

test "the story's rules and its quests each see a moment once, whichever steps first" {
    for ([_]bool{ true, false }) |rules_first| {
        var p: Played = undefined;
        try p.init(
            \\facts:
            \\  rang:  int    (moment)
            \\  go:    bool   (game)
            \\  heard: int
            \\  late:  int
            \\== bells (rules)
            \\= answer   when { happened(rang) }
            \\  [heard += 1]
            \\== door (quest)
            \\= opened    when { happened(rang) }
            \\  [stage]
            \\  [heard = rang]
            \\= entered   when { opened and happened(rang) }
            \\  [outcome]
            \\== watchman (quest)
            \\= woken     when { go }
            \\  [outcome]
            \\  [late = rang]
        , .{});
        defer p.deinit();
        var rules: runtime.react.Rules = try .init(gpa, &p.story, p.memory.store(), &p.host, &p.owners, .{});
        defer rules.deinit();
        const door = p.quest("door");
        try expect.equal(@as(usize, 0), (try rules.step()).len);
        _ = try p.quests.step();
        try p.set("rang", .{ .int = 3 });
        if (rules_first) {
            // they step twice before the quests do once, and fire once
            try expect.equal(@as(usize, 1), (try rules.step()).len);
            try expect.equal(@as(usize, 0), (try rules.step()).len);
        }
        const s = try p.quests.step();
        try expect.equal(@as(i64, 3), s.events[1].what.reached.effects[0].set.value.int);
        // one ring brings on one stage, held on in the facts for the rules or not
        try std.testing.expect(p.quests.reached(door, p.stage("door", "opened")));
        try expect.equal(cairn.Status.active, p.quests.status(door));
        try expect.equal(@as(i64, if (rules_first) 0 else 3), p.memory.get(p.fact("rang")).int);
        // and what a stage does once the quests have seen it reads it as over
        try p.set("go", .{ .boolean = true });
        const woken = try p.quests.step();
        try expect.equal(@as(i64, 0), woken.events[1].what.reached.effects[0].set.value.int);
        try expect.equal(cairn.Status.active, p.quests.status(door));
        if (!rules_first) try expect.equal(@as(usize, 1), (try rules.step()).len);
        try expect.equal(@as(i64, 0), p.memory.get(p.fact("rang")).int);
        // over for both: the next ring is seen by both
        try expect.equal(@as(usize, 0), (try rules.step()).len);
        _ = try p.quests.step();
        try p.set("rang", .{ .int = 1 });
        if (rules_first) try expect.equal(@as(usize, 1), (try rules.step()).len);
        _ = try p.quests.step();
        if (!rules_first) try expect.equal(@as(usize, 1), (try rules.step()).len);
        try expect.equal(cairn.Status.done, p.quests.status(door));
        try expect.equal(@as(i64, 0), p.memory.get(p.fact("rang")).int);
    }
}

test "quests built again while a moment is on see it anew, and the rules see it once" {
    var p: Played = undefined;
    try p.init(
        \\facts (world):
        \\  rang: bool   (moment)
        \\facts (life):
        \\  answered: bool
        \\== bells (rules)
        \\= answer   when { happened(rang) }
        \\  [answered = true]
        \\== door (quest)
        \\  [scope life]
        \\= opened   when { happened(rang) }
        \\  [outcome]
    , .{});
    defer p.deinit();
    var rules: runtime.react.Rules = try .init(gpa, &p.story, p.memory.store(), &p.host, &p.owners, .{});
    defer rules.deinit();
    const door = p.quest("door");
    try p.set("rang", .{ .boolean = true });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(door));
    // the life gone back to its start, in a world where the bell rings on for the rules
    p.memory.reset(p.memory.schema.scopeNamed("life").?);
    try p.quests.restored();
    try expect.equal(cairn.Status.idle, p.quests.status(door));
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(door));
    try std.testing.expect(p.memory.get(p.fact("rang")).boolean);
    try expect.equal(@as(usize, 1), (try rules.step()).len);
    try std.testing.expect(!p.memory.get(p.fact("rang")).boolean);
}

test "the effects of a step are each worked out over what those before them leave" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  go:   bool   (game)
        \\  heap: int    (game)
        \\  a: int
        \\  b: int
        \\  c: int
        \\  d: int
        \\== one (quest)
        \\= out   when { go }
        \\  [outcome]
        \\  [a = 1] [b = a + 1]
        \\== broken (quest)
        \\= out   when { go }
        \\  [outcome]
        \\  [b = 50] [a = heap + 1]
        \\== two (quest)
        \\= met   when { go }
        \\  [stage]
        \\  [c = b + 1]
        \\= out   when { met }
        \\  [outcome]
        \\  [d = c + 1]
    , .{});
    defer p.deinit();
    try p.set("heap", .{ .int = std.math.maxInt(i64) });
    try p.set("go", .{ .boolean = true });
    // what the quest that could not move would have done is not among them
    try expect.failure(error.Overflow, p.quests.step());
    try p.set("heap", .{ .int = 4 });
    const s = try p.quests.step();
    for (s.events) |e| if (e.what == .reached) {
        for (e.what.reached.effects) |f| _ = try facts.apply(p.memory.store(), f);
    };
    try expect.equal(@as(i64, 1 + 1 + 1), p.memory.get(p.fact("c")).int);
    try expect.equal(@as(i64, 4), p.memory.get(p.fact("d")).int);
    // and it goes on after them, at the next step
    try expect.equal(@as(i64, 50), p.memory.get(p.fact("b")).int);
    try expect.equal(@as(i64, 5), p.memory.get(p.fact("a")).int);
}

test "a quest only the host starts is not given its roles before it does" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  dead(person): bool   (game)
        \\== errand (quest)
        \\  [start host]
        \\facts:
        \\  who: ref of person   (role)
        \\= over   when { dead(who) }
        \\  [outcome]
        \\== bounty (quest)
        \\  [repeat]
        \\facts:
        \\  who: ref of person   (role)
        \\= over   when { dead(who) }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const i = p.quest("errand");
    try expect.failure(error.HostStarts, p.quests.bind(i.quest, &.{.{ .ref = 41 }}));
    try expect.failure(error.HostStarts, p.quests.bind(p.quest("bounty").quest, &.{.{ .ref = 41 }}));
    try p.memory.setKey(p.fact("dead"), 41, .{ .boolean = true });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.idle, p.quests.status(i));
    _ = try p.quests.start(i.quest, &.{.{ .ref = 41 }});
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(i));
}

test "a query that could not answer is asked again, with every condition of its step" {
    const Gate = struct {
        shut: bool,

        fn open(g: *@This(), _: runtime.run.Context) runtime.run.QueryError!bool {
            return if (g.shut) error.QueryFailed else true;
        }
    };
    var gate: Gate = .{ .shut = true };
    var p: Played = undefined;
    try p.initWith(
        \\facts:
        \\  go: bool   (game)
        \\extern:
        \\  open() -> bool   (reads gate)
        \\== early (quest)
        \\= out   when { go }
        \\  [outcome]
        \\== late (quest)
        \\= through   when { go and open() }
        \\  [outcome]
    , .{}, &gate, .{ .open = Gate.open });
    defer p.deinit();
    try p.set("go", .{ .boolean = true });
    try expect.failure(error.QueryFailed, p.quests.step());
    gate.shut = false;
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(p.quest("early")));
    try expect.equal(cairn.Status.done, p.quests.status(p.quest("late")));
}

test "a budget changes when stages are reached, never what" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  go: bool   (game)
        \\== q (quest)
        \\= a   when { go }
        \\  [stage]
        \\= b   when { go }
        \\  [stage]
        \\= c   when { a and b }
        \\  [outcome]
    , .{ .budget = 1 });
    defer p.deinit();
    const i = p.quest("q");
    try p.set("go", .{ .boolean = true });
    var steps: usize = 0;
    while (p.quests.status(i) != .done) : (steps += 1) _ = try p.quests.step();
    try std.testing.expect(steps > 1);
    try std.testing.expect(p.quests.reached(i, p.stage("q", "a")) and p.quests.reached(i, p.stage("q", "b")));
}

test "a budget of exactly what changes at every step reaches stages when an unbounded step does" {
    for ([_]?u32{ null, 2, 1 }) |budget| {
        var p: Played = undefined;
        try p.init(
            \\facts:
            \\  hour: int   (game)
            \\== q (quest)
            \\= a   when { hour > 2 }
            \\  [stage]
            \\= b   when { hour > 3 }
            \\  [outcome]
        , .{ .budget = budget });
        defer p.deinit();
        const i = p.quest("q");
        // both conditions read the hour, which moves before every step
        for (1..9) |hour| {
            try p.set("hour", .{ .int = @intCast(hour) }); // safe: a few
            _ = try p.quests.step();
            // one less, and one of the two is always left
            const status: cairn.Status = if (budget == 1 or hour < 3) .idle else if (hour == 3) .active else .done;
            try expect.equal(status, p.quests.status(i));
        }
    }
}

test "stages whose conditions come to hold together are reached together, whatever the budget" {
    for ([_]?u32{ null, 1, 2 }) |budget| {
        var p: Played = undefined;
        try p.init(
            \\facts:
            \\  go:   bool   (game)
            \\  stop: bool   (game)
            \\== q (quest)
            \\= a   when { go }
            \\  [stage]
            \\= b   when { go }
            \\  [stage]
            \\= early   when { before(a, b) }
            \\  [outcome]
            \\= over    when { stop and not before(a, b) }
            \\  [fails]
        , .{ .budget = budget });
        defer p.deinit();
        const i = p.quest("q");
        try p.set("go", .{ .boolean = true });
        for (0..16) |_| _ = try p.quests.step();
        // reached in the same round, neither came first
        try std.testing.expect(p.quests.reached(i, p.stage("q", "a")) and p.quests.reached(i, p.stage("q", "b")));
        try expect.equal(cairn.Status.active, p.quests.status(i));
    }
}

test "a shared stage reads every role it names as the quest's, in its effects as in its condition" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  dead(person): bool   (game)
        \\  met: bool   (game)
        \\  closed(room): bool
        \\== everyone (quest rules)
        \\facts:
        \\  giver: ref of person   (role)
        \\  shop: ref of room   (role)
        \\= abandoned   when { dead(giver) }
        \\  [fails]
        \\  [closed(shop) = true]
        \\== errand (quest)
        \\  [start host]
        \\facts:
        \\  shop: ref of room   (role)
        \\  giver: ref of person   (role)
        \\= done   when { met }
        \\  [outcome]
        \\== favour (quest)
        \\  [start host] [follows everyone]
        \\facts:
        \\  giver: ref of person   (role)
        \\= done   when { met }
        \\  [outcome]
    , .{});
    defer p.deinit();
    // a quest without the shop the stage closes does not have the stage, though it follows the rules
    try expect.equal(@as(?cairn.StageId, null), p.quests.stageNamed(p.quest("favour").quest, "abandoned"));
    const i = try p.quests.start(p.quest("errand").quest, &.{ .{ .ref = 7 }, .{ .ref = 41 } });
    try p.memory.setKey(p.fact("dead"), 41, .{ .boolean = true });
    const s = try p.quests.step();
    try expect.equal(cairn.Status.failed, p.quests.status(i));
    try std.testing.expect(s.events[1].what == .reached);
    try expect.equal(@as(?facts.Key, 7), s.events[1].what.reached.effects[0].set.key);
}

test "a stage keeps its keys from it until the quest ends" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  met: bool   (game)
        \\  told: bool  (game)
        \\  done: bool  (game)
        \\== q (quest)
        \\= a   when { met }
        \\  [stage] [keeps pin]
        \\= b   when { told }
        \\  [stage] [active spawn] [after a]
        \\= c   when { done }
        \\  [outcome]
    , .{});
    defer p.deinit();
    try p.set("met", .{ .boolean = true });
    _ = try p.quests.step();
    try p.set("told", .{ .boolean = true });
    _ = try p.quests.step();
    try expect.equal(@as(usize, 2), p.quests.activeSet().len);
    try p.set("done", .{ .boolean = true });
    const s = try p.quests.step();
    var gone: usize = 0;
    for (s.events) |e| gone += @intFromBool(e.what == .deactivated);
    try expect.equal(@as(usize, 2), gone);
    try expect.equal(@as(usize, 0), p.quests.activeSet().len);
}

const before_patch =
    \\facts (life):
    \\  met: bool   (game)
    \\  seen_it: bool   (game)
    \\== q (quest)
    \\  [scope life]
    \\= noticed  when { met }
    \\  [stage]
    \\= found    when { met and seen_it }
    \\  [stage] [after noticed]
    \\= done     when { found }
    \\  [outcome] [after found]
;

const after_patch =
    \\facts (life):
    \\  met: bool   (game)
    \\  seen_it: bool   (game)
    \\== q (quest)
    \\  [scope life]
    \\= noticed   when { met }
    \\  [stage]
    \\= found     when { met }
    \\  [stage] [after noticed]
    \\= recalled  when { met }
    \\  [stage] [after noticed]
    \\= done      when { found and recalled }
    \\  [outcome] [after found]
;

test "a save survives a patch: a stage whose condition now holds is reached at the first step" {
    var old: Played = undefined;
    try old.init(before_patch, .{});
    defer old.deinit();
    try old.set("met", .{ .boolean = true });
    _ = try old.quests.step();
    try expect.equal(cairn.Status.active, old.quests.status(old.quest("q")));
    var saved: std.Io.Writer.Allocating = .init(gpa);
    defer saved.deinit();
    const life = old.memory.schema.scopeNamed("life").?;
    try facts.snapshot.write(&old.memory, &saved.writer, life, old.story.hash());
    // the patch fixes `found` and adds `recalled`; the save is restored under it with no migration
    var new: Played = undefined;
    try new.init(after_patch, .{});
    defer new.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    _ = try facts.snapshot.read(&new.memory, arena.allocator(), new.memory.schema.scopeNamed("life").?, new.story.hash(), saved.written());
    try new.quests.restored();
    try expect.equal(cairn.Status.active, new.quests.status(new.quest("q")));
    _ = try new.quests.step();
    try expect.equal(cairn.Status.done, new.quests.status(new.quest("q")));
}

test "a `since` and a `before` a patch adds count from the save it finds, not from the start of the game" {
    const accepted =
        \\facts (life):
        \\  met: bool   (game)
        \\  day: int   (clock)
        \\== q (quest)
        \\  [scope life]
        \\= accepted  when { met }
        \\  [stage]
        \\= done      when { day > 100 }
        \\  [outcome]
        \\
    ;
    const added =
        \\= late      when { since(accepted, day) > 3 }
        \\  [fails]
        \\= asked     when { day > 90 }
        \\  [stage]
        \\= first     when { before(accepted, asked) }
        \\  [stage]
        \\= last      when { before(asked, accepted) }
        \\  [stage]
        \\
    ;
    var old: Played = undefined;
    try old.init(accepted, .{});
    defer old.deinit();
    try old.set("met", .{ .boolean = true });
    try old.set("day", .{ .int = 38 });
    _ = try old.quests.step();
    try old.set("day", .{ .int = 40 });
    _ = try old.quests.step();
    var saved: std.Io.Writer.Allocating = .init(gpa);
    defer saved.deinit();
    try facts.snapshot.write(&old.memory, &saved.writer, old.memory.schema.scopeNamed("life").?, old.story.hash());
    var new: Played = undefined;
    try new.init(accepted ++ added, .{});
    defer new.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    _ = try facts.snapshot.read(&new.memory, arena.allocator(), new.memory.schema.scopeNamed("life").?, new.story.hash(), saved.written());
    try new.quests.restored();
    const q = new.quest("q");
    _ = try new.quests.step();
    try expect.equal(cairn.Status.active, new.quests.status(q));
    // accepted, and `asked` never: the one came before the other
    try std.testing.expect(new.quests.reached(q, new.stage("q", "first")));
    try std.testing.expect(!new.quests.reached(q, new.stage("q", "last")));
    // three days from the save are not more than three, whether it is saved and restored again meanwhile
    try new.set("day", .{ .int = 43 });
    try new.quests.restored();
    _ = try new.quests.step();
    try expect.equal(cairn.Status.active, new.quests.status(q));
    try new.set("day", .{ .int = 44 });
    _ = try new.quests.step();
    try expect.equal(cairn.Status.failed, new.quests.status(q));
}

test "the journal of a quest that ended reads what a patch adds, counted from the save" {
    const before =
        \\facts (life):
        \\  met: bool   (game)
        \\  day: int   (clock)
        \\== q (quest)
        \\  [scope life]
        \\= accepted  when { met }
        \\  [stage]
        \\= done      when { day > 5 }
        \\  [outcome]
        \\== errand (quest)
        \\  [repeat] [scope life]
        \\= accepted  when { met }
        \\  [stage]
        \\= done      when { day > 5 }
        \\  [outcome]
        \\
    ;
    const after =
        \\facts (life):
        \\  met: bool   (game)
        \\  day: int   (clock)
        \\== q (quest)
        \\  [scope life]
        \\= accepted  when { met }
        \\  [stage]
        \\  It was {since(accepted, day)} days ago.
        \\= done      when { day > 5 }
        \\  [outcome]
        \\== errand (quest)
        \\  [repeat] [scope life]
        \\= accepted  when { met }
        \\  [stage]
        \\  It was {since(accepted, day)} days ago.
        \\= done      when { day > 5 }
        \\  [outcome]
        \\
    ;
    var old: Played = undefined;
    try old.init(before, .{});
    defer old.deinit();
    const errand = try old.quests.start(old.quest("errand").quest, &.{});
    try old.set("met", .{ .boolean = true });
    _ = try old.quests.step();
    try old.set("day", .{ .int = 9 });
    _ = try old.quests.step();
    try expect.equal(cairn.Status.done, old.quests.status(old.quest("q")));
    try expect.equal(cairn.Status.done, old.quests.status(errand));
    var saved: std.Io.Writer.Allocating = .init(gpa);
    defer saved.deinit();
    try facts.snapshot.write(&old.memory, &saved.writer, old.memory.schema.scopeNamed("life").?, old.story.hash());
    var new: Played = undefined;
    try new.init(after, .{});
    defer new.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    _ = try facts.snapshot.read(&new.memory, arena.allocator(), new.memory.schema.scopeNamed("life").?, new.story.hash(), saved.written());
    try new.quests.restored();
    try new.set("day", .{ .int = 12 });
    const words: runtime.story.Strings = try .init(new.built.compiled.?.words, .{});
    for ([_]struct { []const u8, u64 }{ .{ "q", facts.Value.no_ref }, .{ "errand", errand.key } }) |of| {
        const i: cairn.Instance = .{ .quest = new.quest(of[0]).quest, .key = of[1] };
        const accepted = new.stage(of[0], "accepted");
        var texts: [1]runtime.story.TextId = undefined;
        const said = (try new.quests.say(&words, i, accepted, new.quests.lines(i.quest, accepted, &texts)[0], .{})).words;
        try std.testing.expectEqualStrings("It was 3 days ago.", said);
    }
}

test "a quest that starts itself, restored before it started, still starts itself" {
    var p: Played = undefined;
    try p.init(
        \\facts (life):
        \\  met: bool   (game)
        \\== q (quest)
        \\  [scope life]
        \\= seen   when { met }
        \\  [outcome]
    , .{});
    defer p.deinit();
    _ = try p.quests.step();
    try p.quests.restored();
    try p.set("met", .{ .boolean = true });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(p.quest("q")));
}

test "a quest was given its roles when `bind` gave them, whatever their values" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  day: int   (clock)
        \\  met: bool   (game)
        \\== early (quest)
        \\facts:
        \\  n: int   (role)
        \\= seen   when { met and day >= n }
        \\  [outcome]
        \\== later (quest)
        \\facts:
        \\  n: int from 5 to 10   (role)
        \\= seen   when { met and day >= n }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const early = p.quest("early");
    const later = p.quest("later");
    var out: [2]cairn.QuestId = undefined;
    try expect.equal(@as(usize, 2), p.quests.unbound(&out).len);
    try p.quests.bind(early.quest, &.{.{ .int = 0 }});
    try expect.equal(cairn.Status.idle, p.quests.status(early));
    // a save restored holds the same: the one given its roles waits for its stages, the other for its roles
    try p.quests.restored();
    const unbound = p.quests.unbound(&out);
    try expect.equal(@as(usize, 1), unbound.len);
    try expect.equal(later.quest, unbound[0]);
    try p.set("met", .{ .boolean = true });
    try p.set("day", .{ .int = 9 });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(early));
    try expect.equal(cairn.Status.idle, p.quests.status(later));
}

test "a stage waits for any two of three others, whichever they are" {
    const text =
        \\facts:
        \\  a: bool   (game)
        \\  b: bool   (game)
        \\  c: bool   (game)
        \\== q (quest)
        \\= first    when { a }
        \\  [objective]
        \\= second   when { b }
        \\  [objective]
        \\= third    when { c }
        \\  [objective]
        \\= two      when { reached(first) + reached(second) + reached(third) >= 2 }
        \\  [outcome]
        \\  You found {reached(first) + reached(second) + reached(third)}.
    ;
    const facts_of = [_][]const u8{ "a", "b", "c" };
    for ([_][2]usize{ .{ 0, 1 }, .{ 0, 2 }, .{ 1, 2 }, .{ 2, 0 } }) |pair| {
        var p: Played = undefined;
        try p.init(text, .{});
        defer p.deinit();
        const i = p.quest("q");
        try p.set(facts_of[pair[0]], .{ .boolean = true });
        _ = try p.quests.step();
        try expect.equal(cairn.Status.active, p.quests.status(i));
        try std.testing.expect(!p.quests.reached(i, p.stage("q", "two")));
        try p.set(facts_of[pair[1]], .{ .boolean = true });
        _ = try p.quests.step();
        try expect.equal(cairn.Status.done, p.quests.status(i));
        const words: runtime.story.Strings = try .init(p.built.compiled.?.words, .{});
        const two = p.stage("q", "two");
        var texts: [1]runtime.story.TextId = undefined;
        try std.testing.expectEqualStrings("You found 2.", (try p.quests.say(&words, i, two, p.quests.lines(i.quest, two, &texts)[0], .{})).words);
    }
}

test "each instance of a repeat quest counts its own stages" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  trading: bool   (game)
        \\== job (quest)
        \\  [repeat]
        \\facts:
        \\  swept: bool   (game)
        \\  fed: bool   (game)
        \\= sweep   when { swept }
        \\  [objective]
        \\= feed    when { fed }
        \\  [objective]
        \\= paid    when { trading and 1 < reached(sweep) + reached(feed) }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const quest = p.quest("job").quest;
    const first = try p.quests.start(quest, &.{});
    const second = try p.quests.start(quest, &.{});
    try p.set("trading", .{ .boolean = true });
    try p.memory.setKey(p.fact("job.swept"), first.key, .{ .boolean = true });
    try p.memory.setKey(p.fact("job.fed"), second.key, .{ .boolean = true });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.active, p.quests.status(first));
    try expect.equal(cairn.Status.active, p.quests.status(second));
    try p.memory.setKey(p.fact("job.fed"), first.key, .{ .boolean = true });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.done, p.quests.status(first));
    try expect.equal(cairn.Status.active, p.quests.status(second));
}

test "how many stages are reached is decided as each of them is" {
    const three =
        \\facts:
        \\  a: bool
        \\  b: bool
        \\  c: bool   (game)
        \\const:
        \\  need = 2
        \\== s
        \\* A.
        \\  [a = true]
        \\  -> end
        \\* B.
        \\  [b = true]
        \\  -> end
        \\== q (quest)
        \\= first    when { a and not b }
        \\  [objective]
        \\= second   when { b and not a }
        \\  [objective]
        \\
    ;
    // `first` is reached before `b` holds and stays reached, but `second` can then never be
    var both = try build(three ++
        \\= over    when { reached(first) + reached(second) >= need }
        \\  [outcome]
    );
    defer both.deinit();
    try both.has(.warning, 19, 3, "`over` can never be reached: nothing the story does makes its condition hold");
    // one of the two, and none of them: the two never hold together, whichever way round the number stands
    for ([_][2][]const u8{
        .{ "reached(first) + reached(second) >= 1", "reached(first) + reached(second) = 0 and c" },
        .{ "1 <= reached(first) + reached(second)", "1 > reached(first) + reached(second) and c" },
        .{ "reached(first) + reached(second) > 0", "reached(first) + reached(second) < 1 and c" },
        .{ "0 < reached(first) + reached(second)", "0 >= reached(first) + reached(second) and c" },
        .{ "reached(first) + reached(second) + 1 != 1", "reached(first) + reached(second) - 1 <= -1 and c" },
    }) |ends| {
        const text = try gpa.print("{s}= some   when {{ {s} }}\n  [outcome]\n= none   when {{ {s} }}\n  [fails]\n", .{ three, ends[0], ends[1] });
        defer gpa.free(text);
        var b = try build(text);
        defer b.deinit();
        try expect.equal(@as(usize, 0), b.diags.list.items.len);
    }
    // and two that do hold together are found
    var clash = try build(three ++
        \\= some   when { reached(first) + reached(second) >= 1 }
        \\  [outcome]
        \\= few    when { reached(first) + reached(second) < 2 and c }
        \\  [fails]
    );
    defer clash.deinit();
    try clash.has(.err, 21, 3, "`some` and `few` can hold at once, and a quest ends once: make their conditions exclusive");
}

test "a live stage that comes back to itself through how many are reached is refused" {
    var b = try build(
        \\facts:
        \\  met: bool   (game)
        \\  n: int   (game)
        \\== q (quest)
        \\= lit    when { met and not back }
        \\  [objective] [live]
        \\= back   when { reached(lit) + n >= 1 }
        \\  [stage]
        \\= over   when { n > 9 }
        \\  [outcome]
    );
    defer b.deinit();
    try b.only(.err, 5, 3, "`lit` is live and its condition comes back to it through other stages': they could keep changing each other for ever");
}

const put_down =
    \\facts (life):
    \\  met: bool   (game)
    \\  day: int   (clock)
    \\  trust: int
    \\  carrying: set of needles, money
    \\== errand (quest)
    \\  [start host] [scope life]
    \\facts (life):
    \\  asked: int
    \\= taken      when { met }
    \\  [stage] [active pin]
    \\  [carrying += needles]
    \\= late       when { since(taken, day) > 3 }
    \\  [fails]
    \\= done       when { asked >= 2 }
    \\  [outcome]
    \\= put_down
    \\  [given_up]
    \\  You gave the needles back.
    \\  [carrying -= needles] [trust -= 1]
    \\== a
    \\[errand.asked = 1]
    \\-> end
;

// What a step or a `giveUp` did, and its effects applied, as a game applies them.
fn applied(p: *Played, done: cairn.Step, want: []const std.meta.Tag(cairn.Event.What)) !void {
    try expect.equal(want.len, done.events.len);
    for (want, done.events) |w, e| {
        try expect.equal(w, std.meta.activeTag(e.what));
        if (e.what == .reached) for (e.what.reached.effects) |f| {
            _ = try facts.apply(p.memory.store(), f);
        };
    }
}

test "a quest given up is over at once: what that does is said, its keys go, and its journal stays" {
    var p: Played = undefined;
    try p.init(put_down, .{});
    defer p.deinit();
    const i = p.quest("errand");
    try expect.failure(error.NotUnderWay, p.quests.giveUp(i));
    // given up before a step said it started: that is said first
    _ = try p.quests.start(i.quest, &.{});
    try applied(&p, try p.quests.giveUp(i), &.{ .started, .reached, .given_up });
    try expect.equal(@as(i64, -1), p.memory.get(p.fact("trust")).int);
    try expect.failure(error.NotUnderWay, p.quests.giveUp(i));
    try expect.equal(@as(usize, 0), (try p.quests.step()).events.len);
    // taken again, and given up under way
    _ = try p.quests.start(i.quest, &.{});
    try p.set("met", .{ .boolean = true });
    try applied(&p, try p.quests.step(), &.{ .started, .reached, .activated });
    try std.testing.expect(p.memory.get(p.fact("carrying")).set_of.isSet(0));
    const done = try p.quests.giveUp(i);
    try expect.equal(p.stage("errand", "put_down"), done.events[0].what.reached.stage);
    try expect.equal(@as(usize, 2), done.events[0].what.reached.effects.len);
    try applied(&p, done, &.{ .reached, .given_up, .deactivated });
    try std.testing.expect(!p.memory.get(p.fact("carrying")).set_of.isSet(0));
    try expect.equal(@as(i64, -2), p.memory.get(p.fact("trust")).int);
    try expect.equal(cairn.Status.given_up, p.quests.status(i));
    try expect.equal(@as(usize, 0), p.quests.activeSet().len);
    // nothing it waited for moves it any more
    try p.set("day", .{ .int = 9 });
    try expect.equal(@as(usize, 0), (try p.quests.step()).events.len);
    var entries: [4]cairn.Entry = undefined;
    const journal = p.quests.journal(i, &entries);
    try expect.equal(@as(usize, 2), journal.len);
    try expect.equal(p.stage("errand", "taken"), journal[0].stage);
    try expect.equal(block.Kind.given_up, journal[1].kind);
    try std.testing.expect(!journal[1].open);
}

test "a quest taken again starts its own facts anew, and the story's stay as they are" {
    var p: Played = undefined;
    try p.init(put_down, .{});
    defer p.deinit();
    const i = p.quest("errand");
    _ = try p.quests.start(i.quest, &.{});
    try p.set("met", .{ .boolean = true });
    try p.set("errand.asked", .{ .int = 1 });
    _ = try p.quests.step();
    try p.set("day", .{ .int = 3 });
    _ = try p.quests.giveUp(i);
    try p.set("day", .{ .int = 5 });
    _ = try p.quests.start(i.quest, &.{});
    try expect.equal(@as(i64, 0), p.memory.get(p.fact("errand.asked")).int);
    try expect.equal(cairn.Status.active, p.quests.status(i));
    try std.testing.expect(!p.quests.reached(i, p.stage("errand", "put_down")));
    try std.testing.expect(!p.quests.reached(i, p.stage("errand", "taken")));
    // `met` is the story's and still holds: `taken` is reached again, and `since` counts from day 5
    _ = try p.quests.step();
    try std.testing.expect(p.quests.reached(i, p.stage("errand", "taken")));
    try p.set("day", .{ .int = 8 });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.active, p.quests.status(i));
    try p.set("day", .{ .int = 9 });
    _ = try p.quests.step();
    try expect.equal(cairn.Status.failed, p.quests.status(i));
    // one that failed is not taken again
    try expect.failure(error.AlreadyStarted, p.quests.start(i.quest, &.{}));
}

test "a save made once a quest is given up holds that it is, and it starts by the game's word alone" {
    var old: Played = undefined;
    try old.init(put_down, .{});
    defer old.deinit();
    const i = old.quest("errand");
    _ = try old.quests.start(i.quest, &.{});
    try old.set("met", .{ .boolean = true });
    try applied(&old, try old.quests.step(), &.{ .started, .reached, .activated });
    try applied(&old, try old.quests.giveUp(i), &.{ .reached, .given_up, .deactivated });
    var saved: std.Io.Writer.Allocating = .init(gpa);
    defer saved.deinit();
    try facts.snapshot.write(&old.memory, &saved.writer, old.memory.schema.scopeNamed("life").?, old.story.hash());
    var new: Played = undefined;
    try new.init(put_down, .{});
    defer new.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    _ = try facts.snapshot.read(&new.memory, arena.allocator(), new.memory.schema.scopeNamed("life").?, new.story.hash(), saved.written());
    try new.quests.restored();
    try expect.equal(cairn.Status.given_up, new.quests.status(i));
    try expect.equal(@as(i64, -1), new.memory.get(new.fact("trust")).int);
    try expect.equal(@as(usize, 0), (try new.quests.step()).events.len);
    _ = try new.quests.start(i.quest, &.{});
    try applied(&new, try new.quests.step(), &.{ .started, .reached, .activated });
}

test "a quest that starts itself and is given up does not start itself again" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  met: bool   (game)
        \\  told: bool   (game)
        \\== q (quest)
        \\= seen   when { met }
        \\  [stage]
        \\= over   when { told }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const i = p.quest("q");
    try p.set("met", .{ .boolean = true });
    _ = try p.quests.step();
    // it says nothing of giving up, and is given up all the same
    try applied(&p, try p.quests.giveUp(i), &.{.given_up});
    try p.quests.restored();
    try p.set("told", .{ .boolean = true });
    try expect.equal(@as(usize, 0), (try p.quests.step()).events.len);
    try expect.failure(error.AlreadyStarted, p.quests.bind(i.quest, &.{}));
    var none: [1]cairn.QuestId = undefined;
    try expect.equal(@as(usize, 0), p.quests.unbound(&none).len);
    _ = try p.quests.start(i.quest, &.{});
    try applied(&p, try p.quests.step(), &.{ .started, .reached, .reached, .ended });
}

test "one instance of a repeat quest is given up, and the others go on" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  dead(person): bool   (game)
        \\== bounty (quest)
        \\  [repeat]
        \\facts:
        \\  target: ref of person   (role)
        \\= posted   when { true }
        \\  [stage] [active pin]
        \\= claimed   when { dead(target) }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const quest = p.quest("bounty").quest;
    const first = try p.quests.start(quest, &.{.{ .ref = 41 }});
    const second = try p.quests.start(quest, &.{.{ .ref = 42 }});
    _ = try p.quests.step();
    try applied(&p, try p.quests.giveUp(first), &.{ .given_up, .deactivated });
    try expect.failure(error.NotUnderWay, p.quests.giveUp(first));
    try expect.failure(error.NotUnderWay, p.quests.giveUp(.{ .quest = quest, .key = 9 }));
    // the place it was run in is the next one's, which knows nothing of it
    const third = try p.quests.start(quest, &.{.{ .ref = 41 }});
    try expect.equal(@as(u64, 3), third.key);
    try p.memory.setKey(p.fact("dead"), 42, .{ .boolean = true });
    try applied(&p, try p.quests.step(), &.{ .started, .reached, .activated, .reached, .ended, .deactivated });
    try expect.equal(cairn.Status.done, p.quests.status(second));
    try expect.equal(cairn.Status.active, p.quests.status(third));
    try expect.equal(cairn.Status.given_up, p.quests.status(first));
}

test "a start of a repeat quest that memory runs out in makes its instance or none, and goes on after `restored`" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var p: Played = undefined;
        try p.init(
            \\facts:
            \\  dead(person): bool   (game)
            \\== bounty (quest)
            \\  [repeat]
            \\facts:
            \\  target: ref of person   (role)
            \\= posted   when { true }
            \\  [stage] [active pin]
            \\= claimed   when { dead(target) }
            \\  [outcome]
        , .{});
        defer p.deinit();
        var failing: std.testing.FailingAllocator = .init(gpa, .{});
        p.quests.deinit();
        p.quests = try .init(failing.allocator(), &p.story, p.memory.store(), &p.host, &p.owners, .{});
        const quest = p.quest("bounty").quest;
        const i: cairn.Instance = .{ .quest = quest, .key = 1 };
        failing.fail_index = failing.alloc_index + n;
        const last = if (p.quests.start(quest, &.{.{ .ref = 41 }})) |_| true else |e| blk: {
            try expect.equal(error.OutOfMemory, e);
            break :blk false;
        };
        failing.fail_index = std.math.maxInt(usize);
        if (!last) {
            const made = p.quests.started(quest) == 1;
            try expect.equal(if (made) cairn.Status.active else cairn.Status.idle, p.quests.status(i));
            try p.quests.restored();
            if (!made) try expect.equal(i, try p.quests.start(quest, &.{.{ .ref = 41 }}));
        }
        try p.memory.setKey(p.fact("dead"), 41, .{ .boolean = true });
        _ = try p.quests.step();
        try expect.equal(cairn.Status.done, p.quests.status(i));
        try expect.equal(@as(usize, 0), p.quests.activeSet().len);
        if (last) return;
    }
}

test "a giving up that memory runs out in leaves the facts as one or the other, and is done again after `restored`" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var p: Played = undefined;
        try p.init(put_down, .{});
        defer p.deinit();
        var failing: std.testing.FailingAllocator = .init(gpa, .{});
        p.quests.deinit();
        p.quests = try .init(failing.allocator(), &p.story, p.memory.store(), &p.host, &p.owners, .{});
        const i = p.quest("errand");
        _ = try p.quests.start(i.quest, &.{});
        try p.set("met", .{ .boolean = true });
        _ = try p.quests.step();
        failing.fail_index = failing.alloc_index + n;
        const last = if (p.quests.giveUp(i)) |_| true else |e| blk: {
            try expect.equal(error.OutOfMemory, e);
            break :blk false;
        };
        failing.fail_index = std.math.maxInt(usize);
        if (last) return expect.equal(cairn.Status.given_up, p.quests.status(i));
        try p.quests.restored();
        if (p.quests.status(i) == .active) _ = try p.quests.giveUp(i);
        try expect.equal(cairn.Status.given_up, p.quests.status(i));
        try std.testing.expect(p.quests.reached(i, p.stage("errand", "put_down")));
        try expect.equal(@as(usize, 0), p.quests.activeSet().len);
    }
}

test "giving up is one part of a quest, with no condition, and is no ending the checker counts on" {
    var two = try build(
        \\facts:
        \\  met: bool   (game)
        \\== q (quest)
        \\= a   when { met }
        \\  [outcome]
        \\= b
        \\  [given_up]
        \\= c
        \\  [given_up]
    );
    defer two.deinit();
    try two.only(.err, 8, 3, "`b` and `c` both say what giving `q` up does, and it is given up in one way: keep one, and one it inherits is written over by its name");
    var held = try build(
        \\facts:
        \\  met: bool   (game)
        \\== q (quest)
        \\= a   when { met }
        \\  [outcome]
        \\= b   when { met }
        \\  [given_up] [live]
    );
    defer held.deinit();
    try expect.equal(@as(usize, 2), held.diags.list.items.len);
    try held.has(.err, 6, 3, "`b` is reached once, when the quest is given up: it is never `live`");
    try held.has(.err, 6, 3, "`b` is reached when the game gives the quest up, whatever holds: write `= b` with no `when`");
    // a quest that can only be got out of by giving it up is stuck
    var stuck = try build(
        \\facts:
        \\  dead: bool
        \\  asked: bool   (game)
        \\== q (quest)
        \\= saved   when { asked and not dead }
        \\  [outcome]
        \\= let_go
        \\  [given_up]
        \\== a
        \\[dead = true]
        \\-> end
    );
    defer stuck.deinit();
    try stuck.only(.err, 4, 4, "`q` can get stuck once `dead` holds: no outcome or failure can be reached from there");
}

test "a stage of another quest goes when that is taken again, unless it ended it" {
    const other =
        \\facts:
        \\  met: bool   (game)
        \\  asked: bool   (game)
        \\== other (quest)
        \\= taken   when { met }
        \\  [stage]
        \\= over    when { met and taken }
        \\  [outcome]
        \\
    ;
    var goes = try build(other ++
        \\== q (quest)
        \\= waits   when { asked }
        \\  [stage]
        \\= free    when { waits and not other.taken }
        \\  [outcome]
    );
    defer goes.deinit();
    try expect.equal(@as(usize, 0), goes.diags.list.items.len);
    var stays = try build(other ++
        \\== q (quest)
        \\= waits   when { asked }
        \\  [stage]
        \\= free    when { waits and not other.over }
        \\  [outcome]
    );
    defer stays.deinit();
    try stays.only(.err, 9, 4, "`q` can get stuck once `other.over` holds: no outcome or failure can be reached from there");
}

// A need as a test writes it: how deep it stands, what a group asks of those under it or what has to hold, and the two
// ints a comparison of ints holds.
const Wants = struct { u32, []const u8, ?[2]i64 };

fn waitsFor(why: cairn.Why, want: []const Wants) !void {
    if (why != .waits) return error.TestExpectedWaits;
    errdefer for (why.waits) |n| std.debug.print("{d} {s}\n", .{ n.depth, if (n.what == .term) n.what.term.words else @tagName(n.what) });
    try expect.equal(want.len, why.waits.len);
    for (want, why.waits) |w, n| {
        try expect.equal(w[0], n.depth);
        try std.testing.expectEqualStrings(w[1], if (n.what == .term) n.what.term.words else @tagName(n.what));
        if (w[2]) |holds| {
            try expect.equal(holds[0], n.what.term.sides.?.left.value.int);
            try expect.equal(holds[1], n.what.term.sides.?.right.value.int);
        }
    }
}

test "why a stage is not reached: what its condition still waits for, group by group, and how far each is" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  a: bool   (game)
        \\  b: bool   (game)
        \\  c: bool   (game)
        \\  n: int   (game)
        \\  carrying: set of needles, money   (game)
        \\  place: one of stall, mill   (game)
        \\conditions:
        \\  empty_handed   when { not (c or carrying has money) }
        \\== q (quest)
        \\  [start host]
        \\= over   when { a and (n >= 3 or not b) and empty_handed and place = mill }
        \\  [outcome]
    , .{});
    defer p.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const i = p.quest("q");
    const over = p.stage("q", "over");
    try expect.equal(cairn.Why{ .not_started = .host }, try p.quests.why(a, i, over));
    _ = try p.quests.start(i.quest, &.{});
    try p.set("b", .{ .boolean = true });
    try p.set("c", .{ .boolean = true });
    try p.set("n", .{ .int = 1 });
    var money: facts.Set = .empty;
    money.set(1);
    try p.set("carrying", .{ .set_of = money });
    const all = try p.quests.why(a, i, over);
    try waitsFor(all, &.{
        .{ 0, "all", null },
        .{ 1, "a", null },
        .{ 1, "any", null },
        .{ 2, "n >= 3", .{ 1, 3 } },
        .{ 2, "not b", null },
        .{ 1, "not c", null },
        .{ 1, "carrying hasnt money", null },
        .{ 1, "place = mill", null },
    });
    const n = all.waits[3].what.term.sides.?;
    try std.testing.expect(!n.left.written(&p.story));
    try std.testing.expect(n.right.written(&p.story));
    try std.testing.expect(all.waits[6].what.term.sides.?.left.value.set_of.isSet(1));
    try expect.equal(@as(u16, 0), all.waits[7].what.term.sides.?.left.value.one_of);
    // what comes to hold is waited for no more, and a group of one is that one
    try p.set("a", .{ .boolean = true });
    try p.set("b", .{ .boolean = false });
    try p.set("carrying", .{ .set_of = .empty });
    try waitsFor(try p.quests.why(a, i, over), &.{ .{ 0, "all", null }, .{ 1, "not c", null }, .{ 1, "place = mill", null } });
    try p.set("c", .{ .boolean = false });
    try waitsFor(try p.quests.why(a, i, over), &.{.{ 0, "place = mill", null }});
    try p.set("place", .{ .one_of = 1 });
    try expect.equal(@as(cairn.Why, .next_step), try p.quests.why(a, i, over));
    _ = try p.quests.step();
    try expect.equal(@as(cairn.Why, .reached), try p.quests.why(a, i, over));
}

test "what a stage waits for is written with the quest's own names, its roles, what it counts and what the game answers" {
    const World = struct {
        fn count(n: *i64, _: runtime.run.Context, _: u64) i64 {
            return n.*;
        }
    };
    var coins: i64 = 7;
    var p: Played = undefined;
    try p.initWith(
        \\facts:
        \\  day: int   (clock)
        \\  gold: int   (game)
        \\  dead(person): bool   (game)
        \\  met: bool   (game)
        \\extern:
        \\  count(who: ref of person) -> int (reads stock(who))
        \\== job (quest)
        \\  [repeat]
        \\facts:
        \\  giver: ref of person   (role)
        \\  swept: int   (game)
        \\= taken     when { true }
        \\  [stage]
        \\= sweep     when { swept >= 2 }
        \\  [objective]
        \\= feed      when { count(giver) = 10 }
        \\  [objective]
        \\= dawdled   when { since(taken, day) > 3 and not dead(giver) }
        \\  [stage]
        \\= paid      when { reached(sweep) + reached(feed) > 1 and gold - (day + swept) != 0 }
        \\  [outcome]
        \\= quit
        \\  [given_up]
        \\== everyone (quest rules)
        \\facts:
        \\  giver: ref of person   (role)
        \\= orphaned   when { dead(giver) and met }
        \\  [fails]
    , .{}, &coins, .{ .count = World.count });
    defer p.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const i = try p.quests.start(p.quest("job").quest, &.{.{ .ref = 41 }});
    try expect.equal(@as(cairn.Why, .next_step), try p.quests.why(a, i, p.stage("job", "taken")));
    _ = try p.quests.step();
    try p.set("day", .{ .int = 2 });
    try p.set("gold", .{ .int = 3 });
    try p.memory.setKey(p.fact("job.swept"), i.key, .{ .int = 1 });
    try waitsFor(try p.quests.why(a, i, p.stage("job", "sweep")), &.{.{ 0, "swept >= 2", .{ 1, 2 } }});
    try waitsFor(try p.quests.why(a, i, p.stage("job", "feed")), &.{.{ 0, "count(giver) = 10", .{ 7, 10 } }});
    try waitsFor(try p.quests.why(a, i, p.stage("job", "dawdled")), &.{.{ 0, "since(taken, day) > 3", .{ 2, 3 } }});
    try waitsFor(try p.quests.why(a, i, p.stage("job", "paid")), &.{
        .{ 0, "all", null },
        .{ 1, "reached(sweep) + reached(feed) > 1", .{ 0, 1 } },
        .{ 1, "gold - (day + swept) != 0", .{ 0, 0 } },
    });
    try waitsFor(try p.quests.why(a, i, p.stage("job", "orphaned")), &.{ .{ 0, "all", null }, .{ 1, "dead(giver)", null }, .{ 1, "met", null } });
    try expect.equal(@as(cairn.Why, .giving_up), try p.quests.why(a, i, p.stage("job", "quit")));
    _ = try p.quests.giveUp(i);
    try expect.equal(cairn.Why{ .over = .given_up }, try p.quests.why(a, i, p.stage("job", "paid")));
}

test "of a quest that starts itself, its first stages say what starts it" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  day: int   (clock)
        \\  met: bool   (game)
        \\== q (quest)
        \\facts:
        \\  n: int   (role)
        \\= seen   when { met and day >= n }
        \\  [stage]
        \\= over   when { seen and day >= 9 }
        \\  [outcome] [after seen]
    , .{});
    defer p.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const i = p.quest("q");
    try expect.equal(cairn.Why{ .not_started = .roles }, try p.quests.why(a, i, p.stage("q", "seen")));
    try p.quests.bind(i.quest, &.{.{ .int = 5 }});
    try waitsFor(try p.quests.why(a, i, p.stage("q", "seen")), &.{ .{ 0, "all", null }, .{ 1, "met", null }, .{ 1, "day >= n", .{ 0, 5 } } });
    try expect.equal(cairn.Why{ .not_started = .first_stage }, try p.quests.why(a, i, p.stage("q", "over")));
}

test "what a query that fails keeps from being told is its named error, where it is written" {
    const World = struct {
        lost: bool = true,

        fn count(w: *@This(), _: runtime.run.Context) runtime.run.QueryError!i64 {
            return if (w.lost) error.QueryFailed else 0;
        }
    };
    var world: World = .{};
    var p: Played = undefined;
    try p.initWith(
        \\facts:
        \\  met: bool   (game)
        \\extern:
        \\  count() -> int (reads stock)
        \\== q (quest)
        \\  [start host]
        \\= over   when { met and count() > 2 }
        \\  [outcome]
    , .{}, &world, .{ .count = World.count });
    defer p.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const i = try p.quests.start(p.quest("q").quest, &.{});
    try expect.failure(error.QueryFailed, p.quests.why(arena.allocator(), i, p.stage("q", "over")));
    try std.testing.expect(p.quests.metAt() != null);
    // once the game answers it is told
    world.lost = false;
    try waitsFor(try p.quests.why(arena.allocator(), i, p.stage("q", "over")), &.{ .{ 0, "all", null }, .{ 1, "met", null }, .{ 1, "count() > 2", .{ 0, 2 } } });
}

test "why gives what is allocated back whenever memory runs out" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  a: bool   (game)
        \\  n: int   (game)
        \\== q (quest)
        \\  [start host]
        \\= over   when { a and (n >= 3 or n < -2) }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const i = try p.quests.start(p.quest("q").quest, &.{});
    try std.testing.checkAllAllocationFailures(gpa, struct {
        fn one(any: std.mem.Allocator, played: *Played, of: cairn.Instance) !void {
            var arena: std.heap.ArenaAllocator = .init(any);
            defer arena.deinit();
            const why = try played.quests.why(arena.allocator(), of, played.stage("q", "over"));
            try waitsFor(why, &.{ .{ 0, "all", null }, .{ 1, "a", null }, .{ 1, "any", null }, .{ 2, "n >= 3", .{ 0, 3 } }, .{ 2, "n < -2", .{ 0, -2 } } });
        }
    }.one, .{ &p, i });
}

test "a condition holds once what it waits for does: all of a group, and any one of another" {
    try shakedown.check(gpa, {}, struct {
        const names = [_][]const u8{ "f0", "f1", "f2", "f3", "f4", "f5", "f6", "f7" };

        fn one(_: void, case: *shakedown.Case) anyerror!void {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const a = arena.allocator();
            var text: std.ArrayList(u8) = .empty;
            try text.appendSlice(a, "facts:\n");
            for (names) |n| try text.print(a, "  {s}: bool   (game)\n", .{n});
            try text.appendSlice(a, "== q (quest)\n  [start host]\n= over   when { ");
            var used: usize = 0;
            try condition(case.source, a, &text, &used, 3);
            try text.appendSlice(a, " }\n  [outcome]\n");
            var p: Played = undefined;
            try p.init(text.items, .{});
            defer p.deinit();
            errdefer std.debug.print("{s}\n", .{text.items});
            for (names) |n| try p.set(n, .{ .boolean = shakedown.gen.boolean(case.source) });
            const i = try p.quests.start(p.quest("q").quest, &.{});
            const why = try p.quests.why(a, i, p.stage("q", "over"));
            switch (why) {
                .next_step => case.reached("holds"),
                .waits => |needs| {
                    case.reached("waits");
                    var at: usize = 0;
                    try satisfy(&p, case, needs, &at, true);
                    try expect.equal(needs.len, at);
                },
                else => return error.TestUnexpectedResult,
            }
            _ = try p.quests.step();
            try expect.equal(cairn.Status.done, p.quests.status(i));
        }

        // A condition over the facts not used yet, each once, so that one may be made to hold without the others.
        fn condition(s: *shakedown.Source, a: std.mem.Allocator, text: *std.ArrayList(u8), used: *usize, depth: usize) anyerror!void {
            const leaf = depth == 0 or used.* + 1 >= names.len or shakedown.gen.intRange(s, u8, 0, 3) == 0;
            if (shakedown.gen.boolean(s)) try text.appendSlice(a, "not ");
            if (leaf) {
                try text.appendSlice(a, names[used.* % names.len]);
                used.* += 1;
                return;
            }
            try text.append(a, '(');
            try condition(s, a, text, used, depth - 1);
            try text.appendSlice(a, if (shakedown.gen.boolean(s)) " and " else " or ");
            try condition(s, a, text, used, depth - 1);
            try text.append(a, ')');
        }

        // Makes the need at `at`, and what it holds, be as it asks, where `made`; moves past it either way.
        fn satisfy(p: *Played, case: *shakedown.Case, needs: []const cairn.why.Need, at: *usize, made: bool) anyerror!void {
            const need = needs[at.*];
            at.* += 1;
            if (need.what == .term) {
                const t = need.what.term;
                const name = if (t.wanted) t.words else t.words["not ".len..];
                if (made) try p.set(name, .{ .boolean = t.wanted });
                return;
            }
            case.reached(@tagName(need.what));
            var first = true;
            while (at.* < needs.len and needs[at.*].depth > need.depth) {
                try satisfy(p, case, needs, at, made and (first or need.what == .all));
                first = false;
            }
        }
    }.one, .{ .cases = 200, .seed = 0x3b7, .reach = &.{ "holds", "waits", "all", "any" } });
}

test "the story's dependency index finds the stages that read a fact" {
    var p: Played = undefined;
    try p.init(
        \\facts:
        \\  met: bool   (game)
        \\  day: int   (clock)
        \\  paid: int   (game)
        \\  mood: int   (game)
        \\== q (quest)
        \\= a   when { met }
        \\  [stage]
        \\= b   when { a }
        \\  [stage]
        \\= c   when { since(a, paid) >= 2 and since(a, day) >= 1 and before(a, b) }
        \\  [stage]
        \\= d   when { since_changed(mood, day) > 3 }
        \\  [outcome]
    , .{});
    defer p.deinit();
    const readers = p.quests.readers(p.fact("met"));
    try expect.equal(@as(usize, 1), readers.len);
    try expect.equal(@as(u8, 0), readers[0].stage);
    // what a builtin reads is read by the stage that calls it, once however many of them read it
    const Case = struct { fact: []const u8, stages: []const u8 };
    for ([_]Case{
        .{ .fact = "q.a", .stages = &.{ 1, 2 } },
        .{ .fact = "q.b", .stages = &.{2} },
        .{ .fact = "paid", .stages = &.{2} },
        .{ .fact = "day", .stages = &.{ 2, 3 } },
        .{ .fact = "mood", .stages = &.{3} },
    }) |case| {
        const of = p.quests.readers(p.fact(case.fact));
        try expect.equal(case.stages.len, of.len);
        for (case.stages, of) |stage, r| try expect.equal(stage, r.stage);
    }
}
