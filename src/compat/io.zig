const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;

pub const Writer = std.Io.Writer;

pub const Mutex = struct {
    inner: std.Io.Mutex = .init,

    pub fn lock(self: *Mutex) void {
        self.inner.lockUncancelable(std.Options.debug_io);
    }

    pub fn unlock(self: *Mutex) void {
        self.inner.unlock(std.Options.debug_io);
    }
};

pub const FixedBufferStream = struct {
    stream_writer: std.Io.Writer,

    pub fn writer(self: *FixedBufferStream) *std.Io.Writer {
        return &self.stream_writer;
    }

    pub fn getWritten(self: *const FixedBufferStream) []const u8 {
        return self.stream_writer.buffer[0..self.stream_writer.end];
    }

    pub fn reset(self: *FixedBufferStream) void {
        self.stream_writer.end = 0;
    }
};

pub fn fixedBufferStream(buffer: []u8) FixedBufferStream {
    return .{ .stream_writer = .fixed(buffer) };
}

pub fn writeFd(fd: posix.fd_t, bytes: []const u8) !usize {
    while (true) {
        const rc = linux.write(fd, bytes.ptr, bytes.len);
        switch (posix.errno(rc)) {
            .SUCCESS => return rc,
            .INTR => continue,
            .AGAIN => return error.WouldBlock,
            .BADF => return error.NotOpenForWriting,
            .DESTADDRREQ => return error.DestinationAddressRequired,
            .DQUOT => return error.DiskQuota,
            .FBIG => return error.FileTooBig,
            .INVAL => return error.InvalidArgument,
            .IO => return error.InputOutput,
            .NOSPC => return error.NoSpaceLeft,
            .PERM => return error.AccessDenied,
            .PIPE => return error.BrokenPipe,
            .FAULT => unreachable,
            else => |err| return posix.unexpectedErrno(err),
        }
    }
}

pub fn trimLeft(comptime T: type, slice: []const T, values_to_strip: []const T) []const T {
    var begin: usize = 0;
    while (begin < slice.len and std.mem.indexOfScalar(T, values_to_strip, slice[begin]) != null) {
        begin += 1;
    }
    return slice[begin..];
}

pub fn trimRight(comptime T: type, slice: []const T, values_to_strip: []const T) []const T {
    var end = slice.len;
    while (end > 0 and std.mem.indexOfScalar(T, values_to_strip, slice[end - 1]) != null) {
        end -= 1;
    }
    return slice[0..end];
}

pub fn randomBytes(buffer: []u8) void {
    var filled: usize = 0;
    while (filled < buffer.len) {
        const rc = linux.getrandom(buffer[filled..].ptr, buffer.len - filled, 0);
        switch (linux.errno(rc)) {
            .SUCCESS => filled += rc,
            .INTR => continue,
            else => {
                var seed = nanoTimestamp();
                for (buffer[filled..]) |*b| {
                    seed = seed *% 6364136223846793005 +% 1442695040888963407;
                    b.* = @truncate(@as(u128, @bitCast(seed)) >> 56);
                }
                return;
            },
        }
    }
}

pub fn closeFd(fd: posix.fd_t) void {
    while (true) {
        switch (posix.errno(linux.close(fd))) {
            .SUCCESS => return,
            .INTR => continue,
            else => return,
        }
    }
}

pub fn timerfdCreate(clockid: linux.timerfd_clockid_t, flags: linux.TFD) !posix.fd_t {
    const rc = linux.timerfd_create(clockid, flags);
    switch (posix.errno(rc)) {
        .SUCCESS => return @intCast(rc),
        .INVAL => return error.InvalidArgument,
        .MFILE => return error.ProcessFdQuotaExceeded,
        .NFILE => return error.SystemFdQuotaExceeded,
        .NODEV, .NOMEM => return error.SystemResources,
        else => |err| return posix.unexpectedErrno(err),
    }
}

pub fn sleep(nanoseconds: u64) void {
    var remaining = linux.timespec{
        .sec = @intCast(nanoseconds / std.time.ns_per_s),
        .nsec = @intCast(nanoseconds % std.time.ns_per_s),
    };
    while (true) {
        switch (posix.errno(linux.nanosleep(&remaining, &remaining))) {
            .SUCCESS => return,
            .INTR => continue,
            else => return,
        }
    }
}

pub fn nanoTimestamp() i128 {
    const ts = clockGettime(.MONOTONIC) catch return 0;
    return @as(i128, ts.sec) * std.time.ns_per_s + ts.nsec;
}

