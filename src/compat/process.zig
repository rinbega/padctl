const std = @import("std");
const compat_fs = @import("compat_fs");

var runtime_args: ?std.process.Args = null;

pub fn init(init_data: std.process.Init) void {
    runtime_args = init_data.minimal.args;
}

pub fn argsWithAllocator(allocator: std.mem.Allocator) !std.process.Args.Iterator {
    const args = runtime_args orelse return error.ProcessArgsNotInitialized;
    return std.process.Args.Iterator.initAllocator(args, allocator);
}

pub fn getCwdAlloc(allocator: std.mem.Allocator) ![]u8 {
    return std.process.currentPathAlloc(compat_fs.currentIo(), allocator);
}

pub const Child = struct {
    argv: []const []const u8,
    allocator: std.mem.Allocator,
    stdin_behavior: StdIo = .Inherit,
    stdout_behavior: StdIo = .Inherit,
    stderr_behavior: StdIo = .Inherit,
    inner: ?std.process.Child = null,
    stdin: ?compat_fs.File = null,
    stdout: ?compat_fs.File = null,
    stderr: ?compat_fs.File = null,

    pub const StdIo = enum { Inherit, Ignore, Pipe };

    pub const Term = union(enum) {
        Exited: u8,
        Signal: u32,
        Stopped: u32,
        Unknown: u32,
    };

    pub const RunResult = struct {
        term: Term,
        stdout: []u8,
        stderr: []u8,
    };

    pub const RunOptions = struct {
        allocator: std.mem.Allocator,
        argv: []const []const u8,
        max_output_bytes: usize = 50 * 1024,
    };

    pub fn init(argv: []const []const u8, allocator: std.mem.Allocator) Child {
        return .{ .argv = argv, .allocator = allocator };
    }

    fn toNewStdIo(behavior: StdIo) std.process.SpawnOptions.StdIo {
        return switch (behavior) {
            .Inherit => .inherit,
            .Ignore => .ignore,
            .Pipe => .pipe,
        };
    }

    fn convertTerm(term: std.process.Child.Term) Term {
        return switch (term) {
            .exited => |code| .{ .Exited = code },
            .signal => |sig| .{ .Signal = @intFromEnum(sig) },
            .stopped => |sig| .{ .Stopped = @intFromEnum(sig) },
            .unknown => |code| .{ .Unknown = code },
        };
    }

    pub fn spawn(self: *Child) !void {
        const child = try std.process.spawn(compat_fs.currentIo(), .{
            .argv = self.argv,
            .stdin = toNewStdIo(self.stdin_behavior),
            .stdout = toNewStdIo(self.stdout_behavior),
            .stderr = toNewStdIo(self.stderr_behavior),
        });
        if (child.stdin) |f| self.stdin = .{ .inner = f, .handle = f.handle };
        if (child.stdout) |f| self.stdout = .{ .inner = f, .handle = f.handle };
        if (child.stderr) |f| self.stderr = .{ .inner = f, .handle = f.handle };
        self.inner = child;
    }

    pub fn wait(self: *Child) !Term {
        var child = self.inner orelse return error.ProcessNotStarted;
        const term = try child.wait(compat_fs.currentIo());
        self.inner = null;
        return convertTerm(term);
    }

    pub fn spawnAndWait(self: *Child) !Term {
        try self.spawn();
        return self.wait();
    }

    pub fn kill(self: *Child) void {
        if (self.inner) |*child| child.kill(compat_fs.currentIo());
        self.inner = null;
    }

    pub fn run(options: RunOptions) !RunResult {
        const result = try std.process.run(options.allocator, compat_fs.currentIo(), .{
            .argv = options.argv,
            .stdout_limit = .limited(options.max_output_bytes),
            .stderr_limit = .limited(options.max_output_bytes),
        });
        return .{
            .term = convertTerm(result.term),
            .stdout = result.stdout,
            .stderr = result.stderr,
        };
    }
};
