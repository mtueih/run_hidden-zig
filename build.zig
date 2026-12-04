// SPDX-License-Identifier: MIT
// Copyright (c) 2026 mtueih

//! 此项目只支持 Windows 平台，在非 Windows 平台上，会直接 panic，什么都不会执行。
//!
//! 与测试相关的构建操作，仅在 zig build tests 时，才会执行，
//! 执行 zig build，只会执行 cli 相关的构建操作。
//! cli 可执行程序的构建，仅在非 debug 模式下，构建为 GUI 程序以隐藏自身窗口，
//! 其余模式则正常构建为控制台程序。
//! 选项 strip 用于控制 cli 构建产物是否剥离调试信息，和不生产调试文件，
//! 其默认值在 debug 模式下为 false，在其余模式下为 true，这一点与 zig 默认行为有所不同。
//!
//! 执行 zig build tests 时，会自动先构建 cli。
//! 执行 zig build tests 会自动构建相关产物，并运行所有测试。
//! 测试相关的可执行文件全部固定使用 debug 模式构建以加快编译速度。

const std = @import("std");

/// CLI 目标类型。存储不同 CLI 之间的差异信息。
const Cli = struct {
    name: []const u8,
    is_wait_mode: bool,
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    if (target.result.os.tag != .windows) @panic("run_hidden only supports Windows targets.");

    // 本项目主要使用两种构建模式：开发阶段用 Debug（不带参数时的默认值），
    // 发布用 ReleaseFast（zig build -Doptimize=ReleaseFast，本工具的性质决定速度比体积更重要）。
    // 其他模式（如 ReleaseSmall）同样可用。
    const optimize = b.standardOptimizeOption(.{});

    // Zig 默认行为：除 ReleaseSmall 外所有构建模式都会生成 .pdb 调试符号文件并安装到 zig-out/bin，
    // 并且生成的二进制文件会包含调试信息。发布模式一般不需要这些，对于此项目而言，只有 debug 模式下才需要它们。
    // 因此增加 strip 选项，表示是否剥离调试信息和不生成调试符号文件，
    // 其默认值，在 debug 下为 false，表示不剥离，其他模式下则为 true，表示剥离。
    const strip = b.option(bool, "strip", "Remove debug info and do not emit PDB files.") orelse
        (optimize != .debug);

    // 定义两个 CLI 目标，通过编译期选项控制不同的行为。
    const clis = [_]Cli{
        .{ .name = "run_hidden", .is_wait_mode = false },
        .{ .name = "run_hidden_wait", .is_wait_mode = true },
    };

    // 定义一个 step，用于运行所有测试。
    const tests_step = b.step("tests", "Run all tests.");

    for (clis) |cli| {
        // 定义 CLI 可执行文件。
        const cli_exe = b.addExecutable(.{
            .name = cli.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/main.zig"),
                .target = target,
                .optimize = optimize,
                // 由于自定义启动代码，绕过了 TLS 的初始化，而默认情况下，zig 默认的 panic handler
                // 依赖 TLS 初始化的产物，导致编译报符号未声明错误，而显式声明为单线程，可以避免对产物的依赖。
                .single_threaded = true,
                .strip = strip,
            }),
        });

        // 传递编译期常量/选项，可执行文件名（用于打印错误消息）与是否等待（控制不同行为）。
        const cli_opts = b.addOptions();

        cli_opts.addOption([]const u8, "cli_name", cli.name);
        cli_opts.addOption(bool, "is_wait_mode", cli.is_wait_mode);

        cli_exe.root_module.addOptions("build_options", cli_opts);

        // 非 debug 模式下，可执行文件均编译为 GUI 程序以隐藏自身控制台窗口。
        if (optimize != .debug) {
            cli_exe.subsystem = .windows;
        }

        // 定义安装目标。
        b.installArtifact(cli_exe);

        // 定义测试辅助程序（参数记录器）。
        const helper_exe = b.addExecutable(.{
            .name = b.fmt("helper-{s}", .{cli.name}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/args_echo.zig"),
                .target = target,
                // 辅助程序始终使用 debug 模式构建，以加快编译速度。
                .optimize = .debug,
            }),
        });

        // 两个 cli 的测试可能会并行跑，因此需要分别使用两套测试/辅助程序来避免冲突。

        // 测试程序与辅助程序需要共享一个信息，就是参数记录文件的路径，在构建系统中统一指定。
        const args_record_file_path = b.fmt("tests\\args_record-{s}.txt", .{cli.name});

        // 辅助程序与测试程序需要通过 Windows 命名事件，来传递测试程序已完成写入的信号，
        // 为避免冲突，分别使用两个不同的事件名称，
        // 并且，测试程序和辅助程序的事件名称要一致，为了统一管理，在构建系统中指定。
        const written_event_name = b.fmt("{s}-ArgsRecordWrittenEvent", .{cli.name});

        // 传递编译期常量/选项给辅助程序。
        const helper_opts = b.addOptions();

        helper_opts.addOption([]const u8, "args_record_file_path", args_record_file_path);
        helper_opts.addOption([]const u8, "written_event_name", written_event_name);

        helper_exe.root_module.addOptions("build_options", helper_opts);

        // 定义配套测试程序可执行文件。
        const test_exe = b.addExecutable(.{
            .name = b.fmt("test-{s}", .{cli.name}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/cli_test.zig"),
                .target = target,
                // 测试程序始终使用 debug 模式构建，以加快编译速度。
                .optimize = .debug,
            }),
        });

        // 传递编译期选项/常量给测试程序。
        const test_opts = b.addOptions();

        test_opts.addOption([]const u8, "cli_name", cli.name);
        test_opts.addOptionPath("cli_path", cli_exe.getEmittedBin());
        test_opts.addOptionPath("helper_path", helper_exe.getEmittedBin());
        test_opts.addOption([]const u8, "args_record_file_path", args_record_file_path);
        test_opts.addOption([]const u8, "written_event_name", written_event_name);

        test_exe.root_module.addOptions("build_options", test_opts);

        // 定义运行工件，依赖 cli 和辅助程序。
        const run_test = b.addRunArtifact(test_exe);

        run_test.step.dependOn(&cli_exe.step);
        run_test.step.dependOn(&helper_exe.step);

        // 将运行工件添加到 tests step 的依赖中。
        tests_step.dependOn(&run_test.step);
    }
}
