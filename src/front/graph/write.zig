//! The graph of a story's quests in words: for Graphviz (`dot`) and for
//! Mermaid (`mermaid`). A quest is a box of its stages, each with its kind
//! under its name and a shape of its own: a stage square, an objective
//! rounded, an outcome round, a failure and what giving up does with sides
//! cut. A full line goes from a stage to one that comes after it, a broken
//! line from what a condition reads to the stage it reaches.

const std = @import("std");
const cairn = @import("cairn");
const graph = @import("build.zig");

const Writer = std.Io.Writer;
const Graph = graph.Graph;

pub const Options = struct {
    /// Whether what drives the stages is drawn too: the facts, the queries and the visits they read, and the scenes
    /// that set the facts. Without them a story of many quests stays readable.
    drivers: bool = true,
};

/// As a directed graph of the DOT language; a stage a quest starts by has a second border.
pub fn dot(w: *Writer, g: *const Graph, options: Options) Writer.Error!void {
    try w.writeAll("digraph quests {\n  node [shape=box];\n");
    for (g.quests, 0..) |q, i| {
        try w.print("  subgraph cluster_{d} {{\n    label=\"", .{i});
        try plain(w, q.name);
        try w.writeAll("\";\n");
        for (q.stages, 0..) |st, k| {
            try w.print("    q{d}s{d} [label=\"", .{ i, k });
            try plain(w, st.name);
            try w.writeAll("\\n");
            try kind(w, st);
            try w.print("\", {s}{s}];\n", .{ switch (st.kind) {
                .stage => "shape=box",
                .objective => "shape=box, style=rounded",
                .outcome => "shape=ellipse",
                .fails => "shape=octagon",
                .given_up => "shape=trapezium",
            }, if (st.starts) ", peripheries=2" else "" });
        }
        try w.writeAll("  }\n");
    }
    for (g.edges, 0..) |e, i| {
        if (said(g.edges[0..i], e)) continue;
        try w.print("  q{d}s{d} -> q{d}s{d}", .{ e.from.quest, e.from.stage, e.to.quest, e.to.stage });
        try w.writeAll(switch (e.how) {
            .after => ";\n",
            .reads => " [style=dashed];\n",
            .reached => " [style=dashed, label=\"reached\"];\n",
            .since => " [style=dashed, label=\"since\"];\n",
            .before => " [style=dashed, label=\"before\"];\n",
        });
    }
    if (options.drivers) for (g.drivers, 0..) |d, i| {
        try w.print("  d{d} [label=\"", .{i});
        try plain(w, d.name);
        try w.print("\\n{s}\", shape=plaintext];\n", .{driven(d)});
        for (d.read_by) |s| try w.print("  d{d} -> q{d}s{d} [style=dashed];\n", .{ i, s.quest, s.stage });
        for (d.set_in) |p| {
            for (p.stages) |s| try w.print("  q{d}s{d} -> d{d};\n", .{ s.quest, s.stage, i });
            if (p.stages.len > 0) continue;
            try placed(w, p);
            try w.writeAll(" [label=\"");
            try plain(w, p.name);
            try w.writeAll("\"];\n");
            try placed(w, p);
            try w.print(" -> d{d};\n", .{i});
        }
    };
    try w.writeAll("}\n");
}

