// The Keychain calls behind store.Keychain.Live: generic passwords under a service name and an
// account, never synced to iCloud. Names are UTF-8 without NUL and are checked before
// Security.framework is asked. exists and accounts ask for attributes only, never the data.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <stdint.h>
#include <string.h>

#if !__has_feature(objc_arc)
#error "keychain.m must be compiled with -fobjc-arc"
#endif

// What every call answers; store.keychain_error reads them.
enum {
    MINT_KEYCHAIN_OK = 0,
    MINT_KEYCHAIN_NOT_FOUND = 1,
    MINT_KEYCHAIN_LOCKED = 2,
    MINT_KEYCHAIN_FAILED = 3,
};

// Longer names are refused; mint's are well under it.
#define MINT_KEYCHAIN_MAX_NAME 4096u
// Matches store.KEYCHAIN_MAX_SECRET.
#define MINT_KEYCHAIN_MAX_SECRET 16384u

static NSString *name_of(const uint8_t *bytes, uint64_t len) {
    if (bytes == NULL || len == 0 || len > MINT_KEYCHAIN_MAX_NAME) return nil;
    if (memchr(bytes, 0, (size_t)len) != NULL) return nil;
    return [[NSString alloc] initWithBytes:bytes length:(NSUInteger)len encoding:NSUTF8StringEncoding];
}

static int32_t answer(OSStatus status) {
    switch (status) {
        case errSecSuccess:
            return MINT_KEYCHAIN_OK;
        case errSecItemNotFound:
            return MINT_KEYCHAIN_NOT_FOUND;
        case errSecInteractionNotAllowed:
        case errSecAuthFailed:
        case errSecUserCanceled:
        case errSecNoAccessForItem:
        case errSecNotAvailable:
        case errSecNoSuchKeychain:
        case errSecMissingEntitlement:
            return MINT_KEYCHAIN_LOCKED;
        default:
            return MINT_KEYCHAIN_FAILED;
    }
}

// The items under service, or under service and account; never a synchronizable one.
static NSMutableDictionary *query(NSString *service, NSString *account) {
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    q[(__bridge id)kSecClass] = (__bridge id)kSecClassGenericPassword;
    q[(__bridge id)kSecAttrService] = service;
    if (account != nil) q[(__bridge id)kSecAttrAccount] = account;
    q[(__bridge id)kSecAttrSynchronizable] = (__bridge id)kCFBooleanFalse;
    return q;
}

int32_t mint_store_keychain_read(const uint8_t *svc, uint64_t svc_len, const uint8_t *acct, uint64_t acct_len,
                                 uint8_t *out, uint64_t out_cap, uint64_t *out_len) {
    if (out_len == NULL) return MINT_KEYCHAIN_FAILED;
    *out_len = 0;
    @autoreleasepool {
        NSString *service = name_of(svc, svc_len);
        NSString *account = name_of(acct, acct_len);
        if (service == nil || account == nil || out == NULL) return MINT_KEYCHAIN_FAILED;
        NSMutableDictionary *q = query(service, account);
        q[(__bridge id)kSecReturnData] = @YES;
        q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
        CFTypeRef found = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)q, &found);
        if (status != errSecSuccess) {
            if (found != NULL) CFRelease(found);
            return answer(status);
        }
        if (found == NULL || CFGetTypeID(found) != CFDataGetTypeID()) {
            if (found != NULL) CFRelease(found);
            return MINT_KEYCHAIN_FAILED;
        }
        CFIndex len = CFDataGetLength((CFDataRef)found);
        if (len <= 0 || (uint64_t)len > out_cap) {
            CFRelease(found);
            return MINT_KEYCHAIN_FAILED;
        }
        memcpy(out, CFDataGetBytePtr((CFDataRef)found), (size_t)len);
        *out_len = (uint64_t)len;
        CFRelease(found);
        return MINT_KEYCHAIN_OK;
    }
}