pub fn clockGettime(clockid: linux.clockid_t) !linux.timespec {
    var ts: linux.timespec = undefined;
    switch (posix.errno(linux.clock_gettime(clockid, &ts))) {
        .SUCCESS => return ts,
        .INVAL => return error.InvalidArgument,
        else => |err| return posix.unexpectedErrno(err),
    }
}

pub fn milliTimestamp() i64 {
    return @intCast(@divTrunc(nanoTimestamp(), std.time.ns_per_ms));
}

pub fn timestamp() i64 {
    const ts = clockGettime(.REALTIME) catch return 0;
    return @intCast(ts.sec);
}

pub fn getenv(name: [:0]const u8) ?[]const u8 {
    const value = std.c.getenv(name.ptr) orelse return null;
    return std.mem.sliceTo(value, 0);
}

pub fn geteuid() linux.uid_t {
    return linux.geteuid();
}

pub fn isatty(fd: posix.fd_t) bool {
    return std.c.isatty(fd) != 0;
}

pub const FdStat = struct {
    nlink: u64,
    size: u64,
};

pub fn fstat(fd: posix.fd_t) !FdStat {
    var stx = std.mem.zeroes(linux.Statx);
    while (true) {
        switch (linux.errno(linux.statx(fd, "", linux.AT.EMPTY_PATH, .{ .SIZE = true, .NLINK = true }, &stx))) {
            .SUCCESS => return .{ .nlink = @intCast(stx.nlink), .size = stx.size },
            .INTR => continue,
            .BADF => return error.BadFileDescriptor,
            .FAULT => unreachable,
            .IO => return error.InputOutput,
            .LOOP => return error.SymLinkLoop,
            .NAMETOOLONG => return error.NameTooLong,
            .NOENT => return error.FileNotFound,
            .NOMEM => return error.SystemResources,
            .NOTDIR => return error.NotDir,
            .ACCES => return error.AccessDenied,
            else => |err| return posix.unexpectedErrno(err),
        }
    }
}

pub fn fchown(fd: posix.fd_t, owner: linux.uid_t, group: linux.gid_t) !void {
    while (true) {
        switch (linux.errno(linux.fchown(fd, owner, group))) {
            .SUCCESS => return,
            .INTR => continue,
            .BADF => return error.BadFileDescriptor,
            .INVAL => return error.InvalidArgument,
            .IO => return error.InputOutput,
            .PERM => return error.AccessDenied,
            .ROFS => return error.ReadOnlyFileSystem,
            else => |err| return posix.unexpectedErrno(err),
        }
    }
}

pub fn fchmodat(dirfd: posix.fd_t, path: []const u8, mode: u32, flags: u32) !void {
    const path_c = try posix.toPosixPath(path);
    while (true) {
        const rc = if (flags == 0)
            linux.fchmodat(dirfd, &path_c, @intCast(mode))
        else
            linux.fchmodat2(dirfd, &path_c, @intCast(mode), flags);
        switch (linux.errno(rc)) {
            .SUCCESS => return,
            .INTR => continue,
            .ACCES => return error.AccessDenied,
            .BADF => return error.BadFileDescriptor,
            .FAULT => unreachable,
            .INVAL => return error.InvalidArgument,
            .IO => return error.InputOutput,
            .LOOP => return error.SymLinkLoop,
            .NAMETOOLONG => return error.NameTooLong,
            .NOENT => return error.FileNotFound,
            .NOMEM => return error.SystemResources,
            .NOTDIR => return error.NotDir,
            .PERM => return error.AccessDenied,
            .ROFS => return error.ReadOnlyFileSystem,
            else => |err| return posix.unexpectedErrno(err),
        }
    }
}

pub fn pipe2(flags: linux.O) ![2]posix.fd_t {
    var fds: [2]posix.fd_t = undefined;
    while (true) {
        switch (linux.errno(linux.pipe2(&fds, flags))) {
            .SUCCESS => return fds,
            .INTR => continue,
            .FAULT => unreachable,
            .INVAL => return error.InvalidArgument,
            .MFILE => return error.ProcessFdQuotaExceeded,
            .NFILE => return error.SystemFdQuotaExceeded,
            else => |err| return posix.unexpectedErrno(err),
        }
    }
}

