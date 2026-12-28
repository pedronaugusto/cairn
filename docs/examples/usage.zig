const std = @import("std");
const cairn = @import("cairn");
const riverrun = @import("riverrun");

/// Runs the story's `errand` as the needles go from the stall to the mill, and writes its journal.
pub fn run(gpa: std.mem.Allocator, story: *const riverrun.story.Story, words: *const riverrun.story.Strings, facts: riverrun.facts.Store, out: *std.Io.Writer) !void {
    const owners: [riverrun.facts.max_scopes]u64 = @splat(0);
    var quests: cairn.Quests = try .init(gpa, story, facts, &riverrun.run.Host.none, &owners, .{});
    defer quests.deinit();
    const errand: cairn.Instance = .{ .quest = quests.questNamed("errand").? };

    // the game changes a fact, and the quest moves on: in the player's coat, then at the mill
    for ([_]u16{ 1, 2 }) |place| {
        try facts.set(story.factNamed("needles").?, .{ .one_of = place });
        for ((try quests.step()).events) |event| if (event.what == .reached) {
            for (event.what.reached.effects) |effect| _ = try riverrun.facts.apply(facts, effect);
        };
        try out.print("{t}\n", .{quests.status(errand)});
    }

    // the journal: what each stage it reached wrote, in order
    var entries: [8]cairn.Entry = undefined;
    for (quests.journal(errand, &entries)) |entry| {
        var texts: [4]riverrun.story.TextId = undefined;
        for (quests.lines(errand.quest, entry.stage, &texts)) |text| {
            try out.print("- {s}\n", .{(try quests.say(words, errand, entry.stage, text, .{})).words});
        }
    }
}
