const std = @import("std");

pub export fn memset(dst: *anyopaque, c: c_int, n: c_uint) *anyopaque {
    var cdst: [*]u8 = @alignCast(@ptrCast(dst));
    for (0..n) |i| {
        cdst[i] = @intCast(c);
    }
    return dst;
}

pub export fn memcmp(v1: *const anyopaque, v2: *const anyopaque, n: c_uint) c_int {
    var s1: [*]const u8 = @alignCast(@ptrCast(v1));
    var s2: [*]const u8 = @alignCast(@ptrCast(v2));

    for (0..n) |_| {
        if (s1[0] != s2[0]) {
            return s1[0] - s2[0];
        }
        s1 += 1;
        s2 += 1;
    }

    return 0;
}

pub export fn memmove(dst: *anyopaque, src: *const anyopaque, n: c_uint) *anyopaque {
    if (n == 0) {
        return dst;
    }

    var s: [*]const u8 = @alignCast(@ptrCast(src));
    var d: [*]u8 = @alignCast(@ptrCast(dst));
    const s_int = @intFromPtr(s);
    const d_int = @intFromPtr(s);
    // var n_int =@intFromPtr(s);
    if (s_int < d_int and s_int + n > d_int) {
        s += n;
        d += n;
        for (0..n) |_| {
            d -= 1;
            s -= 1;
            d[0] = s[0];
        }
    } else for (0..n) |_| {
        d[0] = s[0];
        d += 1;
        s += 1;
    }

    return dst;
}

// memcpy exists to placate GCC.  Use memmove.
pub export fn memcpy(dst: *anyopaque, src: *const anyopaque, n: c_uint) *anyopaque {
    return memmove(dst, src, n);
}

pub export fn strncmp(p_param: [*]const u8, q_param: [*]const u8, n_param: c_uint) c_int {
    var p = p_param;
    var q = q_param;
    var n = n_param;
    while (n > 0 and p[0] != 0 and p[0] == q[0]) {
        n -= 1;
        p += 1;
        q += 1;
    }
    if (n == 0) {
        return 0;
    }
    const p_int: c_int = @intCast(p[0]);
    const q_int: c_int = @intCast(q[0]);
    return p_int - q_int;
}

// Like strncpy but guaranteed to NUL-terminate.
pub export fn strncpy(s_param: [*]u8, t_param: [*]const u8, n_param: c_int) [*]u8 {
    var s = s_param;
    var t = t_param;
    var n = n_param;

    while (n > 0) {
        s[0] = t[0];

        s += 1;
        t += 1;
        n -= 1;

        if (t[0] == 0) break;
    }

    while (n > 0) : (n -= 1) {
        s[0] = 0;
        s += 1;
    }
    return s_param;
}

pub export fn safestrcpy(s_param: [*:0]u8, t_param: [*:0]const u8, n_param: c_int) [*]u8 {
    var s = s_param;
    var t = t_param;
    var n = n_param;
    if (n <= 0) {
        return s_param;
    }
    while (n > 0) {
        s[0] = t[0];

        s += 1;
        t += 1;
        n -= 1;

        if (t[0] == 0) break;
    }
    s[0] = 0;
    return s_param;
}

pub export fn strlen(s: [*]const u8) c_int {
    var n: usize = 0;

    while (s[n] != 0) {
        n += 1;
    }
    return @intCast(n);
}
