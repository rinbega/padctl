const std = @import("std");
const compat_io = @import("compat_io");
const builtin = @import("builtin");
const linux = std.os.linux;
const posix = std.posix;

pub const path = std.fs.path;
pub const max_path_bytes = std.Io.Dir.max_path_bytes;
pub const max_name_bytes = std.Io.Dir.max_name_bytes;

var runtime_io: ?std.Io = null;

pub fn init(io: std.Io) void {
    runtime_io = io;
}

pub fn currentIo() std.Io {
    if (comptime builtin.is_test) return std.testing.io;
    return runtime_io orelse @panic("compat fs used before initialization");
}

pub const Stat = struct {
    size: u64,
    mode: u32,
    kind: std.Io.File.Kind,
    mtime: i128,
};

fn modeFromPermissions(permissions: std.Io.File.Permissions) u32 {
    const P = @TypeOf(permissions);
    if (comptime @hasDecl(P, "toMode")) {
        return @intCast(permissions.toMode());
    }
    return 0;
}

fn statFromIo(st: std.Io.File.Stat) Stat {
    return .{
        .size = st.size,
        .mode = modeFromPermissions(st.permissions),
        .kind = st.kind,
        .mtime = st.mtime.nanoseconds,
    };
}

pub const File = struct {
    inner: std.Io.File,
    handle: posix.fd_t,

    pub fn stdout() File {
        return wrapFile(std.Io.File.stdout());
    }

    pub fn stderr() File {
        return wrapFile(std.Io.File.stderr());
    }

    pub fn stdin() File {
        return wrapFile(std.Io.File.stdin());
    }

    pub fn close(self: File) void {
        self.inner.close(currentIo());
    }

    pub fn write(self: File, bytes: []const u8) !usize {
        return compat_io.writeFd(self.inner.handle, bytes);
    }

    pub fn writeAll(self: File, bytes: []const u8) !void {
        var written: usize = 0;
        while (written < bytes.len) {
            written += try self.write(bytes[written..]);
        }
    }

    pub fn read(self: File, buffer: []u8) !usize {
        return posix.read(self.inner.handle, buffer);
    }

    pub fn readAll(self: File, buffer: []u8) !usize {
        var total: usize = 0;
        while (total < buffer.len) {
            const n = try self.read(buffer[total..]);
            if (n == 0) break;
            total += n;
        }
        return total;
    }

    pub fn readToEndAlloc(self: File, allocator: std.mem.Allocator, max_bytes: usize) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);

        var buf: [4096]u8 = undefined;
        while (true) {
            const n = try self.read(&buf);
            if (n == 0) break;
            if (out.items.len + n > max_bytes) return error.StreamTooLong;
            try out.appendSlice(allocator, buf[0..n]);
        }
        return out.toOwnedSlice(allocator);
    }

    pub fn stat(self: File) !Stat {
        return statFromIo(try self.inner.stat(currentIo()));
    }

    pub fn seekTo(self: File, offset: u64) !void {
        const rc = linux.lseek(self.inner.handle, @intCast(offset), linux.SEEK.SET);
        if (linux.errno(rc) != .SUCCESS) return error.Unseekable;
    }

    pub fn getEndPos(self: File) !u64 {
        return (try self.stat()).size;
    }

    pub fn chmod(self: File, mode: u32) !void {
        const rc = linux.fchmod(self.inner.handle, @intCast(mode));
        if (linux.errno(rc) != .SUCCESS) return error.AccessDenied;
    }

    pub fn sync(self: File) !void {
        while (true) {
            switch (linux.errno(linux.fsync(self.inner.handle))) {
                .SUCCESS => return,
                .INTR => continue,
                .BADF => return error.BadFileDescriptor,
                .INVAL => return error.InvalidArgument,
                .IO => return error.InputOutput,
                .ROFS => return error.ReadOnlyFileSystem,
                else => return error.Unexpected,
            }
        }
    }

    pub fn writer(self: File, buffer: []u8) std.Io.File.Writer {
        return self.inner.writer(currentIo(), buffer);
    }
};

fn wrapFile(inner: std.Io.File) File {
    return .{ .inner = inner, .handle = inner.handle };
}

