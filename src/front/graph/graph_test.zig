//! The graph of quests: what its data says of a small story, what each form
//! writes of it, that any story has one, and that one is made or not where
//! memory runs out.

const std = @import("std");
const expect = @import("shakedown").expect;
const shakedown = @import("shakedown");
const riverrun = @import("riverrun-compiler");
const graph = @import("../graph.zig");
const vocabulary = @import("../vocabulary.zig");

const check = riverrun.check;
const gpa = std.testing.allocator;
const gen = shakedown.gen;

const Vocabulary = struct {
    pub const options: check.Options = .{};
    pub const packages: []const riverrun.Package = &.{vocabulary.package};
};
const joined = riverrun.join(Vocabulary);

/// A story checked and not compiled, so one with errors in it is one too.
const Told = struct {
    arena: std.heap.ArenaAllocator,
    diags: riverrun.syntax.Diagnostics,
    files: [1]riverrun.syntax.ast.File,
    checked: check.Checked,

    fn init(t: *Told, text: []const u8) !void {
        t.arena = .init(gpa);
        errdefer t.arena.deinit();
        t.diags = .{};
        errdefer t.diags.deinit(gpa);
        t.files[0] = try riverrun.syntax.parse(t.arena.allocator(), gpa, &t.diags, 0, "q.river", text);
        t.checked = try check.run(gpa, &t.diags, &t.files, joined.options);
    }

    fn deinit(t: *Told) void {
        t.checked.deinit();
        t.diags.deinit(gpa);
        t.arena.deinit();
    }
};

const small =
    \\facts:
    \\  asked: bool
    \\  day: int   (clock)
    \\  hurt(person): bool   (game)
    \\conditions:
    \\  willing   when { asked }
    \\== stall
    \\[asked = true]
    \\-> end
    \\== errand (quest)
    \\facts:
    \\  giver: ref of person   (role)
    \\= taken   when { willing }
    \\  [stage]
    \\= sold   when { taken and reached(taken) + reached(sold_out) >= 1 }
    \\  [objective] [optional] [after taken]
    \\= sold_out   when { since(taken, day) > 3 and not hurt(giver) }
    \\  [outcome] [after taken]
    \\= put_down
    \\  [given_up]
    \\  [asked = false]
    \\== other (quest)
    \\  [start host]
    \\= over   when { errand.sold_out }
    \\  [fails]
;

fn ref(quest: u32, stage: u8) graph.StageRef {
    return .{ .quest = quest, .stage = stage };
}

test "a graph has each quest's stages, what comes to each, what drives them and where the story sets that" {
    var t: Told = undefined;
    try t.init(small);
    defer t.deinit();
    try expect.equal(@as(usize, 0), t.diags.errors());
    const g = try graph.of(t.arena.allocator(), &t.checked);
    try expect.equal(@as(usize, 2), g.quests.len);
    try std.testing.expectEqualStrings("errand", g.quests[0].name);
    try expect.equal(@as(usize, 4), g.quests[0].stages.len);
    try std.testing.expect(g.quests[0].stages[0].starts);
    try std.testing.expect(!g.quests[0].stages[1].starts);
    try std.testing.expect(g.quests[0].stages[1].optional);
    try std.testing.expect(!g.quests[0].stages[3].starts);
    // only the host starts it
    try std.testing.expect(!g.quests[1].stages[0].starts);
    try expect.equalSlices(graph.Edge, &.{
        .{ .from = ref(0, 0), .to = ref(0, 1), .how = .after },
        .{ .from = ref(0, 0), .to = ref(0, 1), .how = .reads },
        .{ .from = ref(0, 0), .to = ref(0, 1), .how = .reached },
        .{ .from = ref(0, 2), .to = ref(0, 1), .how = .reached },
        .{ .from = ref(0, 0), .to = ref(0, 2), .how = .after },
        .{ .from = ref(0, 0), .to = ref(0, 2), .how = .since },
        .{ .from = ref(0, 2), .to = ref(1, 0), .how = .reads },
    }, g.edges);
    // a role drives nothing: it is given once
    try expect.equal(@as(usize, 3), g.drivers.len);
    try std.testing.expectEqualStrings("asked", g.drivers[0].name);
    try std.testing.expect(!g.drivers[0].game);
    try expect.equalSlices(graph.StageRef, &.{ref(0, 0)}, g.drivers[0].read_by);
    try expect.equal(@as(usize, 2), g.drivers[0].set_in.len);
    try std.testing.expectEqualStrings("stall", g.drivers[0].set_in[0].name);
    try expect.equal(@as(usize, 0), g.drivers[0].set_in[0].stages.len);
    try std.testing.expectEqualStrings("errand.put_down", g.drivers[0].set_in[1].name);
    try expect.equalSlices(graph.StageRef, &.{ref(0, 3)}, g.drivers[0].set_in[1].stages);
    try std.testing.expectEqualStrings("day", g.drivers[1].name);
    try std.testing.expectEqualStrings("hurt", g.drivers[2].name);
    try std.testing.expect(g.drivers[2].game);
    try expect.equal(@as(usize, 0), g.drivers[2].set_in.len);
}

