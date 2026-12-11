//! Obtains or switches Input Method open status in Windows.
//!
//! Size-oriented port for Zig 0.17: avoids std.log / std.Io / std.fmt, which pull
//! in std.Io.Threaded and compiler-rt (memcpy/memset) and grow the binary to
//! hundreds of KiB.

const std = @import("std");
const win = std.os.windows;

/// The default panic handler pulls in std.Io.Threaded (hundreds of KiB), so
/// release builds just trap on panic.
pub const panic = if (@import("builtin").mode == .debug)
    std.debug.FullPanic(std.debug.defaultPanic)
else
    std.debug.no_panic;

const WM_IME_CONTROL = 0x0283;
const IMC_GETOPENSTATUS = 0x0005;
const IMC_SETOPENSTATUS = 0x0006;

const PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;

const VK_IME_ON = 0x16;
const VK_IME_OFF = 0x1A;
const VK_ESCAPE = 0x1B;
const VK_LWIN = 0x5B;
const VK_RWIN = 0x5C;
const VK_F10 = 0x79;
const VK_LSHIFT = 0xA0;
const VK_RSHIFT = 0xA1;
const VK_LCONTROL = 0xA2;
const VK_RCONTROL = 0xA3;
const VK_LMENU = 0xA4;
const VK_RMENU = 0xA5;

const KEYEVENTF_EXTENDEDKEY = 0x0001;
const KEYEVENTF_KEYUP = 0x0002;
const KEYEVENTF_UNICODE = 0x0004;
const KEYEVENTF_SCANCODE = 0x0008;

const INPUT_MOUSE = 0;
const INPUT_KEYBOARD = 1;
const INPUT_HARDWARE = 2;

const STD_OUTPUT_HANDLE: win.DWORD = @bitCast(@as(i32, -11));
const STD_ERROR_HANDLE: win.DWORD = @bitCast(@as(i32, -12));

// Removed from std.os.windows in Zig 0.16.
const WPARAM = usize;
const LRESULT = isize;
const RECT = extern struct { left: win.LONG = 0, top: win.LONG = 0, right: win.LONG = 0, bottom: win.LONG = 0 };

const GUITHREADINFO = extern struct {
    cbSize: win.DWORD = @sizeOf(GUITHREADINFO),
    flags: win.DWORD = 0,
    hwndActive: ?win.HWND = null,
    hwndFocus: ?win.HWND = null,
    hwndCapture: ?win.HWND = null,
    hwndMenuOwner: ?win.HWND = null,
    hwndMoveSize: ?win.HWND = null,
    hwndCaret: ?win.HWND = null,
    rcCaret: RECT = .{},
};

const MOUSEINPUT = extern struct {
    dx: win.LONG,
    dy: win.LONG,
    mouseData: win.DWORD,
    dwFlags: win.DWORD,
    time: win.DWORD,
    dwExtraInfo: win.ULONG_PTR,
};

const KEYBDINPUT = extern struct {
    wVk: win.WORD,
    wScan: win.WORD = 0,
    dwFlags: win.DWORD = 0,
    time: win.DWORD = 0,
    dwExtraInfo: win.ULONG_PTR = 0,
};

const HARDWAREINPUT = extern struct {
    uMsg: win.DWORD,
    wParamL: win.WORD,
    wParamH: win.WORD,
};

const INPUT = extern struct {
    type: win.DWORD,
    u: extern union {
        mi: MOUSEINPUT,
        ki: KEYBDINPUT,
        hi: HARDWAREINPUT,
    },

    fn key(vk: win.WORD, flags: win.DWORD) INPUT {
        return .{ .type = INPUT_KEYBOARD, .u = .{ .ki = .{ .wVk = vk, .dwFlags = flags } } };
    }
};

