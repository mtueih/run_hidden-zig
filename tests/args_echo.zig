// SPDX-License-Identifier: MIT
// Copyright (c) 2026 mtueih

//! 集成测试用的参数记录器。
//!
//! 用法：`args_echo [args...]`
//!
//! 把解析后的 args 数组（不包括 args[0]）原样输出到 target_file 中，一行一个。

const std = @import("std");
const build_options = @import("build_options");

const DWORD = u32;
const BOOL = i32;
const LPCWSTR = [*:0]const u16;
const HANDLE = *anyopaque;

const FALSE: BOOL = 0;
const EVENT_MODIFY_STATE: DWORD = 0x0002;

extern "kernel32" fn OpenEventW(dwDesiredAccess: DWORD, bInheritHandle: BOOL, lpName: LPCWSTR) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetEvent(hEvent: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(handle: HANDLE) callconv(.winapi) BOOL;

pub fn main(init: std.process.Init) !void {
    const event_name = std.unicode.utf8ToUtf16LeStringLiteral(build_options.written_event_name);

    // 获取参数数组。
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    // 创建文件。默认截断。
    const file = try std.Io.Dir.cwd().createFile(init.io, build_options.args_record_file_path, .{});
    defer file.close(init.io);

    // 创建用于文件写入的缓冲区，并获取用于文件写入的接口。
    // 集成测试示例中，写入后记录文件的字符数不超过 64，因此缓冲区大小 64 字节即可。
    var buffer: [64]u8 = undefined;
    var file_writer = file.writer(init.io, &buffer);
    const file_out = &file_writer.interface;

    // 遍历参数并写入文件。
    // 跳过 args[0]。
    for (args[1..]) |arg| {
        try file_out.print("{s}\n", .{arg});
    }
    try file_out.flush();

    // 打开“写入完成”事件。
    const event_handle = OpenEventW(EVENT_MODIFY_STATE, FALSE, event_name) orelse return error.OpenEventFailed;
    defer _ = CloseHandle(event_handle);

    // 激活事件，以通知测试程序已完成写入。
    if (SetEvent(event_handle) == FALSE) {
        return error.SetEventFailed;
    }
}
