//! A story's quests as a graph: each quest's stages, what each comes after
//! and what it reads, across quests too; the facts, the queries and the
//! visits that drive them; and where the story sets those facts. The data a
//! tool draws from; `graph.write` puts it in words, for Graphviz and for
//! Mermaid.
//!
//! It is of the story as written: a stage is there whether or not anything
//! reaches it, which cairn's check says.

const build = @import("graph/build.zig");

pub const write = @import("graph/write.zig");

pub const Graph = build.Graph;
pub const Quest = build.Quest;
pub const Stage = build.Stage;
pub const StageRef = build.StageRef;
pub const Edge = build.Edge;
pub const Driver = build.Driver;
pub const Place = build.Place;
pub const of = build.of;

test {
    _ = write;
    _ = @import("graph/graph_test.zig");
}
