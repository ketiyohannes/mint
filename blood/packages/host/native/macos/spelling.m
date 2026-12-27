// host.Spelling.Live: the macOS spell checker, in the languages the learner chose in System
// Settings. Only checks and guesses: nothing here learns or ignores a word or sets a language,
// so the learner's dictionary and settings stay as they were.
#import <AppKit/AppKit.h>
#include "answer.h"

// NSSpellChecker is one shared object; one caller at a time.
static NSObject *checker_lock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}

// Writes each misspelling as a start and an end, in UTF-16 offsets as NSString counts them,
// into out while it has room; returns how many words that took in all.
uint64_t mint_host_spell_check(const uint8_t *text, size_t len, uint64_t *out, size_t cap) {
    @autoreleasepool {
        NSString *s = mint_host_string(text, len);
        uint64_t n = 0;
        @synchronized (checker_lock()) {
            NSSpellChecker *sc = [NSSpellChecker sharedSpellChecker];
            // A tag of its own, closed after, so no word ignored elsewhere is ignored here.
            NSInteger tag = [NSSpellChecker uniqueSpellDocumentTag];
            NSUInteger at = 0;
            while (at < s.length) {
                NSRange r = [sc checkSpellingOfString:s startingAt:at language:nil wrap:NO inSpellDocumentWithTag:tag wordCount:NULL];
                if (r.location == NSNotFound || r.length == 0 || r.location < at) break;
                if (n + 2 <= cap) {
                    out[n] = r.location;
                    out[n + 1] = NSMaxRange(r);
                }
                n += 2;
                at = NSMaxRange(r);
            }
            [sc closeSpellDocumentWithTag:tag];
        }
        return n;
    }
}

// The checker's guesses for one word, best first, one per line.
uint64_t mint_host_spell_guesses(const uint8_t *word, size_t len, uint8_t *buf, size_t cap) {
    @autoreleasepool {
        NSString *w = mint_host_string(word, len);
        NSArray<NSString *> *g = nil;
        if (w.length > 0) {
            @synchronized (checker_lock()) {
                NSSpellChecker *sc = [NSSpellChecker sharedSpellChecker];
                NSInteger tag = [NSSpellChecker uniqueSpellDocumentTag];
                g = [sc guessesForWordRange:NSMakeRange(0, w.length) inString:w language:nil inSpellDocumentWithTag:tag];
                [sc closeSpellDocumentWithTag:tag];
            }
        }
        return mint_host_answer([g ?: @[] componentsJoinedByString:@"\n"], buf, cap);
    }
}
