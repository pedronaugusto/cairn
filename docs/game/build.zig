//! The build of a game with quests and time: the game, its story compiled
//! in, and the `riverrun` program its writers run, with the game's
//! vocabulary. The program plays every chapter of the manual, whose stories
//! are installed beside it.

const std = @import("std");
const riverrun = @import("riverrun");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // the story, compiled with cairn and tide in the program that reads it
    const river = b.dependency("riverrun", riverrun.building(b));
    const quests = @import("cairn").compiler(b.dependency("cairn", riverrun.building(b))) orelse return;
    const time = @import("tide").compiler(b.dependency("tide", riverrun.building(b))) orelse return;
    const story = riverrun.addStory(b, river, .{
        .files = &.{b.path("story/main.river")},
        .vocabulary = b.path("src/vocabulary.zig"),
        .packages = &.{
            .{ .name = "cairn-compiler", .module = quests },
            .{ .name = "tide-compiler", .module = time },
        },
    });
    b.installArtifact(story.program);
    b.step("story", "Check the story").dependOn(&story.check.step);

    // the game, which tells it
    const exe = b.addExecutable(.{
        .name = "landing",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "riverrun", .module = b.dependency("riverrun", .{ .target = target, .optimize = optimize }).module("riverrun") },
                .{ .name = "cairn", .module = b.dependency("cairn", .{ .target = target, .optimize = optimize }).module("cairn") },
                .{ .name = "tide", .module = b.dependency("tide", .{ .target = target, .optimize = optimize }).module("tide") },
                .{ .name = "story", .module = story.module },
            },
        }),
    });
    b.installArtifact(exe);
    b.step("run", "Play the game").dependOn(&b.addRunArtifact(exe).step);

    // the manual's stories, each chapter's from the package it is in: zig-out/stories/10, zig-out/mistakes/10
    for ([_][]const u8{ "riverrun", "cairn", "tide" }) |package| for ([_][]const u8{ "stories", "mistakes" }) |folder| {
        b.installDirectory(.{
            .source_dir = b.dependency(package, riverrun.building(b)).path(b.fmt("docs/manual/{s}", .{folder})),
            .install_dir = .prefix,
            .install_subdir = folder,
            .exclude_extensions = &.{".zig"},
        });
    };
}