/// As a Mermaid flowchart; a stage a quest starts by says so.
pub fn mermaid(w: *Writer, g: *const Graph, options: Options) Writer.Error!void {
    try w.writeAll("flowchart TD\n");
    for (g.quests, 0..) |q, i| {
        try w.print("  subgraph q{d}[\"", .{i});
        try marked(w, q.name);
        try w.writeAll("\"]\n");
        for (q.stages, 0..) |st, k| {
            const c = corners(st.kind);
            try w.print("    q{d}s{d}{s}\"", .{ i, k, c.open });
            try marked(w, st.name);
            try w.writeAll("<br/>");
            try kind(w, st);
            try w.print("{s}\"{s}\n", .{ if (st.starts) ", starts it" else "", c.close });
        }
        try w.writeAll("  end\n");
    }
    for (g.edges, 0..) |e, i| {
        if (said(g.edges[0..i], e)) continue;
        try w.print("  q{d}s{d} {s} q{d}s{d}\n", .{ e.from.quest, e.from.stage, switch (e.how) {
            .after => "-->",
            .reads => "-.->",
            .reached => "-.->|reached|",
            .since => "-.->|since|",
            .before => "-.->|before|",
        }, e.to.quest, e.to.stage });
    }
    if (options.drivers) for (g.drivers, 0..) |d, i| {
        try w.print("  d{d}>\"", .{i});
        try marked(w, d.name);
        try w.print("<br/>{s}\"]\n", .{driven(d)});
        for (d.read_by) |s| try w.print("  d{d} -.-> q{d}s{d}\n", .{ i, s.quest, s.stage });
        for (d.set_in) |p| {
            for (p.stages) |s| try w.print("  q{d}s{d} --> d{d}\n", .{ s.quest, s.stage, i });
            if (p.stages.len > 0) continue;
            try placed(w, p);
            try w.writeAll("[\"");
            try marked(w, p.name);
            try w.print("\"] --> d{d}\n", .{i});
        }
    };
}

// What stands around a stage's words, which is its shape.
fn corners(of: cairn.block.Kind) struct { open: []const u8, close: []const u8 } {
    return switch (of) {
        .stage => .{ .open = "[", .close = "]" },
        .objective => .{ .open = "(", .close = ")" },
        .outcome => .{ .open = "([", .close = "])" },
        .fails => .{ .open = "{{", .close = "}}" },
        .given_up => .{ .open = "[/", .close = "\\]" },
    };
}

// A section or a part, by its place in the story, so one place is one node whatever it sets.
fn placed(w: *Writer, p: graph.Place) Writer.Error!void {
    try w.print("  p{d}", .{p.section.raw()});
    if (p.part) |k| try w.print("_{d}", .{k});
}

// What a stage reads by its name while it comes after it is one line: `after`'s, which stands before it. Two stages may
// be read in two ways, each its own line.
fn said(before: []const graph.Edge, e: graph.Edge) bool {
    if (e.how != .reads) return false;
    var i = before.len;
    // the edges to one stage stand together
    while (i > 0) {
        i -= 1;
        if (!std.meta.eql(before[i].to, e.to)) return false;
        if (before[i].how == .after and std.meta.eql(before[i].from, e.from)) return true;
    }
    return false;
}

fn kind(w: *Writer, st: graph.Stage) Writer.Error!void {
    try w.writeAll(switch (st.kind) {
        .stage => "stage",
        .objective => "objective",
        .outcome => "outcome",
        .fails => "failure",
        .given_up => "given up",
    });
    if (st.optional) try w.writeAll(", optional");
    if (st.live) try w.writeAll(", live");
    if (st.inherited) try w.writeAll(", inherited");
}

fn driven(d: graph.Driver) []const u8 {
    return switch (d.what) {
        .fact => if (d.game) "the game's" else "fact",
        .query => "query",
        .visits => "visits",
    };
}

// A name is letters, digits, `_` and the `.` between two, none of which DOT's quotes read; what the reader refused as a
// name may hold anything, and is written without it.
fn plain(w: *Writer, s: []const u8) Writer.Error!void {
    for (s) |c| try w.writeByte(if (isName(c)) c else '?');
}

// Mermaid reads Markdown in its quotes, where a `_` that does not stand within a word may mean something: it is written
// by its number there.
fn marked(w: *Writer, s: []const u8) Writer.Error!void {
    for (s, 0..) |c, i| {
        const within = i > 0 and i + 1 < s.len and std.ascii.isAlphanumeric(s[i - 1]) and std.ascii.isAlphanumeric(s[i + 1]);
        if (c == '_' and !within) try w.writeAll("#95;") else try w.writeByte(if (isName(c)) c else '?');
    }
}

fn isName(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '.';
}