const Form = fn (*std.Io.Writer, *const graph.Graph, graph.write.Options) std.Io.Writer.Error!void;

fn expectWritten(comptime form: Form, options: graph.write.Options, want: []const u8) !void {
    var t: Told = undefined;
    try t.init(small);
    defer t.deinit();
    const g = try graph.of(t.arena.allocator(), &t.checked);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try form(&out.writer, &g, options);
    try std.testing.expectEqualStrings(want, out.written());
}

test "for Mermaid, a quest is a box of its stages, and what drives them stands beside it" {
    try expectWritten(graph.write.mermaid, .{},
        \\flowchart TD
        \\  subgraph q0["errand"]
        \\    q0s0["taken<br/>stage, starts it"]
        \\    q0s1("sold<br/>objective, optional")
        \\    q0s2(["sold_out<br/>outcome"])
        \\    q0s3[/"put_down<br/>given up"\]
        \\  end
        \\  subgraph q1["other"]
        \\    q1s0{{"over<br/>failure"}}
        \\  end
        \\  q0s0 --> q0s1
        \\  q0s0 -.->|reached| q0s1
        \\  q0s2 -.->|reached| q0s1
        \\  q0s0 --> q0s2
        \\  q0s0 -.->|since| q0s2
        \\  q0s2 -.-> q1s0
        \\  d0>"asked<br/>fact"]
        \\  d0 -.-> q0s0
        \\  p0["stall"] --> d0
        \\  q0s3 --> d0
        \\  d1>"day<br/>the game's"]
        \\  d1 -.-> q0s2
        \\  d2>"hurt<br/>the game's"]
        \\  d2 -.-> q0s2
        \\
    );
}

test "for Graphviz, the stages alone where that is what is asked for" {
    try expectWritten(graph.write.dot, .{ .drivers = false },
        \\digraph quests {
        \\  node [shape=box];
        \\  subgraph cluster_0 {
        \\    label="errand";
        \\    q0s0 [label="taken\nstage", shape=box, peripheries=2];
        \\    q0s1 [label="sold\nobjective, optional", shape=box, style=rounded];
        \\    q0s2 [label="sold_out\noutcome", shape=ellipse];
        \\    q0s3 [label="put_down\ngiven up", shape=trapezium];
        \\  }
        \\  subgraph cluster_1 {
        \\    label="other";
        \\    q1s0 [label="over\nfailure", shape=octagon];
        \\  }
        \\  q0s0 -> q0s1;
        \\  q0s0 -> q0s1 [style=dashed, label="reached"];
        \\  q0s2 -> q0s1 [style=dashed, label="reached"];
        \\  q0s0 -> q0s2;
        \\  q0s0 -> q0s2 [style=dashed, label="since"];
        \\  q0s2 -> q1s0 [style=dashed];
        \\}
        \\
    );
}

test "a story in any order, right or wrong, has a graph, and it is written in every form" {
    try shakedown.check(gpa, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            var rows: [64][]const u8 = undefined;
            var n: usize = 0;
            var it = std.mem.splitScalar(u8, small, '\n');
            while (it.next()) |r| : (n += 1) rows[n] = r;
            var text: std.ArrayList(u8) = .empty;
            defer text.deinit(gpa);
            for (0..gen.intRange(case.source, usize, 0, 40)) |k| {
                // most rows in their own order, so that quests are made
                const own = k < n and gen.intRange(case.source, u8, 0, 5) != 0;
                try text.appendSlice(gpa, if (own) rows[k] else gen.oneOf(case.source, []const u8, rows[0..n]));
                try text.append(gpa, '\n');
            }
            var t: Told = undefined;
            try t.init(text.items);
            defer t.deinit();
            const g = try graph.of(t.arena.allocator(), &t.checked);
            for (g.edges) |e| for ([_]graph.StageRef{ e.from, e.to }) |s| try std.testing.expect(s.stage < g.quests[s.quest].stages.len);
            if (g.edges.len > 0) case.reached("an edge");
            var out: std.Io.Writer.Allocating = .init(gpa);
            defer out.deinit();
            try graph.write.dot(&out.writer, &g, .{});
            try graph.write.mermaid(&out.writer, &g, .{});
        }
    }.one, .{ .cases = 300, .seed = 0x6a9, .reach = &.{"an edge"} });
}

test "a graph is made or not, wherever memory runs out" {
    var t: Told = undefined;
    try t.init(small);
    defer t.deinit();
    try std.testing.checkAllAllocationFailures(gpa, struct {
        fn made(a: std.mem.Allocator, checked: *const check.Checked) !void {
            var arena: std.heap.ArenaAllocator = .init(a);
            defer arena.deinit();
            _ = try graph.of(arena.allocator(), checked);
        }
    }.made, .{&t.checked});
}
