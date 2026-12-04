// SPDX-License-Identifier: MIT
// Copyright (c) 2026 mtueih

//! CLI 集成测试：验证 `run_hidden` / `run_hidden_wait` 是否原样转发了命令行。
//!
//! 测试思路：调用 cli，传入辅助程序路径和测试用例，让 cli 执行辅助程序，
//! 进而让辅助程序将测试用例参数输出到记录文件中，然后读取记录文件，检查传入用例是否相等，
//! 从而验证 cli 是否正确转发了命令行参数。
//!
//! 读取完参数记录文件后，会删除它，因此它是临时的，但 .gitignore 加入它们更保险。

const std = @import("std");
const build_options = @import("build_options");

const DWORD = u32;
const BOOL = i32;
const LPCWSTR = [*:0]const u16;
const HANDLE = *anyopaque;

const FALSE: BOOL = 0;
const TRUE: BOOL = 1;
const INFINITE: DWORD = 0xffffffff;
const WAIT_OBJECT_0: DWORD = 0x00000000;

extern "kernel32" fn CreateEventW(lpEventAttributes: ?*anyopaque, bManualReset: BOOL, bInitialState: BOOL, lpName: LPCWSTR) callconv(.winapi) ?HANDLE;
extern "kernel32" fn WaitForSingleObject(hHandle: HANDLE, dwMilliseconds: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn CloseHandle(handle: HANDLE) callconv(.winapi) BOOL;

const cases = [_][]const u8{
    "", // 空参数
    " ", // 纯空格
    "\t", // 纯 Tab
    "a b", // 普通字符 + 空格

    "\"\"", // 连续两个引号
    "\"abc", // 引号在开头        → 实际内容: "abc
    "abc\"", // 引号在末尾        → 实际内容: abc"
    "a\"b", // 引号在中间        → 实际内容: a"b

    "\\", // 纯反斜杠（末尾 1 个） → 实际内容: \
    "\\\\", // 纯反斜杠（末尾 2 个） → 实际内容: \\
    "\\a", // 反斜杠开头 + 普通     → 实际内容: \a
    "a\\b", // 反斜杠在中间          → 实际内容: a\b

    "\\\"", // 1 个 \ + 引号（奇数） → 实际内容: \"
    "\\\\\"", // 2 个 \ + 引号（偶数） → 实际内容: \\"

    "abc\"\\", // 引号 + 末尾反斜杠     → 实际内容: abc"\
};

// 命令前缀，cli 调用辅助程序，后传所有 cases。
const cmd_prefix = [_][]const u8{
    build_options.cli_path,
    build_options.helper_path,
};

const cmd_args = cmd_prefix ++ cases;

pub fn main(init: std.process.Init) !void {
    std.debug.print("======== Test For CLI: " ++ build_options.cli_name ++ " ========\n", .{});

    std.debug.print("cli_path: {s}\n", .{build_options.cli_path});
    std.debug.print("helper_path: {s}\n", .{build_options.helper_path});
    std.debug.print("args_record_file_path: {s}\n", .{build_options.args_record_file_path});
    std.debug.print("written_event_name: {s}\n", .{build_options.written_event_name});

    // 创建一个命名事件，辅助程序写入完成后触发，以实现确保辅助程序写入完成后再读取。
    const event_name = std.unicode.utf8ToUtf16LeStringLiteral(build_options.written_event_name);
    const event_handle = CreateEventW(null, TRUE, FALSE, event_name) orelse return error.CreateEventFailed;
    defer _ = CloseHandle(event_handle);

    // 执行进程。
    const result = try std.process.run(init.gpa, init.io, .{ .argv = &cmd_args });
    defer init.gpa.free(result.stdout);
    defer init.gpa.free(result.stderr);

    // 正常情况下，cli 返回 0，其他情况均视为进程执行失败。
    switch (result.term) {
        .exited => |exit_code| {
            if (exit_code != 0) {
                std.debug.print("Error: CLI execution failed, exit code: {d}.\n", .{exit_code});
                return error.CliExecutionFailed;
            }
        },
        else => {
            std.debug.print("Error: CLI execution failed: {any}.\n", .{result.term});
            return error.CliExecutionFailed;
        },
    }

    // 等待辅助程序完成写入。
    std.debug.print("Waiting for the helper program to finish writing...\n", .{});
    const wait_result = WaitForSingleObject(event_handle, INFINITE);
    if (wait_result != WAIT_OBJECT_0) {
        return error.WaitFailed;
    }
    std.debug.print("The helper program has finished writing.\n", .{});

    // 一次性读取整个文件内容。
    const content = try std.Io.Dir.cwd().readFileAlloc(init.io, build_options.args_record_file_path, init.gpa, .unlimited);
    defer init.gpa.free(content);

    // 尝试删除文件，删除失败无关紧要。
    std.Io.Dir.cwd().deleteFile(init.io, build_options.args_record_file_path) catch {};

    // 按行切分，辅助程序固定使用 '\n' 换行符。
    var lines = std.mem.splitScalar(u8, content, '\n');

    var mismatch_count: u8 = 0;
    for (cases) |case| {
        const line = lines.next() orelse break;

        if (!std.mem.eql(u8, line, case)) {
            mismatch_count += 1;

            std.debug.print("Mismatch: [{s}] is not equal to [{s}].\n", .{ line, case });
        }
    }

    if (mismatch_count > 0) {
        std.debug.print("Test failed: {d} examples, {d} mismatches.\n", .{ cases.len, mismatch_count });
        return error.TestFailed;
    } else {
        std.debug.print("Test passed: All {d} examples matched.\n", .{cases.len});
    }
}
