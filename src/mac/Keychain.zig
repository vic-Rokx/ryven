//! One secret in the user's login keychain, the database's URL: it has a
//! password in it, and the app's preferences are a file anyone's backup has.
const std = @import("std");

const Ref = *const anyopaque;

extern "c" const kCFTypeDictionaryKeyCallBacks: anyopaque;
extern "c" const kCFTypeDictionaryValueCallBacks: anyopaque;
extern "c" const kCFBooleanTrue: Ref;
extern "c" fn CFDictionaryCreateMutable(allocator: ?Ref, capacity: isize, keys: *const anyopaque, values: *const anyopaque) ?*anyopaque;
extern "c" fn CFDictionarySetValue(dictionary: *anyopaque, key: Ref, value: Ref) void;
extern "c" fn CFStringCreateWithBytes(allocator: ?Ref, bytes: [*]const u8, len: isize, encoding: u32, external: u8) ?Ref;
extern "c" fn CFDataCreate(allocator: ?Ref, bytes: [*]const u8, len: isize) ?Ref;
extern "c" fn CFDataGetBytePtr(data: Ref) [*]const u8;
extern "c" fn CFDataGetLength(data: Ref) isize;
extern "c" fn CFRelease(ref: Ref) void;

extern "c" const kSecClass: Ref;
extern "c" const kSecClassGenericPassword: Ref;
extern "c" const kSecAttrService: Ref;
extern "c" const kSecAttrAccount: Ref;
extern "c" const kSecAttrLabel: Ref;
extern "c" const kSecValueData: Ref;
extern "c" const kSecReturnData: Ref;
extern "c" fn SecItemCopyMatching(query: Ref, result: *?Ref) i32;
extern "c" fn SecItemAdd(attributes: Ref, result: ?*?Ref) i32;
extern "c" fn SecItemUpdate(query: Ref, changes: Ref) i32;

const not_found: i32 = -25300;

const service = @import("build_options").mac_id;
const account = "database";

/// Allocated from `allocator`; null when there is none, or when the user does
/// not let the app read it.
pub fn load(allocator: std.mem.Allocator) ?[]const u8 {
    const query = item() orelse return null;
    defer CFRelease(query);
    CFDictionarySetValue(query, kSecReturnData, kCFBooleanTrue);
    var result: ?Ref = null;
    if (SecItemCopyMatching(query, &result) != 0) return null;
    const data = result orelse return null;
    defer CFRelease(data);
    return allocator.dupe(u8, CFDataGetBytePtr(data)[0..@intCast(CFDataGetLength(data))]) catch null;
}

/// Replaces what was there.
pub fn save(secret: []const u8) !void {
    const data = CFDataCreate(null, secret.ptr, @intCast(secret.len)) orelse return error.OutOfMemory;
    defer CFRelease(data);
    const query = item() orelse return error.OutOfMemory;
    defer CFRelease(query);
    const changes = dictionary() orelse return error.OutOfMemory;
    defer CFRelease(changes);
    CFDictionarySetValue(changes, kSecValueData, data);
    var status = SecItemUpdate(query, changes);
    if (status == not_found) {
        CFDictionarySetValue(query, kSecValueData, data);
        const label = string("Ryven database") orelse return error.OutOfMemory;
        defer CFRelease(label);
        CFDictionarySetValue(query, kSecAttrLabel, label);
        status = SecItemAdd(query, null);
    }
    if (status != 0) return error.KeychainRefused;
}

/// What names the secret.
fn item() ?*anyopaque {
    const query = dictionary() orelse return null;
    const service_ref = string(service) orelse return null;
    defer CFRelease(service_ref);
    const account_ref = string(account) orelse return null;
    defer CFRelease(account_ref);
    CFDictionarySetValue(query, kSecClass, kSecClassGenericPassword);
    CFDictionarySetValue(query, kSecAttrService, service_ref);
    CFDictionarySetValue(query, kSecAttrAccount, account_ref);
    return query;
}

fn dictionary() ?*anyopaque {
    return CFDictionaryCreateMutable(null, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
}

fn string(text: []const u8) ?Ref {
    const utf8 = 0x08000100;
    return CFStringCreateWithBytes(null, text.ptr, @intCast(text.len), utf8, 0);
}
