// What the test host's native files share. Nothing here is in the shipping app.
#pragma once
#include <stdint.h>
#include <sys/types.h>
#import <Foundation/Foundation.h>

#define MINT_TESTHOST_TOKEN 0x6d696e7467756172ull

uint64_t mint_testhost_token(void);
NSDictionary *mint_testhost_blocked(void);
NSString *mint_testhost_clipboard(void);
int mint_testhost_tree(pid_t *out, int cap);
int32_t mint_testhost_onscreen(void);
void mint_testhost_measure_after_guard(void);
void mint_testhost_measure_start(void);
NSDictionary *mint_testhost_startup(void);
int mint_testhost_measured_tree(pid_t *out, int cap);
void mint_testhost_menu_plan(NSInteger pick);
NSArray *mint_testhost_menus(void);
NSDictionary *mint_testhost_guards(Class cls);