pub const Dir = struct {
    inner: std.Io.Dir,
    fd: posix.fd_t,

    pub const MakeError = anyerror;
    pub const OpenError = std.Io.Dir.OpenError;
    pub const OpenOptions = std.Io.Dir.OpenOptions;
    pub const OpenFileOptions = std.Io.Dir.OpenFileOptions;
    pub const CreateFileOptions = std.Io.Dir.CreateFileOptions;
    pub const WriteFileOptions = std.Io.Dir.WriteFileOptions;
    pub const Entry = std.Io.Dir.Entry;

    pub fn close(self: Dir) void {
        self.inner.close(currentIo());
    }

    pub fn openDir(self: Dir, sub_path: []const u8, options: OpenOptions) !Dir {
        return wrapDir(try self.inner.openDir(currentIo(), sub_path, options));
    }

    pub fn openFile(self: Dir, sub_path: []const u8, options: OpenFileOptions) !File {
        return wrapFile(try self.inner.openFile(currentIo(), sub_path, options));
    }

    pub fn createFile(self: Dir, sub_path: []const u8, options: CreateFileOptions) !File {
        return wrapFile(try self.inner.createFile(currentIo(), sub_path, options));
    }

    pub fn writeFile(self: Dir, options: WriteFileOptions) !void {
        return self.inner.writeFile(currentIo(), options);
    }

    pub fn readFileAlloc(self: Dir, allocator: std.mem.Allocator, sub_path: []const u8, limit: usize) ![]u8 {
        return self.inner.readFileAlloc(currentIo(), sub_path, allocator, .limited(limit));
    }

    pub fn access(self: Dir, sub_path: []const u8, options: std.Io.Dir.AccessOptions) !void {
        return self.inner.access(currentIo(), sub_path, options);
    }

    pub fn statFile(self: Dir, sub_path: []const u8) !Stat {
        return statFromIo(try self.inner.statFile(currentIo(), sub_path, .{}));
    }

    pub fn makePath(self: Dir, sub_path: []const u8) !void {
        return self.inner.createDirPath(currentIo(), sub_path);
    }

    pub fn realpathAlloc(self: Dir, allocator: std.mem.Allocator, sub_path: []const u8) ![]u8 {
        return self.inner.realPathFileAlloc(currentIo(), sub_path, allocator);
    }

    pub fn iterate(self: Dir) Iterator {
        return .{ .inner = self.inner.iterate() };
    }

    pub fn walk(self: Dir, allocator: std.mem.Allocator) !Walker {
        return .{ .inner = try self.inner.walk(allocator) };
    }
};

fn wrapDir(inner: std.Io.Dir) Dir {
    return .{ .inner = inner, .fd = inner.handle };
}

pub const Iterator = struct {
    inner: std.Io.Dir.Iterator,

    pub fn next(self: *Iterator) !?std.Io.Dir.Entry {
        return self.inner.next(currentIo());
    }
};

pub const Walker = struct {
    inner: std.Io.Dir.Walker,

    pub const Entry = struct {
        dir: Dir,
        basename: [:0]const u8,
        path: [:0]const u8,
        kind: std.Io.File.Kind,
    };

    pub fn next(self: *Walker) !?Entry {
        const entry = try self.inner.next(currentIo()) orelse return null;
        return .{
            .dir = wrapDir(entry.dir),
            .basename = entry.basename,
            .path = entry.path,
            .kind = entry.kind,
        };
    }

    pub fn deinit(self: *Walker) void {
        self.inner.deinit();
    }
};

pub fn cwd() Dir {
    return wrapDir(std.Io.Dir.cwd());
}

pub fn openDirAbsolute(absolute_path: []const u8, options: std.Io.Dir.OpenOptions) !Dir {
    return wrapDir(try std.Io.Dir.openDirAbsolute(currentIo(), absolute_path, options));
}

pub fn openFileAbsolute(absolute_path: []const u8, options: std.Io.Dir.OpenFileOptions) !File {
    return wrapFile(try std.Io.Dir.openFileAbsolute(currentIo(), absolute_path, options));
}

pub fn createFileAbsolute(absolute_path: []const u8, options: std.Io.Dir.CreateFileOptions) !File {
    return wrapFile(try std.Io.Dir.createFileAbsolute(currentIo(), absolute_path, options));
}

pub fn makeDirAbsolute(absolute_path: []const u8) !void {
    return std.Io.Dir.createDirAbsolute(currentIo(), absolute_path, .default_dir);
}

pub fn accessAbsolute(absolute_path: []const u8, options: std.Io.Dir.AccessOptions) !void {
    return std.Io.Dir.accessAbsolute(currentIo(), absolute_path, options);
}

pub fn deleteFileAbsolute(absolute_path: []const u8) !void {
    return std.Io.Dir.deleteFileAbsolute(currentIo(), absolute_path);
}

pub fn deleteTreeAbsolute(absolute_path: []const u8) !void {
    return std.Io.Dir.cwd().deleteTree(currentIo(), absolute_path);
}

pub fn renameAbsolute(old_path: []const u8, new_path: []const u8) !void {
    return std.Io.Dir.renameAbsolute(old_path, new_path, currentIo());
}

pub fn readLinkAbsolute(absolute_path: []const u8, buffer: []u8) ![]u8 {
    const n = try std.Io.Dir.readLinkAbsolute(currentIo(), absolute_path, buffer);
    return buffer[0..n];
}

pub fn selfExePathAlloc(allocator: std.mem.Allocator) ![]u8 {
    var buf: [max_path_bytes]u8 = undefined;
    const path_slice = try readLinkAbsolute("/proc/self/exe", &buf);
    return allocator.dupe(u8, path_slice);
}
