const std = @import("std");

pub extern fn memset(dst: *anyopaque, c: c_int, n: c_uint) *anyopaque;

pub extern fn memcmp(v1: *const anyopaque, v2: *const anyopaque, n: c_uint) c_int;

pub extern fn memmove(dst: *anyopaque, src: *const anyopaque, n: c_uint) *anyopaque;

// memcpy exists to placate GCC.  Use memmove.
pub extern fn memcpy(dst: *anyopaque, src: *const anyopaque, n: c_uint) *anyopaque;

pub extern fn strncmp(p: [*]const u8, q: [*]const u8, n: c_uint) c_int;

// Like strncpy but guaranteed to NUL-terminate.
pub extern fn strncpy(s: [*]u8, t: [*]const u8, n: c_int) [*]u8;

pub extern fn safestrcpy(s: [*:0]u8, t: [*:0]const u8, n: c_int) [*]u8;

pub extern fn strlen(s: [*]const u8) c_int;