pub fn socket(domain: u32, socket_type: u32, protocol: u32) !posix.fd_t {
    const rc = linux.socket(domain, socket_type, protocol);
    switch (linux.errno(rc)) {
        .SUCCESS => return @intCast(rc),
        .ACCES, .PERM => return error.AccessDenied,
        .AFNOSUPPORT => return error.AddressFamilyNotSupported,
        .INVAL => return error.InvalidArgument,
        .MFILE => return error.ProcessFdQuotaExceeded,
        .NFILE => return error.SystemFdQuotaExceeded,
        .NOBUFS, .NOMEM => return error.SystemResources,
        .PROTONOSUPPORT => return error.ProtocolNotSupported,
        else => |err| return posix.unexpectedErrno(err),
    }
}

pub fn connect(fd: posix.fd_t, addr: *const anyopaque, len: linux.socklen_t) !void {
    while (true) {
        switch (linux.errno(linux.connect(fd, addr, len))) {
            .SUCCESS => return,
            .INTR => continue,
            .ACCES, .PERM => return error.AccessDenied,
            .ADDRINUSE => return error.AddressInUse,
            .ADDRNOTAVAIL => return error.AddressNotAvailable,
            .AFNOSUPPORT => return error.AddressFamilyNotSupported,
            .AGAIN => return error.SystemResources,
            .ALREADY => return error.ConnectionPending,
            .BADF => return error.BadFileDescriptor,
            .CONNREFUSED => return error.ConnectionRefused,
            .FAULT => unreachable,
            .INPROGRESS => return error.WouldBlock,
            .ISCONN => return error.AlreadyConnected,
            .NETUNREACH => return error.NetworkUnreachable,
            .NOTSOCK => return error.FileDescriptorNotASocket,
            .PROTOTYPE => return error.ProtocolMismatch,
            .TIMEDOUT => return error.ConnectionTimedOut,
            else => |err| return posix.unexpectedErrno(err),
        }
    }
}

pub fn mkdir(path: []const u8, mode: u32) !void {
    const path_c = try posix.toPosixPath(path);
    while (true) {
        switch (linux.errno(linux.mkdir(&path_c, @intCast(mode)))) {
            .SUCCESS => return,
            .INTR => continue,
            .ACCES, .PERM => return error.AccessDenied,
            .EXIST => return error.PathAlreadyExists,
            .FAULT => unreachable,
            .LOOP => return error.SymLinkLoop,
            .MLINK => return error.LinkQuotaExceeded,
            .NAMETOOLONG => return error.NameTooLong,
            .NOENT => return error.FileNotFound,
            .NOMEM => return error.SystemResources,
            .NOSPC => return error.NoSpaceLeft,
            .NOTDIR => return error.NotDir,
            .ROFS => return error.ReadOnlyFileSystem,
            else => |err| return posix.unexpectedErrno(err),
        }
    }
}

pub fn eventfd(initval: u32, flags: u32) !posix.fd_t {
    const rc = linux.eventfd(initval, flags);
    switch (linux.errno(rc)) {
        .SUCCESS => return @intCast(rc),
        .INVAL => return error.InvalidArgument,
        .MFILE => return error.ProcessFdQuotaExceeded,
        .NFILE => return error.SystemFdQuotaExceeded,
        .NODEV, .NOMEM => return error.SystemResources,
        else => |err| return posix.unexpectedErrno(err),
    }
}

pub fn signalfd(fd: posix.fd_t, mask: *const std.c.sigset_t, flags: u32) !posix.fd_t {
    const rc = std.c.signalfd(fd, mask, flags);
    switch (posix.errno(rc)) {
        .SUCCESS => return @intCast(rc),
        .BADF => return error.BadFileDescriptor,
        .INVAL => return error.InvalidArgument,
        .MFILE => return error.ProcessFdQuotaExceeded,
        .NFILE => return error.SystemFdQuotaExceeded,
        .NODEV, .NOMEM => return error.SystemResources,
        else => |err| return posix.unexpectedErrno(err),
    }
}

pub fn bind(fd: posix.fd_t, addr: *const anyopaque, len: linux.socklen_t) !void {
    while (true) {
        switch (linux.errno(linux.bind(fd, @ptrCast(@alignCast(addr)), len))) {
            .SUCCESS => return,
            .INTR => continue,
            .ACCES, .PERM => return error.AccessDenied,
            .ADDRINUSE => return error.AddressInUse,
            .BADF => return error.BadFileDescriptor,
            .INVAL => return error.InvalidArgument,
            .NOTSOCK => return error.FileDescriptorNotASocket,
            else => |err| return posix.unexpectedErrno(err),
        }
    }
}