extern "kernel32" fn GetStdHandle(nStdHandle: win.DWORD) callconv(.winapi) ?win.HANDLE;
extern "kernel32" fn WriteFile(hFile: ?win.HANDLE, lpBuffer: [*]const u8, nNumberOfBytesToWrite: win.DWORD, lpNumberOfBytesWritten: ?*win.DWORD, lpOverlapped: ?*anyopaque) callconv(.winapi) win.BOOL;
extern "kernel32" fn OpenProcess(dwDesiredAccess: win.DWORD, bInheritHandle: win.BOOL, dwProcessId: win.DWORD) callconv(.winapi) ?win.HANDLE;
extern "kernel32" fn QueryFullProcessImageNameW(hProcess: win.HANDLE, dwFlags: win.DWORD, lpExeName: [*]u16, lpdwSize: *win.DWORD) callconv(.winapi) win.BOOL;
extern "user32" fn GetWindowThreadProcessId(hWnd: win.HWND, lpdwProcessId: ?*win.DWORD) callconv(.winapi) win.DWORD;
extern "user32" fn GetGUIThreadInfo(idThread: win.DWORD, pgui: *GUITHREADINFO) callconv(.winapi) win.BOOL;
extern "user32" fn SendMessageW(hWnd: win.HWND, Msg: win.UINT, wParam: WPARAM, lParam: win.LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn SendInput(cInputs: win.UINT, pInputs: [*]const INPUT, cbSize: c_int) callconv(.winapi) win.UINT;
extern "imm32" fn ImmGetDefaultIMEWnd(hWnd: win.HWND) callconv(.winapi) ?win.HWND;

noinline fn writeAll(std_handle: win.DWORD, bytes: []const u8) void {
    var written: win.DWORD = undefined;
    _ = WriteFile(GetStdHandle(std_handle), bytes.ptr, @intCast(bytes.len), &written, null);
}

fn writeDecimal(std_handle: win.DWORD, value: u32) void {
    var buf: [10]u8 = undefined;
    var i: usize = buf.len;
    var v = value;
    while (true) {
        i -= 1;
        buf[i] = @intCast('0' + v % 10);
        v /= 10;
        if (v == 0) break;
    }
    writeAll(std_handle, buf[i..]);
}

/// Prints "error: <what> failed: err=<GetLastError()>" to stderr.
noinline fn fail(what: []const u8) error{Failed} {
    const code = win.GetLastError();
    writeAll(STD_ERROR_HANDLE, "error: ");
    writeAll(STD_ERROR_HANDLE, what);
    writeAll(STD_ERROR_HANDLE, " failed: err=");
    writeDecimal(STD_ERROR_HANDLE, @backingInt(code));
    writeAll(STD_ERROR_HANDLE, "\n");
    return error.Failed;
}

fn imGetFocus() !win.HWND {
    var gui: GUITHREADINFO = .{};
    if (GetGUIThreadInfo(0, &gui) == .FALSE) return fail("GetGUIThreadInfo");
    return gui.hwndFocus orelse {
        writeAll(STD_ERROR_HANDLE, "error: hwndFocus is null\n");
        return error.Failed;
    };
}

fn imIsVSCode(hWnd: win.HWND) !bool {
    var pid: win.DWORD = 0;
    if (GetWindowThreadProcessId(hWnd, &pid) == 0) return fail("GetWindowThreadProcessId");
    const process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, .FALSE, pid) orelse return fail("OpenProcess");
    defer win.CloseHandle(process);

    var buf: [1024]u16 = undefined;
    var len: win.DWORD = buf.len;
    if (QueryFullProcessImageNameW(process, 0, &buf, &len) == .FALSE) return fail("QueryFullProcessImageName");
    return std.mem.endsWith(u16, buf[0..len], std.unicode.utf8ToUtf16LeStringLiteral("\\Code.exe"));
}

fn imGetWindow() !win.HWND {
    return ImmGetDefaultIMEWnd(try imGetFocus()) orelse fail("ImmGetDefaultIMEWnd");
}

fn imControl(hWnd: win.HWND, wParam: WPARAM, lParam: win.LPARAM) !LRESULT {
    // SendMessage does not clear the last error on success.
    win.teb().LastErrorValue = .SUCCESS;
    const r = SendMessageW(hWnd, WM_IME_CONTROL, wParam, lParam);
    if (win.GetLastError() != .SUCCESS) return fail("SendMessage");
    return r;
}

fn imSendInput(inputs: []const INPUT) !void {
    if (SendInput(@intCast(inputs.len), inputs.ptr, @sizeOf(INPUT)) != inputs.len) return fail("SendInput");
}

fn imGetStatus() bool {
    const hWnd = imGetWindow() catch return false;
    return (imControl(hWnd, IMC_GETOPENSTATUS, 0) catch 0) != 0;
}

fn imOff() !void {
    _ = try imControl(try imGetWindow(), IMC_SETOPENSTATUS, 0);
}

fn imOn() !void {
    try imSendInput(&.{
        // Release modifier keys first.
        .key(VK_LSHIFT, KEYEVENTF_KEYUP),
        .key(VK_RSHIFT, KEYEVENTF_KEYUP),
        .key(VK_LCONTROL, KEYEVENTF_KEYUP),
        .key(VK_RCONTROL, KEYEVENTF_KEYUP),
        .key(VK_IME_ON, 0),
        .key(VK_IME_ON, KEYEVENTF_KEYUP),
    });
    // Work around a display issue in VSCodeVim after opening IM.
    if (try imIsVSCode(try imGetFocus())) {
        try imSendInput(&.{
            .key(VK_LSHIFT, 0),
            .key(VK_F10, 0),
            .key(VK_F10, KEYEVENTF_KEYUP),
            .key(VK_LSHIFT, KEYEVENTF_KEYUP),
            .key(VK_ESCAPE, 0),
            .key(VK_ESCAPE, KEYEVENTF_KEYUP),
        });
    }
}

/// Returns the first UTF-16 code unit of the first argument, or null if there is none.
/// argv[0] is skipped with the same rule as CommandLineToArgvW.
fn firstArgChar(cmd_line: []const u16) ?u16 {
    var i: usize = 0;
    if (cmd_line.len > 0 and cmd_line[0] == '"') {
        i = 1;
        while (i < cmd_line.len and cmd_line[i] != '"') i += 1;
        i += 1;
    } else {
        while (i < cmd_line.len and cmd_line[i] != ' ' and cmd_line[i] != '\t') i += 1;
    }
    while (i < cmd_line.len and (cmd_line[i] == ' ' or cmd_line[i] == '\t')) i += 1;
    if (i < cmd_line.len and cmd_line[i] == '"') i += 1;
    return if (i < cmd_line.len) cmd_line[i] else null;
}

fn run(cmd_line: []const u16) !void {
    const arg = firstArgChar(cmd_line) orelse {
        writeAll(STD_OUTPUT_HANDLE, if (imGetStatus()) "1\n" else "0\n");
        return;
    };
    switch (arg) {
        '0' => try imOff(),
        '1' => try imOn(),
        else => {
            writeAll(STD_ERROR_HANDLE, "error: invalid parameter\n");
            return error.InvalidParameter;
        },
    }
}

pub fn main(init: std.process.Init.Minimal) u8 {
    run(init.args.vector) catch return 1;
    return 0;
}