int32_t mint_store_keychain_write(const uint8_t *svc, uint64_t svc_len, const uint8_t *acct, uint64_t acct_len,
                                  const uint8_t *secret, uint64_t secret_len) {
    @autoreleasepool {
        NSString *service = name_of(svc, svc_len);
        NSString *account = name_of(acct, acct_len);
        if (service == nil || account == nil) return MINT_KEYCHAIN_FAILED;
        if (secret == NULL || secret_len == 0 || secret_len > MINT_KEYCHAIN_MAX_SECRET) return MINT_KEYCHAIN_FAILED;
        // Lent for these calls only, so the secret is not copied into a buffer mint cannot wipe.
        NSData *data = [NSData dataWithBytesNoCopy:(void *)secret length:(NSUInteger)secret_len freeWhenDone:NO];
        NSMutableDictionary *q = query(service, account);
        NSDictionary *change = @{(__bridge id)kSecValueData: data};
        OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)q, (__bridge CFDictionaryRef)change);
        if (status == errSecItemNotFound) {
            NSMutableDictionary *add = query(service, account);
            add[(__bridge id)kSecValueData] = data;
            add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
            status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
            if (status == errSecDuplicateItem) {
                status = SecItemUpdate((__bridge CFDictionaryRef)q, (__bridge CFDictionaryRef)change);
            }
        }
        return answer(status);
    }
}

int32_t mint_store_keychain_delete(const uint8_t *svc, uint64_t svc_len, const uint8_t *acct, uint64_t acct_len) {
    @autoreleasepool {
        NSString *service = name_of(svc, svc_len);
        NSString *account = name_of(acct, acct_len);
        if (service == nil || account == nil) return MINT_KEYCHAIN_FAILED;
        return answer(SecItemDelete((__bridge CFDictionaryRef)query(service, account)));
    }
}

int32_t mint_store_keychain_exists(const uint8_t *svc, uint64_t svc_len, const uint8_t *acct, uint64_t acct_len) {
    @autoreleasepool {
        NSString *service = name_of(svc, svc_len);
        NSString *account = name_of(acct, acct_len);
        if (service == nil || account == nil) return MINT_KEYCHAIN_FAILED;
        NSMutableDictionary *q = query(service, account);
        q[(__bridge id)kSecReturnAttributes] = @YES;
        q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
        CFTypeRef found = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)q, &found);
        if (found != NULL) CFRelease(found);
        return answer(status);
    }
}

// Writes each account name followed by a NUL into out. Names holding a NUL are left out.
int32_t mint_store_keychain_accounts(const uint8_t *svc, uint64_t svc_len, uint8_t *out, uint64_t out_cap,
                                     uint64_t *out_len) {
    if (out_len == NULL) return MINT_KEYCHAIN_FAILED;
    *out_len = 0;
    @autoreleasepool {
        NSString *service = name_of(svc, svc_len);
        if (service == nil || out == NULL) return MINT_KEYCHAIN_FAILED;
        NSMutableDictionary *q = query(service, nil);
        q[(__bridge id)kSecReturnAttributes] = @YES;
        q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitAll;
        CFTypeRef found = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)q, &found);
        if (status != errSecSuccess) {
            if (found != NULL) CFRelease(found);
            return answer(status);
        }
        id items = (__bridge_transfer id)found;
        if (![items isKindOfClass:[NSArray class]]) return MINT_KEYCHAIN_FAILED;
        uint64_t used = 0;
        for (id item in (NSArray *)items) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            id account = ((NSDictionary *)item)[(__bridge id)kSecAttrAccount];
            if (![account isKindOfClass:[NSString class]]) continue;
            const char *utf8 = [(NSString *)account UTF8String];
            if (utf8 == NULL) continue;
            size_t len = strlen(utf8);
            if (len != [(NSString *)account lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) continue;
            if (used + len + 1 > out_cap) return MINT_KEYCHAIN_FAILED;
            memcpy(out + used, utf8, len);
            out[used + len] = 0;
            used += len + 1;
        }
        *out_len = used;
        return MINT_KEYCHAIN_OK;
    }
}