pub fn listen(fd: posix.fd_t, backlog: u32) !void {
    switch (linux.errno(linux.listen(fd, backlog))) {
        .SUCCESS => return,
        .BADF => return error.BadFileDescriptor,
        .DESTADDRREQ => return error.DestinationAddressRequired,
        .INVAL => return error.InvalidArgument,
        .NOTSOCK => return error.FileDescriptorNotASocket,
        .OPNOTSUPP => return error.OperationNotSupported,
        else => |err| return posix.unexpectedErrno(err),
    }
}

pub fn accept(fd: posix.fd_t, addr: ?*linux.sockaddr, len: ?*linux.socklen_t, flags: u32) !posix.fd_t {
    while (true) {
        const rc = linux.accept4(fd, addr, len, flags);
        switch (linux.errno(rc)) {
            .SUCCESS => return @intCast(rc),
            .INTR => continue,
            .AGAIN => return error.WouldBlock,
            .BADF => return error.BadFileDescriptor,
            .CONNABORTED => return error.ConnectionAborted,
            .FAULT => unreachable,
            .INVAL => return error.InvalidArgument,
            .MFILE => return error.ProcessFdQuotaExceeded,
            .NFILE => return error.SystemFdQuotaExceeded,
            .NOBUFS, .NOMEM => return error.SystemResources,
            .NOTSOCK => return error.FileDescriptorNotASocket,
            .OPNOTSUPP => return error.OperationNotSupported,
            .PERM => return error.AccessDenied,
            else => |err| return posix.unexpectedErrno(err),
        }
    }
}

pub fn recv(fd: posix.fd_t, buffer: []u8, flags: u32) !usize {
    while (true) {
        const rc = linux.recvfrom(fd, buffer.ptr, buffer.len, flags, null, null);
        switch (linux.errno(rc)) {
            .SUCCESS => return rc,
            .INTR => continue,
            .AGAIN => return error.WouldBlock,
            .BADF => return error.BadFileDescriptor,
            .CONNREFUSED => return error.ConnectionRefused,
            .FAULT => unreachable,
            .INVAL => return error.InvalidArgument,
            .NOMEM => return error.SystemResources,
            .NOTCONN => return error.SocketNotConnected,
            .NOTSOCK => return error.FileDescriptorNotASocket,
            else => |err| return posix.unexpectedErrno(err),
        }
    }
}

pub const NullWriter = struct {
    pub fn write(_: NullWriter, bytes: []const u8) error{}!usize {
        return bytes.len;
    }

    pub fn writeAll(_: NullWriter, _: []const u8) error{}!void {}

    pub fn print(_: NullWriter, comptime _: []const u8, _: anytype) error{}!void {}

    pub fn writeByte(_: NullWriter, _: u8) error{}!void {}

    pub fn splatByteAll(_: NullWriter, _: u8, _: usize) error{}!void {}
};

pub const null_writer = NullWriter{};

pub const FdWriter = struct {
    fd: posix.fd_t,

    pub fn write(self: FdWriter, bytes: []const u8) !usize {
        return writeFd(self.fd, bytes);
    }

    pub fn writeAll(self: FdWriter, bytes: []const u8) !void {
        var written: usize = 0;
        while (written < bytes.len) {
            written += try self.write(bytes[written..]);
        }
    }

    pub fn print(self: FdWriter, comptime fmt: []const u8, args: anytype) !void {
        var buf: [1024]u8 = undefined;
        const out = std.fmt.bufPrint(&buf, fmt, args) catch {
            const heap = try std.fmt.allocPrint(std.heap.page_allocator, fmt, args);
            defer std.heap.page_allocator.free(heap);
            try self.writeAll(heap);
            return;
        };
        try self.writeAll(out);
    }

    pub fn writeByte(self: FdWriter, byte: u8) !void {
        try self.writeAll((&byte)[0..1]);
    }

    pub fn splatByteAll(self: FdWriter, byte: u8, n: usize) !void {
        var buf: [256]u8 = undefined;
        @memset(&buf, byte);
        var remaining = n;
        while (remaining > 0) {
            const chunk = @min(remaining, buf.len);
            try self.writeAll(buf[0..chunk]);
            remaining -= chunk;
        }
    }
};

pub fn fdWriter(fd: posix.fd_t) FdWriter {
    return .{ .fd = fd };
}
